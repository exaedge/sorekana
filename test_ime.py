from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from ime import CONTEXT, INPUT, OUTPUT, ConversionSession, EngineRegistry, JapaneseEngine, Model, dictionary_candidates, make_prompt


class StubEngine:
    def __init__(self, label: str) -> None:
        self.label = label

    def convert(self, text: str, context: str) -> tuple[str, ...]:
        return self.label, text, context


class DictionaryCandidatesTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        project = Path(directory.name)
        lexicon = project / "ja-lexicon"
        lexicon.mkdir()
        with closing(sqlite3.connect(lexicon / "words.sqlite3")) as db, db:
            db.execute("CREATE TABLE words (reading TEXT PRIMARY KEY, candidates TEXT NOT NULL)")
            db.executemany("INSERT INTO words VALUES (?, ?)", (
                ("キイ", "聞い\n聴い\n効い\n紀伊"),
                ("カイ", "会\n書い\n描い"),
                ("アッ", "有っ\n遭っ\n会っ\n合っ\n逢っ\n遇っ"),
                ("アッタ", "有った\n会った\n会った"),
                ("ケントウ", "検討\n健闘\n見当\n剣闘\n献灯\n拳闘\n拳闘\n兼頭"),
                ("デ", "出"),
                ("デル", "出る"),
                ("オ", "尾\n居\n折"),
                ("オル", "居る\n折る"),
            ))
        project_patch = patch("ime.PROJECT", project)
        project_patch.start()
        self.addCleanup(project_patch.stop)

    def test_adds_inflected_spellings_without_changing_the_rest_of_the_phrase(self) -> None:
        self.assertEqual(
            dictionary_candidates("クスリガキイテタ", ["薬が聞いてた", "薬が聴いてた"]),
            ["薬が効いてた"],
        )
        self.assertEqual(dictionary_candidates("エヲカイテタ", ["絵を書いてた"]), ["絵を描いてた"])
        self.assertEqual(dictionary_candidates("ケッカガデナイ", ["結果がでない"]), ["結果が出ない"])
        self.assertEqual(dictionary_candidates("ソコニオナイ", ["そこにおない"]), [])

    def test_prioritizes_exact_matches_and_caps_inflection_fill(self) -> None:
        self.assertEqual(
            dictionary_candidates("アッタ", ["有った", "有った"]),
            ["会った", "遭った", "合った", "逢った"],
        )

    def test_keeps_all_distinct_exact_matches(self) -> None:
        self.assertEqual(
            dictionary_candidates("ケントウ", ["検討", "健闘", "検討"]),
            ["見当", "剣闘", "献灯", "拳闘", "兼頭"],
        )


class CandidateConcurrencyTest(unittest.TestCase):
    def test_limits_concurrency_and_preserves_candidate_order(self) -> None:
        model = Model("unused.gguf", alternative_seeds=(9, 4, 15))
        alternatives = ("帰還", "器官", "基幹")
        candidates_by_seed: dict[int | None, str] = dict(zip(model.alternative_seeds, alternatives))
        candidates_by_seed[None] = "期間"

        def convert_stub(_runner, _weights, _prompt, *, seed, **_options):
            return candidates_by_seed[seed]

        for mode, prefix in (("alternatives", ()), ("all", ("期間",))):
            with (
                self.subTest(mode=mode),
                patch("ime.convert", side_effect=convert_stub),
                patch("ime.dictionary_candidates", return_value=["機関"]),
                patch("ime.ThreadPoolExecutor", wraps=ThreadPoolExecutor) as executor,
            ):
                engine = JapaneseEngine(model, Path("unused-runner"), Path(model.filename), mode)
                self.assertEqual(engine.convert("きかん", ""), prefix + alternatives + ("機関",))
                executor.assert_called_once_with(max_workers=2)


class MultilineContextTest(unittest.TestCase):
    def test_prompt_keeps_previous_lines_and_normalizes_boundaries(self) -> None:
        model = Model("unused.gguf")
        for separator in ("\n", "\r\n", "\r", "\u2028", "\u2029"):
            with self.subTest(separator=separator):
                self.assertEqual(make_prompt(model, "うつる", "前の行" + separator + "画面に"),
                                 f"{CONTEXT}前の行 画面に{INPUT}ウツル{OUTPUT}")
        self.assertEqual(make_prompt(model, "うつる", "前の行\n\n"),
                         f"{CONTEXT}前の行  {INPUT}ウツル{OUTPUT}")
        self.assertEqual(make_prompt(model, "うつる", "字" * 64 + "\n画面に"),
                         f"{CONTEXT}{'字' * 60} 画面に{INPUT}ウツル{OUTPUT}")
        self.assertEqual(make_prompt(model, "うつる", "病院に転院した。\n画面に"),
                         f"{CONTEXT}画面に{INPUT}ウツル{OUTPUT}")
        self.assertEqual(make_prompt(model, "うつる", "病院に転院した｡\n画面に"),
                         f"{CONTEXT}画面に{INPUT}ウツル{OUTPUT}")
        self.assertEqual(make_prompt(model, "うつる", "前の話を終えた。\n\n"),
                         f"{CONTEXT}前の話を終えた。  {INPUT}ウツル{OUTPUT}")
        self.assertEqual(make_prompt(model, "うつる", "画像を確認した。\n絵が"),
                         f"{CONTEXT}画像を確認した。 絵が{INPUT}ウツル{OUTPUT}")

    def test_reading_and_non_newline_controls_remain_invalid(self) -> None:
        model = Model("unused.gguf")
        for reading, context in (("う\nつる", "前"), ("うつる", "前\x00"), ("うつる", "前\uee00")):
            with self.subTest(reading=reading, context=context), self.assertRaises(ValueError):
                make_prompt(model, reading, context)


class ConversionSessionTest(unittest.TestCase):
    def test_switches_lazily_and_caches_by_language_and_model(self) -> None:
        registry = EngineRegistry()
        loaded = []

        def load(label: str) -> StubEngine:
            loaded.append(label)
            return StubEngine(label)

        registry.register("ja", "shared", lambda: load("Japanese"))
        registry.register("ja", "alternate", lambda: load("Japanese alternate"))
        registry.register("en", "shared", lambda: load("English"))
        session = ConversionSession(registry)
        self.assertEqual(loaded, [])

        session.switch("ja")
        self.assertEqual(session.active_selection, ("ja", "shared"))
        self.assertEqual(session.convert(" あ ", "前"), ("Japanese", " あ ", "前"))
        session.switch("en")
        self.assertEqual(session.convert(" Ａ ", " left "), ("English", " Ａ ", " left "))
        session.switch("ja", "alternate")
        session.switch("en", "shared")
        session.switch("ja")
        self.assertEqual(session.active_selection, ("ja", "alternate"))
        session.switch("ja", "shared")
        self.assertEqual(session.convert("あ"), ("Japanese", "あ", ""))
        self.assertEqual(loaded, ["Japanese", "English", "Japanese alternate"])

    def test_failed_switch_preserves_active_engine_and_language_preference(self) -> None:
        registry = EngineRegistry()

        def fail_to_load() -> StubEngine:
            raise ValueError("test engine unavailable")

        registry.register("ja", "working", lambda: StubEngine("Japanese"))
        registry.register("en", "working", lambda: StubEngine("English"))
        registry.register("en", "broken", fail_to_load)
        session = ConversionSession(registry)
        session.switch("en", "working")
        session.switch("ja")

        with self.assertRaisesRegex(ValueError, "test engine unavailable"):
            session.switch("en", "broken")
        with self.assertRaisesRegex(ValueError, "未対応"):
            session.switch("unsupported")
        with self.assertRaisesRegex(ValueError, "利用できません"):
            session.switch("ja", "broken")

        self.assertEqual(session.active_selection, ("ja", "working"))
        self.assertEqual(session.convert("あ"), ("Japanese", "あ", ""))
        session.switch("en")
        self.assertEqual(session.active_selection, ("en", "working"))
