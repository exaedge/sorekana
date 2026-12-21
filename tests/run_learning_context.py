"""Measure production candidate learning with synthetic histories.

python3 tests/run_learning_context.py
Use --legacy-source with the earlier CandidateHistory.swift to reproduce the
historical 3/6/8 comparison. No installed IME or actual history is accessed.
"""
import argparse
import base64
import csv
import hashlib
import hmac
import json
import os
from pathlib import Path
import platform
import plistlib
import sqlite3
import subprocess
import sys
import tempfile

from run_learning_performance import digits, summarize

MODELS = ("kanakanji-edge-33m", "jinen-v2-small", "jinen-v2-xsmall")
KANA = "".join(chr(c) for c in range(0x3041, 0x3097))
HOT_WORDS = ("検討", "拳闘", "健闘", "見当", "剣闘", "献灯", "兼党", "建棟")


def common_suffix(a, b):
    count = 0
    for left, right in zip(reversed(a), reversed(b)):
        if left != right:
            break
        count += 1
    return count


def cases(path):
    with path.open() as source:
        rows = list(csv.DictReader(source, delimiter="\t"))
    training = []
    questions = []
    for index, row in enumerate(rows):
        training.append({"reading": row["reading"], "expected": row["expected"], "context": row["train"],
                         "uses": 3 if index % 4 in (0, 3) else 5})
        for field in ("train", "variant_near", "variant_middle", "variant_short", "novel"):
            context = row[field]
            shared = common_suffix(row["train"], context)
            group = "replay" if field == "train" else (
                "8+" if shared >= 8 else "6-7" if shared >= 6 else "3-5" if shared >= 3 else "<3")
            questions.append({"id": f"{index + 1}-{field}", "reading": row["reading"],
                              "expected": row["expected"], "context": context, "group": group})
    assert len({(q["reading"], q["context"]) for q in questions}) == len(questions)
    return training, questions


def model_predictions(project, questions):
    payload = "".join("\t" + json.dumps({"reading": q["reading"], "context": q["context"]},
                                         ensure_ascii=False) + "\n" for q in questions)
    for question in questions:
        question["primary"] = {}
    for model in MODELS:
        result = subprocess.run([sys.executable, project / "ime.py", "--language", "ja", "--model", model,
                                 "--ime-mode", "worker"], input=payload, capture_output=True, text=True,
                                check=True, timeout=300)
        outputs = result.stdout.splitlines()
        if len(outputs) != len(questions) or not all(outputs):
            raise RuntimeError(f"{model}: incomplete model responses: "
                               f"{sum(bool(value) for value in outputs)}/{len(questions)}")
        for question, output in zip(questions, outputs):
            question["primary"][model] = output
        print(f"{model}: {len(outputs)} first candidates generated", file=sys.stderr, flush=True)


def background_context(index):
    # Same 3-character suffixes recur across longer, distinct contexts.
    return digits(index // 2048, KANA, 2) + digits((index // 64) % 32, KANA, 3) + digits(index % 64, KANA, 3)


def seed(database, events, length):
    with sqlite3.connect(database) as db:
        secret = db.execute("SELECT value FROM context_key WHERE id = 1").fetchone()[0]
        def digest(context):
            return base64.b64encode(hmac.digest(secret, context.encode(), "sha256")).decode()

        batch = []
        long_batch = []
        for index in range(events):
            if index % 10 == 0:
                reading = "けんとう"
                candidate = HOT_WORDS[(index // 10) % len(HOT_WORDS)]
            else:
                reading = "あ" + digits(index % 500, KANA, 3)
                candidate = "合成" + digits(index % 500, KANA, 3)
            context = background_context(index)
            short_key = digest(context[-(length or 3):])
            batch.append((reading, candidate, short_key, 2))
            # Seed mixed legacy and current choices when testing the production ranking.
            if length is None and index % 2 == 0:
                long_batch.append((reading, candidate, short_key, digest(context[-8:]), 2, 20000, 20030))
            if len(batch) == 2000 or index == events - 1:
                db.executemany("""
                    INSERT INTO choices (reading,candidate,context,uses) VALUES (?,?,?,?)
                    ON CONFLICT(reading, candidate, context) DO UPDATE SET uses = MIN(uses + excluded.uses, 10000)
                    """, batch)
                if long_batch:
                    db.executemany("""
                        INSERT INTO choice_contexts8 (reading,candidate,context3,context8,uses,first_observed_day,last_used_day)
                        VALUES (?,?,?,?,?,?,?) ON CONFLICT(reading,candidate,context3,context8)
                        DO UPDATE SET uses = uses + excluded.uses
                        """, long_batch)
                batch.clear()
                long_batch.clear()
        rows, = db.execute("SELECT COUNT(*) FROM choices").fetchone()
        hot_rows, = db.execute("SELECT COUNT(*) FROM choices WHERE reading = 'けんとう'").fetchone()
        long_rows = db.execute("SELECT COUNT(*) FROM choice_contexts8").fetchone()[0] if length is None else 0
    return rows, hot_rows, long_rows


def accuracy(questions, ranks):
    result = {}
    for model in MODELS:
        for group in ("all", "replay", "8+", "6-7", "3-5", "<3"):
            subset = [q for q in questions if group == "all" or q["group"] == group]
            primary_correct = sum(q["primary"][model] == q["expected"] for q in subset)
            correct = sum(ranks[q["id"]][model][0] == q["expected"] for q in subset)
            improved = sum(q["primary"][model] != q["expected"] == ranks[q["id"]][model][0] for q in subset)
            regressed = sum(q["primary"][model] == q["expected"] != ranks[q["id"]][model][0] for q in subset)
            result.setdefault(model, {})[group] = {
                "n": len(subset), "model_correct": primary_correct, "learned_correct": correct,
                "improved": improved, "regressed": regressed,
            }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--events", nargs="+", type=int, default=[0, 10000, 100000])
    parser.add_argument("--corpus", type=Path, help="Alternative synthetic TSV corpus")
    parser.add_argument("--legacy-source", type=Path, help="Earlier CandidateHistory.swift for the historical suffix comparison")
    args = parser.parse_args()
    if not args.events or any(n < 0 or n > 1000000 for n in args.events):
        parser.error("events must be between 0 and 1000000")
    tests = Path(__file__).resolve().parent
    project = tests.parent
    macos = project / "macos"
    source = args.legacy_source or macos / "CandidateHistory.swift"
    corpus = args.corpus or tests / "learning_context_cases.tsv"
    training, questions = cases(corpus)
    model_predictions(project, questions)
    fixture_data = {"training": training, "questions": questions, "hotContext": background_context(0)}
    print(json.dumps({"environment": {"macos": platform.mac_ver()[0], "arch": platform.machine(),
                                      "models": MODELS, "events": args.events,
                                      "source_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in
                                                        (source, corpus, tests / "learning_context.swift",
                                                         Path(__file__).resolve(), project / "ime.py")}},
                      **fixture_data}, ensure_ascii=False), flush=True)
    with tempfile.TemporaryDirectory(prefix="sorekana-learning-context-") as directory:
        build = Path(directory)
        fixture = build / "fixture.json"
        fixture.write_text(json.dumps(fixture_data, ensure_ascii=False))
        original = source.read_text()
        target = ".trimmingCharacters(in: .whitespacesAndNewlines).suffix(3)"
        if args.legacy_source and original.count(target) != 1:
            raise RuntimeError("CandidateHistory context boundary changed")
        for length in (3, 6, 8) if args.legacy_source else (None,):
            isolated = build / "CandidateHistory.swift"
            isolated.write_text(original.replace(target, target.replace("suffix(3)", f"suffix({length})"))
                                if length is not None else original)
            program = build / "LearningContext"
            subprocess.run(["xcrun", "swiftc", "-O", "-warnings-as-errors", "-module-cache-path",
                            build / "module-cache", isolated, macos / "Composition.swift", macos / "Conversion.swift", macos / "NativeConversion.swift", macos / "TypoDecision.swift",
                            tests / "learning_context.swift", "-o", program], check=True)
            for events in args.events:
                with tempfile.TemporaryDirectory(prefix="fixture-", dir=build) as directory:
                    assets = Path(directory)
                    (assets / ".synthetic-learning-fixture").touch()
                    (assets / "settings.plist").write_bytes(plistlib.dumps({"CandidateLearning": "enabled"}))
                    env = {**os.environ, "LOCAL_IME_ASSETS": str(assets)}
                    subprocess.run([program, "initialize"], env=env, check=True)
                    database = assets / "learning" / "candidates.sqlite3"
                    rows, hot_rows, long_rows = seed(database, events, length)
                    result = json.loads(subprocess.check_output([program, fixture], env=env, text=True))
                    print(json.dumps({"context_length": length if length is not None else "8+3", "background_events": events,
                                      "background_rows": rows, "hot_rows": hot_rows, "background_long_rows": long_rows,
                                      "database_bytes": database.stat().st_size,
                                      "peak_rss_bytes": result["peakRSSBytes"],
                                      "metrics": {name: summarize(values) for name, values in result["samples"].items()},
                                      "accuracy": accuracy(questions, result["ranks"]), "ranks": result["ranks"]
                                      }, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
