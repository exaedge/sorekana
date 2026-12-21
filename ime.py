"""Local conversion sessions with language-specific model engines."""

from __future__ import annotations

import argparse
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from dataclasses import dataclass
from functools import cache, partial
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import sys
from typing import Protocol
import unicodedata

PROJECT = Path(__file__).resolve().parent
DEFAULT_LANGUAGE = "ja"
DEFAULT_MODEL = "kanakanji-edge-33m"
INPUT, OUTPUT, CONTEXT = "\uee00", "\uee01", "\uee02"
MAX_READING = 128
MAX_CONTEXT = 64
INFLECTION_FILL_LIMIT = 4


class ConversionEngine(Protocol):
    def convert(self, text: str, context: str) -> tuple[str, ...]:
        """Return candidates in preference order for raw input and left context."""
        ...


class EngineRegistry:
    def __init__(self) -> None:
        self._factories: dict[str, dict[str, Callable[[], ConversionEngine]]] = {}

    def register(self, language: str, model: str, factory: Callable[[], ConversionEngine]) -> None:
        """Register a factory that returns a ready engine. The first model is the language default."""
        factories = self._factories.setdefault(language, {})
        if model in factories:
            raise ValueError(f"モデル {model!r} は言語 {language!r} に登録済みです。")
        factories[model] = factory

    def models_for(self, language: str) -> tuple[str, ...]:
        if language not in self._factories:
            available = ", ".join(self._factories) or "なし"
            raise ValueError(f"言語 {language!r} は未対応です。利用できる言語: {available}")
        return tuple(self._factories[language])

    def resolve(self, language: str, model: str | None) -> tuple[str, Callable[[], ConversionEngine]]:
        models = self.models_for(language)
        if model is None:
            model = models[0]
        if model not in models:
            available = ", ".join(models)
            raise ValueError(
                f"モデル {model!r} は言語 {language!r} で利用できません。利用できるモデル: {available}"
            )
        return model, self._factories[language][model]


class ConversionSession:
    def __init__(self, registry: EngineRegistry) -> None:
        self._registry = registry
        self._engines: dict[tuple[str, str], ConversionEngine] = {}
        self._selected_models: dict[str, str] = {}
        self._active_selection: tuple[str, str] | None = None

    @property
    def active_selection(self) -> tuple[str, str] | None:
        return self._active_selection

    def switch(self, language: str, model: str | None = None) -> None:
        """Select a ready engine, using the last successfully selected model if omitted."""
        if model is None:
            model = self._selected_models.get(language)
        model, factory = self._registry.resolve(language, model)
        selection = (language, model)
        if selection not in self._engines:
            self._engines[selection] = factory()
        self._selected_models[language] = model
        self._active_selection = selection

    def convert(self, text: str, context: str = "") -> tuple[str, ...]:
        selection = self._active_selection
        if selection is None:
            raise ValueError("変換エンジンを選択してください。")
        return self._engines[selection].convert(text, context)


@dataclass(frozen=True)
class Model:
    filename: str
    require_context_marker: bool = False
    alternative_seeds: tuple[int, ...] = (4, 6, 9)


MODELS = {
    DEFAULT_MODEL: Model("kanakanji-edge-33m-Q8_0.gguf", require_context_marker=True, alternative_seeds=(4, 9, 15)),
    "jinen-v2-small": Model("jinen-v2-small-Q5_K_M.gguf"),
    "jinen-v2-xsmall": Model("jinen-v2-xsmall-Q5_K_M.gguf"),
}

JAPANESE_FALLBACK_CANDIDATES = {
    "カイ": ("回",),
    "シコウ": ("試行",),
    "サイシコウ": ("再試行",),
    "ウツル": ("移る", "映る", "写る"),
    "ニウツル": ("に移る", "に映る", "に写る"),
    "ガメンニウツル": ("画面に映る", "画面に移る"),
    "画面ニウツル": ("画面に映る", "画面に移る"),
}
PAST_AND_TE_PATTERNS = ("イテ", "イデ", "イタ", "イダ", "ッテ", "ッタ", "ンデ", "ンダ", "シテ", "シタ")


def katakana_reading(reading: str) -> str:
    return "".join(chr(ord(ch) + 0x60) if "ぁ" <= ch <= "ゖ" else ch for ch in reading)


def inflected_spellings(
    reading: str, surface: str, lookup: Callable[[str], tuple[str, ...]]
) -> tuple[str, ...]:
    """Find alternate spellings by matching the kana suffix of a model candidate."""
    shared_length = 0
    for reading_kana, written_kana in zip(reversed(reading), reversed(katakana_reading(surface))):
        if reading_kana != written_kana:
            break
        shared_length += 1
    if not shared_length:
        return ()
    shared_kana = reading[-shared_length:]
    surface_suffix_start = len(surface) - shared_length

    if shared_kana.startswith(PAST_AND_TE_PATTERNS):
        # Include the first shared kana in the dictionary stem (e.g. 書い).
        reading_stem_end = len(reading) - shared_length + 1
        surface_stem_end = surface_suffix_start + 1
        stem, ending = surface[:surface_stem_end], surface[surface_stem_end:]
        for length in range(min(6, reading_stem_end), 1, -1):
            stem_reading = reading[reading_stem_end - length:reading_stem_end]
            spellings = tuple(
                word for word in lookup(stem_reading)
                if len(word) > 1 and word.endswith(stem[-1])
            )
            matched_stem = next((word for word in spellings if stem.endswith(word)), None)
            if matched_stem:
                prefix = stem[:-len(matched_stem)]
                return tuple(prefix + word + ending for word in spellings)

    # A stem left in kana needs a unique spelling backed by its る dictionary form.
    negative_start = shared_kana.find("ナイ", 1)
    if negative_start == -1:
        return ()
    surface_stem_end = surface_suffix_start + negative_start
    for length in range(min(4, negative_start), 0, -1):
        stem_reading = shared_kana[negative_start - length:negative_start]
        spellings = lookup(stem_reading)
        if len(spellings) == 1 and spellings[0] + "る" in lookup(stem_reading + "ル"):
            prefix = surface[:surface_stem_end - length]
            return (prefix + spellings[0] + surface[surface_stem_end:],)
    return ()


def dictionary_candidates(reading: str, existing: list[str]) -> list[str]:
    """Return dictionary additions in order, with exact readings before stem matches."""
    database = PROJECT / "ja-lexicon" / "words.sqlite3"
    if not database.is_file():
        database = PROJECT / ".local" / "dictionaries" / "ja-lexicon" / "words.sqlite3"
    if not database.is_file():
        return []
    seen = set(existing)
    try:
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as connection:
            @cache
            def lookup(kana: str) -> tuple[str, ...]:
                row = connection.execute("SELECT candidates FROM words WHERE reading = ?", (kana,)).fetchone()
                return tuple(row[0].splitlines()) if row else ()

            candidates = [word for word in dict.fromkeys(lookup(reading)) if word not in seen]
            seen.update(candidates)
            limit = max(len(candidates), INFLECTION_FILL_LIMIT)
            for surface in dict.fromkeys(existing):
                if len(candidates) >= limit:
                    break
                for word in inflected_spellings(reading, surface, lookup):
                    if word not in seen:
                        seen.add(word)
                        candidates.append(word)
            return candidates[:limit]
    except sqlite3.Error:
        return []


def make_prompt(model: Model, reading: str, context: str) -> str:
    reading = unicodedata.normalize("NFKC", reading.strip())
    context = unicodedata.normalize("NFKC", context)
    # Keep line boundaries as spaces. When a previous sentence is complete
    # and the current line already has context, avoid priming it with that sentence.
    lines = re.split(r"\r\n|[\n\r\v\f\x85\u2028\u2029]", context)
    if len(lines) > 1 and len(lines[-1].strip()) >= 3:
        previous = next((line.strip() for line in reversed(lines[:-1]) if line.strip()), "")
        if previous.rstrip("」』】〉》\"'”’)").endswith(("。", ".", "!", "?")):
            lines = lines[-1:]
    context = " ".join(lines)[-MAX_CONTEXT:]
    if not reading or len(reading) > MAX_READING:
        raise ValueError(f"読みを1〜{MAX_READING}文字で入力してください。")
    if any(unicodedata.category(ch) in {"Cc", "Co", "Cs"} for ch in reading + context):
        raise ValueError("読みと左文脈には制御文字や私用領域の文字を使えません。")
    reading = katakana_reading(reading)
    prefix = f"{CONTEXT}{context}" if context or model.require_context_marker else ""
    return f"{prefix}{INPUT}{reading}{OUTPUT}"


def find_runner(requested: Path | None) -> Path:
    bundled = PROJECT / ".local" / "runtime" / "llama-completion"
    runner = requested or bundled
    if requested is None and not bundled.is_file():
        on_path = shutil.which("llama-completion")
        if on_path is not None:
            runner = Path(on_path)
    if not runner.is_file() or not os.access(runner, os.X_OK):
        raise ValueError("llama-completionが見つかりません。READMEの実行環境を確認してください。")
    return runner.resolve()


def _check_weights(weights: Path) -> None:
    if not weights.is_file():
        raise ValueError(f"モデルの重みが見つかりません。READMEを参照してください。({weights})")


def convert(
    runner: Path, weights: Path, prompt: str, *, seed: int | None = None, threads: int | None = None,
    timeout: int = 60,
) -> str:
    _check_weights(weights)
    # Prevent inherited llama.cpp arguments from changing model or output behavior.
    runner_env = {key: value for key, value in os.environ.items() if not key.startswith("LLAMA_ARG_")}
    args = [str(runner), "-m", str(weights), "-f", "/dev/stdin", "--no-display-prompt",
            "--no-conversation", "--no-warmup", "--device", "none", "--fit", "off",
            "-ngl", "0", "-n", "128", "-c", "1024"]
    if seed is None:
        args += ["--temp", "0", "--top-k", "1"]
    else:
        args += ["--temp", "0.8", "--top-k", "12", "--seed", str(seed)]
    if threads is not None:
        args += ["-t", str(threads)]
    result = subprocess.run(
        args,
        input=prompt,
        capture_output=True,
        encoding="utf-8",
        errors="replace",
        env=runner_env,
        timeout=timeout,
        check=False,
    )
    if result.returncode:
        raise ValueError(f"ローカル推論に失敗しました。llama-completion終了コード {result.returncode}。")
    output = result.stdout.strip().removesuffix("[end of text]").strip()
    if not output:
        raise ValueError("モデルから変換結果が返りませんでした。")
    if "\ufffd" in output or any(unicodedata.category(ch) in {"Cc", "Co", "Cs"} for ch in output):
        raise ValueError("単一の変換候補を読み取れませんでした。")
    return output


@dataclass(frozen=True)
class JapaneseEngine:
    model: Model
    runner: Path
    weights: Path
    candidate_mode: str = "primary"

    @classmethod
    def load(
        cls, model: Model, runner: Path | None, weights: Path | None, candidate_mode: str = "primary"
    ) -> JapaneseEngine:
        """Check local files for the adapter that starts a subprocess per conversion."""
        runner = find_runner(runner)
        weights = (weights or PROJECT / ".local" / "models" / model.filename).resolve()
        _check_weights(weights)
        return cls(model, runner, weights, candidate_mode)

    def convert(self, text: str, context: str) -> tuple[str, ...]:
        prompt = make_prompt(self.model, text, context)
        reading = katakana_reading(unicodedata.normalize("NFKC", text.strip()))

        def generate(*, seed: int | None = None, threads: int | None = None, timeout: int = 60) -> str:
            candidate = convert(self.runner, self.weights, prompt, seed=seed, threads=threads, timeout=timeout)
            # ナンノ starts the interrogative 何の. 男の on its own is read オトコノ.
            if reading.startswith("ナンノ") and candidate.startswith("男の"):
                return "何の" + candidate.removeprefix("男の")
            return candidate

        if self.candidate_mode == "primary":
            return (generate(),)
        if self.candidate_mode == "worker":
            return (generate(threads=4, timeout=4),)

        # Limit concurrent inference to avoid timeouts under load.
        seeds = self.model.alternative_seeds
        include_primary = self.candidate_mode == "all"
        with ThreadPoolExecutor(max_workers=2) as pool:
            primary = pool.submit(generate, threads=2) if include_primary else None
            alternatives = [pool.submit(generate, seed=seed, threads=2, timeout=2) for seed in seeds]
            results = [primary.result()] if primary is not None else []
            for alternative in alternatives:
                try:
                    results.append(alternative.result())
                except (OSError, ValueError, subprocess.TimeoutExpired):
                    continue
        results.extend(JAPANESE_FALLBACK_CANDIDATES.get(reading, ()))
        results.extend(dictionary_candidates(reading, results))
        return tuple(dict.fromkeys(results))


def default_registry(
    runner: Path | None = None, weights: Path | None = None, *, candidate_mode: str = "primary"
) -> EngineRegistry:
    registry = EngineRegistry()
    for model_id, model in MODELS.items():
        registry.register("ja", model_id, partial(JapaneseEngine.load, model, runner, weights, candidate_mode))
    return registry


def main() -> None:
    parser = argparse.ArgumentParser(description="標準入力を選択した言語のモデルでローカル変換します。")
    parser.add_argument("--language", default=DEFAULT_LANGUAGE, help=f"変換言語を指定（既定: {DEFAULT_LANGUAGE}）")
    parser.add_argument("--list-models", action="store_true", help="選択した言語で切り替え可能なモデルを表示")
    parser.add_argument("--model", help="選択した言語の変換モデルを指定")
    parser.add_argument("--context", default="", help="直前に確定した左文脈")
    parser.add_argument("--weights", type=Path, help="ローカルのGGUFを明示指定")
    parser.add_argument("--runner", type=Path, help="llama-completionの実行ファイルを明示指定")
    parser.add_argument("--candidates", action="store_true", help="変換候補を1行ずつ複数出力")
    parser.add_argument("--ime-mode", choices=("worker", "alternatives"), help=argparse.SUPPRESS)
    args = parser.parse_args()
    candidate_mode = args.ime_mode or ("all" if args.candidates else "primary")
    registry = default_registry(args.runner, args.weights, candidate_mode=candidate_mode)
    try:
        model, _ = registry.resolve(args.language, args.model)
    except ValueError as error:
        parser.error(str(error))
    if args.list_models:
        models = registry.models_for(args.language)
        for model_id in models:
            print(f"{model_id}{' (default)' if model_id == models[0] else ''}")
        return
    session = ConversionSession(registry)
    try:
        session.switch(args.language, model)
        if args.ime_mode == "worker":
            run_ime_worker(session, args.context)
            return
        text = sys.stdin.readline().removesuffix("\n")
        if args.ime_mode == "alternatives":
            candidates = session.convert(*ime_request(text, args.context))
            sys.stdout.write("".join(candidate + "\n" for candidate in candidates))
            return
        candidates = session.convert(text, args.context)
        if not candidates:
            raise ValueError("モデルから変換結果が返りませんでした。")
        print("\n".join(candidates) if args.candidates else candidates[0])
    except subprocess.TimeoutExpired:
        parser.exit(1, "ローカル推論が60秒以内に完了しませんでした。\n")
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


def ime_request(line: str, context: str) -> tuple[str, str]:
    if not line.startswith("\t"):
        return line, context
    payload = json.loads(line[1:])
    if isinstance(payload, dict):
        reading, left_context = payload.get("reading"), payload.get("context")
        if isinstance(reading, str) and isinstance(left_context, str):
            return reading, left_context
    raise ValueError("ローカルIMEの変換要求を読み取れませんでした。")


def run_ime_worker(session: ConversionSession, context: str) -> None:
    for line in sys.stdin:
        try:
            candidate = session.convert(*ime_request(line.removesuffix("\n"), context))[0]
        except (OSError, ValueError, subprocess.TimeoutExpired):
            candidate = ""
        print(candidate, flush=True)


if __name__ == "__main__":
    main()
