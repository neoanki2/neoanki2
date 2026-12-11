import gzip
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
from normalize_learning_dictionaries import bccwj_frequencies, jmdict_entries, wordnet_entries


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

    def test_bccwj_counts_become_the_entry_frequency_by_spelling_reading_and_part_of_speech(self):
        with tempfile.TemporaryDirectory() as directory:
            corpus = pathlib.Path(directory) / "suw.tsv"
            corpus.write_text("rank\tlForm\tlemma\tpos\tsubLemma\twType\tfrequency\n" + "".join(
                f"{index}\t{reading}\t{lemma}\t{pos}\t\t和\t{count}\n" for index, (reading, lemma, pos, count) in enumerate([
                    ("ツク", "付く", "動詞-非自立可能", 44047), ("ツク", "つく", "動詞-一般", 114674),
                    ("ツク", "吐く", "動詞-一般", 1471), ("ソウ", "そう", "副詞", 131102),
                    ("ソウ", "そう", "形状詞-助動詞語幹", 38826), ("ソウ", "層", "名詞-普通名詞-一般", 7110),
                    ("ヨイ", "良い", "形容詞-非自立可能", 198994),
                ], start=1)), encoding="utf-8")
            counts = bccwj_frequencies(corpus)
            entries = self.convert("""
                <!DOCTYPE JMdict [<!ENTITY v5k "Godan verb with 'ku' ending"><!ENTITY adv "adverb (fukushi)">
                <!ENTITY uk "word usually written using kana alone"><!ENTITY n "noun (common) (futsuumeishi)">
                <!ENTITY adj-ix "adjective (keiyoushi) - yoi/ii class">]>
                <JMdict><entry><ent_seq>1</ent_seq>
                  <k_ele><keb>付く</keb></k_ele><r_ele><reb>つく</reb></r_ele>
                  <sense><pos>&v5k;</pos><gloss>to be attached</gloss></sense>
                </entry><entry><ent_seq>2</ent_seq>
                  <k_ele><keb>点く</keb></k_ele><r_ele><reb>つく</reb></r_ele>
                  <sense><pos>&v5k;</pos><misc>&uk;</misc><gloss>to be lit</gloss></sense>
                </entry><entry><ent_seq>3</ent_seq>
                  <k_ele><keb>然う</keb></k_ele><r_ele><reb>そう</reb></r_ele>
                  <sense><pos>&adv;</pos><misc>&uk;</misc><gloss>so</gloss></sense>
                </entry><entry><ent_seq>4</ent_seq>
                  <k_ele><keb>層</keb></k_ele><r_ele><reb>そう</reb></r_ele>
                  <sense><pos>&n;</pos><gloss>layer</gloss></sense>
                </entry><entry><ent_seq>5</ent_seq>
                  <k_ele><keb>良い</keb><ke_pri>ichi1</ke_pri></k_ele><r_ele><reb>よい</reb><re_pri>ichi1</re_pri></r_ele>
                  <sense><pos>&adj-ix;</pos><gloss>good</gloss></sense>
                </entry><entry><ent_seq>6</ent_seq>
                  <r_ele><reb>いい</reb><re_pri>ichi1</re_pri></r_ele>
                  <sense><pos>&adj-ix;</pos><gloss>good</gloss></sense>
                </entry></JMdict>
            """, lambda path: jmdict_entries(path, {}, set(), frequencies=counts))
        frequency = {entry["canonicalForm"]["text"]["value"]: entry.get("frequency") for entry in entries}
        # 点く is usually kana, but BCCWJ's kana verb つく is any of several verbs; 然う takes the
        # kana adverb そう but not the auxiliary stem; いい, which BCCWJ files under 良い, takes the
        # count of the entries with its priority score.
        self.assertEqual(frequency, {"付く": 44047, "点く": None, "然う": 131102, "層": 7110,
                                     "良い": 198994, "いい": 198994})
