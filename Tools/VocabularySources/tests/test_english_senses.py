import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
from english_senses import Synsets, gloss_segments, paraphrased_sense  # noqa: E402
from normalize_wiktionary_english import Wiktionary, add_semcor_counts, merged_entries, order_examples  # noqa: E402


def oewn_noun(word, senses):
    """An OEWN entry whose senses are (sense ID, synset ID, definition)."""
    return {
        "id": f"oewn-{word}-n", "language": "en",
        "canonicalForm": {"text": {"value": word, "language": "en"}, "kind": "lemma",
                          "grammaticalFeatures": [{"name": "partOfSpeech", "value": "noun"}]},
        "forms": [], "pronunciations": [],
        "senses": [{"id": sense_id, "definitions": [{"text": {"value": text, "language": "en"},
                                                     "provenance": {"sourceID": "open-english-wordnet", "recordID": synset}}],
                    "examples": [], "labels": []} for sense_id, synset, text in senses],
    }


def wiktionary(word, pos, glosses):
    return {"word": word, "pos": pos, "lang_code": "en", "senses": [
        {"id": f"{word}-{index}", "glosses": [gloss], "examples": [{"text": example}] if example else []}
        for index, (gloss, example) in enumerate(glosses)]}


class ParaphraseTests(unittest.TestCase):
    def setUp(self):
        self.synsets = Synsets()
        self.synsets.add("oewn-07301073-n", ["omen", "portent", "presage", "prodigy"], "n")
        self.synsets.add("oewn-prodigy-1-n", ["prodigy", "wonder", "marvel"], "n")
        self.synsets.add("oewn-prodigy-2-n", ["prodigy"], "n")
        self.synsets.add("oewn-why-n", ["why", "wherefore"], "n")

    def merge(self, wordnet, records):
        source = Wiktionary()
        for record in records:
            source.add(record)
        return list(merged_entries(wordnet, source, None, {}, self.synsets))

    def test_gloss_segments(self):
        self.assertEqual(gloss_segments("An intent or purpose; a why."), {"intent", "purpose", "why"})
        self.assertEqual(gloss_segments("A state that excites detestation or abhorrence; pollution."),
                         {"state that excites detestation or abhorrence", "pollution"})

    def test_a_monosemous_synonym_named_in_the_gloss_makes_a_repeat(self):
        portent = oewn_noun("portent", [("oewn-portent__1.11.00..", "oewn-07301073-n", "a sign of something about to happen")])
        entry, = self.merge([portent], [wiktionary("portent", "noun", [
            ("Something that portends an event about to occur, especially an unfortunate or evil event; an omen.",
             "It was a portent of things to come."),
            ("Something regarded as portentous; a marvel; prodigy.", None)])])
        # "an omen" names the OEWN sense; prodigy has other senses, so "a marvel; prodigy" stays a sense.
        self.assertEqual([sense["definitions"][0]["text"]["value"] for sense in entry["senses"]],
                         ["a sign of something about to happen", "Something regarded as portentous; a marvel; prodigy."])
        self.assertEqual(entry["senses"][0]["examples"][0]["text"]["value"], "It was a portent of things to come.")

    def test_no_merge_when_the_synonym_is_not_a_segment_or_two_senses_match(self):
        sense = {"definitions": [{"text": {"value": "a sign"}, "provenance": {"recordID": "oewn-07301073-n"}}]}
        other = {"definitions": [{"text": {"value": "a reason"}, "provenance": {"recordID": "oewn-why-n"}}]}
        self.assertIsNone(paraphrased_sense("A bird regarded as an omen of death.", [sense], "portent", "n", self.synsets))
        self.assertIs(paraphrased_sense("An omen; a why.", [sense], "portent", "n", self.synsets), sense)
        self.assertIsNone(paraphrased_sense("An omen; a why.", [sense, other], "portent", "n", self.synsets))


class HypernymTests(unittest.TestCase):
    def test_a_whole_gloss_naming_the_hypernym_of_a_single_sense(self):
        synsets = Synsets()
        synsets.add("oewn-mother-n", ["mother", "female parent"], "n")
        synsets.add("oewn-mom-n", ["ma", "mom", "mum"], "n", hypernyms=["oewn-mother-n"])
        mom = {"definitions": [{"text": {"value": "informal terms for a mother"}, "provenance": {"recordID": "oewn-mom-n"}}]}
        other = {"definitions": [{"text": {"value": "something else"}, "provenance": {"recordID": "oewn-x-n"}}]}
        self.assertIs(paraphrased_sense("(US, informal) Mother.", [mom], "mom", "n", synsets), mom)
        self.assertIsNone(paraphrased_sense("A mother who drives a minivan.", [mom], "mom", "n", synsets))
        self.assertIsNone(paraphrased_sense("Mother.", [mom, other], "mom", "n", synsets))


class SenseOrderTests(unittest.TestCase):
    def test_obsolete_and_archaic_senses_come_after_current_ones(self):
        record = {"word": "may", "pos": "verb", "lang_code": "en", "senses": [
            {"id": "m1", "glosses": ["To be strong; to have power (over)."], "tags": ["obsolete", "intransitive"]},
            {"id": "m2", "glosses": ["To be able; can."], "tags": ["modal"]}]}
        source = Wiktionary()
        source.add(record)
        entry, = list(merged_entries([], source))
        self.assertEqual([sense["definitions"][0]["text"]["value"] for sense in entry["senses"]],
                         ["To be able; can.", "To be strong; to have power (over)."])


class RankingEvidenceTests(unittest.TestCase):
    def test_wiktionary_only_parts_of_speech_take_semcor_tag_counts(self):
        source = Wiktionary()
        source.add(wiktionary("wherefore", "adv", [("Why, for what reason.", None)]))
        entries = list(merged_entries([], source))
        self.assertEqual(add_semcor_counts(entries, {("wherefore", "adverb"): 2, ("wherefore", "noun"): 9}), 1)
        self.assertIn({"name": "neoanki.senseTagCount", "value": "2"}, entries[0]["canonicalForm"]["grammaticalFeatures"])


class ExampleOrderTests(unittest.TestCase):
    def test_modern_examples_before_early_modern_quotations(self):
        def example(text, attribution=None):
            result = {"text": {"value": text}, "target": {"exactText": "x"}, "provenance": {"sourceID": "test"}}
            if attribution:
                result["provenance"]["attribution"] = attribution
            return result
        sense = {"examples": [example("VVherefore weepe you?"), example("Wherefore art thou Romeo?", "1597, Shakespeare"),
                              example("Wherefore doe the wicked liue?"), example("I asked him wherefore he came.", "1897, A Novel"),
                              {"text": {"value": "No target here."}, "provenance": {}}]}
        order_examples([{"senses": [sense]}])
        self.assertEqual([item["text"]["value"] for item in sense["examples"]],
                         ["I asked him wherefore he came.", "VVherefore weepe you?", "Wherefore art thou Romeo?",
                          "Wherefore doe the wicked liue?", "No target here."])


if __name__ == "__main__":
    unittest.main()
