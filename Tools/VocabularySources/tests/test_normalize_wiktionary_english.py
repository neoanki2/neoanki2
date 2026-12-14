import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
from normalize_wiktionary_english import (Wiktionary, add_britfone, add_tatoeba_examples, arpabet_ipa,  # noqa: E402
                                          britfone_ipa, fill_pronunciations, merged_entries,
                                          wiktionary_pronunciations)
from normalize_learning_dictionaries import word_frequencies  # noqa: E402


def oewn(identifier, word, part, senses, usage=None, pronunciations=(), forms=()):
    traits = [{"name": "partOfSpeech", "value": part}]
    if usage:
        traits.append({"name": "neoanki.usageCount", "value": str(usage)})
    return {
        "id": identifier, "language": "en",
        "canonicalForm": {"text": {"value": word, "language": "en"}, "kind": "lemma", "grammaticalFeatures": traits},
        "forms": [{"text": {"value": form, "language": "en"}, "kind": "inflected", "grammaticalFeatures": []}
                  for form in forms],
        "senses": [{"id": f"{identifier}-{index}", "definitions": [{"text": {"value": text, "language": "en"}}],
                    "examples": [], "labels": []} for index, text in enumerate(senses)],
        "pronunciations": [{"scheme": "ipa", "label": "IPA", "representations": [{"text": {"_0": {"value": value}}}]}
                           for value in pronunciations],
    }


COME_VERB = {
    "word": "come", "pos": "verb", "lang_code": "en",
    "sounds": [{"tags": ["Received-Pronunciation"], "ipa": "/kʌm/"}, {"tags": ["General-American"], "ipa": "[kʰʌm]"},
               {"enpr": "kŭm", "tags": ["Received-Pronunciation"]}, {"audio": "En-uk-to come.ogg"}],
    "forms": [{"form": "comes", "tags": ["present", "singular", "third-person"]}, {"form": "came", "tags": ["past"]},
              {"form": "no-table-tags", "source": "conjugation", "tags": ["table-tags"]}],
    "senses": [
        {"id": "s1", "glosses": ["To move toward something or somebody."], "tags": ["intransitive"],
         "examples": [{"text": "Stop dawdling and come here!", "bold_text_offsets": [[18, 22]], "type": "example"}]},
        {"id": "s2", "glosses": ["To have an orgasm."], "tags": ["slang"],
         "examples": [{"text": "A long quotation about coming.", "type": "quotation", "ref": "1900, Someone, A Book:"}]},
    ],
}
CAME = {"word": "came", "pos": "verb", "lang_code": "en",
        "senses": [{"glosses": ["simple past of come"], "tags": ["form-of", "past"], "form_of": [{"word": "come"}]}]}
CAME_NOUN = {"word": "came", "pos": "noun", "lang_code": "en", "forms": [{"form": "cames", "tags": ["plural"]}],
             "senses": [{"id": "c1", "glosses": ["A grooved strip of lead holding panes of glass."]}]}
IT_PRONOUN = {"word": "it", "pos": "pron", "lang_code": "en", "sounds": [{"ipa": "/ɪt/"}],
              "senses": [{"id": "i1", "glosses": ["The thing previously mentioned."]}]}


class WiktionaryMergeTests(unittest.TestCase):
    def merge(self, wordnet, records, oanc=None):
        wiktionary = Wiktionary()
        for record in records:
            wiktionary.add(record)
        stats = {}
        return list(merged_entries(wordnet, wiktionary, oanc, stats)), stats

    def test_pronunciations_are_labelled_by_accent_and_audio_is_skipped(self):
        values = [(p["scheme"], p["label"], p["representations"][0]["text"]["_0"]["value"])
                  for p in wiktionary_pronunciations(COME_VERB["sounds"], "come")]
        self.assertEqual(values, [("ipa", "UK (RP)", "/kʌm/"), ("ipa", "US (General American)", "[kʰʌm]"),
                                  ("enpr", "enPR, UK (RP)", "kŭm")])

    def test_oewn_entry_gains_new_senses_forms_and_ipa_but_not_repeats(self):
        wordnet = [oewn("come-v", "come", "verb", ["move toward, travel toward something or somebody"], usage=4067,
                        pronunciations=["kʌm"], forms=["came"])]
        entries, stats = self.merge(wordnet, [COME_VERB, CAME])
        come, = entries
        self.assertEqual([sense["definitions"][0]["text"]["value"] for sense in come["senses"]],
                         ["move toward, travel toward something or somebody", "To have an orgasm."])
        # The repeated sense lends its example to the OEWN sense, with Wiktionary's bold target.
        example = come["senses"][0]["examples"][0]
        self.assertEqual(example["target"], {"exactText": "come", "scalarRange": {"location": 18, "length": 4}})
        self.assertEqual(come["senses"][1]["examples"][0]["provenance"]["attribution"], "1900, Someone, A Book:")
        self.assertEqual(come["senses"][1]["labels"], ["slang"])
        # /kʌm/ repeats OEWN's kʌm; the phonetic US form and enPR are new.
        self.assertEqual([p["label"] for p in come["pronunciations"]], ["IPA", "US (General American)", "enPR, UK (RP)"])
        forms = {form["text"]["value"]: form["grammaticalFeatures"] for form in come["forms"]}
        self.assertEqual(forms["came"], [{"name": "tag", "value": "past"}])
        self.assertIn("comes", forms)
        self.assertNotIn("no-table-tags", forms)
        self.assertEqual(stats["senses_repeating_oewn"], 1)
        self.assertEqual(come["canonicalForm"]["grammaticalFeatures"][1], {"name": "neoanki.usageCount", "value": "4067"})

    def test_wiktionary_only_parts_of_speech_become_entries_with_oanc_usage(self):
        entries, _ = self.merge([], [IT_PRONOUN, CAME_NOUN, CAME], oanc={"it": {"PRON": 50000}})
        by_word = {entry["canonicalForm"]["text"]["value"]: entry for entry in entries}
        it = by_word["it"]
        self.assertEqual(it["canonicalForm"]["grammaticalFeatures"],
                         [{"name": "partOfSpeech", "value": "pronoun"}, {"name": "neoanki.usageCount", "value": "50000"}])
        self.assertEqual(it["pronunciations"][0]["representations"][0]["text"]["_0"]["value"], "/ɪt/")
        # The form-of entry for "came" folds into nothing here (come is absent), and the noun stays a word.
        self.assertEqual(set(by_word), {"it", "came"})
        self.assertEqual(by_word["came"]["canonicalForm"]["grammaticalFeatures"][0]["value"], "noun")
        word_frequencies(entries, None, {"it": 61000})
        self.assertEqual(it["frequency"], 61000.0)

    def test_tatoeba_examples_only_for_single_sense_entries_without_examples(self):
        entries, _ = self.merge([], [IT_PRONOUN, COME_VERB])
        # A capitalized first word could be a name (It, the novel), so only "Is it raining?" counts.
        sentences = [("1", "It is snowing.", None, "CC0 1.0"), ("2", "Is it raining?", "owner", "CC BY 2.0 FR"),
                     ("3", "Come here and come now.", None, "CC0 1.0")]
        self.assertEqual(add_tatoeba_examples(entries, sentences), 1)
        it = next(entry for entry in entries if entry["canonicalForm"]["text"]["value"] == "it")
        example, = it["senses"][0]["examples"]
        self.assertEqual(example["target"], {"exactText": "it", "scalarRange": {"location": 3, "length": 2}})
        self.assertEqual(example["provenance"]["attribution"], "owner")
        self.assertEqual(example["provenance"]["sourceURL"], "https://tatoeba.org/en/sentences/show/2")

    def test_tatoeba_skips_a_spelling_another_entry_shares(self):
        it_noun = {"word": "it", "pos": "noun", "lang_code": "en", "senses": [{"id": "n1", "glosses": ["Sex appeal."]}]}
        entries, _ = self.merge([], [IT_PRONOUN, it_noun])
        self.assertEqual(add_tatoeba_examples(entries, [("1", "Is it raining?", None, "CC0 1.0")]), 0)

    def test_relation_notes_are_not_examples(self):
        record = {"word": "lockmaster", "pos": "noun", "lang_code": "en", "senses": [
            {"id": "l1", "glosses": ["A lock keeper."], "examples": [
                {"text": "Near-synonyms: lockkeeper, locktender, lockman"},
                {"text": "The lockmaster opened the gates."}]}]}
        entries, _ = self.merge([], [record])
        self.assertEqual([example["text"]["value"] for example in entries[0]["senses"][0]["examples"]],
                         ["The lockmaster opened the gates."])

    def test_form_of_records_lend_agreeing_ipa_to_the_spelling(self):
        bombing_form = {"word": "bombing", "pos": "verb", "lang_code": "en", "sounds": [{"ipa": "/ˈbɒmɪŋ/"}],
                        "senses": [{"glosses": ["present participle of bomb"], "tags": ["form-of"],
                                    "form_of": [{"word": "bomb"}]}]}
        wound_form = {"word": "wound", "pos": "verb", "lang_code": "en", "sounds": [{"ipa": "/waʊnd/"}],
                      "senses": [{"glosses": ["past of wind"], "tags": ["form-of"], "form_of": [{"word": "wind"}]}]}
        wiktionary = Wiktionary()
        for record in (bombing_form, wound_form):
            wiktionary.add(record)
        bombing = oewn("bombing-n", "bombing", "noun", ["an attack with bombs"])
        wound_noun = oewn("wound-n", "wound", "noun", ["an injury"], pronunciations=["wuːnd"])
        wound_verb = oewn("wound-v", "wound", "verb", ["cause injury"])
        self.assertEqual(fill_pronunciations([bombing, wound_noun, wound_verb], None, wiktionary.form_pronunciations), (1, 0))
        self.assertEqual(bombing["pronunciations"][0]["representations"][0]["text"]["_0"]["value"], "/ˈbɒmɪŋ/")
        # The noun's /wuːnd/ and the past tense's /waʊnd/ disagree, so the verb gets neither.
        self.assertEqual(wound_verb["pronunciations"], [])

    def test_cmudict_pronunciations_become_ipa_with_stress_before_the_onset(self):
        self.assertEqual(arpabet_ipa("S EH2 R AH0 N D IH1 P IH0 T IY0".split()), "/ˌsɛɹənˈdɪpɪti/")
        self.assertEqual(arpabet_ipa("IH0 K S T R AO1 R D AH0 N EH2 R IY0".split()), "/ɪkˈstɹɔɹdəˌnɛɹi/")
        self.assertEqual(arpabet_ipa("F Y UW1".split()), "/fju/")

    def test_entries_share_agreeing_ipa_and_fall_back_to_cmudict(self):
        few_adj = oewn("few-a", "few", "adjective", ["a small number"], pronunciations=["fju"])
        few_noun = oewn("few-n", "few", "noun", ["an elite few"])
        record_n = oewn("record-n", "record", "noun", ["a document"], pronunciations=["ˈɹɛkɚd"])
        record_v = oewn("record-v", "record", "verb", ["register"], pronunciations=["ɹəˈkɔɹd"])
        record_a = oewn("record-a", "record", "adjective", ["best"])
        thousand = oewn("thousand-n", "thousand", "noun", ["the number"])
        entries = [few_adj, few_noun, record_n, record_v, record_a, thousand]
        cmu = {"thousand": ["/ˈθaʊzənd/"], "record": ["/ˈɹɛkɚd/", "/ɹəˈkɔɹd/"]}
        self.assertEqual(fill_pronunciations(entries, cmu), (1, 1))
        self.assertEqual(few_noun["pronunciations"][0]["representations"][0]["text"]["_0"]["value"], "fju")
        # The noun and verb record disagree, so the adjective gets neither.
        self.assertEqual(record_a["pronunciations"], [])
        self.assertEqual(thousand["pronunciations"][0]["label"], "US (CMUdict)")

    def test_britfone_stress_moves_to_the_syllable_onset(self):
        self.assertEqual(britfone_ipa("ɹ ˈeɪ n b ˌəʊ".split()), "/ˈɹeɪnˌbəʊ/")
        self.assertEqual(britfone_ipa("ˈɔː g ə n ˌaɪ z d".split()), "/ˈɔːɡəˌnaɪzd/")
        self.assertEqual(britfone_ipa("ɪ k s t ɹ ˈɔː d ɪ n ə ɹ i".split()), "/ɪkˈstɹɔːdɪnəɹi/")
        self.assertEqual(britfone_ipa("ɹ ˈeɪ z".split()), "/ɹeɪz/")

    def test_britfone_fills_only_spellings_wiktionary_and_oewn_leave_without(self):
        organised = oewn("organised-a", "organised", "adjective", ["methodical"])
        theatre = oewn("theatre-n", "theatre", "noun", ["a building"], pronunciations=["ˈθɪətə"])
        jewelry_n, jewelry_v = oewn("jewelry-n", "jewelry", "noun", ["adornments"]), oewn("jewelry-v", "jewelry", "verb", ["adorn"])
        thousand = oewn("thousand-n", "thousand", "noun", ["the number"])
        fill_pronunciations([thousand], {"thousand": ["/ˈθaʊzənd/"]})
        britfone = {"organised": ["/ˈɔːɡəˌnaɪzd/"], "theatre": ["/ˈθɪətə/"], "jewelry": ["/ˈdʒuːəlɹi/", "/ˈdʒuːlɹi/"],
                    "thousand": ["/ˈθaʊzənd/"]}
        self.assertEqual(add_britfone([organised, theatre, jewelry_n, jewelry_v, thousand], britfone), 2)
        self.assertEqual(organised["pronunciations"][0]["label"], "UK (Britfone)")
        self.assertEqual(len(theatre["pronunciations"]), 1)
        # Two entries and two variants: which goes with which is unknown.
        self.assertEqual(jewelry_n["pronunciations"], [])
        self.assertEqual([p["label"] for p in thousand["pronunciations"]], ["US (CMUdict)", "UK (Britfone)"])

    def test_a_sense_repeated_by_two_etymologies_is_kept_once(self):
        second = {**IT_PRONOUN, "etymology_number": 2}
        entries, _ = self.merge([], [IT_PRONOUN, second])
        self.assertEqual(len(entries[0]["senses"]), 1)

    def test_proper_nouns_that_only_name_a_kind_of_name_are_left_out(self):
        smith = {"word": "Smith", "pos": "name", "lang_code": "en", "senses": [{"glosses": ["An occupational surname."]}]}
        london = {"word": "London", "pos": "name", "lang_code": "en",
                  "senses": [{"glosses": ["The capital city of the United Kingdom."]}]}
        entries, stats = self.merge([], [smith, london])
        self.assertEqual([entry["canonicalForm"]["text"]["value"] for entry in entries], ["London"])
        self.assertEqual(stats["generic_names_left_out"], 1)

    def test_alt_of_entries_become_variant_forms_and_initialisms_get_no_cmudict(self):
        develope = {"word": "develope", "pos": "verb", "lang_code": "en", "senses": [
            {"glosses": ["Archaic spelling of develop."], "tags": ["alt-of", "archaic"], "alt_of": [{"word": "develop"}]}]}
        develop = oewn("develop-v", "develop", "verb", ["make something new"], pronunciations=["dɪˈvɛləp"])
        entries, _ = self.merge([develop], [develope])
        self.assertEqual(len(entries), 1)
        self.assertEqual([(f["text"]["value"], f["kind"], f["grammaticalFeatures"]) for f in entries[0]["forms"]],
                         [("develope", "variant", [{"name": "tag", "value": "archaic"}])])
        initialism = oewn("IT-n", "IT", "noun", ["information technology"])
        fill_pronunciations([initialism], {"it": ["/ɪt/"]})
        self.assertEqual(initialism["pronunciations"], [])


if __name__ == "__main__":
    unittest.main()
