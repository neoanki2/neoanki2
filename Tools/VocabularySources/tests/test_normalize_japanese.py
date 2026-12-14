import bz2
import gzip
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
import normalize_japanese_sources as japanese  # noqa: E402
from normalize_learning_dictionaries import (add_tanaka_examples, jmdict_entries, reading_pronunciations,  # noqa: E402
                                             tanaka_entry)


def link(sentence, translations, sense=None, spelling="w", reading=None, source="index", good=False, evidence=False):
    example = {"text": {"value": sentence, "language": "ja"},
               "translations": [{"value": text, "language": "en"} for text in translations]}
    return {"sense": sense, "good": good, "example": example, "spelling": spelling, "reading": reading,
            "source": source, "evidence": evidence}


def senses(record, count):
    return [{"id": f"{record}:{index}", "examples": []} for index in range(1, count + 1)]


class PartOfSpeechTests(unittest.TestCase):
    def test_first_class_label_wins_and_notes_only_name_a_class_alone(self):
        self.assertEqual(japanese.part_of_speech(["noun (common) (futsuumeishi)",
                                                  "noun or participle which takes the aux. verb suru"]), "noun")
        self.assertEqual(japanese.part_of_speech(["noun or participle which takes the aux. verb suru",
                                                  "transitive verb"]), "noun")
        self.assertEqual(japanese.part_of_speech(["Ichidan verb", "transitive verb"]), "verb")
        self.assertEqual(japanese.part_of_speech(["adjectival nouns or quasi-adjectives (keiyodoshi)"]), "na-adjective")
        self.assertEqual(japanese.part_of_speech(["adjective (keiyoushi) - yoi/ii class"]), "adjective")
        self.assertEqual(japanese.part_of_speech(["adverb taking the 'to' particle"]), "adverb")
        self.assertEqual(japanese.part_of_speech(["adverbial noun (fukushitekimeishi)"]), "noun")
        self.assertEqual(japanese.part_of_speech(["auxiliary verb"]), "auxiliary verb")
        self.assertEqual(japanese.part_of_speech(["expressions (phrases, clauses, etc.)"]), "phrase")
        self.assertEqual(japanese.part_of_speech(["noun, used as a suffix"]), "suffix")
        self.assertIsNone(japanese.part_of_speech(["unclassified"]))


class GlossEvidenceTests(unittest.TestCase):
    def test_a_gloss_matches_its_regular_forms_as_whole_words(self):
        glosses = [["to eat"], ["story", "tale"], ["forest"]]
        self.assertEqual(japanese.gloss_evidence(glosses, ["He is eating."]), [1])
        self.assertEqual(japanese.gloss_evidence(glosses, ["Two STORIES."]), [2])
        self.assertEqual(japanese.gloss_evidence(glosses, ["Two forests."]), [3])
        self.assertEqual(japanese.gloss_evidence(glosses, ["Deforestation."]), [])
        self.assertEqual(japanese.gloss_evidence(glosses, ["We ate a story."]), [2])
        # Generic and very short glosses are not evidence.
        self.assertIsNone(japanese.gloss_pattern("to go"))
        self.assertIsNone(japanese.gloss_pattern("he"))

    def test_translations_are_unique_ignoring_punctuation(self):
        self.assertEqual(japanese.unique_texts(["Hi, Tom.", "hi tom", "Bye."]), ["Hi, Tom.", "Bye."])


class ExactLinkTests(unittest.TestCase):
    def linker(self):
        spellings = {"政府", "府", "支払", "支払う", "高木", "シャツ", "Ｔシャツ", "帰る", "約束"}
        return japanese.ExactLinker(spellings, [("支払", "う"), ("帰", "る")])

    def found(self, sentence, classes):
        return [(spelling, kind) for spelling, _, kind in self.linker().find(sentence, classes)]

    def test_whole_words_only(self):
        classes = {"府": "kanji", "政府": "kanji", "支払": "kanji", "高木": "kanji", "シャツ": "katakana",
                   "帰る": "inflecting", "約束": "kanji"}
        # 府 inside 政府 is not the word 府.
        self.assertEqual(self.found("政府は約束した。", classes), [("政府", "kanji"), ("約束", "kanji")])
        # 支払 before った is 支払う's stem.
        self.assertEqual(self.found("もう支払った。", classes), [])
        self.assertEqual(self.found("支払を済ませた。", classes), [("支払", "kanji")])
        # A katakana word next to Latin letters or kanji is part of a longer word.
        self.assertEqual(self.found("Tシャツを着た。", classes), [])
        self.assertEqual(self.found("白シャツだ。", classes), [])
        self.assertEqual(self.found("このシャツは高い。", classes), [("シャツ", "katakana")])
        # A dictionary form before a particle, not inside a longer conjugation.
        self.assertEqual(self.found("家に帰るまで。", classes), [("帰る", "inflecting")])
        self.assertEqual(self.found("家に帰るる。", classes), [])
        # Twice in one sentence: no single target.
        self.assertEqual(self.found("約束は約束だ。", classes), [])
        self.assertTrue(japanese.ExactLinker.before_honorific("高木さんだ。", 0, "高木"))

    def test_word_classes(self):
        self.assertEqual(japanese.ExactLinker.word_class("政府", False), "kanji")
        self.assertIsNone(japanese.ExactLinker.word_class("府", False))
        self.assertEqual(japanese.ExactLinker.word_class("シャツ", False), "katakana")
        self.assertIsNone(japanese.ExactLinker.word_class("ペン", False))
        self.assertEqual(japanese.ExactLinker.word_class("帰る", True), "inflecting")
        self.assertIsNone(japanese.ExactLinker.word_class("思い", False))


class SourceFileTests(unittest.TestCase):
    def test_unidic_accents_are_dictionary_forms_without_proper_nouns(self):
        def row(surface, pos, pos2, cform, orth_base, kana_base, accent):
            values = ["*"] * 33
            values[0], values[4], values[5], values[9] = surface, pos, pos2, cform
            values[14], values[25], values[28] = orth_base, kana_base, accent
            return ",".join(values)

        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "lex_3_1.csv"
            path.write_text("\n".join([
                row("箸", "名詞", "普通名詞", "*", "箸", "ハシ", "1"),
                row("橋", "名詞", "普通名詞", "*", "橋", "ハシ", "2"),
                row("橋", "名詞", "固有名詞", "*", "橋", "ハシ", "1"),
                row("食べる", "動詞", "一般", "終止形-一般", "食べる", "タベル", "2"),
                row("食べ", "動詞", "一般", "連用形-一般", "食べる", "タベル", "1"),
                row("今日", "名詞", "普通名詞", "*", "今日", "キョウ", '"1,0"'),
            ]) + "\n", encoding="utf-8")
            accents = japanese.unidic_accents(path)
            self.assertEqual(accents[("箸", "はし")], [(1, "名詞")])
            self.assertEqual(accents[("橋", "はし")], [(2, "名詞")])
            self.assertEqual(accents[("食べる", "たべる")], [(2, "動詞")])
            self.assertEqual(accents[("今日", "きょう")], [(1, "名詞"), (0, "名詞")])
            self.assertEqual(set(japanese.unidic_accents(path, {"箸"})), {("箸", "はし")})

    def test_long_units_and_english_links(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = pathlib.Path(directory)
            luw = directory / "luw.tsv"
            luw.write_text("rank\tlForm\tlemma\tpos\tsubLemma\twType\tfrequency\n"
                           "1\tオキャクサン\tお客さん\t名詞-普通名詞-一般\t\t混\t2047\n"
                           "2\tグタイテキ\t具体的\t形状詞-一般\t\t漢\t9000\n", encoding="utf-8")
            self.assertEqual(japanese.long_unit_frequencies(luw, {"お客さん"}),
                             {("お客さん", "おきゃくさん"): {"名詞": 2047}})
            links, english = directory / "links.tsv.bz2", directory / "eng.tsv.bz2"
            with bz2.open(links, "wt", encoding="utf-8") as output:
                output.write("10\t21\n10\t20\n11\t22\n")
            with bz2.open(english, "wt", encoding="utf-8") as output:
                output.write("20\teng\tA forest.\tann\t\\N\t\\N\n21\teng\ta forest\tbob\t\\N\t\\N\n"
                             "22\teng\tWoods.\tcy\t\\N\t\\N\n")
            self.assertEqual(japanese.english_translations(links, english, {"10"}), {"10": ["A forest."]})


class TanakaLinkTests(unittest.TestCase):
    def test_hiragana_word_names_its_kana_only_entry(self):
        index = {"by_spelling": {"に": {"1", "2", "3"}, "二": {"2"}}, "by_pair": {("二", "に"): {"2"}},
                 "kana_only": {"に": {"1"}}}
        word = dict(head="に", reading=None, seq=None, sense=None, surface=None, good=None)
        self.assertEqual(tanaka_entry(word, index), "1")
        self.assertEqual(tanaka_entry({**word, "head": "ニ"}, {**index, "by_spelling": {"ニ": {"1", "2"}}}), None)
        self.assertEqual(tanaka_entry({**word, "head": "二", "reading": "に"}, index), "2")

    def test_senses_follow_the_index_number_unless_the_english_names_another(self):
        glosses = [["to return"], ["to go home"], ["to change"]]
        entry = senses("9", 3)
        add_tanaka_examples("9", entry, [
            link("A", ["He went home."], sense=2),            # number and evidence agree
            link("B", ["They will change it."], sense=1),     # evidence names sense 3: dropped
            link("C", ["Nothing here."], sense=1),            # no evidence: the number stands
            link("D", ["He will return it."]),                # unnumbered, the English names sense 1
            link("E", ["Go home."]),                          # unnumbered, the English names sense 2
            link("A", ["He went home."], sense=1),            # the entry already has this sentence
        ], lambda spelling, reading: None, glosses)
        self.assertEqual([[example["text"]["value"] for example in sense["examples"]] for sense in entry],
                         [["C", "D"], ["A"], []])

    def test_a_spelling_of_one_sense_takes_it_and_exact_links_need_evidence_when_asked(self):
        glosses = [["forest"], ["grove"]]
        entry = senses("7", 2)
        allowed = {"森": {"7:1"}, "杜": {"7:2"}}
        add_tanaka_examples("7", entry, [
            link("A", ["No match."], spelling="森"),
            link("B", ["A grove."], spelling="杜", source="exact", evidence=True),
            link("C", ["Nothing."], spelling="杜", source="exact", evidence=True),
            link("D", ["Nothing."], spelling="杜", source="exact"),
            link("E", ["A forest."], spelling="森", sense=2),  # JMdict does not allow sense 2 for 森
        ], lambda spelling, reading: allowed.get(spelling), glosses)
        self.assertEqual([[example["text"]["value"] for example in sense["examples"]] for sense in entry],
                         [["A"], ["B", "D"]])


class WiktionaryTests(unittest.TestCase):
    def test_examples_link_by_spelling_and_reading_and_show_the_word(self):
        import json
        records = [
            {"word": "帰る", "pos": "verb", "forms": [{"form": "帰る", "ruby": [["帰", "かえ"]], "tags": ["canonical"]}],
             "senses": [
                 {"id": "s1", "glosses": ["to go home, to return"], "examples": [
                     {"text": "今帰るぞ！", "english": "I'm coming home!", "bold_text_offsets": [[1, 3]]},
                     {"text": "Kaeru.", "english": "Romanized."},
                     {"text": "家へ帰った。", "english": "(please add an English translation of this example)"},
                     {"text": "古き帰る", "english": "Old.", "ref": "1603, Nippo Jisho"},
                     {"text": "別の文。", "english": "Another sentence."}]},
                 {"id": "s2", "glosses": ["to leave"]}]},
            {"word": "ペン", "pos": "noun", "forms": [{"form": "ペン", "tags": ["canonical"]}],
             "senses": [{"id": "p1", "glosses": ["pen"], "examples": [{"text": "ペンで書く", "english": "write with a pen"}]}]},
            {"word": "森", "pos": "name", "senses": [{"glosses": ["a surname"], "examples": [{"text": "森さん", "english": "Mr Mori"}]}]},
        ]
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "ja.jsonl.gz"
            with gzip.open(path, "wt", encoding="utf-8") as output:
                output.write("".join(json.dumps(record, ensure_ascii=False) + "\n" for record in records))
            links = japanese.wiktionary_examples(path, {("帰る", "かえる"): {"1"}, ("ペン", "ペン"): {"2"},
                                                        ("森", "もり"): {"3"}})
        self.assertEqual(sorted(links), ["1", "2"])
        帰る, = links["1"]
        self.assertEqual(帰る["example"]["target"], {"exactText": "帰る", "scalarRange": {"location": 1, "length": 2}})
        self.assertEqual((帰る["reading"], 帰る["definition"], 帰る["one sense"]), ("かえる", ["to go home, to return"], False))
        self.assertEqual(links["2"][0]["example"]["target"]["exactText"], "ペン")

    def test_a_wiktionary_example_takes_the_sense_its_definition_names(self):
        glosses = [["to return"], ["to go home"], ["to leave"]]
        entry = senses("5", 3)
        wiktionary = dict(source="wiktionary", spelling="帰る", reading="かえる")
        add_tanaka_examples("5", entry, [
            {**link("A", ["I'm home."]), **wiktionary, "definition": ["to go home"], "one sense": False},
            {**link("B", ["They will return."]), **wiktionary, "definition": ["to go home"], "one sense": False},
            {**link("C", ["x"]), **wiktionary, "definition": ["to return, to go home"], "one sense": False},
        ], lambda spelling, reading: None, glosses)
        # B's English names another sense; C's definition names two.
        self.assertEqual([[example["text"]["value"] for example in sense["examples"]] for sense in entry], [[], ["A"], []])


class KFTTTests(unittest.TestCase):
    def test_whole_short_sentences_link_by_exact_spelling_and_need_evidence(self):
        import io
        import tarfile
        japanese_lines = "天台宗の寺である。\n天台宗の寺\n" + "長い" * 40 + "天台宗。\n"
        english_lines = "It is a temple of the Tendai sect.\nA Tendai temple\nLong.\n"
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "kftt.tar.gz"
            with tarfile.open(path, "w:gz") as archive:
                for suffix, text in (("ja", japanese_lines), ("en", english_lines)):
                    data = text.encode("utf-8")
                    info = tarfile.TarInfo(f"kftt-data-1.0/data/orig/kyoto-train.{suffix}")
                    info.size = len(data)
                    archive.addfile(info, io.BytesIO(data))
            index = {"by_spelling": {"天台宗": {"1"}, "寺": {"2"}}, "stems": [], "classes": {"天台宗": "kanji"}}
            links = japanese.kftt_examples(path, index)
        link, = links["1"]
        self.assertEqual((link["source"], link["evidence"], link["example"]["provenance"]["recordID"]),
                         ("kftt", True, "kyoto-train:1"))
        self.assertEqual(link["example"]["target"], {"exactText": "天台宗", "scalarRange": {"location": 0, "length": 3}})


class SenseOneAndOrderTests(unittest.TestCase):
    def test_an_exact_link_of_several_senses_takes_the_first_only_when_the_english_names_it(self):
        glosses = [["top", "summit"], ["head (of a company)"]]
        entry = senses("4", 2)
        both = lambda spelling, reading: {"4:1", "4:2"}
        add_tanaka_examples("4", entry, [
            link("A", ["The summit was cold."], spelling="頂", source="kftt", evidence=True),
            link("B", ["He is the head of the company."], spelling="頂", source="exact", evidence=True),
            link("C", ["Nothing."], spelling="頂", source="exact"),
        ], both, glosses)
        self.assertEqual([[example["text"]["value"] for example in sense["examples"]] for sense in entry], [["A"], []])

    def test_short_whole_tatoeba_sentences_come_first(self):
        def example(text, source, translated=True):
            value = {"text": {"value": text}, "provenance": {"sourceID": source}}
            if translated:
                value["translations"] = [{"value": "x"}]
            return value
        examples = [example("京都の長い歴史の寺である。", "kftt"), example("固い信念", "kaikki-wiktionary"),
                    example("とても長い普通の文です。", "tatoeba"), example("短い文。", "tatoeba"),
                    example("訳なし。", "tatoeba", translated=False), example("本当", "tatoeba")]
        self.assertEqual([value["text"]["value"] for value in sorted(examples, key=japanese.example_order)],
                         ["短い文。", "とても長い普通の文です。", "本当", "固い信念", "京都の長い歴史の寺である。", "訳なし。"])


class JMdictTests(unittest.TestCase):
    def convert(self, xml, parse):
        with tempfile.TemporaryDirectory() as directory:
            source = pathlib.Path(directory) / "dictionary.xml.gz"
            with gzip.open(source, "wt", encoding="utf-8") as output:
                output.write(xml)
            return list(parse(source))

    def test_part_of_speech_trait_long_unit_counts_and_unidic_accents(self):
        xml = """
            <!DOCTYPE JMdict [<!ENTITY n "noun (common) (futsuumeishi)"><!ENTITY v1 "Ichidan verb">]>
            <JMdict><entry><ent_seq>1</ent_seq>
              <k_ele><keb>お客さん</keb></k_ele><r_ele><reb>おきゃくさん</reb></r_ele>
              <sense><pos>&n;</pos><gloss>guest</gloss></sense>
            </entry><entry><ent_seq>2</ent_seq>
              <k_ele><keb>食べる</keb></k_ele><r_ele><reb>たべる</reb></r_ele>
              <sense><pos>&v1;</pos><gloss>to eat</gloss></sense>
            </entry></JMdict>"""
        short = {("食べる", "たべる"): {"動詞": 20000}}
        long = {("お客さん", "おきゃくさん"): {"名詞": 2047}, ("食べる", "たべる"): {"動詞": 1}}
        unidic = {("お客さん", "おきゃくさん"): [(0, "名詞")], ("食べる", "たべる"): [(2, "名詞")]}
        entries = self.convert(xml, lambda path: jmdict_entries(path, {}, set(), frequencies=short, long_units=long,
                                                                unidic=unidic))
        by_word = {entry["canonicalForm"]["text"]["value"]: entry for entry in entries}
        self.assertEqual(by_word["お客さん"]["canonicalForm"]["grammaticalFeatures"],
                         [{"name": "partOfSpeech", "value": "noun"}])
        self.assertEqual(by_word["食べる"]["canonicalForm"]["grammaticalFeatures"],
                         [{"name": "partOfSpeech", "value": "verb"}])
        # The long-unit list counts only what the short-unit list does not.
        self.assertEqual({word: entry.get("frequency") for word, entry in by_word.items()},
                         {"お客さん": 2047, "食べる": 20000})
        accents = {word: [(p["representations"][0]["text"]["_0"]["value"], p["provenance"]["sourceID"])
                          for p in entry["pronunciations"] if p["scheme"] == "pitch-accent"]
                   for word, entry in by_word.items()}
        # UniDic's accent of another part of speech does not apply to the verb.
        self.assertEqual(accents, {"お客さん": [("おきゃくさん [0]", "unidic-cwj")], "食べる": []})

    def test_readings_in_another_group_and_unidic_kana_spellings(self):
        entry = {"canonicalForm": {"text": {"value": "鳶"}, "id": "canonical"}, "forms": [],
                 "provenance": {"recordID": "1"}}
        result = [(p["scheme"], p["representations"][0]["text"]["_0"]["value"], p["formIDs"])
                  for p in reading_pronunciations(entry, {("鳶", "とび")}, {}, {("鳶", "とび"): [(1, "名詞")]})]
        self.assertEqual(result, [("kana", "とび", ["canonical"]), ("pitch-accent", "とꜜび [1]", ["canonical"])])
        箸 = {"canonicalForm": {"text": {"value": "箸"}, "id": "canonical"},
             "forms": [{"text": {"value": "はし"}, "kind": "reading", "id": "form-1"}], "provenance": {"recordID": "2"}}
        unidic = {("はし", "はし"): [(1, "名詞"), (2, "名詞")], ("箸", "はし"): [(1, "名詞")]}
        accents = [p["representations"][0]["text"]["_0"]["value"]
                   for p in reading_pronunciations(箸, {("箸", "はし")}, {}, unidic) if p["scheme"] == "pitch-accent"]
        # The kana spelling はし is every word written so in UniDic: the reading of 箸 takes 箸's accent.
        self.assertEqual(accents, ["はꜜし [1]"])


if __name__ == "__main__":
    unittest.main()
