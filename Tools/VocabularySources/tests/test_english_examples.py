import io
import pathlib
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
from english_examples import (SEMCOR, SpellingIndex, add_matched_examples, add_tagged_examples,  # noqa: E402
                              detokenize, gloss_examples, oewn_senses, readable, semcor_examples,
                              semcor_sentences, sense_key)


def entry(identifier, word, part, senses, forms=(), sense_ids=None):
    return {
        "id": identifier, "language": "en",
        "canonicalForm": {"text": {"value": word, "language": "en"}, "kind": "lemma",
                          "grammaticalFeatures": [{"name": "partOfSpeech", "value": part}]},
        "forms": [{"text": {"value": form, "language": "en"}, "kind": "inflected", "grammaticalFeatures": []}
                  for form in forms],
        "senses": [{"id": (sense_ids or {}).get(index, f"{identifier}-{index}"),
                    "definitions": [{"text": {"value": text, "language": "en"}}], "examples": [], "labels": []}
                   for index, text in enumerate(senses)],
        "pronunciations": [],
    }


SEMCOR_FILE = """<contextfile concordance="brown">
<context filename="br-x01" paras="yes">
<p pnum="1">
<s snum="1">
<wf cmd="ignore" pos="DT">The</wf>
<wf cmd="done" rdf="group" pos="NNP" lemma="group" wnsn="1" lexsn="1:03:00::" pn="group">Fulton_County_Grand_Jury</wf>
<wf cmd="done" pos="VB" lemma="say" wnsn="1" lexsn="2:32:00::">said</wf>
<wf cmd="ignore" pos="IN">that</wf>
<wf cmd="ignore" pos="DT">the</wf>
<wf cmd="done" pos="NN" lemma="poet" wnsn="1" lexsn="1:18:00::">poets</wf>
<wf cmd="done" pos="VB" lemma="take_off" wnsn="1" lexsn="2:38:00::">took_off</wf>
<wf cmd="done" pos="RB" lemma="early" wnsn="1;2" lexsn="4:02:00::;4:02:01::">early</wf>
<punc>.</punc>
</s>
<s snum="2">
<wf cmd="done" pos="NN" lemma="poet" wnsn="1" lexsn="1:18:00::">Poets</wf>
<punc>.</punc>
</s>
</p>
</context>
</contextfile>
"""


class SenseKeyTests(unittest.TestCase):
    def test_oewn_sense_ids_unescape_to_wordnet_sense_keys(self):
        self.assertEqual(sense_key("oewn-poet__1.18.00.."), "poet%1:18:00::")
        self.assertEqual(sense_key("oewn-take_off__2.38.00.."), "take_off%2:38:00::")
        self.assertEqual(sense_key("oewn-rock--and--roll__1.10.00.."), "rock-and-roll%1:10:00::")
        self.assertEqual(sense_key("oewn-lenga_d-apos-òc__1.10.00.."), "lenga_d'òc%1:10:00::")
        self.assertEqual(sense_key("oewn-a-sol-c__1.06.00.."), "a/c%1:06:00::")
        self.assertEqual(sense_key("oewn-new__5.00.00.unaccustomed-sp-to.00"), "new%5:00:00:unaccustomed_to:00")
        self.assertIsNone(sense_key("wikt-0123456789abcdef"))


class SemCorTests(unittest.TestCase):
    def test_tokens_are_joined_as_written(self):
        text, spans = detokenize(["``", "He", "'s", "here", ",", "is", "n't", "he", "?", "''", "took_place", "."])
        self.assertEqual(text, "“He's here, isn't he?” took place.")
        self.assertEqual(text[slice(*spans[10])], "took place")

    def test_tagged_words_give_their_sentence_to_the_sense_key(self):
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "semcor.zip"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("semcor/brown1/tagfiles/br-x01.xml", SEMCOR_FILE)
            examples = list(semcor_examples(semcor_sentences(path)))
        # The proper name tagged as "group", the ambiguous double tag and the two-word sentence are skipped.
        self.assertEqual([(key, text[start:end], record) for key, text, start, end, record in examples],
                         [("say%2:32:00::", "said", "brown1/br-x01#1"), ("poet%1:18:00::", "poets", "brown1/br-x01#1"),
                          ("take_off%2:38:00::", "took off", "brown1/br-x01#1")])
        self.assertEqual(examples[0][1], "The Fulton County Grand Jury said that the poets took off early.")

    def test_readable_sentences(self):
        self.assertTrue(readable("The poets took off early in the morning."))
        self.assertFalse(readable("the poets took off early."))
        self.assertFalse(readable("The poets (who were tired took off early."))
        self.assertFalse(readable("Poets left."))

    def test_examples_join_their_oewn_sense_up_to_the_limits(self):
        poet = entry("oewn-poet-n", "poet", "noun", ["a writer of poems"], sense_ids={0: "oewn-poet__1.18.00.."})
        senses = oewn_senses([poet])
        text = "The young poets of the city read their work aloud every Friday night."
        examples = [("poet%1:18:00::", text, 10, 15, "brown1/br-x01#1"),
                    ("poet%1:18:00::", text, 10, 15, "brown1/br-x01#9"),
                    ("missing%1:18:00::", text, 10, 15, "brown1/br-x01#2")]
        self.assertEqual(add_tagged_examples(senses, examples, SEMCOR, 3), (1, 1))
        example, = poet["senses"][0]["examples"]
        self.assertEqual(example["target"], {"exactText": "poets", "scalarRange": {"location": 10, "length": 5}})
        self.assertEqual(example["provenance"]["recordID"], "brown1/br-x01#1")
        # A sense that has an example gains nothing when only empty senses may.
        self.assertEqual(add_tagged_examples(senses, [("poet%1:18:00::", "Poets write poems at night in the city.", 0, 5,
                                                       "x", "WordNet 3.0 definition")], SEMCOR, 2, only_empty=True), (0, 0))


class GlossCorpusTests(unittest.TestCase):
    def test_hand_tagged_definition_words(self):
        tokens = [("an", " ", None), ("island", " ", ["island%1:17:00::"]), ("consisting", " ", None), ("of", " ", None),
                  ("a", " ", None), ("coral", " ", None), ("reef", " ", None), ("surrounding", " ", None),
                  ("a", " ", None), ("lagoon", "", ["lagoon%1:17:00::"]), (";", " ", None)]
        examples = list(gloss_examples([("n09265620", "atoll", tokens)]))
        self.assertEqual([(key, text[start:end]) for key, text, start, end, _, _ in examples],
                         [("island%1:17:00::", "island"), ("lagoon%1:17:00::", "lagoon")])
        self.assertEqual(examples[1][1], "an island consisting of a coral reef surrounding a lagoon")


class MatchedExampleTests(unittest.TestCase):
    def sentences(self, *texts):
        return [(text, str(number)) for number, text in enumerate(texts)]

    def test_only_unambiguous_single_sense_spellings_written_as_the_entry_writes_them(self):
        lagoon = entry("lagoon", "lagoon", "noun", ["a body of water cut off by a reef"], forms=["lagoons"])
        felt = entry("felt", "felt", "noun", ["a fabric of matted fibres"])
        feel = entry("feel", "feel", "verb", ["perceive", "touch"], forms=["felt", "feels"])
        blue = entry("blue-lagoon", "blue lagoon", "noun", ["a cocktail"])
        entries = [lagoon, felt, feel, blue]
        sentences = self.sentences(
            "We swam in the lagoon all afternoon.",           # lagoon
            "She felt the cold lagoons around her feet.",     # lagoons; felt is a form of feel
            "The Lagoon Hotel was closed for the summer.",    # a name inside a sentence
            "Lagoons are common along this coast.",           # capitalized first word: could be a name
            "He ordered a blue lagoon at the bar.",           # inside the phrase blue lagoon
            "The lagoon fed another lagoon to the south.",    # twice
        )
        self.assertEqual(add_matched_examples(entries, sentences, lambda record: {"sourceID": "test", "recordID": record}), 1)
        self.assertEqual([(example["text"]["value"], example["target"]["exactText"]) for example in lagoon["senses"][0]["examples"]],
                         [("We swam in the lagoon all afternoon.", "lagoon"),
                          ("She felt the cold lagoons around her feet.", "lagoons")])
        self.assertEqual(felt["senses"][0]["examples"], [])
        # A lowercase phrase is not matched: "a blue lagoon" could be a lagoon that is blue.
        self.assertEqual(blue["senses"][0]["examples"], [])

    def test_names_abbreviations_and_numbers_are_not_matched(self):
        arava = entry("arava", "Arava", "noun", ["an anti-TNF drug"])
        pid = entry("pid", "PID", "noun", ["pelvic inflammatory disease"], forms=["PIDs"])
        holiday = entry("april-14", "April 14", "noun", ["Pan American Day"])
        party = entry("gop", "Republican Party", "noun", ["a political party of the United States"])
        sentences = self.sentences("One Arava aircraft was returned to service.", "The PIDs display the next trams.",
                                   "It was released on April 14 that year.", "He joined the Republican Party in 1950.")
        self.assertEqual(add_matched_examples([arava, pid, holiday, party], sentences, lambda record: {"sourceID": "test"}), 1)
        self.assertEqual(party["senses"][0]["examples"][0]["target"]["exactText"], "Republican Party")

    def test_tagged_surfaces_must_be_written_like_the_lemma(self):
        abo = entry("oewn-Abo-n", "Abo", "noun", ["an Aboriginal Australian"], sense_ids={0: "oewn-abo__1.18.00.."})
        young = entry("oewn-have_young-v", "have young", "verb", ["give birth"], sense_ids={0: "oewn-have_young__2.29.00.."})
        senses = oewn_senses([abo, young])
        text = "The tests were done for the ABO samples, which have offspring."
        self.assertEqual(add_tagged_examples(senses, [("abo%1:18:00::", text, 28, 31, "a"),
                                                      ("have_young%2:29:00::", text, 47, 51, "b")], SEMCOR, 3), (0, 0))

    def test_lowercase_phrases_are_not_matched(self):
        fish_fly = entry("fish-fly", "fish fly", "noun", ["an insect like the dobsonfly"])
        self.assertEqual(add_matched_examples([fish_fly], self.sentences("Some fish fly over the waves."),
                                              lambda record: {"sourceID": "test"}), 0)

    def test_verb_phrases_are_not_matched(self):
        run_across = entry("run-across", "run across", "verb", ["meet by chance"])
        index = SpellingIndex([run_across])
        self.assertTrue(index.unambiguous("run across"))
        self.assertEqual(add_matched_examples([run_across], self.sentences("We had to run across the street."),
                                              lambda record: {"sourceID": "test"}), 0)


if __name__ == "__main__":
    unittest.main()
