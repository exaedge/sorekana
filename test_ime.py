from contextlib import closing
from pathlib import Path
import sqlite3
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from ime import ConversionSession, EngineRegistry, dictionary_candidates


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

    def test_prioritizes_exact_matches_and_caps_distinct_additions(self) -> None:
        self.assertEqual(
            dictionary_candidates("アッタ", ["有った", "有った"]),
            ["会った", "遭った", "合った", "逢った"],
        )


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
