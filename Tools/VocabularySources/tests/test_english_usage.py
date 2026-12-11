import gzip
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

import english_usage as usage  # noqa: E402

OANC = """lemma,pos,count,per_million,genres_present
come,VERB,4067,1,6
come,NOUN,36,1,6
come,ADJ,9,1,6
have,VERB,43207,1,6
have,ADJ,7,1,6
have,NOUN,4,1,6
the,DET,298407,1,6
it,PRON,29997,1,6
like,PREP,4735,1,6
like,VERB,625,1,6
like,ADJ,123,1,6
like,NOUN,55,1,6
there,EX,7013,1,6
there,ADV,983,1,6
so,ADV,5840,1,6
so,PREP,1190,1,6
near,PREP,724,1,6
near,ADJ,120,1,6
near,VERB,25,1,6
near,ADV,9,1,6
are,PREP,32,1,6
affords,PREP,3,1,6
affords,VERB,3,1,6
ca,MODAL,22,1,6
up,PART,4968,1,6
up,ADV,769,1,6
up,PREP,422,1,6
tie,NOUN,10,1,6
tie,VERB,10,1,6
""".splitlines(keepends=True)

CNTLIST = """come%2:38:04:: 1 1310
come%1:14:00:: 1 2
have%2:40:00:: 1 3000
tie%1:06:00:: 1 4
tie%2:35:00:: 1 9
near%5:00:00:close:01 1 7
bad line
""".splitlines()


def oewn():
    index = usage.OEWNIndex()
    defs = {"s-a": ["the 1st letter of the Roman alphabet"], "s-b": ["a metric unit of length"]}
    index.add_entry("come", "v", ["came"])
    index.add_entry("come", "n")
    index.add_entry("have", "v", ["has", "had"])
    index.add_entry("have", "n")
    index.add_entry("like", "v")
    index.add_entry("like", "n")
    index.add_entry("like", "a")
    index.add_entry("there", "r")
    index.add_entry("so", "r")
    index.add_entry("near", "s")
    index.add_entry("near", "v")
    index.add_entry("near", "r")
    index.add_entry("be", "v", ["are", "was"])
    index.add_entry("are", "n")
    index.add_entry("afford", "v")
    index.add_entry("tie", "n")
    index.add_entry("tie", "v")
    index.add_entry("up", "r")
    index.add_entry("IT", "n")
    index.add_entry("a", "n", senses=[("oewn-a__1", "s-a")], definitions=defs)
    index.add_entry("metre", "n", senses=[("oewn-metre__1", "s-b")], definitions=defs)
    return index


class LetterSenseTests(unittest.TestCase):
    def test_matches_letter_glosses(self):
        for text in ("the 1st letter of the Roman alphabet",
                     "the 4th letter of the Greek alphabet",
                     "the 22nd letter of the Hebrew alphabet",
                     "Letter of the alphabet"):
            self.assertTrue(usage.is_letter_sense(text), text)

    def test_rejects_other_glosses(self):
        for text in ("a letter to the editor", "the alphabet", "letter of the alphabets",
                     "a letterof the Roman alphabet", "letter of the Græco alphabet", "", None):
            self.assertFalse(usage.is_letter_sense(text), text)

    def test_index_lists_letter_sense_ids(self):
        self.assertEqual(oewn().letter_senses, ["oewn-a__1"])


class UsageCountTests(unittest.TestCase):
    def setUp(self):
        self.oanc = usage.read_oanc(OANC)
        self.semcor = usage.read_semcor(CNTLIST)
        self.counts = usage.usage_counts(self.oanc, self.semcor, oewn())

    def test_reads_semcor_sense_keys(self):
        self.assertEqual(self.semcor["come"], {"v": 1310, "n": 2})
        self.assertEqual(self.semcor["near"], {"a": 7})

    def test_keeps_only_pos_oewn_has(self):
        self.assertEqual(self.counts["oanc"]["come"], {"n": 36, "v": 4067})
        self.assertEqual(self.counts["oanc"]["have"], {"n": 4, "v": 43207})
        self.assertNotIn("the", self.counts["oanc"])
        self.assertNotIn("it", self.counts["oanc"])  # OEWN has only "IT"

    def test_satellite_adjectives_count_as_adjectives(self):
        self.assertEqual(self.counts["oanc"]["near"], {"a": 120, "r": 9, "v": 25})

    def test_verb_ranks_first(self):
        self.assertEqual(usage.usage_order(self.counts, "come", ["n", "v"]), ["v", "n"])

    def test_semcor_breaks_oanc_ties(self):
        self.assertEqual(self.counts["oanc"]["tie"], {"n": 10, "v": 10})
        self.assertEqual(usage.usage_order(self.counts, "tie", ["n", "v"]), ["v", "n"])

    def test_pos_letter_breaks_remaining_ties(self):
        self.assertEqual(usage.usage_order(self.counts, "unknown", ["v", "n"]), ["n", "v"])

    def test_reads_oewn_xml(self):
        xml = b"""<?xml version="1.0"?><LexicalResource><Lexicon>
        <LexicalEntry id="e1"><Lemma writtenForm="a" partOfSpeech="n"/>
          <Sense id="oewn-a__1.10.00.." synset="s1"/></LexicalEntry>
        <LexicalEntry id="e2"><Lemma writtenForm="go" partOfSpeech="v"/><Form writtenForm="went"/>
          <Sense id="oewn-go__2.38.00.." synset="s2"/></LexicalEntry>
        <Synset id="s1"><Definition>the 1st letter of the Roman alphabet</Definition></Synset>
        <Synset id="s2"><Definition>move</Definition></Synset>
        </Lexicon></LexicalResource>"""
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "oewn.xml.gz"
            path.write_bytes(gzip.compress(xml))
            index = usage.OEWNIndex.from_xml(path)
        self.assertEqual(index.letter_senses, ["oewn-a__1.10.00.."])
        self.assertEqual(dict(index.lemma_pos), {"a": {"n"}, "go": {"v"}})
        self.assertEqual(index.inflections, {"went"})
        self.assertEqual(index.spellings, {"a", "go", "went"})


class FunctionWordTests(unittest.TestCase):
    def setUp(self):
        self.words = usage.function_words(usage.read_oanc(OANC), oewn())

    def test_closed_class_words_without_oewn_coverage(self):
        self.assertEqual(self.words["the"], {"class": "determiner", "count": 298407,
                                             "closedShare": 1.0, "oewnCoverage": 0.0})
        self.assertEqual(self.words["it"]["class"], "pronoun")
        self.assertEqual(self.words["it"]["oewnCoverage"], 0.0)

    def test_partial_coverage_below_threshold(self):
        self.assertEqual(self.words["like"]["class"], "preposition")
        self.assertEqual(self.words["like"]["oewnCoverage"], 0.145)
        self.assertEqual(self.words["there"]["class"], "pronoun")  # existential there
        self.assertEqual(self.words["up"]["class"], "particle")

    def test_coverage_at_or_above_threshold_is_excluded(self):
        # near: PREP 724 of 878 (82%), OEWN covers ADJ+VERB+ADV = 154/878 = 17.5% -> kept.
        self.assertIn("near", self.words)
        oanc = usage.read_oanc(OANC + ["near,NOUN,100,1,6\n"])
        index = oewn()
        index.add_entry("near", "n")
        # Now 254/978 = 26% is covered.
        self.assertNotIn("near", usage.function_words(oanc, index))
        oanc = usage.read_oanc(["lemma,pos,count\n", "x,PREP,80,\n", "x,NOUN,20,\n"])
        index = usage.OEWNIndex()
        index.add_entry("x", "n")
        self.assertNotIn("x", usage.function_words(oanc, index))  # exactly 20%
        oanc = usage.read_oanc(["lemma,pos,count\n", "x,PREP,81,\n", "x,NOUN,19,\n"])
        self.assertEqual(usage.function_words(oanc, index)["x"]["oewnCoverage"], 0.19)

    def test_closed_share_below_half_is_excluded(self):
        self.assertNotIn("so", self.words)  # ADV 5840 dominates PREP 1190
        oanc = usage.read_oanc(["lemma,pos,count\n", "x,PREP,50,\n", "x,ADV,50,\n"])
        self.assertIn("x", usage.function_words(oanc, usage.OEWNIndex()))  # exactly 50%
        oanc = usage.read_oanc(["lemma,pos,count\n", "x,PREP,49,\n", "x,ADV,51,\n"])
        self.assertNotIn("x", usage.function_words(oanc, usage.OEWNIndex()))

    def test_open_class_words_are_excluded(self):
        self.assertNotIn("come", self.words)
        self.assertNotIn("have", self.words)

    def test_lemma_noise_is_excluded(self):
        self.assertNotIn("are", self.words)  # OEWN form of "be"
        self.assertNotIn("affords", self.words)  # regular form of the verb "afford"
        self.assertNotIn("ca", self.words)  # clitic fragment of "can't"

    def test_dominant_class_tie_breaks_by_tag(self):
        oanc = usage.read_oanc(["lemma,pos,count\n", "x,PRON,5,\n", "x,DET,5,\n"])
        self.assertEqual(usage.function_words(oanc, usage.OEWNIndex())["x"]["class"], "determiner")

    def test_modal_and_auxiliary_labels(self):
        oanc = usage.read_oanc(["lemma,pos,count\n", "may,MODAL,9,\n", "be,MODAL,9,\n"])
        words = usage.function_words(oanc, usage.OEWNIndex())
        self.assertEqual(words["may"]["class"], "modal verb")
        self.assertEqual(words["be"]["class"], "auxiliary")

    def test_order_is_by_count_then_word(self):
        oanc = usage.read_oanc(["lemma,pos,count\n", "b,DET,5,\n", "a,DET,5,\n", "c,DET,9,\n"])
        self.assertEqual(list(usage.function_words(oanc, usage.OEWNIndex())), ["c", "a", "b"])


if __name__ == "__main__":
    unittest.main()
