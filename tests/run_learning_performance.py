"""Benchmark production learning code against fresh synthetic SQLite histories.

Run on macOS: python3 tests/run_learning_performance.py
Quick run: python3 tests/run_learning_performance.py --profiles 0:0 1000:1000 --samples 5
Use --observed to seed the additional context and usage-date data as well.
Each profile is background choices:preedit_choices. Output is JSON Lines.
The real profile, input source, model and settings are never accessed.
"""

import argparse
import hashlib
import hmac
import base64
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import sqlite3
import subprocess
import tempfile
import uuid


def profile(value):
    try:
        choices, preedit = map(int, value.split(":"))
        if not 0 <= preedit <= choices:
            raise ValueError
        return choices, preedit
    except ValueError as error:
        raise argparse.ArgumentTypeError("Expected choices:preedit, with 0 <= preedit <= choices") from error


def digits(number, alphabet, width):
    result = []
    for _ in range(width):
        number, index = divmod(number, len(alphabet))
        result.append(alphabet[index])
    if number:
        raise ValueError("Synthetic identifier overflow")
    return "".join(reversed(result))


def seed(assets, choices, preedit, observed=False):
    # Production code creates the schema and secret in an empty fixture.
    database = assets / "learning" / "candidates.sqlite3"
    kana = "".join(chr(c) for c in range(0x3041, 0x3097))
    hot_words = ("検討", "拳闘", "健闘", "見当", "剣闘", "献灯", "兼党", "建棟")
    with sqlite3.connect(database) as db:
        secret = db.execute("SELECT value FROM context_key WHERE id = 1").fetchone()[0]

        def digest(text):
            return base64.b64encode(hmac.digest(secret, text.encode(), "sha256")).decode()

        db.executemany("INSERT INTO choices (reading,candidate,context,uses) VALUES (?,?,?,?)", [
            ("うつる", "移る", digest("次の席に"[-3:]), 3),
            ("しんにょう", "心尿", digest("合成左文脈"[-3:]), 3),
        ])
        db.execute("INSERT INTO preedit_choices (keys,context,reading,candidate,uses) VALUES (?,?,?,?,?)",
                   ("shinnyou", digest("合成左文脈"), "しんにょう", "心尿", 3))
        def long_choice(reading, candidate, context, uses):
            return reading, candidate, digest(context[-3:]), digest(context[-8:]), uses, 20000, 20030

        def insert_long(rows):
            db.executemany("INSERT INTO choice_contexts8 (reading,candidate,context3,context8,uses,first_observed_day,last_used_day) VALUES (?,?,?,?,?,?,?)", rows)

        if observed:
            insert_long([long_choice("うつる", "移る", "次の席に", 3),
                         long_choice("しんにょう", "心尿", "合成左文脈", 3)])
        # 5% of background rows share one frequently used reading; other rows
        # span 2,000 readings. All background contexts are distinct.
        batch = []
        reading_batch = []
        long_batch = []
        for index in range(choices):
            context = "合成" + digits(index, kana, 3)
            if index % 20 == 0:
                reading = "けんとう"
                candidate = hot_words[(index // 20) % len(hot_words)]
            else:
                reading = "あ" + digits(index % 2000, kana, 3)
                candidate = "合成" + digits(index % 5000, kana, 3)
            uses = 2 + index % 8
            batch.append((reading, candidate, digest(context[-3:]), uses))
            if observed:
                long_batch.append(long_choice(reading, candidate, context, uses))
            if index < preedit:
                keys = "nn" + digits(index % 2000, "abcdefghijklmnopqrstuvwxyz", 3)
                reading_batch.append((keys, digest(context), reading, candidate, uses))
            if len(batch) == 2000 or index == choices - 1:
                db.executemany("INSERT INTO choices (reading,candidate,context,uses) VALUES (?,?,?,?)", batch)
                db.executemany("INSERT INTO preedit_choices (keys,context,reading,candidate,uses) VALUES (?,?,?,?,?)", reading_batch)
                if observed:
                    insert_long(long_batch)
                    long_batch.clear()
                batch.clear()
                reading_batch.clear()
        counts = [db.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
                  for table in ("choices", "preedit_choices")]
        if counts != [choices + 2, preedit + 1]:
            raise RuntimeError(f"Unexpected fixture size: {counts}")
        if observed:
            for table in ("choices", "preedit_choices"):
                db.execute(f"UPDATE {table} SET observed_uses = uses, first_observed_day = 20000, last_used_day = 20030")
            if db.execute("SELECT COUNT(*) FROM choice_contexts8").fetchone()[0] != choices + 2:
                raise RuntimeError("Unexpected long-context fixture size")
    return database.stat().st_size


def summarize(samples):
    sorted_samples = sorted(samples)
    return {
        "n": len(samples),
        "p50_ms": sorted_samples[math.ceil(len(samples) * 0.5) - 1],
        "p95_ms": sorted_samples[math.ceil(len(samples) * 0.95) - 1],
        "max_ms": sorted_samples[-1],
        "samples_ms": samples,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profiles", type=profile, nargs="+",
                        default=[(0, 0), (1000, 1000), (10000, 10000), (50000, 50000),
                                 (100000, 10000), (100000, 100000)])
    parser.add_argument("--samples", type=int, default=20)
    parser.add_argument("--observed", action="store_true", help="Seed long-context and usage-date observations")
    args = parser.parse_args()
    if args.samples < 5:
        parser.error("--samples must be at least 5")
    tests = Path(__file__).resolve().parent
    macos = tests.parent / "macos"
    source = macos / "CandidateHistory.swift"
    sources = [source, macos / "Composition.swift", macos / "Conversion.swift", macos / "NativeConversion.swift", macos / "TypoDecision.swift"]
    print(json.dumps({"environment": {"macos": platform.mac_ver()[0], "arch": platform.machine(),
                                      "samples": args.samples, "observed": args.observed, "swiftc": subprocess.check_output(
                                          ["xcrun", "swiftc", "--version"], text=True).strip(),
                                      "source_sha256": {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                                                        for p in sources + [tests / "learning_performance.swift",
                                                                            Path(__file__).resolve()]}}}), flush=True)
    with tempfile.TemporaryDirectory(prefix="sorekana-learning-performance-") as directory:
        build = Path(directory)
        # Scope the test notification to this run so forget() cannot invalidate
        # the snapshot in the registered IME. All DB and queue logic is unchanged.
        notification = "com.exaedge.inputmethod.local-ime.preedit-learning-changed"
        original = source.read_text()
        if original.count(notification) != 1:
            raise RuntimeError("CandidateHistory notification boundary changed")
        isolated = build / source.name
        isolated.write_text(original.replace(notification, notification + ".test." + str(uuid.uuid4())))
        program = build / "LearningPerformance"
        subprocess.run(["xcrun", "swiftc", "-O", "-warnings-as-errors", "-module-cache-path",
                        build / "module-cache", isolated, *sources[1:], tests / "learning_performance.swift",
                        "-o", program], check=True)
        for index, (choices, preedit) in enumerate(args.profiles):
            with tempfile.TemporaryDirectory(prefix=f"fixture-{index}-", dir=build) as fixture:
                assets = Path(fixture)
                (assets / ".synthetic-learning-fixture").touch()
                (assets / "settings.plist").write_bytes(plistlib.dumps({"CandidateLearning": "enabled"}))
                env = {**os.environ, "LOCAL_IME_ASSETS": str(assets)}
                subprocess.run([program, "initialize"], env=env, check=True)
                size = seed(assets, choices, preedit, args.observed)
                result = json.loads(subprocess.check_output([program, str(args.samples)], env=env, text=True))
                print(json.dumps({"background_choices": choices, "background_preedit_choices": preedit,
                                  "database_bytes": size, "peak_rss_bytes": result["peakRSSBytes"],
                                  "metrics": {name: summarize(values) for name, values in result["samples"].items()},
                                  "correctness": "passed"}), flush=True)


if __name__ == "__main__":
    main()
