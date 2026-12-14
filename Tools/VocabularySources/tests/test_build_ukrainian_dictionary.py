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


class SumCleanupTests(unittest.TestCase):
    def test_definition_words_ignore_labels(self):
        self.assertFalse(MODULE.has_definition_words("розм."))
        self.assertTrue(MODULE.has_definition_words("розм. Ліс"))

    def test_header_remnants_are_not_meanings(self):
        for remnant in ("ді́ти, е́й).", "роблю́, ро́биш; мн. ро́блять; недок.",
                        "хо́чу, хо́чеш (розм. хоч), хо́чемо, хо́чете (розм. хочте), недок.",
                        "РОЗДЯГТИ́ і РОЗДЯГНУ́ТИ, дягну́, дя́гнеш; мин. ч. роздя́г, ла́, ло́; док., перех.", "що."):
            self.assertTrue(MODULE.sum_header_remnant(remnant), remnant)
        for meaning in ("Маленька дівчинка.", "див. відповіда́ти.", "розм. Те саме, що до́ка.",
                        "тільки недок. Пас. до розпо́рювати."):
            self.assertFalse(MODULE.sum_header_remnant(meaning), meaning)

    def test_header_joins_recovered_grammar(self):
        self.assertEqual(MODULE.join_header("ДИТИ́НА, и, ж. (мн.", "ді́ти, е́й)."), "ДИТИ́НА, и, ж. (мн., ді́ти, е́й).")
        self.assertEqual(MODULE.join_header("НА¹, прийм.", "Сполучення з прийм. на виражають:", ". "),
                         "НА¹, прийм. Сполучення з прийм. на виражають:")
        self.assertEqual(MODULE.join_header("", "що."), "що.")

    def test_definition_prefix_moves_but_case_government_stays(self):
        self.assertEqual(MODULE.split_sum_definition_prefix("а, с. Те саме, що голубівни́цтво."),
                         ("а, с.", "Те саме, що голубівни́цтво."))
        self.assertEqual(MODULE.split_sum_definition_prefix("див. ВИПІРНА́ТИ."), ("", "див. ВИПІРНА́ТИ."))
        meaning = "із знах. і місц. в. Уживається при позначенні предмета:"
        self.assertEqual(MODULE.split_sum_definition_prefix(meaning), ("", meaning))

    def test_meaning_formula_traits(self):
        self.assertEqual(MODULE.sum_definition_traits("", "Присл. до швидки́й."), {"partOfSpeech": "adv"})
        self.assertEqual(MODULE.sum_definition_traits("НЕВЖИ́ВЧИВИЙ, а, е.", "Який не вживається."), {"partOfSpeech": "adj"})

    def test_header_traits_aspect_pairs_tenses_and_pronouns(self):
        pair = MODULE.sum_header_traits("ПРОКРА́ШУВАТИСЯ, ується, недок., ПРОКРА́СИ́ТИСЯ, а́си́ться, док.")
        self.assertEqual(pair["aspect"], "imperfective")
        self.assertEqual(MODULE.sum_header_traits("АТАКУВА́ТИ, у́ю, у́єш, док. і недок.")["aspect"], "biaspectual")
        self.assertEqual(MODULE.sum_header_traits("ЧИТА́В, мин. ч."), {})
        self.assertEqual(MODULE.sum_header_traits("ВЕСЬ, всього́, ч., вся, ж., все, с., займ. означ."),
                         {"partOfSpeech": "pron"})
        self.assertEqual(MODULE.sum_header_traits("ПЕ́РЕД, у сполуч. із займ. я в оруд. в., прийм.")["partOfSpeech"], "prep")

    def test_vesum_readings_share_only_agreed_traits(self):
        readings = [{"partOfSpeech": "noun", "gender": "neuter"}, {"partOfSpeech": "noun", "gender": "masculine"}]
        self.assertEqual(MODULE.agreed_traits(readings), {"partOfSpeech": "noun"})


class SenseOrderTests(unittest.TestCase):
    @staticmethod
    def sense(definition, examples=0):
        return {"definitions": [{"text": {"value": definition}}] if definition else [],
                "examples": [{"id": str(i)} for i in range(examples)], "labels": []}

    def test_reference_follows_the_entrys_own_meanings(self):
        pointer, own, corpus = self.sense("див. відповіда́ти."), self.sense("дати відповідь.", 2), self.sense("", 3)
        senses = [pointer, own, corpus]
        self.assertTrue(MODULE.defer_pointer_senses(senses))
        self.assertEqual(senses, [own, pointer, corpus])

    def test_reference_only_entry_keeps_its_order(self):
        senses = [self.sense("див. змага́ти¹."), self.sense("див. змага́ти².")]
        self.assertFalse(MODULE.defer_pointer_senses(senses))

    def test_modern_targeted_examples_first(self):
        def example(source, target=True):
            return {"provenance": {"sourceID": source}, **({"target": {"exactText": "x"}} if target else {})}
        examples = [example("uk-wikisource"), example("stardict-sum11"), example("stardict-sum11", False),
                    example("leipzig-news-2020"), example("tatoeba")]
        ordered = sorted(examples, key=MODULE.example_rank)
        self.assertEqual([e["provenance"]["sourceID"] for e in ordered],
                         ["tatoeba", "leipzig-news-2020", "stardict-sum11", "uk-wikisource", "stardict-sum11"])


class DerivationTests(unittest.TestCase):
    def test_wiktionary_phrase_template_stress(self):
        self.assertEqual(MODULE.phrase_template_stress({"слово1": "би́ти", "слово2": "байди́"}, "бити байди"), "би́ти байди́")
        self.assertIsNone(MODULE.phrase_template_stress({"слово1": "бити", "слово2": "байди́"}, "бити байди"))

    def test_phraseology_quotations_target_the_bold_idiom(self):
        variants, quotes = MODULE.phraseology_quotes(
            "Він хотів <b>вилити</b> на противників <b>помиїв</b> (Леся Українка). "
            "<b>в{[']}и{[/']}лити пом{[']}и{[/']}ї</b>, безос. Як він <b>вилив помиї</b> (Панас Мирний).")
        self.assertEqual(variants, ["ви́лити поми́ї"])
        self.assertEqual(quotes[0], ("Він хотів вилити на противників помиїв",
                                     {"exactText": "вилити на противників помиїв",
                                      "scalarRange": {"location": 10, "length": 28}}, "Леся Українка"))
        self.assertEqual(quotes[1][0], "Як він вилив помиї")
        self.assertEqual(quotes[1][1]["exactText"], "вилив помиї")

    def test_stem_target_for_aspect_and_euphonic_variants(self):
        self.assertEqual(MODULE.euphonic("вражав"), "уражав")
        self.assertEqual(MODULE.euphonic("йде"), "іде")
        target = MODULE.fuzzy_target("Він розстібнув сорочку.", "розстібати", "verb", {})
        self.assertEqual(target, {"exactText": "розстібнув", "scalarRange": {"location": 4, "length": 10}})
        # A word known only as another part of speech is not the headword.
        self.assertIsNone(MODULE.fuzzy_target("Він розстібнув сорочку.", "розстібати", "verb", {"розстібнув": {"noun"}}))
        self.assertEqual(MODULE.partner_key("розстіба́ти¹"), "розстібати")

    def test_form_stress_rules(self):
        stress = {"читати": ["чита́ти"], "буду": ["бу́ду"], "миюся": ["ми́юся"]}
        cases = [
            ("читатиму", "verb", "читати", "чита́ти", "чита́тиму", "synthetic future"),
            ("буду читати", "verb", "читати", "чита́ти", "бу́ду чита́ти", "analytic future"),
            ("миюсь", "verb", "митися", "ми́тися", "ми́юсь", "-сь form"),
            ("молодого", "adj", "молодий", "молоди́й", "молодо́го", "adjective"),
            ("жестової", "adj", "жестовий", "жесто́вий", "жесто́вої", "adjective"),
        ]
        for form, pos, lemma, stressed, expected, rule in cases:
            analyses = ["future first-person singular"] if pos == "verb" else ["genitive singular"]
            value, derivation = MODULE.derived_form_stress(form, analyses, lemma, stressed, pos, stress)
            self.assertEqual(value, expected)
            self.assertTrue(derivation.startswith(rule), derivation)

    def test_kaikki_analysis_order(self):
        self.assertEqual(MODULE.kaikki_analysis({"singular", "genitive"}), "genitive singular")
        self.assertEqual(MODULE.kaikki_analysis({"past", "feminine", "singular"}), "past feminine singular")


class CorpusTextTests(unittest.TestCase):
    def test_old_orthography_is_rejected(self):
        self.assertFalse(MODULE.acceptable_sentence("Сїм разів відміряй, а раз відріж."))
        self.assertTrue(MODULE.acceptable_sentence("Сім разів відміряй, а раз відріж."))
        self.assertEqual(list(MODULE.modern_sentences("Він прийшов додому. Сїли вони. Мама їсть хліб!")),
                         ["Він прийшов додому.", "Мама їсть хліб!"])

    def test_wiki_markup_and_paragraphs(self):
        self.assertEqual(MODULE.strip_wiki_markup("'''Ліс''' — [[дерево|дерева]] і [[кущ]]і.<ref>x</ref>{{lang|en|f}}"),
                         "Ліс — дерева і кущі.")
        self.assertEqual(list(MODULE.wiki_paragraphs("Перший рядок\nдругий\n\n== Примітки ==\nНе це")),
                         ["Перший рядок другий"])

    def test_wikipedia_leads_define_common_nouns_only(self):
        self.assertEqual(MODULE.wikipedia_lead("Фентаніл", "Фентані́л (англ. fentanyl) — синтетичний опіоїдний анальгетик."),
                         ("Фентані́л", "синтетичний опіоїдний анальгетик."))
        self.assertIsNone(MODULE.wikipedia_lead("Ірпінь", "Ірпі́нь — місто в Київській області."))
        self.assertIsNone(MODULE.wikipedia_lead("Ощадбанк", "Оща́дбанк — український комерційний банк."))
        # A lost unit template leaves `1 метра`.
        self.assertIsNone(MODULE.wikipedia_lead("Нанометр", "Наноме́тр — одиниця відстані, дорівнює 1 метра."))

    def test_ubertext_and_leipzig_readers(self):
        import bz2, io, tarfile, tempfile
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            ubertext = root / "fiction.txt.bz2"
            ubertext.write_bytes(bz2.compress("Перше речення.\n\nДруге речення.\nІсторія Історія почалася тут.\nОМЕЛЮХИ На подвір'ї куток.\n".encode()))
            rows = list(MODULE.ubertext_sentences(ubertext, "fiction"))
            self.assertEqual([r[0] for r in rows], ["Перше речення.", "Друге речення.", "Історія почалася тут.",
                                                  "На подвір'ї куток."])
            self.assertEqual(rows[1][1]["sourceID"], "ubertext-fiction")
            self.assertEqual(rows[1][1]["recordID"], "fiction:3")
            archive = root / "leipzig.tar.gz"
            payload = "1\tМи читаємо книгу.\n".encode()
            with tarfile.open(archive, "w:gz") as tar:
                info = tarfile.TarInfo("ukr_news_2024_1M/ukr_news_2024_1M-sentences.txt")
                info.size = len(payload)
                tar.addfile(info, io.BytesIO(payload))
            rows = list(MODULE.leipzig_sentences(archive))
            self.assertEqual(rows[0][0], "Ми читаємо книгу.")
            self.assertEqual(rows[0][1]["sourceID"], "leipzig-ukr_news_2024_1M")


class DeduplicationTests(unittest.TestCase):
    def test_apostrophe_and_spacing_variants_are_one_example(self):
        self.assertEqual(MODULE.text_key("На нашому подвір'ї є куток."), MODULE.text_key("На нашому подвір’ї є  куток"))
        self.assertNotEqual(MODULE.text_key("Мешканців 99 %."), MODULE.text_key("Мешканців 94 %."))
