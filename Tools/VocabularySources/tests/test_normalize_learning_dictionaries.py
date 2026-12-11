import gzip
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
from normalize_learning_dictionaries import jmdict_entries, wordnet_entries


class LearningDictionaryTests(unittest.TestCase):
    def convert(self, xml, parse):
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / "dictionary.xml.gz"
            with gzip.open(source, "wt", encoding="utf-8") as output:
                output.write(xml)
            return list(parse(source))

    def test_wordnet_links_each_example_to_its_english_sense_and_form(self):
        entry, = self.convert("""
            <LexicalResource><Lexicon><LexicalEntry id="run-v">
              <Lemma writtenForm="run" partOfSpeech="v"/><Form writtenForm="ran"/>
              <Sense id="run-1" synset="speed"/>
            </LexicalEntry><Synset id="speed">
              <Definition>Travel on foot at speed.</Definition>
              <Example>🏃 She ran home.</Example><Example>He sprinted away.</Example>
              <Example>They ran and ran again.</Example>
            </Synset></Lexicon></LexicalResource>
        """, wordnet_entries)
        sense, = entry["senses"]
        example, = sense["examples"]
        self.assertEqual(sense["definitions"][0]["text"]["language"], "en")
        self.assertEqual(example["target"], {"exactText": "ran", "scalarRange": {"location": 6, "length": 3}})
        self.assertEqual(example["provenance"]["recordID"], "speed")

    def test_jmdict_retains_reading_restrictions_and_japanese_example_attribution(self):
        entries = self.convert("""
            <JMdict><entry><ent_seq>1</ent_seq>
              <k_ele><keb>開く</keb></k_ele>
              <r_ele><reb>あく</reb></r_ele><r_ele><reb>ひらく</reb></r_ele>
              <sense><stagr>あく</stagr><gloss>to open</gloss>
                <example><ex_srce exsrc_type="tat">123</ex_srce><ex_text>開いた</ex_text>
                  <ex_sent xml:lang="jpn">ドアが開いた。</ex_sent>
                  <ex_sent xml:lang="eng">The door opened.</ex_sent>
                </example>
              </sense>
              <sense><stagr>ひらく</stagr><gloss>to hold</gloss><gloss xml:lang="fre">tenir</gloss></sense>
            </entry></JMdict>
        """, lambda path: jmdict_entries(path, {"123": "test-author"}, {"123"}))
        opening = next(entry for entry in entries if entry["canonicalForm"]["text"]["value"] == "あく")
        sense, = opening["senses"]
        example, = sense["examples"]
        self.assertEqual(sense["definitions"][0]["text"], {"value": "to open", "language": "en"})
        self.assertEqual(example["text"]["language"], "ja")
        self.assertEqual(example["target"]["exactText"], "開いた")
        self.assertEqual(example["provenance"]["attribution"], "test-author")
        self.assertEqual(example["provenance"]["license"], "CC0 1.0")
        self.assertIn("開いた", [form["text"]["value"] for form in opening["forms"]])

    def test_jmdict_priority_tags_become_the_entry_frequency(self):
        entries = self.convert("""
            <JMdict><entry><ent_seq>2</ent_seq>
              <k_ele><keb>立つ</keb><ke_pri>ichi1</ke_pri><ke_pri>news1</ke_pri><ke_pri>nf21</ke_pri></k_ele>
              <r_ele><reb>たつ</reb><re_pri>ichi1</re_pri><re_pri>news1</re_pri><re_pri>nf21</re_pri></r_ele>
              <sense><gloss>to stand</gloss></sense>
            </entry><entry><ent_seq>3</ent_seq>
              <k_ele><keb>経つ</keb><ke_pri>ichi1</ke_pri><ke_pri>news2</ke_pri><ke_pri>nf41</ke_pri></k_ele>
              <r_ele><reb>たつ</reb></r_ele>
              <sense><gloss>to pass</gloss></sense>
            </entry><entry><ent_seq>4</ent_seq>
              <k_ele><keb>絶つ</keb></k_ele><r_ele><reb>たつ</reb></r_ele>
              <sense><gloss>to sever</gloss></sense>
            </entry></JMdict>
        """, lambda path: jmdict_entries(path, {}, set()))
        frequency = {entry["canonicalForm"]["text"]["value"]: entry.get("frequency") for entry in entries}
        self.assertEqual(frequency, {"立つ": 8 + 8 + 28, "経つ": 8 + 4 + 8, "絶つ": None})
