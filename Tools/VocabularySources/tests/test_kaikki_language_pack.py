import bz2
import collections
import gzip
import hashlib
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
import download_language_sources as downloads  # noqa: E402
import kaikki_language_pack as pack  # noqa: E402
import normalize_kaikki as kaikki  # noqa: E402

OPTIONS = dict(language="es", definition_language="en", line_number=1, source_id="kaikki-wiktionary",
               source_name="Kaikki", attribution="Wiktionary", license_name="CC BY-SA",
               wiktionary_base_url="https://en.wiktionary.org/wiki")


def record(word, pos, senses, forms=(), sounds=()):
    return {"word": word, "lang_code": "es", "pos": pos, "senses": list(senses), "forms": list(forms),
            "sounds": list(sounds)}


def sense(*glosses, tags=(), examples=()):
    return {"glosses": list(glosses), "tags": list(tags), "examples": list(examples)}


def entry(word, pos, senses, forms=(), sounds=()):
    return kaikki.normalize_entry(record(word, pos, senses, forms, sounds), **OPTIONS)


class KaikkiOptionTests(unittest.TestCase):
    def test_translations_references_and_accent_labels_are_opt_in(self):
        source = record("casa", "noun", [sense("house", examples=[
            {"text": "Mi casa.", "translation": "My house.", "bold_text_offsets": [[3, 7]]},
            {"text": "Una casa vieja.", "english": "An old house.", "ref": "1605, Cervantes", "type": "quotation"}])],
            sounds=[{"ipa": "/ˈkasa/"}, {"ipa": "/ˈkasa/", "tags": ["Latin-America"]}])
        plain = kaikki.normalize_entry(source, **OPTIONS)
        self.assertNotIn("translations", plain["senses"][0]["examples"][0])
        self.assertEqual([p["label"] for p in plain["pronunciations"]], ["IPA"])
        rich = kaikki.normalize_entry(source, **OPTIONS, example_translation_language="en", example_references=True,
                                      labelled_pronunciations=True)
        first, second = rich["senses"][0]["examples"]
        self.assertEqual(first["translations"], [{"value": "My house.", "language": "en"}])
        self.assertEqual(second["translations"][0]["value"], "An old house.")
        self.assertEqual(second["provenance"]["attribution"], "1605, Cervantes")
        self.assertEqual(first["provenance"]["attribution"], "Wiktionary")
        self.assertEqual([p["label"] for p in rich["pronunciations"]], ["IPA", "IPA, Latin America"])
        # The unlabelled pronunciation keeps the identity it had without the option.
        self.assertEqual(rich["pronunciations"][0]["id"], plain["pronunciations"][0]["id"])


def translated(text, english, offsets=None):
    example = {"text": text, "translation": english}
    if offsets:
        example["bold_text_offsets"] = offsets
    return example


def rich(word, pos, senses, forms=(), sounds=()):
    return kaikki.normalize_entry(record(word, pos, senses, forms, sounds), **OPTIONS,
                                  example_translation_language="en")


class FormOfMergeTests(unittest.TestCase):
    def lines(self):
        def line(word, pos, senses, forms=()):
            return json.dumps(record(word, pos, senses, forms)) + "\n"
        form_of = lambda gloss, target, *tags: {"glosses": [gloss], "tags": ["form-of", *tags], "form_of": [{"word": target}]}
        return [line("juzgar", "verb", [sense("to judge")], forms=[{"form": "juzgado", "tags": ["participle", "past"]}]),
                line("juzgado", "verb", [form_of("past participle of juzgar", "juzgar", "participle", "past")]),
                line("juzgada", "verb", [form_of("feminine singular of juzgado", "juzgado", "feminine", "participle")]),
                line("mucho", "adv", [sense("a lot")]),
                line("muchísimo", "det", [form_of("superlative degree of mucho", "mucho", "superlative")]),
                line("muchísima", "det", [form_of("feminine singular of muchísimo", "muchísimo", "feminine", "singular")])]

    def test_participles_merge_into_the_verb_only_when_the_language_inflects_them(self):
        default = kaikki.plan_form_of_merges(self.lines(), language="es")
        self.assertEqual((default.merged, default.derivational, default.missing_target), (0, 3, 1))
        spanish = kaikki.plan_form_of_merges(self.lines(), language="es", merge_into_derivational=True,
                                             derivational_tags=kaikki.DERIVATIONAL_LINK_TAGS - {"participle"})
        self.assertEqual(spanish.derivational, 1)  # muchísimo stays a word of its own
        self.assertEqual(len(spanish.merged_entry_ids), 3)  # juzgado, juzgada, muchísima
        added = sorted(form.value for forms in spanish.additions.values() for form in forms)
        self.assertEqual(added, ["juzgada", "muchísima"])

    def test_written_spellings_join_a_lemma_whose_table_marks_stress(self):
        def line(word, pos, senses, forms=()):
            return json.dumps(record(word, pos, senses, forms)) + "\n"
        form_of = lambda gloss, target, *tags: {"glosses": [gloss], "tags": ["form-of", *tags], "form_of": [{"word": target}]}
        lines = [line("parlare", "verb", [sense("to speak")], forms=[{"form": "pàrlo", "tags": ["first-person", "present"]},
                                                                     {"form": "parlò", "tags": ["third-person", "past"]}]),
                 line("parlo", "verb", [form_of("first-person present of parlare", "parlare", "first-person")],
                      forms=[{"form": "pàrlo", "tags": ["canonical"]}]),
                 line("parlò", "verb", [form_of("third-person past of parlare", "parlare", "third-person")])]
        default = kaikki.plan_form_of_merges(lines, language="es")
        self.assertEqual((default.merged, default.already_listed), (0, 2))  # pàrlo hides parlo
        written = kaikki.plan_form_of_merges(lines, language="es", written_spellings=True)
        self.assertEqual((written.merged, written.already_listed, len(written.merged_entry_ids)), (1, 1, 2))
        self.assertEqual([form.value for forms in written.additions.values() for form in forms], ["parlo"])


class CompactFormTests(unittest.TestCase):
    def test_one_form_per_spelling_with_its_analyses(self):
        result = rich("hablar", "verb", [sense("to speak")], forms=[
            {"form": "hablar", "tags": ["infinitive"]}, {"form": "hablara", "tags": ["first-person", "imperfect", "subjunctive"]},
            {"form": "hablara", "tags": ["third-person", "imperfect", "subjunctive"]}, {"form": "habla", "tags": ["present"]}])
        result["forms"].append({"text": {"value": "hablase", "language": "es"}, "kind": "inflected",
                                "grammaticalFeatures": [{"name": "tag", "value": "subjunctive"}, {"name": "source", "value": "form-of"}],
                                "provenance": {"sourceID": "kaikki-wiktionary", "recordID": "kaikki:es:other", "license": "x"}})
        pack.compact_forms(result)
        self.assertEqual([f["text"]["value"] for f in result["forms"]], ["hablara", "habla", "hablase"])
        self.assertEqual(result["forms"][0]["grammaticalFeatures"],
                         [{"name": "analysis", "value": "first-person imperfect subjunctive"},
                          {"name": "analysis", "value": "third-person imperfect subjunctive"}])
        self.assertNotIn("provenance", result["forms"][0])
        self.assertEqual(result["forms"][2]["provenance"], {"sourceID": "kaikki-wiktionary", "recordID": "kaikki:es:other"})

    def test_conjugation_table_artifacts_are_no_forms(self):
        result = rich("pouvoir", "verb", [sense("can")], forms=[
            {"form": "puisse", "tags": ["first-person", "present", "singular", "subjunctive"]},
            {"form": "pɥis", "tags": ["first-person", "present", "singular", "subjunctive"]},
            {"form": "avoir + past participle", "tags": ["infinitive", "multiword-construction"]},
            {"form": "ayant", "tags": ["gerund", "multiword-construction", "participle", "present", "reflexive"]},
            {"form": "se pouvoir", "tags": ["infinitive", "reflexive"]}])
        pack.compact_forms(result)
        self.assertEqual([f["text"]["value"] for f in result["forms"]], ["puisse", "se pouvoir"])
        german = rich("sehen", "verb", [sense("to see")], forms=[{"form": "haben", "tags": ["auxiliary"]},
                                                                 {"form": "sieht", "tags": ["third-person"]}])
        pack.compact_forms(german)
        self.assertEqual([f["text"]["value"] for f in german["forms"]], ["sieht"])


class CleanEntryTests(unittest.TestCase):
    def test_drops_untranslated_examples_and_finds_a_unique_target(self):
        result = pack.clean_entry(rich("hablar", "verb", [sense("to speak", examples=[
            {"text": "Hablo poco."},
            translated("Ella habla mucho.", "She talks a lot."),
            translated("Habla, habla.", "Talk, talk.")])], forms=[{"form": "habla", "tags": ["present"]}]))
        examples = result["senses"][0]["examples"]
        self.assertEqual([x["text"]["value"] for x in examples], ["Ella habla mucho.", "Habla, habla."])
        self.assertEqual(examples[0]["target"], {"exactText": "habla", "scalarRange": {"location": 5, "length": 5}})
        self.assertNotIn("target", examples[1])  # the form occurs twice

    def test_orders_senses_and_names_a_noun_gender(self):
        result = pack.clean_entry(rich("vaso", "noun", [
            sense("vessel", tags=["masculine", "archaic"]), sense("glass", tags=["masculine"]),
            sense("plural of vasa", tags=["form-of"])]))
        self.assertEqual([s["definitions"][0]["text"]["value"] for s in result["senses"]],
                         ["glass", "vessel", "plural of vasa"])
        self.assertIn({"name": "gender", "value": "masculine"}, result["canonicalForm"]["grammaticalFeatures"])
        both = pack.clean_entry(rich("mar", "noun", [sense("sea", tags=["masculine"]), sense("sea", tags=["feminine"])]))
        self.assertIn({"name": "gender", "value": "masculine or feminine"}, both["canonicalForm"]["grammaticalFeatures"])
        two = pack.clean_entry(rich("Joghurt", "noun", [sense("yogurt", tags=["neuter"]), sense("yogurt", tags=["masculine"])]))
        self.assertIn({"name": "gender", "value": "masculine or neuter"}, two["canonicalForm"]["grammaticalFeatures"])
        three = pack.clean_entry(rich("Dschungel", "noun", [sense("jungle", tags=["neuter", "feminine", "masculine"])]))
        self.assertIn({"name": "gender", "value": "masculine, feminine or neuter"}, three["canonicalForm"]["grammaticalFeatures"])

    def test_entries_without_a_gloss_are_dropped(self):
        self.assertIsNone(pack.clean_entry(rich("x", "noun", [sense()])))

    def test_entries_spelled_alike_share_agreeing_ipa(self):
        a = rich("bajo", "adj", [sense("short")], sounds=[{"ipa": "/ˈbaxo/"}])
        b = rich("bajo", "prep", [sense("under")])
        c = rich("bajo", "noun", [sense("bass")], sounds=[{"ipa": "/ˈbaxo/"}])
        self.assertEqual(pack.share_ipa([a, b, c]), 1)
        self.assertEqual([p["representations"][0]["text"]["_0"]["value"] for p in b["pronunciations"]], ["/ˈbaxo/"])
        d = rich("x", "noun", [sense("a")], sounds=[{"ipa": "/a/"}])
        e = rich("x", "verb", [sense("b")], sounds=[{"ipa": "/b/"}])
        f = rich("x", "adj", [sense("c")])
        self.assertEqual(pack.share_ipa([d, e, f]), 0)


def ser_ir_era():
    ser = rich("ser", "verb", [sense("to be"), sense("to happen")], forms=[{"form": "era"}, {"form": "fue"}])
    ir = rich("ir", "verb", [sense("to go")], forms=[{"form": "fue"}])
    era = rich("era", "noun", [sense("era, age"), sense("threshing floor")])
    return [ser, ir, era]


class FrequencyTests(unittest.TestCase):
    def test_ud_splits_shared_spellings_and_one_entry_carries_the_frequency(self):
        entries = ser_ir_era()
        ud = {"era": collections.Counter({("ser", "AUX"): 98, ("era", "NOUN"): 2}),
              "fue": collections.Counter({("ser", "AUX"): 60, ("ir", "VERB"): 40})}
        index = pack.spelling_index(entries)
        self.assertEqual(index["fue"], [0, 1])
        counts, shares = pack.allocate_frequencies(entries, {"ser": 0.001, "era": 0.002, "fue": 0.001, "ir": 0.0005},
                                                   ud, index)
        self.assertAlmostEqual(shares["era"][0], 0.98)
        self.assertAlmostEqual(counts[0], 0.001 + 0.002 * 0.98 + 0.001 * 0.6)
        self.assertAlmostEqual(counts[1], 0.0005 + 0.001 * 0.4)
        self.assertEqual(entries[0]["frequency"], round(counts[0] * 1e6, 4))
        self.assertAlmostEqual(entries[2]["frequency"], 40.0)

    def test_multiword_tokens_count_for_the_contraction_only_when_asked(self):
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "it.conllu"
            path.write_text("# text = sulla sulla\n1-2\tsulla\t_\t_\n1\tsu\tsu\tADP\n2\tla\til\tDET\n"
                            "3\tsulla\tsulla\tNOUN\n\n", encoding="utf-8")
            self.assertEqual(pack.ud_counts([path])["sulla"], collections.Counter({("sulla", "NOUN"): 1}))
            counts = pack.ud_counts([path], contractions=True)
        self.assertEqual(counts["sulla"], collections.Counter({("sulla", "NOUN"): 1, ("sulla", "CONTRACTION"): 1}))
        self.assertEqual(counts["su"], collections.Counter({("su", "ADP"): 1}))
        entries = [rich("sulla", "noun", [sense("sulla (plant)")]), rich("sulla", "contraction", [sense("on the")])]
        self.assertEqual(pack.spelling_shares("sulla", [0, 1], entries, counts), {0: 0.5, 1: 0.5})

    def test_lemma_mismatch_falls_back_to_the_part_of_speech_and_then_to_equal_shares(self):
        entries = [rich("la", "article", [sense("the")]), rich("la", "pron", [sense("her")]),
                   rich("la", "noun", [sense("A (musical note)")])]
        shares = pack.spelling_shares("la", [0, 1, 2], entries,
                                      {"la": collections.Counter({("el", "DET"): 80, ("él", "PRON"): 20})})
        self.assertEqual(shares, {0: 0.8, 1: 0.2})
        self.assertEqual(pack.spelling_shares("la", [0, 1], entries, {}), {0: 0.5, 1: 0.5})

    def test_sentences_prefer_the_entry_spelled_like_the_word(self):
        entries = [rich("él", "pron", [sense("he")], forms=[{"form": "ella", "tags": ["feminine"]}]),
                   rich("ella", "pron", [sense("she")])]
        ud = {"ella": collections.Counter({("él", "PRON"): 50})}
        self.assertEqual(pack.spelling_shares("ella", [0, 1], entries, ud), {0: 1.0})
        self.assertEqual(pack.spelling_shares("ella", [0, 1], entries, ud, prefer_headword=True), {1: 1.0})

    def test_homographs_are_numbered_by_use(self):
        entries = [rich("como", "adv", [sense("how")]), rich("como", "conj", [sense("as")]), rich("casa", "noun", [sense("house")])]
        pack.rank_ids(entries, [1.0, 5.0, 2.0])
        ids = [e["id"] for e in entries]
        self.assertTrue(ids[1].startswith("kaikki:es:01-") and ids[0].startswith("kaikki:es:02-"))
        self.assertTrue(ids[2].startswith("kaikki:es:01-"))
        self.assertLess(ids[1], ids[0])


def sentence(number, text, *english):
    return pack.Sentence(str(number), text, "owner", False, list(english))


class TatoebaTests(unittest.TestCase):
    def test_gloss_parts_of_function_words_are_no_evidence(self):
        patterns = pack.gloss_patterns({"definitions": [{"text": {"value": "for, by means of (instrument); bench"}}]})
        self.assertEqual(len(patterns), 1)
        self.assertTrue(patterns[0].search("on the benches"))

    def test_only_distinctive_gloss_parts_name_a_sense(self):
        senses = rich("cerrar", "verb", [sense("to close, to shut"), sense("to close off (oneself)"), sense("to lock")])["senses"]
        evidence = pack.SenseEvidence()
        self.assertEqual(evidence.named(senses, ["Close the door."]), [])
        self.assertEqual(evidence.named(senses, ["Shut the door."]), [senses[0]])
        self.assertEqual(evidence.named(senses, ["He locked it."]), [senses[2]])

    def test_sense_choice(self):
        entries = ser_ir_era()
        entries.append(rich("banco", "noun", [sense("bank (financial institution)"), sense("bench")]))
        entries.append(rich("bajo", "prep", [sense("under"), sense("beneath")]))
        evidence = pack.SenseEvidence()
        choose = lambda candidates, english, split=None: pack.choose_sense(entries, candidates, [english], evidence, split)
        i, chosen, reason = choose([3], "I sat on a bench.")
        self.assertEqual((i, chosen["definitions"][0]["text"]["value"], reason), (3, "bench", "gloss evidence"))
        self.assertEqual(choose([3], "It is cold.")[1:], (pack.CORPUS, "corpus-example sense"))
        self.assertEqual(choose([1], "We went home.")[2], "one sense")
        self.assertEqual(choose([0, 1], "That was it.")[0], None)
        self.assertEqual(choose([0, 1], "That was it.", {0: 0.95, 1: 0.05})[:2], (0, pack.CORPUS))
        # Evidence for an entry UD almost never gives the spelling falls back to the dominant entry.
        entries.append(rich("ser", "noun", [sense("being, organism"), sense("value, worth")]))
        self.assertEqual(choose([0, 5], "It's worth considering.", {0: 0.99, 5: 0.01})[:2], (0, pack.CORPUS))
        self.assertEqual(choose([0, 5], "It's worth considering.", {0: 0.5, 5: 0.5})[0], 5)
        # Prepositions never choose a sense by their English.
        self.assertEqual(choose([4], "It is under the bed.")[1:], (pack.CORPUS, "corpus-example sense"))

    def test_links_sentences_once_per_entry_within_the_limit(self):
        entries = [rich("banco", "noun", [sense("bank"), sense("bench")], forms=[{"form": "bancos", "tags": ["plural"]}]),
                   rich("verde", "adj", [sense("green")]), rich("sin embargo", "adv", [sense("however")])]
        index = pack.spelling_index(entries)
        sentences = [sentence(1, "El banco verde.", "The green bench."),
                     sentence(2, "Los bancos, sin embargo, cierran.", "The banks, however, close."),
                     sentence(3, "Banco y banco.", "Bench and bench."),
                     sentence(4, "Hay un banco aquí.", "There is a bank here.", "A bank is here.")]
        sentences += [sentence(10 + n, f"Un banco verde número {n}.", "A green bench.") for n in range(8)]
        stats = pack.link_tatoeba(entries, sentences, index, {}, "es")
        bank, bench = entries[0]["senses"][:2]
        self.assertEqual([x["text"]["value"] for x in bank["examples"]], ["Hay un banco aquí.", "Los bancos, sin embargo, cierran."])
        self.assertEqual(len(bench["examples"]), pack.MAX_TATOEBA_PER_SENSE)
        self.assertEqual(bank["examples"][0]["translations"], [{"value": "There is a bank here.", "language": "en"},
                                                               {"value": "A bank is here.", "language": "en"}])
        self.assertEqual(bank["examples"][1]["target"], {"exactText": "bancos", "scalarRange": {"location": 4, "length": 6}})
        phrase = entries[2]["senses"][0]["examples"]
        self.assertEqual(phrase[0]["target"]["exactText"], "sin embargo")
        self.assertEqual(phrase[0]["provenance"]["license"], "CC BY 2.0 FR (Tatoeba default)")
        self.assertGreater(stats["over the limit or already shown"], 0)
        self.assertNotIn("Banco y banco.", [x["text"]["value"] for s in entries[0]["senses"] for x in s["examples"]])

    def test_reads_tatoeba_exports(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            def write(name, lines):
                with bz2.open(root / name, "wt", encoding="utf-8") as output:
                    output.write("".join(line + "\n" for line in lines))
                return root / name
            details = write("spa.tsv.bz2", ["1\tspa\tHola.\tana\t\\N\t\\N", "2\tspa\tSin traducción.\t\\N\t\\N\t\\N",
                                            "3\tspa\tAdiós.\t\\N\t\\N\t\\N"])
            cc0 = write("cc0.tsv.bz2", ["3\tspa\tAdiós.\t2020"])
            links = write("links.tsv.bz2", ["1\t11", "1\t12", "3\t13"])
            english = write("eng.tsv.bz2", ["11\teng\tHello.\tx", "12\teng\tHello!\tx", "13\teng\tBye.\tx"])
            result = pack.tatoeba_sentences(details, cc0, links, english, "spa")
        self.assertEqual(result, [pack.Sentence("1", "Hola.", "ana", False, ["Hello."]),
                                  pack.Sentence("3", "Adiós.", None, True, ["Bye."])])


class ParallelTests(unittest.TestCase):
    def test_parallel_sentences_go_only_to_entries_short_of_examples(self):
        import io, tarfile
        target = ["La agrupación votó hoy en el pleno.", "El banco cerró sus puertas ayer.",
                  "Corto.", "La agrupación política presentó su informe."]
        english = ["The group voted today in the plenary.", "The bank closed its doors yesterday.", "Short.",
                   "The political party presented its report."]
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "es-en.tgz"
            with tarfile.open(path, "w:gz") as archive:
                for name, lines in (("c.es", target), ("c.en", english)):
                    data = "".join(line + "\n" for line in lines).encode()
                    info = tarfile.TarInfo(name); info.size = len(data)
                    archive.addfile(info, io.BytesIO(data))
            pairs = pack.parallel_pairs(path, "c.es", "c.en")
        self.assertEqual([p.id for p in pairs], ["1", "2", "4"])
        entries = [rich("agrupación", "noun", [sense("group, grouping")]),
                   rich("banco", "noun", [sense("bank"), sense("bench")], forms=[{"form": "bancos"}])]
        entries[1]["senses"][0]["examples"] = [{"text": {"value": f"x{n}"}} for n in range(3)]
        source = {"sourceID": "europarl", "sourceName": "Europarl", "attribution": "EP", "license": "free",
                  "sourceURL": "https://www.statmt.org/europarl/", "members": {"target": "c.es"}}
        stats = pack.link_parallel(entries, pairs, pack.spelling_index(entries), {}, "es", source)
        linked = entries[0]["senses"][0]["examples"]
        self.assertEqual([x["text"]["value"] for x in linked],
                         ["La agrupación votó hoy en el pleno.", "La agrupación política presentó su informe."])
        self.assertEqual(linked[0]["provenance"]["recordID"], "c.es:1")
        self.assertEqual(linked[0]["provenance"]["sourceID"], "europarl")
        self.assertEqual(stats["linked"], 2)
        self.assertEqual(len(entries[1]["senses"][0]["examples"]), 3)  # banco already has three


def essen():
    """German writes the noun Essen ("food") capitalized and the verb essen ("to eat") lowercase."""
    return [rich("Essen", "noun", [sense("food"), sense("meal")], forms=[{"form": "Essens", "tags": ["genitive"]}]),
            rich("essen", "verb", [sense("to eat")], forms=[{"form": "isst", "tags": ["third-person"]}]),
            rich("Brot", "noun", [sense("bread")])]


class CapitalizedWordsTests(unittest.TestCase):
    def test_capitalized_entries_are_indexed_and_counted_only_when_the_language_capitalizes_words(self):
        entries = essen()
        self.assertEqual(pack.spelling_index(entries)["essen"], [1])
        index = pack.spelling_index(entries, capitalized_words=True)
        self.assertEqual((index["essen"], index["essens"], index["brot"]), ([0, 1], [0], [2]))
        acronym = pack.spelling_index([rich("AM", "noun", [sense("acronym")]), rich("am", "contraction", [sense("at the")])],
                                      capitalized_words=True)
        self.assertEqual(acronym["am"], [1])
        ud = {"essen": collections.Counter({("essen", "NOUN"): 30, ("essen", "VERB"): 70})}
        counts, shares = pack.allocate_frequencies(entries, {"essen": 0.001, "isst": 0.0001, "brot": 0.0002}, ud,
                                                   index, capitalized_words=True)
        self.assertAlmostEqual(shares["essen"][0], 0.3)
        self.assertAlmostEqual(counts[1], 0.0008)
        # One entry carries the frequency of both case variants, so frequency bands list essen once.
        self.assertEqual(entries[1]["frequency"], 1100.0)
        self.assertNotIn("frequency", entries[0])
        self.assertEqual(entries[2]["frequency"], 200.0)

    def test_words_link_to_the_entries_spelled_as_they_are_written(self):
        entries = essen()
        written = pack.written_index(entries)
        self.assertEqual(pack.written_candidates("Essen", 1, written), [0])
        self.assertEqual(pack.written_candidates("essen", 2, written), [1])
        self.assertEqual(pack.written_candidates("Essen", 0, written), [0, 1])  # a sentence's first word
        index = pack.spelling_index(entries, capitalized_words=True)
        sentences = [sentence(1, "Das Essen ist kalt.", "The food is cold."),
                     sentence(2, "Wir essen Brot.", "We eat bread."),
                     sentence(3, "Essen ist fertig.", "The meal is ready.")]
        pack.link_tatoeba(entries, sentences, index, {"essen": {0: 0.3, 1: 0.7}}, "de", written)
        food, meal = entries[0]["senses"][:2]
        self.assertEqual([x["text"]["value"] for x in food["examples"]], ["Das Essen ist kalt."])
        self.assertEqual([x["text"]["value"] for x in meal["examples"]], ["Essen ist fertig."])
        self.assertEqual([x["text"]["value"] for x in entries[1]["senses"][0]["examples"]], ["Wir essen Brot."])
        self.assertEqual(entries[2]["senses"][0]["examples"][0]["target"]["exactText"], "Brot")
        # Without the written index, only a capitalized headword links (as a name would): its forms do not.
        plain = essen()
        pack.link_tatoeba(plain, [sentence(4, "Der Duft des Essens.", "The smell of the food.")],
                          pack.spelling_index(plain), {}, "de")
        self.assertEqual(plain[0]["senses"][0]["examples"], [])
        linked = essen()
        pack.link_tatoeba(linked, [sentence(4, "Der Duft des Essens.", "The smell of the food.")],
                          pack.spelling_index(linked, capitalized_words=True), {}, "de", pack.written_index(linked))
        self.assertEqual(linked[0]["senses"][0]["examples"][0]["target"]["exactText"], "Essens")

    def test_wordfreq_is_folded_like_the_index(self):
        folded = pack.folded_wordfreq({"groß": 0.001, "gross": 0.0002, "haus": 0.003})
        self.assertEqual(sorted(folded), ["gross", "haus"])
        self.assertAlmostEqual(folded["gross"], 0.0012)
        self.assertEqual(folded["haus"], 0.003)  # a word the folding keeps has its own value exactly


class EditionPronunciationTests(unittest.TestCase):
    def test_entries_without_ipa_take_another_editions_ipa_for_their_part_of_speech(self):
        records = [{"word": "deutlich", "pos": "adj", "lang_code": "es", "sounds": [{"ipa": "[ˈdɔɪ̯tlɪç]"}, {"audio": "x.ogg"}]},
                   {"word": "dadurch", "pos": "adv", "lang_code": "es", "sounds": [{"ipa": "[daˈdʊʁç]"}, {"ipa": "[ˈdaːdʊʁç]"}]},
                   {"word": "modern", "pos": "adj", "lang_code": "es", "sounds": [{"ipa": "[moˈdɛʁn]"}]},
                   {"word": "modern", "pos": "verb", "lang_code": "es", "sounds": [{"ipa": "[ˈmoːdɐn]"}]},
                   {"word": "Haus", "pos": "noun", "lang_code": "en", "sounds": [{"ipa": "[haʊ̯s]"}]},
                   {"word": "Tag", "pos": "noun", "lang_code": "es", "sounds": [
                       {"ipa": "[taːk]"}, {"ipa": "[ˈtaːɡə]", "tags": ["plural"]}, {"ipa": "[tax]", "tags": ["North-German"]}]},
                   {"word": "casa", "pos": "noun", "lang_code": "es", "sounds": [
                       {"ipa": "/ˈka.zɐ/", "tags": ["Brazil", "IPA"]}, {"ipa": '/"ka.z6/', "tags": ["Brazil", "X-SAMPA"]}]}]
        entries = [rich("deutlich", "adv", [sense("clearly")]), rich("dadurch", "adv", [sense("thereby")]),
                   rich("modern", "verb", [sense("to rot")]), rich("modern", "noun", [sense("x")]),
                   rich("Haus", "noun", [sense("house")]), rich("gut", "adj", [sense("good")], sounds=[{"ipa": "/ɡuːt/"}]),
                   rich("Tag", "noun", [sense("day")]), rich("casa", "noun", [sense("house")])]
        source = {"sourceID": "kaikki-dewiktionary", "sourceName": "German Wiktionary", "attribution": "contributors",
                  "license": "CC BY-SA 4.0", "sourceURL": "https://de.wiktionary.org/wiki/"}
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / "de.jsonl.gz"
            path.write_bytes(gzip.compress("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in records).encode()))
            self.assertEqual(pack.supplement_ipa(entries, path, "es", source), 5)
        ipa = lambda e: [p["representations"][0]["text"]["_0"]["value"] for p in e["pronunciations"]]
        self.assertEqual(ipa(entries[0]), ["[ˈdɔɪ̯tlɪç]"])  # the one record agrees, whatever its part of speech
        self.assertEqual(ipa(entries[1]), ["[daˈdʊʁç]", "[ˈdaːdʊʁç]"])
        self.assertEqual(ipa(entries[2]), ["[ˈmoːdɐn]"])  # the verb's, not the adjective's
        self.assertEqual(ipa(entries[3]), [])  # records that disagree, none a noun
        self.assertEqual(ipa(entries[4]), [])  # another language's record
        self.assertEqual(ipa(entries[5]), ["/ɡuːt/"])
        self.assertEqual(entries[0]["pronunciations"][0]["provenance"]["sourceURL"], "https://de.wiktionary.org/wiki/deutlich")
        # Another form's IPA (the plural Tage) and X-SAMPA are left out; accents label the IPA.
        labelled = lambda e: [(p["representations"][0]["text"]["_0"]["value"], p["label"]) for p in e["pronunciations"]]
        self.assertEqual(labelled(entries[6]), [("[taːk]", "IPA"), ("[tax]", "IPA, North German")])
        self.assertEqual(labelled(entries[7]), [("/ˈka.zɐ/", "IPA, Brazil")])


class DownloadTests(unittest.TestCase):
    def test_pins_then_verifies_and_rejects_changed_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            upstream = root / "upstream.jsonl.gz"
            upstream.write_bytes(gzip.compress(b'{"word": "casa"}\n'))
            lock = root / "lock.json"
            lock.write_text(json.dumps({"files": [{"role": "kaikki", "path": "es/k.jsonl.gz",
                                                   "url": upstream.as_uri(), "validation": "gzip"}]}))
            sources = root / "sources"
            with self.assertRaises(SystemExit):
                downloads.run(lock, sources, verify_only=False, pin=False, minimum_free=0)
            downloads.run(lock, sources, verify_only=False, pin=True, minimum_free=0)
            pinned = json.loads(lock.read_text())["files"][0]
            self.assertEqual(pinned["sha256"], hashlib.sha256(upstream.read_bytes()).hexdigest())
            self.assertEqual(downloads.run(lock, sources, verify_only=True, pin=False, minimum_free=0), 0)
            (sources / "es/k.jsonl.gz").write_bytes(gzip.compress(b"changed\n"))
            with self.assertRaises(SystemExit):
                downloads.run(lock, sources, verify_only=True, pin=False, minimum_free=0)


if __name__ == "__main__":
    unittest.main()
