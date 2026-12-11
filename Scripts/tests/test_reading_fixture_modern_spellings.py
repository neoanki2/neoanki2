"""modern_spellings() in Scripts/build-reading-fixture-packs.py agrees with the shared vectors that
VocabularyMatchKey.modernSpellings (NeoAnkiVocabularyKit) is tested against."""

import importlib.util
import json
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("build_reading_fixture_packs", ROOT / "Scripts/build-reading-fixture-packs.py")
BUILDER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(BUILDER)
VECTORS = json.loads((ROOT / "NeoAnkiCore/Tests/Fixtures/ukrainian-modern-spellings.json").read_text(encoding="utf-8"))


class ModernSpellingsTests(unittest.TestCase):
    def test_builder_agrees_with_the_shared_vectors(self):
        self.assertGreater(len(VECTORS["vectors"]), 20)
        for vector in VECTORS["vectors"]:
            # The builder runs only for Ukrainian; other languages have no modern spellings.
            expected = vector["spellings"]
            actual = BUILDER.modern_spellings(vector["input"]) if vector["language"] == "uk" else []
            self.assertEqual(actual, expected, vector["input"])


if __name__ == "__main__":
    unittest.main()
