import pathlib
import sys
import unittest

SOURCE_ROOT = pathlib.Path(__file__).parents[1]
sys.path.insert(0, str(SOURCE_ROOT))
import build_ukrainian_dictionary as MODULE  # noqa: E402

WIKI_PAGE = """{{=uk=}}
===Морфосинтаксичні ознаки===
{{імен uk 1c m una|склади=лі́с|лі́с|ліс|р=1}}
=== Вимова ===
* {{transcription|ˈlʲis}}
==== Значення ====
# велика площа землі, заросла деревами і кущами. {{семантика|синоніми=гай, [[бір]]|антоніми=безлісся}} {{приклад2|Пішов дідок у {{виділ|ліс}} по дрова.|Народне|||джерело=}}
## дерева, які ростуть на такій площі. {{приклад2|||джерело=}}
{{приклад|Шумить {{виділ|ліс}} над рікою |Автор}}
# {{тодн.}} x
==== Синоніми ====
# [[праліс]], [[пуща]]
===Етимологія===
Від праслов’янського *lěsъ
"""


class WiktionaryTests(unittest.TestCase):
    def test_parses_grammar_senses_examples_and_relations(self):
        parsed = MODULE.parse_wiktionary_block("ліс", WIKI_PAGE)
        self.assertEqual(parsed["traits"], {"partOfSpeech": "noun", "gender": "masculine", "animacy": "inanimate"})
        self.assertIn("лі́с", parsed["stressed"])
        self.assertEqual(parsed["ipa"], ["ˈlʲis"])
        first, second = parsed["senses"]
        self.assertEqual(first["definition"], "велика площа землі, заросла деревами і кущами.")
        example = first["examples"][0]
        self.assertEqual(example["text"], "Пішов дідок у ліс по дрова.")
        self.assertEqual(example["target"], {"exactText": "ліс", "scalarRange": {"location": 14, "length": 3}})
        self.assertEqual(first["relations"]["синоніми"], ["гай", "бір", "праліс", "пуща"])
        self.assertEqual(first["relations"]["антоніми"], ["безлісся"])
        # An example on its own line belongs to the sense above it; an empty template adds nothing.
        self.assertEqual([e["text"] for e in second["examples"]], ["Шумить ліс над рікою"])
        self.assertEqual(parsed["etymology"], "Від праслов’янського *lěsъ")

    def test_two_highlighted_spans_have_no_single_target(self):
        sentence, target = MODULE.cleaned_with_target("{{виділ|Б'ються}} об {{виділ|заклад}}.")
        self.assertEqual(sentence, "Б'ються об заклад.")
        self.assertIsNone(target)


class GrammarTests(unittest.TestCase):
    def test_sum_header_labels(self):
        self.assertEqual(MODULE.sum_header_traits("ЛІС, у, мн. ліси́, і́в, ч."), {"gender": "masculine", "partOfSpeech": "noun"})
        self.assertEqual(MODULE.sum_header_traits("ЧИТА́ТИ, а́ю, а́єш, недок."), {"aspect": "imperfective", "partOfSpeech": "verb"})
        self.assertEqual(MODULE.sum_header_traits("ЖЕНИ́ТИСЯ, док. і недок."), {"aspect": "biaspectual", "partOfSpeech": "verb"})
        self.assertEqual(MODULE.sum_header_traits("ШВИ́ДКО, присл."), {"partOfSpeech": "adv"})
        self.assertEqual(MODULE.sum_header_traits("СИРОТА́, и́, ч. і ж."), {"gender": "common", "partOfSpeech": "noun"})

    def test_vesum_flags(self):
        self.assertEqual(MODULE.vesum_flag_traits("/n20.a.p.<", ":v-u"), {"partOfSpeech": "noun", "gender": "masculine", "animacy": "animate"})
        self.assertEqual(MODULE.vesum_flag_traits("/n10.p1", ""), {"partOfSpeech": "noun", "gender": "feminine", "animacy": "inanimate"})
        self.assertEqual(MODULE.vesum_flag_traits("/n2n.p2", ""), {"partOfSpeech": "noun", "gender": "neuter", "animacy": "inanimate"})
        self.assertEqual(MODULE.vesum_flag_traits("/v2.cf.advp", ":imperf"), {"partOfSpeech": "verb", "aspect": "imperfective"})
        self.assertEqual(MODULE.vesum_uninflected_traits("adv"), {"partOfSpeech": "adv"})

    def test_unimorph_analysis_restores_past_gender(self):
        self.assertEqual(MODULE.unimorph_analysis("лісів", "N;GEN;PL"), "genitive plural")
        self.assertEqual(MODULE.unimorph_analysis("прочитала", "V;SG;3;PST"), "past feminine singular")
        self.assertEqual(MODULE.unimorph_analysis("прочиталося", "V;SG;3;PST"), "past neuter singular")
        self.assertEqual(MODULE.unimorph_analysis("прочитав", "V;SG;3;PST"), "past masculine singular")
        self.assertEqual(MODULE.unimorph_analysis("прочитали", "V;PL;3;PST"), "past plural")
        self.assertEqual(MODULE.unimorph_analysis("читаю", "V;SG;1;PRS"), "present first-person singular")


class ExampleTests(unittest.TestCase):
    def entry(self, senses):
        return {"id": "e", "canonicalForm": {"text": {"value": "ліс"}, "grammaticalFeatures": []},
                "forms": [{"text": {"value": "лісі"}}], "senses": senses}

    def test_corpus_examples_never_join_one_of_several_meanings(self):
        dictionary = MODULE.Dictionary()
        index = dictionary.add(self.entry([
            {"id": "a", "definitions": [{"text": {"value": "площа"}}], "examples": [], "labels": []},
            {"id": "b", "definitions": [{"text": {"value": "матеріал"}}], "examples": [], "labels": []},
        ]))
        example = MODULE.example_record("Ми гуляли в лісі вчора.", dictionary.spellings(index), {"sourceID": "t"})
        self.assertEqual(example["target"]["exactText"], "лісі")
        self.assertTrue(dictionary.add_unlinked(index, example))
        senses = dictionary.entries[index]["senses"]
        self.assertEqual([len(s["examples"]) for s in senses], [0, 0, 1])
        self.assertEqual(senses[2]["labels"], ["corpus-example"])
        self.assertFalse(dictionary.add_unlinked(index, example), "duplicates are rejected")

    def test_single_meaning_takes_corpus_examples_directly(self):
        dictionary = MODULE.Dictionary()
        index = dictionary.add(self.entry([{"id": "a", "definitions": [{"text": {"value": "площа"}}], "examples": [], "labels": []}]))
        example = MODULE.example_record("Ліс шумів.", dictionary.spellings(index), {"sourceID": "t"})
        dictionary.add_unlinked(index, example)
        self.assertEqual(len(dictionary.entries[index]["senses"][0]["examples"]), 1)

    def test_sentence_with_two_occurrences_has_no_example(self):
        self.assertIsNone(MODULE.example_record("Ліс за лісом.", {"ліс", "лісом"}, {"sourceID": "t"}))

    def test_sentence_filter(self):
        self.assertTrue(MODULE.acceptable_sentence("Ми гуляли в лісі вчора."))
        self.assertFalse(MODULE.acceptable_sentence("див. http://example.com"))
        self.assertFalse(MODULE.acceptable_sentence("Это русское предложение ёлка."))


class StressTests(unittest.TestCase):
    def test_stardict_stress_markup(self):
        self.assertEqual(MODULE.stardict_stress("б{[']}и{[/']}тися"), "би́тися")

    def test_lowercases_capitalized_sum_headwords(self):
        self.assertEqual(MODULE.lower_stressed("ЧИТА́ТИ", "читати"), "чита́ти")
        self.assertEqual(MODULE.lower_stressed("КИ́ЇВ", "Київ"), "Ки́їв")


if __name__ == "__main__":
    unittest.main()
