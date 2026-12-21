"""Evaluate a text-error detector on Sorekana's synthetic conversion candidates.

Generate candidates using the production Swift pipeline and local GGUF:
  python3 tests/run_typo_decision.py generate --output candidates.json
Score them in an isolated PyTorch/Transformers environment:
  python3 tests/run_typo_decision.py score --candidates candidates.json --model MODEL_DIR

The detector is a token classifier. It can only rank candidates already present.
No live input, settings, or learning history is accessed.
"""

import argparse
import csv
import json
import os
from pathlib import Path
import plistlib
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import time


PROJECT = Path(__file__).resolve().parents[1]
TESTS = PROJECT / "tests"
ASSETS = PROJECT / ".local"

# Distinct examples and contexts in calibration and evaluation. Contexts are left-only.
CASES = {
    "calibration": {
        "omission": [
            ("nihogo", "授業では毎日", "日本語"), ("eig", "海外出張に備えて", "英語"),
            ("gakou", "毎朝子供が通う", "学校"), ("syan", "会社で働く", "社員"),
        ],
        "insertion": [
            ("nihonggo", "母国の言葉である", "日本語"), ("eiggo", "外国人と話すための", "英語"),
            ("gakkouu", "授業を受ける", "学校"), ("kaigii", "来週の議題を決める", "会議"),
        ],
        "transposition": [
            ("nihogno", "外国から来た人が学ぶ", "日本語"), ("iego", "世界で使われる", "英語"),
            ("gkakou", "生徒たちが集まる", "学校"), ("knaji", "小学生が習う", "漢字"),
        ],
        "homophone": [
            ("kentou", "ボクシングの競技で", "拳闘"), ("kikan", "呼吸をつかさどる", "器官"),
            ("hyouka", "作品の品質を", "評価"), ("hyouki", "名称の正しい", "表記"),
        ],
        "control": [
            ("ego", "自分の欲望や", "エゴ"), ("nihongo", "普段使う言語は", "日本語"),
            ("gakkou", "児童が通う", "学校"), ("kanji", "読み書きのための", "漢字"),
            ("git", "ソース管理ツールの", "git"), ("api", "プログラムが公開する", "api"),
        ],
    },
    "evaluation": {
        "omission": [
            ("toukyo", "日本の首都である", "東京"), ("kikn", "応募できる", "期間"),
            ("hoen", "病気の費用に備える", "保険"), ("nyukoku", "入るための", "入国"),
            ("kagi", "プロジェクトの議題を審議する", "会議"),
        ],
        "insertion": [
            ("toukyouu", "新幹線で向かう首都", "東京"), ("kiikann", "契約が有効な", "期間"),
            ("hokeen", "医療費を補償する", "保険"), ("riyuou", "欠席した", "理由"),
        ],
        "transposition": [
            ("touykou", "日本政府の所在地である", "東京"), ("kikna", "申請を受け付ける", "期間"),
            ("riuyu", "判断の根拠となる", "理由"), ("kieyaku", "取引条件を記した", "契約"),
        ],
        "homophone": [
            ("hoshou", "事故で生じた損害を", "補償"), ("utsuru", "鏡に顔が", "映る"),
            ("hyoujun", "製品の共通規格となる", "標準"), ("kousei", "原稿の誤字を", "校正"),
            ("hayai", "列車の最高速度が", "速い"), ("hakaru", "料理の材料の重さを", "量る"),
        ],
        "control": [
            ("toukyou", "首都の名前は", "東京"), ("kikan", "提出できる", "期間"),
            ("hoken", "事故に備える", "保険"), ("riyuu", "帰宅した", "理由"),
            ("url", "リンクのアドレスを表す", "url"), ("wifi", "無線接続の方式である", "wifi"),
            ("hyoujun", "基本となる仕様を", "標準"),
        ],
    },
}


def fixtures():
    for partition, groups in CASES.items():
        for group, examples in groups.items():
            for keys, context, expected in examples:
                yield dict(partition=partition, group=group, keys=keys, context=context, expected=expected)


def generate(output):
    with tempfile.TemporaryDirectory(prefix="sorekana-typo-decision-") as directory:
        build = Path(directory)
        app = build / "TypoDecisionProbe.app" / "Contents"
        resources = app / "Resources"
        program = app / "MacOS" / "TypoDecisionProbe"
        program.parent.mkdir(parents=True)
        (resources / "ja-lexicon").mkdir(parents=True)
        (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": program.name,
            "CFBundleIdentifier": "com.exaedge.sorekana.typo-decision-probe", "CFBundlePackageType": "APPL"}))
        shutil.copy2(PROJECT / "ime.py", resources / "ime.py")
        shutil.copy2(ASSETS / "dictionaries/ja-lexicon/words.sqlite3", resources / "ja-lexicon/words.sqlite3")
        assets = build / "assets"
        assets.mkdir()
        (assets / ".synthetic-typo-fixture").touch()
        (assets / "settings.plist").write_bytes(plistlib.dumps({"PythonExecutable": sys.executable,
            "Model": "kanakanji-edge-33m"}))
        for name in ("models", "runtime"):
            (assets / name).symlink_to(ASSETS / name, target_is_directory=True)
        macos = PROJECT / "macos"
        subprocess.run(["xcrun", "swiftc", "-O", "-warnings-as-errors", "-module-cache-path", build / "module-cache",
                        macos / "CandidateHistory.swift", macos / "Composition.swift", macos / "Conversion.swift", macos / "NativeConversion.swift", macos / "TypoDecision.swift",
                        TESTS / "typo_decision.swift", "-o", program], check=True)
        inputs = "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in fixtures())
        env = {**os.environ, "LOCAL_IME_ASSETS": str(assets)}
        completed = subprocess.run([program], input=inputs, env=env, capture_output=True, text=True, check=True, timeout=180)
        rows = [json.loads(line) for line in completed.stdout.splitlines()]
        assert len(rows) == len(list(fixtures())) and all(row["candidates"] for row in rows)
        output.write_text(json.dumps(rows, ensure_ascii=False, indent=2) + "\n")


def generate_training_candidates(output):
    """Generate additional teacher examples from existing synthetic contextual phrases."""
    import random
    sys.path.insert(0, str(PROJECT))
    from ime import DEFAULT_MODEL, JapaneseEngine, MODELS

    rng = random.Random(1729)
    primary = JapaneseEngine.load(MODELS[DEFAULT_MODEL], None, None, "worker")
    alternatives = JapaneseEngine.load(MODELS[DEFAULT_MODEL], None, None, "alternatives")
    output_rows = []
    with (TESTS / "ja_conversion_cases.tsv").open() as handle:
        for index, row in enumerate(csv.DictReader(handle, delimiter="\t")):
            left, reading = row["context"], row["reading"]
            if not left or len(reading) < 3:
                continue
            position = rng.randrange(len(reading) - 1)
            corrupted = (reading[:position] + reading[position + 1:] if index % 3 == 0 else
                         reading[:position] + reading[position] + reading[position:] if index % 3 == 1 else
                         reading[:position] + reading[position + 1] + reading[position] + reading[position + 2:])
            for variant in dict.fromkeys((reading, corrupted)):
                candidates = primary.convert(variant, left) + alternatives.convert(variant, left)
                candidates = list(dict.fromkeys([*candidates[:8], *row["expected"].split("|")]))
                output_rows.append(dict(source=f"conversion-{index}", context=left, candidates=candidates))
    output.write_text(json.dumps(output_rows, ensure_ascii=False, indent=2) + "\n")


def metrics(rows, ranked):
    target = [row["fixture"]["expected"] for row in rows]
    base = [row["candidates"] for row in rows]
    return dict(n=len(rows), first=sum(x == r[0] for x, r in zip(target, ranked)),
                top5=sum(x in r[:5] for x, r in zip(target, ranked)), available=sum(x in r for x, r in zip(target, base)),
                regressions=sum(x == b[0] and x != r[0] for x, b, r in zip(target, base, ranked)),
                changes=sum(b[0] != r[0] for b, r in zip(base, ranked)))


def has_kanji(text):
    return any("\u3400" <= ch <= "\u9fff" or "\U00020000" <= ch <= "\U000323af" for ch in text)


def promote(row, minimum_error, margin):
    candidates = row["candidates"]
    errors = row["errors"]
    # Only promote Japanese spellings, retaining literals and kana as selectable options.
    if errors[0] is None or errors[0] < minimum_error:
        return candidates
    eligible = [i for i in range(1, len(errors)) if errors[i] is not None and has_kanji(candidates[i])]
    if not eligible:
        return candidates
    best = min(eligible, key=lambda i: errors[i])
    if errors[0] - errors[best] < margin:
        return candidates
    return [candidates[best], *candidates[:best], *candidates[best + 1:]]


def detector_errors(tokenizer, model, pairs):
    import torch

    texts = [left + candidate for left, candidate in pairs]
    encoded = tokenizer(texts, padding=True, return_tensors="pt", return_offsets_mapping=True)
    offsets = encoded.pop("offset_mapping").tolist()
    with torch.inference_mode():
        error = 1 - model(**encoded).logits.softmax(dim=-1)[:, :, 0]
    result = []
    for (left, _), spans, probabilities in zip(pairs, offsets, error.tolist()):
        overlapping = [p for (a, b), p in zip(spans, probabilities) if a < b and b > len(left)]
        result.append(max(overlapping) if overlapping else None)
    return result


def evaluate_scores(rows):
    calibration = [row for row in rows if row["fixture"]["partition"] == "calibration"]
    thresholds = [(0.2, 0.1), (0.4, 0.2), (0.6, 0.3), (0.8, 0.4), (1.0, 1.0)]

    def quality(pair):
        result = metrics(calibration, [promote(row, *pair) for row in calibration])
        return (-result["regressions"], result["first"], -result["changes"], pair)

    selected = max(thresholds, key=quality)
    summaries = {}
    for partition in CASES:
        part = [row for row in rows if row["fixture"]["partition"] == partition]
        summaries[partition] = {}
        for group in ("all", *CASES[partition]):
            subset = part if group == "all" else [row for row in part if row["fixture"]["group"] == group]
            summaries[partition][group] = dict(baseline=metrics(subset, [row["candidates"] for row in subset]),
                detector=metrics(subset, [promote(row, *selected) for row in subset]))
    return dict(selected_threshold=selected,
                calibration_thresholds=[dict(threshold=pair, result=metrics(calibration, [promote(row, *pair) for row in calibration])) for pair in thresholds],
                summary=summaries)


def score(candidates, model_dir, limit):
    import torch
    from transformers import AutoModelForTokenClassification, AutoTokenizer

    torch.set_num_threads(4)
    started = time.perf_counter()
    tokenizer = AutoTokenizer.from_pretrained(model_dir, local_files_only=True, trust_remote_code=False)
    model = AutoModelForTokenClassification.from_pretrained(model_dir, local_files_only=True, trust_remote_code=False).eval()
    assert model.config.id2label[0] == "OK"
    load_ms = (time.perf_counter() - started) * 1000
    rows = json.loads(candidates.read_text())

    def measure(row):
        left = row["fixture"]["context"]
        start = time.perf_counter()
        result = detector_errors(tokenizer, model, [(left, candidate) for candidate in row["candidates"][:limit]])
        return result, (time.perf_counter() - start) * 1000

    measure(rows[0])
    for row in rows:
        row["errors"], row["score_ms"] = measure(row)
    times = sorted(row["score_ms"] for row in rows)
    print(json.dumps(dict(model=str(model_dir), candidate_limit=limit, load_ms=load_ms,
        score_p50_ms=statistics.median(times), score_p95_ms=times[(len(times) * 95 + 99) // 100 - 1],
        peak_rss_bytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss, **evaluate_scores(rows),
        rows=rows), ensure_ascii=False, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    generation = subparsers.add_parser("generate")
    generation.add_argument("--output", type=Path, required=True)
    training_generation = subparsers.add_parser("training-candidates")
    training_generation.add_argument("--output", type=Path, required=True)
    scoring = subparsers.add_parser("score")
    scoring.add_argument("--candidates", type=Path, required=True)
    scoring.add_argument("--model", type=Path, required=True)
    scoring.add_argument("--limit", type=int, default=10, choices=range(1, 21))
    args = parser.parse_args()
    if args.command == "generate":
        generate(args.output)
    elif args.command == "training-candidates":
        generate_training_candidates(args.output)
    else:
        score(args.candidates, args.model, args.limit)


if __name__ == "__main__":
    main()
