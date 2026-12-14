import gzip
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
from normalize_learning_dictionaries import (ENGLISH_DATA, WORDNET_PACK_LICENSE, accent_notation, bccwj_frequencies,
                                             english_data, jmdict_entries, parse_accents, reading_pronunciations,
                                             wordnet_entries)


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

    WORDNET_HOMOGRAPHS = """
        <LexicalResource><Lexicon>
          <LexicalEntry id="come-n"><Lemma writtenForm="come" partOfSpeech="n"/><Sense id="come-n-1" synset="semen"/></LexicalEntry>
          <LexicalEntry id="come-v"><Lemma writtenForm="come" partOfSpeech="v"/><Form writtenForm="came"/>
            <Sense id="come-v-1" synset="arrive"/></LexicalEntry>
          <LexicalEntry id="Come-n"><Lemma writtenForm="COME" partOfSpeech="n"/><Sense id="COME-1" synset="acronym"/></LexicalEntry>
          <LexicalEntry id="a-n"><Lemma writtenForm="a" partOfSpeech="n"/>
            <Sense id="a-n-1" synset="letter-a"/><Sense id="a-n-2" synset="vitamin"/></LexicalEntry>
          <LexicalEntry id="musick-target"><Lemma writtenForm="music" partOfSpeech="n"/><Sense id="music-1" synset="sound"/></LexicalEntry>
          <LexicalEntry id="show-v"><Lemma writtenForm="show" partOfSpeech="v"/><Form writtenForm="shown"/>
            <Sense id="show-1" synset="display"/></LexicalEntry>
          <Synset id="semen"><Definition>the thick white fluid containing spermatozoa</Definition></Synset>
          <Synset id="arrive"><Definition>move toward, travel toward something or somebody</Definition></Synset>
          <Synset id="acronym"><Definition>a made-up acronym</Definition></Synset>
          <Synset id="letter-a"><Definition>the 1st letter of the Roman alphabet</Definition></Synset>
          <Synset id="vitamin"><Definition>any of several fat-soluble vitamins</Definition></Synset>
          <Synset id="sound"><Definition>an artistic form of auditory communication</Definition></Synset>
          <Synset id="display"><Definition>make visible or noticeable</Definition></Synset>
        </Lexicon></LexicalResource>
    """
    SAMPLE_DATA = {
        "usage": {"oanc": {"come": {"n": 36, "v": 4067}, "music": {"n": 900}},
                  "semcor": {"come": {"v": 814}, "a": {"n": 13}}},
        "variants": {"sourceURL": "https://en.wiktionary.org/wiki/{variant}",
                     "variants": {"musick": ["music", "obsolete"], "shewn": ["shown", "archaic"],
                                  "comen": ["COME", "obsolete"]}},
    }

    def test_wordnet_usage_counts_are_traits_of_lowercase_entries(self):
        entries = self.convert(self.WORDNET_HOMOGRAPHS, lambda path: wordnet_entries(path, self.SAMPLE_DATA))
        traits = {entry["id"]: entry["canonicalForm"]["grammaticalFeatures"] for entry in entries}
        self.assertEqual(traits["come-v"], [{"name": "partOfSpeech", "value": "verb"},
                                            {"name": "neoanki.usageCount", "value": "4067"},
                                            {"name": "neoanki.senseTagCount", "value": "814"}])
        self.assertEqual(traits["come-n"][1:], [{"name": "neoanki.usageCount", "value": "36"}])
        # The acronym is capitalized, so the counts of "come" are not its own; SemCor alone counts too.
        self.assertEqual(traits["Come-n"], [{"name": "partOfSpeech", "value": "noun"}])
        self.assertEqual(traits["a-n"][1:], [{"name": "neoanki.senseTagCount", "value": "13"}])
        # Without the data, entries are as before apart from letter labels.
        plain = self.convert(self.WORDNET_HOMOGRAPHS, wordnet_entries)
        self.assertTrue(all(len(entry["canonicalForm"]["grammaticalFeatures"]) == 1 for entry in plain))
        self.assertTrue(all("frequency" not in entry and "_partOfSpeech" not in entry for entry in plain))

    def test_wordnet_frequency_is_one_per_word_on_its_most_used_entry(self):
        entries = self.convert(self.WORDNET_HOMOGRAPHS, lambda path: wordnet_entries(path, self.SAMPLE_DATA))
        frequencies = {entry["id"]: entry.get("frequency") for entry in entries}
        # come counts 36 as a noun and 4,067 as a verb: the verb carries the word's 4,103.
        self.assertEqual(frequencies["come-v"], 4103.0)
        self.assertIsNone(frequencies["come-n"])
        # The capitalized acronym never takes the lowercase word's count; SemCor alone gives none.
        self.assertIsNone(frequencies["Come-n"])
        self.assertIsNone(frequencies["a-n"])
        self.assertEqual(frequencies["musick-target"], 900.0)
        self.assertTrue(all("_partOfSpeech" not in entry for entry in entries))

    def test_wordnet_labels_letter_senses(self):
        for data in (None, self.SAMPLE_DATA):
            entries = self.convert(self.WORDNET_HOMOGRAPHS, lambda path: wordnet_entries(path, data))
            letter = next(entry for entry in entries if entry["id"] == "a-n")
            self.assertEqual([sense["labels"] for sense in letter["senses"]], [["letter"], []])
            self.assertTrue(all(sense["labels"] == [] for entry in entries if entry["id"] != "a-n" for sense in entry["senses"]))

    def test_wordnet_archaic_spellings_are_variant_forms_with_wiktionary_provenance(self):
        entries = {entry["id"]: entry for entry in self.convert(
            self.WORDNET_HOMOGRAPHS, lambda path: wordnet_entries(path, self.SAMPLE_DATA))}
        musick, = [value for value in entries["musick-target"]["forms"]]
        self.assertEqual(musick["text"], {"value": "musick", "language": "en"})
        self.assertEqual(musick["kind"], "variant")
        self.assertEqual(musick["provenance"]["sourceID"], "kaikki-wiktionary")
        self.assertEqual(musick["provenance"]["license"], "CC BY-SA 4.0 and GFDL")
        self.assertEqual(musick["provenance"]["sourceURL"], "https://en.wiktionary.org/wiki/musick")
        # A variant of an inflected form goes on the entry that lists the form.
        self.assertEqual([(value["text"]["value"], value["kind"]) for value in entries["show-v"]["forms"]],
                         [("shown", "inflected"), ("shewn", "variant")])
        # Capitalized headwords get none; the entry's own provenance stays OEWN's.
        self.assertEqual(entries["Come-n"]["forms"], [])
        self.assertEqual(entries["musick-target"]["provenance"]["license"], "CC BY 4.0")

    def test_committed_english_data_ranks_the_verb_come_and_maps_develope(self):
        data = english_data(ENGLISH_DATA)
        self.assertGreater(data["usage"]["oanc"]["come"]["v"], data["usage"]["oanc"]["come"]["n"])
        self.assertEqual(data["variants"]["variants"]["develope"][0], "develop")
        for source in ("Open English WordNet", "OANC", "SemCor", "Wiktionary", "CC BY-SA 4.0"):
            self.assertIn(source, WORDNET_PACK_LICENSE)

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

    def test_bccwj_counts_follow_the_reading_merged_lemmas_and_noun_uses(self):
        with tempfile.TemporaryDirectory() as directory:
            corpus = pathlib.Path(directory) / "suw.tsv"
            corpus.write_text("rank\tlForm\tlemma\tpos\tsubLemma\twType\tfrequency\n" + "".join(
                f"{index}\t{reading}\t{lemma}\t{pos}\t\t和\t{count}\n" for index, (reading, lemma, pos, count) in enumerate([
                    ("ナミダ", "涙", "名詞-普通名詞-サ変可能", 6050), ("カエル", "返る", "動詞-一般", 24094),
                    ("セイ", "性", "接尾辞-名詞的-一般", 75759), ("セイ", "性", "名詞-普通名詞-一般", 3660),
                    ("セイ", "所為", "名詞-普通名詞-一般", 8380), ("カエル", "変える", "動詞-一般", 15971),
                    ("キル", "切る", "動詞-一般", 23697),
                ], start=1)), encoding="utf-8")
            counts = bccwj_frequencies(corpus)
            entries = self.convert("""
                <!DOCTYPE JMdict [<!ENTITY v5r "Godan verb with 'ru' ending"><!ENTITY n "noun (common) (futsuumeishi)">
                <!ENTITY v1 "Ichidan verb">
                <!ENTITY suf "suffix">]>
                <JMdict><entry><ent_seq>1</ent_seq>
                  <k_ele><keb>涙</keb></k_ele><r_ele><reb>なみだ</reb></r_ele><r_ele><reb>なんだ</reb></r_ele>
                  <sense><pos>&n;</pos><gloss>tears</gloss></sense>
                </entry><entry><ent_seq>2</ent_seq>
                  <k_ele><keb>返る</keb><ke_pri>ichi1</ke_pri><ke_pri>news2</ke_pri><ke_pri>nf42</ke_pri></k_ele>
                  <r_ele><reb>かえる</reb></r_ele><sense><pos>&v5r;</pos><gloss>to return</gloss></sense>
                </entry><entry><ent_seq>3</ent_seq>
                  <k_ele><keb>帰る</keb><ke_pri>ichi1</ke_pri><ke_pri>news2</ke_pri><ke_pri>nf37</ke_pri></k_ele>
                  <r_ele><reb>かえる</reb></r_ele><sense><pos>&v5r;</pos><gloss>to go home</gloss></sense>
                </entry><entry><ent_seq>4</ent_seq>
                  <k_ele><keb>性</keb></k_ele><r_ele><reb>せい</reb></r_ele>
                  <sense><pos>&n;</pos><pos>&suf;</pos><gloss>nature</gloss></sense>
                </entry><entry><ent_seq>5</ent_seq>
                  <k_ele><keb>所為</keb></k_ele><r_ele><reb>せい</reb></r_ele>
                  <sense><pos>&n;</pos><gloss>cause</gloss></sense>
                </entry><entry><ent_seq>6</ent_seq>
                  <k_ele><keb>変える</keb><ke_pri>ichi1</ke_pri></k_ele>
                  <r_ele><reb>かえる</reb></r_ele><sense><pos>&v1;</pos><gloss>to change</gloss></sense>
                </entry><entry><ent_seq>7</ent_seq>
                  <k_ele><keb>替える</keb><ke_pri>ichi1</ke_pri><ke_pri>news1</ke_pri></k_ele>
                  <r_ele><reb>かえる</reb></r_ele><sense><pos>&v1;</pos><gloss>to replace</gloss></sense>
                </entry><entry><ent_seq>8</ent_seq>
                  <k_ele><keb>切る</keb></k_ele><r_ele><reb>きる</reb></r_ele><r_ele><reb>キる</reb></r_ele>
                  <sense><pos>&v5r;</pos><gloss>to cut</gloss></sense>
                </entry></JMdict>
            """, lambda path: jmdict_entries(path, {}, set(), frequencies=counts))
        own = {(entry["canonicalForm"]["text"]["value"], form["text"]["value"]): form["grammaticalFeatures"]
               for entry in entries for form in entry["forms"]}
        frequency = {entry["canonicalForm"]["text"]["value"]: entry.get("frequency") for entry in entries}
        # 涙's uses are all read なみだ; BCCWJ's 返る also counts 帰る, which JMdict ranks above it, so
        # both take its count; 性 counts its uses as a noun, not as the suffix 〜性.
        self.assertEqual(own[("涙", "なみだ")], [{"name": "frequency", "value": "6050"}])
        self.assertEqual(own[("涙", "なんだ")], [{"name": "frequency", "value": "0"}])
        # 替える, an ichidan verb, takes the count of 変える, which conjugates like it, not of 返る;
        # 切る's katakana reading キる is the same row as きる and counts once.
        self.assertEqual(frequency, {"涙": 6050, "返る": 24094, "帰る": 24094, "性": 3660, "所為": 8380,
                                     "変える": 15971, "替える": 15971, "切る": 23697})

    def test_pitch_accents_mark_the_drop_after_its_mora(self):
        self.assertEqual(accent_notation("はし", 1), "はꜜし [1]")
        self.assertEqual(accent_notation("はし", 2), "はしꜜ [2]")
        self.assertEqual(accent_notation("はし", 0), "はし [0]")
        # A small kana joins its mora: きょう is きょ・う.
        self.assertEqual(accent_notation("きょう", 1), "きょꜜう [1]")
        self.assertIsNone(accent_notation("はし", 3))
        self.assertEqual(parse_accents("(副)1,(形動)0"), [(1, ("adverb",)), (0, ("na-adjective",))])
        self.assertEqual(parse_accents("(名)2,(代)2,0"), [(2, ("noun",)), (2, ("pronoun",)), (0, ("pronoun",))])

    def test_readings_and_pitch_accents_apply_to_the_forms_jmdict_pairs(self):
        entry = {"canonicalForm": {"text": {"value": "箸"}, "id": "canonical"},
                 "forms": [{"text": {"value": "はし"}, "kind": "reading", "id": "form-1"}],
                 "provenance": {"recordID": "1"}}
        accents = {("箸", "はし"): [(1, ())], ("はし", "はし"): [(1, ())]}
        result = [(p["scheme"], p["representations"][0]["text"]["_0"]["value"], p["formIDs"])
                  for p in reading_pronunciations(entry, {("箸", "はし")}, accents)]
        self.assertEqual(result, [("kana", "はし", ["canonical", "form-1"]),
                                  ("pitch-accent", "はꜜし [1]", ["canonical", "form-1"])])
        self.assertEqual(len(reading_pronunciations(entry, {("箸", "はし")}, None)), 1)
