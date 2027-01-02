"""Exercise the bundled MCP server, CLI, store and ranking with synthetic fixtures.

Pass the built app's Contents/MacOS/Sorekana executable as the first argument.
Pass --coreml-only after the executable for the default 0.4.0 installer build.
All dictionary data is stored in an isolated temporary directory.
"""
import concurrent.futures
import copy
import json
import os
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import sys
import tempfile
import time


def entry(reading, surface, count=5, context=None):
    return {"reading": reading, "surface": surface, "count": count,
            "last_seen": "2026-01-01",
            "contexts": ([{"left_context": context, "count": count,
                           "last_seen": "2026-01-01"}] if context else [])}


def snapshot(source, revision, entries):
    return {"schema_version": 1, "source_id": source, "revision": revision,
            "generated_on": "2026-01-02", "entries": entries}


class MCP:
    def __init__(self, executable, env):
        self.process = subprocess.Popen([executable, "mcp", "serve"], env=env,
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.seq = 0
        init = self.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                           "clientInfo": {"name": "synthetic-test", "version": "1"}})
        assert init["protocolVersion"] == "2025-11-25" and "weekly" in init["instructions"]
        self.process.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        self.process.stdin.flush()

    def request(self, method, params=None):
        self.seq += 1
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.seq,
                                             "method": method, "params": params or {}}, ensure_ascii=False) + "\n")
        self.process.stdin.flush()
        response = json.loads(self.process.stdout.readline())
        assert response["id"] == self.seq and "result" in response, response
        return response["result"]

    def call(self, name, **args):
        result = self.request("tools/call", {"name": name, "arguments": args})
        decoded = json.loads(result["content"][0]["text"])
        assert decoded == result["structuredContent"], result
        return decoded

    def close(self):
        self.process.stdin.close()
        assert self.process.wait(timeout=10) == 0
        self.process.stdout.close()


def test(executable, probe, env, assets):
    mcp = MCP(executable, env)
    def status(source, import_id=None):
        args = {"source_id": source}
        if import_id:
            args["import_id"] = import_id
        return mcp.call("get_import_status", **args)
    def preview(data):
        return mcp.call("preview_import", snapshot=data)
    def apply(import_id):
        return mcp.call("import_dictionary", import_id=import_id)
    def manage(*args):
        return subprocess.check_output([probe, *args], env=env, text=True).strip()
    def rank(context, learned=False):
        return json.loads(manage("rank", "けんとう", context, "検討", str(learned).lower()))
    try:
        tools = mcp.request("tools/list")["tools"]
        assert {x["name"] for x in tools} == {"get_dictionary_spec", "get_import_status", "record_dictionary_check", "validate_dictionary",
                                              "preview_import", "import_dictionary", "evaluate_standard_conversion"}
        spec = mcp.call("get_dictionary_spec")
        assert spec["schema_version"] == 1 and spec["example"]["entries"]
        assert any("weekly" in instruction for instruction in spec["instructions"])
        def check_source(revision):
            return mcp.call("record_dictionary_check", source_id=source, accepted_revision=revision)
        source = "synthetic-a"
        left = "前の行\n文脈を"
        checks = [{"reading": "さくせい", "surface": "作成"},
                  {"reading": "さくせい", "surface": "合成テスト用架空表記XYZ"},
                  {"reading": "けんとう", "surface": "拳闘", "context": left}]
        assert mcp.call("evaluate_standard_conversion", items=[])["status"] == "invalid"
        assert mcp.call("evaluate_standard_conversion", items=[{"reading": "ケントウ", "surface": "検討"}])["error"]["code"] == "invalid_reading"
        assert mcp.call("evaluate_standard_conversion", items=[{"reading": "けんとう", "surface": "検討", "context": None}])["status"] == "invalid"
        baseline = mcp.call("evaluate_standard_conversion", items=checks)["results"]
        assert baseline[0]["rank"] is not None and baseline[0]["model"]
        assert baseline[1]["assessment"] == "standard_missing" and baseline[1]["rank"] is None
        assert baseline[0]["top_candidates"] == baseline[1]["top_candidates"]
        assert baseline[2]["assessment"] != "unavailable"
        assert not list(assets.iterdir()), "baseline evaluation must not create personal data"
        settings = assets / "settings.plist"
        settings.write_bytes(plistlib.dumps({"Model": "synthetic-unavailable"}))
        unavailable = mcp.call("evaluate_standard_conversion", items=checks[:1])["results"][0]
        if sys.argv[2:] == ["--coreml-only"]:
            # The bundled build ignores stale model preferences when upgrading.
            assert unavailable == baseline[0]
        else:
            assert unavailable["assessment"] == "unavailable" and unavailable["rank"] is None
        settings.unlink()
        print("standard conversion:", [(r["surface"], r["rank"], r["assessment"]) for r in baseline])
        first = snapshot(source, 1, [entry("けんとう", "拳闘", 5, left),
                                      entry("けんとう", "健闘", 3)])
        state = status(source)
        assert state["status"] == "unregistered" and state["next_revision"] == 1
        assert state["last_checked_at"] is None and state["next_check_at"] is None
        assert check_source(1)["status"] == "not_authorized"
        inbox = Path(state["inbox"])
        assert mcp.call("validate_dictionary", snapshot=first)["status"] == "valid"
        variants = snapshot("synthetic-variants", 1, [entry("えーぴーあい", "API", 5), entry("えーぴーあい", "Api", 3),
                                                       entry("えーぴーあい", "別表記", 2), entry("あぴ", "api")])
        quality = mcp.call("validate_dictionary", snapshot=variants)["quality"]
        assert quality == {"case_variant_group_count": 1, "case_variant_groups": [
            {"reading": "えーぴーあい", "variant_count": 2, "variants": [{"surface": "API", "count": 5}, {"surface": "Api", "count": 3}]}]}
        variant_preview = preview(variants)
        assert variant_preview["quality"] == quality and variant_preview["diff"]["added"] == 4
        assert "quality" not in status("synthetic-variants", variant_preview["import_id"])
        manage("reject", variant_preview["import_id"])
        bad = copy.deepcopy(first)
        bad["entries"].append(bad["entries"][0])
        assert mcp.call("validate_dictionary", snapshot=bad)["error"]["code"] == "duplicate_entry"
        bad = copy.deepcopy(first)
        bad["entries"][0]["count"] = True
        assert mcp.call("validate_dictionary", snapshot=bad)["error"]["code"] == "invalid_integer"
        bad = copy.deepcopy(first)
        bad["entries"][0]["contexts"][0]["count"] = 6
        assert mcp.call("validate_dictionary", snapshot=bad)["error"]["code"] == "context_count_exceeds_entry"
        outside = assets / "outside.json"
        outside.write_text(json.dumps(first), encoding="utf-8")
        (inbox / "symlink.json").symlink_to(outside)
        assert mcp.call("validate_dictionary", file_name="../outside.json")["status"] == "invalid"
        assert mcp.call("validate_dictionary", file_name="symlink.json")["status"] == "invalid"
        (inbox / "duplicate.json").write_text('{"source_id":"a","source_id":"b"}')
        assert mcp.call("validate_dictionary", file_name="duplicate.json")["error"]["code"] == "duplicate_or_invalid_key"
        file = inbox / "snapshot.json"
        file.write_text(json.dumps(first), encoding="utf-8")
        item = mcp.call("preview_import", file_name=file.name)
        import_id = item["import_id"]
        assert item["requires_review"] and item["diff"]["added"] == 2
        assert preview(first)["import_id"] == import_id
        assert apply(import_id)["status"] == "needs_review"
        assert rank(left) == ["検討"]
        file.write_text("corrupt after preview", encoding="utf-8")
        assert manage("approve", import_id, "true") == "applied"
        assert status(source, import_id)["active_revision"] == 1
        db = assets / "agent-dictionaries" / "dictionary.sqlite3"
        before = status(source)
        assert before["last_updated_at"] == before["last_checked_at"] and before["last_updated_at"]
        with sqlite3.connect(db) as conn:
            conn.execute("UPDATE source_checks SET checked=checked-604800 WHERE source=?", (source,))
        assert status(source)["next_check_at"] == before["last_checked_at"]
        assert check_source(True)["status"] == "invalid"
        assert check_source(2)["error"]["code"] == "stale_revision"
        checked = check_source(1)
        assert checked["status"] == "checked"
        assert status(source)["last_checked_at"] == checked["last_checked_at"]
        assert status(source)["last_updated_at"] == before["last_updated_at"]
        assert status(source)["next_revision"] == 2
        with sqlite3.connect(db) as conn:
            persisted = [data for (data,) in conn.execute("SELECT data FROM entries")]
        assert any("拳闘" in data and '"long":' in data and left not in data and "前の行" not in data for data in persisted)
        assert rank(left)[:2] == ["拳闘", "検討"]
        assert mcp.call("evaluate_standard_conversion", items=checks)["results"] == baseline
        assert rank("違う前置き文脈を")[:2] == ["拳闘", "検討"]
        assert rank("別の文脈")[:2] == ["検討", "拳闘"]
        assert rank(left, True)[0] == "検討"
        assert preview(first)["status"] == "unchanged"
        assert apply(import_id)["status"] == "unchanged"
        conflict = copy.deepcopy(first)
        conflict["entries"][0]["count"] = 6
        assert preview(conflict)["status"] == "conflict"
        second = snapshot(source, 2, [entry("けんとう", "拳闘", 8, left), entry("けんとう", "見当")])
        next_item = preview(second)
        assert next_item["diff"] == {"added": 1, "updated": 1, "removed": 1, "unchanged": 0, "excluded": 0}
        assert check_source(1)["error"]["code"] == "pending_import"
        assert not next_item["requires_review"]
        assert apply(next_item["import_id"])["status"] == "applied"
        assert preview(first)["status"] == "stale_revision"
        assert "健闘" not in rank(left) and "見当" in rank(left)
        manage("exclude", source, "けんとう", "拳闘", "true")
        assert "拳闘" not in rank(left)
        third = snapshot(source, 3, second["entries"])
        assert preview(third)["diff"]["excluded"] == 1
        assert apply(preview(third)["import_id"])["status"] == "applied"
        manage("rollback", source)
        assert status(source)["accepted_revision"] == 3 and status(source)["active_revision"] == 2
        assert "拳闘" not in rank(left)
        manage("exclude", source, "けんとう", "拳闘", "false")
        assert "拳闘" in rank(left)
        manage("policy", source, "true", "true")
        empty = preview(snapshot(source, 4, []))
        assert empty["requires_review"] and apply(empty["import_id"])["status"] == "needs_review"
        manage("reject", empty["import_id"])
        assert status(source, empty["import_id"])["status"] == "rejected"
        assert status(source)["next_revision"] == 5
        assert preview(snapshot(source, 4, []))["status"] == "not_authorized"
        other = preview(snapshot("synthetic-b", 1, [entry("けんとう", "謙答", 9)]))
        assert manage("approve", other["import_id"], "true") == "applied"
        assert "謙答" in rank(left)
        manage("delete", source)
        assert status(source)["last_checked_at"] is None
        assert rank(left) == ["検討", "謙答"]
        assert preview(snapshot(source, 5, []))["status"] == "not_authorized"
        # Competing previews are based on the same accepted revision; application must serialize.
        b2 = preview(snapshot("synthetic-b", 2, [entry("けんとう", "謙答", 10)]))
        b3 = preview(snapshot("synthetic-b", 3, [entry("けんとう", "謙答", 11)]))
        def competing(item):
            client = MCP(executable, env)
            try:
                return client.call("import_dictionary", import_id=item["import_id"])["status"]
            finally:
                client.close()
        with concurrent.futures.ThreadPoolExecutor(max_workers=2) as executor:
            outcomes = list(executor.map(competing, [b2, b3]))
        assert outcomes.count("applied") == 1 and any(x in ("expired", "stale_revision") for x in outcomes), outcomes
        # Inspect persistence using only synthetic fixtures.
        with sqlite3.connect(db) as conn:
            records = list(conn.execute("SELECT data FROM entries"))
        assert all(left not in data for (data,) in records)
        assert subprocess.run([executable, "dictionary", "validate", outside], env=env,
                              stdout=subprocess.PIPE, check=True).returncode == 0
        names = preview(snapshot("synthetic-names", 1, [entry("えくさえっじ", "ExaEdge", 1),
                                                        entry("それかな", "Sorekana", 1),
                                                        entry("こあえむえる", "Core ML", 1)]))
        assert manage("approve", names["import_id"], "false") == "applied"
        settings.write_bytes(plistlib.dumps({"CandidateLearning": "enabled"}))
        assert manage("learn-names", "synthetic-names") == "passed"
        # Compare isolated store lookup costs and exercise 10,000-entry file import.
        print("active dictionary tests: passed")
        print("small dictionary lookup:", manage("measure", "けんとう", left, "検討", "false"))
        large = snapshot("synthetic-large", 1, [entry("けんとう" if i == 0 else "ほか", f"合成語{i:05}") for i in range(10000)])
        file = inbox / "large.json"
        file.write_text(json.dumps(large, ensure_ascii=False), encoding="utf-8")
        started = time.perf_counter()
        item = mcp.call("preview_import", file_name=file.name)
        assert item["diff"]["added"] == 10000
        assert manage("approve", item["import_id"], "false") == "applied"
        print(f"10,000 entry preview and approval: {time.perf_counter()-started:.3f}s")
        assert "合成語00000" in rank(left)
        print("10,000 dictionary lookup:", manage("measure", "けんとう", left, "検討", "false"))
        print("10,000 dictionary, same-reading stress:", manage("measure", "ほか", left, "他", "false"))
    finally:
        mcp.close()


def main():
    executable = Path(sys.argv[1]).resolve()
    root = Path(__file__).resolve().parents[1]
    macos = root / "macos"
    with tempfile.TemporaryDirectory(prefix="sorekana-agent-dictionary-") as directory:
        build = Path(directory)
        assets = build / "assets"
        assets.mkdir()
        env = {**os.environ, "LOCAL_IME_ASSETS": str(assets)}
        probe = build / "AgentDictionaryProbe"
        subprocess.run(["xcrun", "swiftc", "-O", "-warnings-as-errors", "-module-cache-path", build / "module-cache",
                        *(macos / name for name in ("Composition.swift", "Conversion.swift", "NativeConversion.swift",
                                                   "CandidateHistory.swift", "TypoDecision.swift", "AgentDictionary.swift")),
                        root / "tests/agent_dictionary.swift", "-o", probe], check=True)
        test(executable, probe, env, assets)


if __name__ == "__main__":
    main()
