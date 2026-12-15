"""Build the optional Japanese candidate dictionary from pinned Mozc data."""

import argparse
from collections import defaultdict
import hashlib
from pathlib import Path
import re
import sqlite3
import tempfile
import unicodedata
from urllib.request import urlopen


PROJECT = Path(__file__).resolve().parents[1]
REVISION = "2b9916deb8204f121a91e6ddad7bf88f0567d706"
SOURCE_URL = f"https://raw.githubusercontent.com/google/mozc/{REVISION}"
FILES = {
    "LICENSE": "44cdd923b91ea9199293abecc2762c70c87dbf1e581c027a94c416368d1a648c",
    "README.txt": "6b1de66bc6fa30e0b45dc45b8c8f6c57bd78aff923c261a3efffac8eb86f7bac",
    "dictionary00.txt": "039b20a4b438ab7093b5ac4cef156dac0b14b1a9085eaa8e2f1fb22be7c25e69",
    "dictionary01.txt": "520eff6061e4c5e353c9be3e5c1a15045073cf9f0a923dddac49a9ad326c1271",
    "dictionary02.txt": "179724de6225d211ccaff4b9cffc77bb3c0efdb741b8048d732cc21f5732c2f1",
    "dictionary03.txt": "ce17e3b0bcc99e93f62bfffce2a90b949cbddd1888ae39f8eed5ce1e39db8886",
    "dictionary04.txt": "344ffdeb3e47da57bd61f205d44c7e603a3133c650efbe6fb2ebf1ba1d2cb85e",
    "dictionary05.txt": "9b19fc5846dd7cb99ce8c042b4323221c612fe7a4ad74dae76d8709b3f3a188f",
    "dictionary06.txt": "81fdbd1c2c43be71c9fb29008be4816f2b67077a19c3ce9360c6f7a9b0de983b",
    "dictionary07.txt": "22313f1e26bf6c79ae01e1097f64a610014025e3ae3de3ff9f0687084ec7f835",
    "dictionary08.txt": "65bb3f78f21dbe07597dbf484cdbf36a3d8a287c7eb02e32bdbb0523679d21bb",
    "dictionary09.txt": "4de999526072040953294b2b326db4a0064a2e896213246f6eb0969caf7cf5ce",
}
KATAKANA = str.maketrans({chr(code): chr(code + 0x60) for code in range(0x3041, 0x3097)})
READING = re.compile(r"[ァ-ヶー]{1,128}")


def read_sources(source_dir):
    for name, expected in FILES.items():
        if source_dir is not None:
            data = (source_dir / name).read_bytes()
        else:
            relative = name if name == "LICENSE" else f"src/data/dictionary_oss/{name}"
            with urlopen(f"{SOURCE_URL}/{relative}", timeout=30) as response:
                data = response.read()
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError(f"Mozcの照合値が一致しません: {name}")
        yield name, data.decode("utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", type=Path, help="取得済みの原本があるフォルダ")
    args = parser.parse_args()
    output = PROJECT / ".local" / "dictionaries" / "ja-lexicon"
    if output.exists():
        parser.exit(1, f"既に生成済みです: {output}\n")

    words = defaultdict(dict)
    notices = {}
    for name, text in read_sources(args.source_dir):
        if not name.startswith("dictionary"):
            notices[name] = text
            continue
        for line in text.splitlines():
            kana, _, _, weight, word = line.split("\t", 4)
            reading = unicodedata.normalize("NFKC", kana).translate(KATAKANA)
            if not word or not READING.fullmatch(reading) or word.translate(KATAKANA) == reading:
                continue
            if any(unicodedata.category(char) in {"Cc", "Co", "Cs"} for char in word):
                continue
            cost = int(weight)
            candidates = words[reading]
            candidates[word] = min(cost, candidates.get(word, cost))

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        staging = Path(temporary) / output.name
        staging.mkdir()
        with sqlite3.connect(staging / "words.sqlite3") as connection:
            connection.execute("CREATE TABLE words (reading TEXT PRIMARY KEY, candidates TEXT NOT NULL) WITHOUT ROWID")
            connection.executemany(
                "INSERT INTO words VALUES (?, ?)",
                ((reading, "\n".join(sorted(candidates, key=lambda word: (candidates[word], word))[:16]))
                 for reading, candidates in sorted(words.items())),
            )
        connection.close()
        (staging / "NOTICE.txt").write_text(
            f"Source: https://github.com/google/mozc/tree/{REVISION}/src/data/dictionary_oss\n"
            "Local-IME normalized readings, removed duplicate entries, and indexed up to 16 spellings per reading.\n\n"
            + notices["LICENSE"] + "\n\n" + notices["README.txt"],
            encoding="utf-8",
        )
        staging.rename(output)
    print(f"{output} ({len(words)} readings)")


if __name__ == "__main__":
    main()
