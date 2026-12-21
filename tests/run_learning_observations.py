"""Verify learning metadata on an isolated old-schema SQLite database.

Run on macOS: python3 tests/run_learning_observations.py
"""

import base64
import hmac
import os
from pathlib import Path
import plistlib
import sqlite3
import subprocess
import tempfile
import time
import uuid


SECRET = bytes(range(32))
FIRST = "病院では患者が次の席に"
SECOND = "映画館では観客が次の席に"


def digest(context):
    return base64.b64encode(hmac.digest(SECRET, context.encode(), "sha256")).decode()


def create_legacy(db):
    db.executescript("""
        CREATE TABLE choices (reading TEXT NOT NULL, candidate TEXT NOT NULL, context TEXT NOT NULL,
            uses INTEGER NOT NULL, PRIMARY KEY (reading,candidate,context)) WITHOUT ROWID;
        CREATE TABLE preedit_choices (keys TEXT NOT NULL, context TEXT NOT NULL, reading TEXT NOT NULL,
            candidate TEXT NOT NULL, uses INTEGER NOT NULL, PRIMARY KEY (keys,context,reading,candidate)) WITHOUT ROWID;
        CREATE TABLE context_key (id INTEGER PRIMARY KEY, value BLOB NOT NULL);
    """)
    db.execute("INSERT INTO context_key VALUES (1,?)", (SECRET,))
    db.executemany("INSERT INTO choices VALUES (?,?,?,?)", [
        ("うつる", "移る", digest(FIRST[-3:]), 7),
        ("はかる", "量る", digest("量を"), 3),
        ("はやい", "早い", digest("朝の予定"[-3:]), 10000),
    ])
    db.execute("INSERT INTO preedit_choices VALUES (?,?,?,?,?)", ("utsuru", digest(FIRST), "うつる", "移る", 4))


def verify(program, env, db):
    def run(mode):
        subprocess.run([program, mode], env=env, check=True)

    def short(reading):
        return db.execute("""SELECT uses,observed_uses,first_observed_day,last_used_day FROM choices
            WHERE reading = ?""", (reading,)).fetchone()

    def preedit(context):
        return db.execute("""SELECT uses,observed_uses,first_observed_day,last_used_day FROM preedit_choices
            WHERE context = ?""", (digest(context),)).fetchone()

    def long(context):
        return db.execute("""SELECT uses,first_observed_day,last_used_day FROM choice_contexts8
            WHERE context8 = ?""", (digest(context[-8:]),)).fetchone()

    def observed(row, counts, start, end):
        assert row[:-2] == counts and start <= row[-2] <= row[-1] <= end, row

    run("initialize")
    run("initialize")
    assert db.execute("SELECT value FROM context_key WHERE id = 1").fetchone()[0] == SECRET
    assert short("うつる") == (7, 0, None, None)
    assert preedit(FIRST) == (4, 0, None, None)
    assert not db.execute("SELECT * FROM choice_contexts8").fetchall()

    started_day = int(time.time() // 86400)
    run("record")
    day = int(time.time() // 86400)
    observed(short("うつる"), (9, 2), started_day, day)
    assert short("はかる") == (3, 0, None, None)
    observed(short("はやい"), (10000, 1), started_day, day)
    observed(short("けんとう"), (1, 1), started_day, day)
    observed(preedit(FIRST), (6, 2), started_day, day)
    observed(preedit(SECOND), (1, 1), started_day, day)
    observed(long(FIRST), (2,), started_day, day)
    observed(long(SECOND), (1,), started_day, day)
    assert db.execute("SELECT COUNT(*) FROM choice_contexts8 WHERE reading='うつる'").fetchone()[0] == 2

    # An earlier binary only increments uses. Its unknown recency must not
    # be mistaken for the last date observed by the new binary.
    with db:
        db.execute("UPDATE choices SET uses = uses + 1 WHERE reading='うつる'")
        db.execute("UPDATE preedit_choices SET uses = uses + 1 WHERE context=?", (digest(FIRST),))
        for table in ("choices", "preedit_choices", "choice_contexts8"):
            db.execute(f"UPDATE {table} SET first_observed_day=? WHERE reading='うつる'", (day - 10,))
    assert short("うつる") == (10, 2, day - 10, None)
    assert preedit(FIRST) == (7, 2, day - 10, None)
    run("record")
    today = int(time.time() // 86400)
    for row, counts in ((short("うつる"), (12, 4)), (preedit(FIRST), (9, 4)),
                        (long(FIRST), (4,)), (long(SECOND), (2,))):
        assert row[:-2] == counts and row[-2] == day - 10 and day <= row[-1] <= today, row
    observed(short("けんとう"), (2, 2), started_day, today)

    run("forget")
    for table in ("choices", "preedit_choices", "choice_contexts8"):
        assert db.execute(f"SELECT COUNT(*) FROM {table} WHERE reading='うつる'").fetchone()[0] == 0
    # Earlier binaries delete only the original table; the extension follows it.
    with db:
        db.execute("DELETE FROM choices WHERE reading='はやい'")
    assert db.execute("SELECT COUNT(*) FROM choice_contexts8 WHERE reading='はやい'").fetchone()[0] == 0
    assert short("はかる") == (3, 0, None, None)
    run("ranking")
    for table in ("choices", "choice_contexts8"):
        assert db.execute(f"SELECT COUNT(*) FROM {table} WHERE reading='こうせい'").fetchone()[0] == 0
    assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)


def main():
    tests = Path(__file__).resolve().parent
    macos = tests.parent / "macos"
    with tempfile.TemporaryDirectory(prefix="sorekana-learning-observations-") as directory:
        build = Path(directory)
        assets = build / "assets"
        (assets / "learning").mkdir(parents=True)
        (assets / ".synthetic-learning-fixture").touch()
        (assets / "settings.plist").write_bytes(plistlib.dumps({"CandidateLearning": "enabled"}))
        env = {**os.environ, "LOCAL_IME_ASSETS": str(assets)}
        program = build / "LearningObservations"
        source = build / "CandidateHistory.swift"
        original = (macos / source.name).read_text()
        notification = "com.exaedge.inputmethod.local-ime.preedit-learning-changed"
        assert original.count(notification) == 1
        source.write_text(original.replace(notification, notification + ".test." + str(uuid.uuid4())))
        subprocess.run(["xcrun", "swiftc", "-O", "-warnings-as-errors", "-module-cache-path", build / "module-cache",
                        source, macos / "Composition.swift", macos / "Conversion.swift", macos / "NativeConversion.swift", macos / "TypoDecision.swift",
                        tests / "learning_observations.swift", "-o", program], check=True)
        with sqlite3.connect(assets / "learning" / "candidates.sqlite3") as db:
            with db:
                create_legacy(db)
            verify(program, env, db)
    print("Legacy migration, observations, deduplication, ranking and deletion passed.")


if __name__ == "__main__":
    main()
