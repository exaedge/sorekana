"""Compare exact first candidates and CLI output times for Japanese models."""

from __future__ import annotations

import argparse
from collections import Counter
from contextlib import suppress
import csv
import os
from pathlib import Path
from selectors import DefaultSelector, EVENT_READ
import signal
import subprocess
import sys
import tempfile
import time
import unicodedata

PROJECT = Path(__file__).resolve().parents[1]
CASE_FILE = Path(__file__).with_name("ja_conversion_cases.tsv")
DEFAULT_MODELS = ("kanakanji-edge-33m", "jinen-v2-small")
MODELS = (*DEFAULT_MODELS, "jinen-v2-xsmall")
CASE_FIELDS = ("id", "category", "reading", "context", "expected")
RESULT_FIELDS = ("id", "category", "model", "expected", "actual", "status", "error", "first_candidate_ms")
TIMEOUT_SECONDS = 70


def load_cases() -> list[dict[str, str]]:
    with CASE_FILE.open(encoding="utf-8", newline="") as source:
        reader = csv.DictReader(source, delimiter="\t")
        if reader.fieldnames != list(CASE_FIELDS):
            raise ValueError("The case file header is invalid.")
        cases = list(reader)

    if len(cases) != 300:
        raise ValueError(f"Expected 300 cases, found {len(cases)}.")
    seen_ids = set()
    seen_inputs = set()
    for case in cases:
        if None in case or any(case[field] is None for field in CASE_FIELDS):
            raise ValueError(f"Invalid fields in case {case.get('id')!r}.")
        reading = unicodedata.normalize("NFKC", case["reading"].strip())
        context = unicodedata.normalize("NFKC", case["context"])
        # The CLI maps hiragana to katakana before passing the reading to a model.
        prompt_reading = "".join(chr(ord(ch) + 0x60) if "ぁ" <= ch <= "ゖ" else ch for ch in reading)
        inputs = (prompt_reading, context)
        if case["id"] in seen_ids or inputs in seen_inputs:
            raise ValueError(f"Duplicate case ID or inputs in case {case['id']!r}.")
        if not (case["id"] and case["category"] and 1 <= len(reading) <= 128):
            raise ValueError(f"Invalid case ID, category, or reading in case {case['id']!r}.")
        if len(context) > 64 or not all(case["expected"].split("|")):
            raise ValueError(f"Invalid context or expectation in case {case['id']!r}.")
        seen_ids.add(case["id"])
        seen_inputs.add(inputs)
    return cases


def run_cli(command: list[str], reading: str) -> tuple[int, str, str, float | None]:
    """Read the first complete stdout line as it arrives, then check the full response."""
    candidate_ms = None
    output = bytearray()
    payload = (reading + "\n").encode("utf-8")
    # A file lets the CLI write diagnostics without filling a separate pipe.
    with tempfile.TemporaryFile() as stderr:
        started = time.monotonic()
        deadline = started + TIMEOUT_SECONDS
        with subprocess.Popen(
            command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=stderr,
            cwd=PROJECT, start_new_session=True,
        ) as process:
            assert process.stdin is not None and process.stdout is not None
            try:
                with suppress(BrokenPipeError), process.stdin:
                    process.stdin.write(payload)
                with DefaultSelector() as selector:
                    descriptor = process.stdout.fileno()
                    selector.register(descriptor, EVENT_READ)
                    while True:
                        remaining = deadline - time.monotonic()
                        if remaining <= 0 or not selector.select(remaining):
                            raise subprocess.TimeoutExpired(command, TIMEOUT_SECONDS)
                        chunk = os.read(descriptor, 8192)
                        if not chunk:
                            break
                        if candidate_ms is None and b"\n" in chunk:
                            candidate_ms = (time.monotonic() - started) * 1000
                        output.extend(chunk)
                returncode = process.wait(timeout=max(0, deadline - time.monotonic()))
            except BaseException:
                # The CLI starts its own inference child. Stop the whole trial on interruption.
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGKILL)
                raise
        stderr.seek(0)
        return returncode, output.decode("utf-8"), stderr.read().decode("utf-8", errors="replace"), candidate_ms


def run_case(case: dict[str, str], model: str) -> dict[str, str]:
    row = {
        "id": case["id"],
        "category": case["category"],
        "model": model,
        "expected": case["expected"],
        "actual": "",
        "status": "runtime_error",
        "error": "",
        "first_candidate_ms": "",
    }
    try:
        returncode, stdout, stderr, candidate_ms = run_cli(
            [sys.executable, str(PROJECT / "ime.py"), "--language", "ja",
             "--model", model, "--context", case["context"]],
            case["reading"],
        )
    except (OSError, UnicodeError, subprocess.TimeoutExpired) as error:
        row["error"] = type(error).__name__
        return row

    actual = stdout.removesuffix("\n")
    row["actual"] = actual
    if returncode:
        detail = " ".join(stderr.split())
        row["error"] = f"CLI exit {returncode}: {detail}"
    elif candidate_ms is None or not actual or "\n" in actual:
        row["error"] = "CLI did not return one candidate."
    else:
        row["status"] = "match" if actual in case["expected"].split("|") else "mismatch"
        row["first_candidate_ms"] = f"{candidate_ms:.3f}"
    return row


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path, help="Path to a new results TSV.")
    parser.add_argument("--model", action="append", choices=MODELS, help="Model to include. Repeat to compare models.")
    args = parser.parse_args()
    models = tuple(dict.fromkeys(args.model)) if args.model else DEFAULT_MODELS
    try:
        cases = load_cases()
        results = args.output.open("x", encoding="utf-8", newline="")
    except (OSError, ValueError) as error:
        parser.error(str(error))

    counts = {model: Counter() for model in models}
    with results:
        writer = csv.DictWriter(results, fieldnames=RESULT_FIELDS, delimiter="\t", lineterminator="\n")
        writer.writeheader()
        for index, case in enumerate(cases, start=1):
            model_order = models if index % 2 else reversed(models)
            for model in model_order:
                row = run_case(case, model)
                writer.writerow(row)
                counts[model][row["status"]] += 1
            results.flush()
            if index % 10 == 0:
                print(f"Cases completed: {index}/{len(cases)}", file=sys.stderr, flush=True)

    for model, count in counts.items():
        print(f"{model}\t{count['match']} match\t{count['mismatch']} mismatch\t"
              f"{count['runtime_error']} runtime error")
    if any(count["runtime_error"] for count in counts.values()):
        sys.exit(1)


if __name__ == "__main__":
    main()
