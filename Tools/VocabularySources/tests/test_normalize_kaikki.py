import bz2
import gzip
import importlib.util
import io
import json
import pathlib
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).parents[1] / "normalize_kaikki.py"
SPEC = importlib.util.spec_from_file_location("normalize_kaikki", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


class KaikkiNormalizerTests(unittest.TestCase):
    def test_preserves_generic_lexical_content_and_scalar_target(self):
        source = {
            "word": "cafe",
            "lang_code": "xy",
            "pos": "noun",
            "forms": [
                {"form": "cafe\u0301", "tags": ["canonical"]},
                {"form": "cafes", "tags": ["plural"], "source": "declension"},
                {"form": "template-name", "tags": ["inflection-template"]},
            ],
            "sounds": [{"ipa": "/kafe/"}],
            "senses": [
                {
                    "id": "source-sense",
                    "glosses": ["a test gloss"],
                    "tags": ["figurative"],
                    "examples": [
                        {
                            "text": "🙂 cafe\u0301 here",
                            "bold_text_offsets": [[2, 7]],
                            "type": "example",
                        }
                    ],
                }
            ],
        }
        result = MODULE.normalize_entry(
            source,
            language="xy",
            definition_language="en",
            line_number=1,
            source_id="source",
            source_name="Source",
            attribution="Attribution",
            license_name="License",
            wiktionary_base_url="https://example.invalid/wiki",
        )

        self.assertEqual(result["canonicalForm"]["text"]["language"], "xy")
        self.assertEqual(result["canonicalForm"]["provenance"]["sourceID"], "source")
        schemes = [item["scheme"] for item in result["pronunciations"]]
        self.assertEqual(schemes, ["orthographic-respelling", "ipa"])
        self.assertTrue(all(item["provenance"]["sourceID"] == "source" for item in result["pronunciations"]))
        self.assertNotIn("template-name", [form["text"]["value"] for form in result["forms"]])
        self.assertTrue(all(form["provenance"]["sourceID"] == "source" for form in result["forms"]))
        example = result["senses"][0]["examples"][0]
        self.assertEqual(example["target"]["exactText"], "cafe\u0301")
        self.assertEqual(example["target"]["scalarRange"], {"location": 2, "length": 5})
        self.assertEqual(result["provenance"]["license"], "License")
        self.assertEqual(result["senses"][0]["definitions"][0]["provenance"]["sourceID"], "source")

    def test_null_source_collections_are_treated_as_empty(self):
        result = MODULE.normalize_entry(
            {"word": "safe", "lang_code": "xy", "forms": None, "sounds": None, "senses": None},
            language="xy",
            definition_language="en",
            line_number=1,
            source_id="source",
            source_name="Source",
            attribution="Attribution",
            license_name="License",
            wiktionary_base_url="https://example.invalid/wiki",
        )
        self.assertEqual(result["forms"], [])
        self.assertEqual(result["pronunciations"], [])
        self.assertEqual(result["senses"], [])

    def test_ambiguous_bold_offsets_do_not_guess_a_target(self):
        example = {"bold_text_offsets": [[0, 3], [4, 7]]}
        self.assertIsNone(MODULE.valid_bold_target(example, "one one"))

    def test_main_filters_language_and_reads_gzip_without_network(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "source.jsonl.gz"
            output = root / "output.jsonl"
            records = [
                {"word": "keep", "lang_code": "aa", "senses": []},
                {"word": "drop", "lang_code": "bb", "senses": []},
            ]
            with gzip.open(source, "wt", encoding="utf-8") as handle:
                for record in records:
                    handle.write(json.dumps(record) + "\n")

            code = MODULE.main(
                ["--input", str(source), "--output", str(output), "--language", "aa"]
            )
            self.assertEqual(code, 0)
            normalized = [json.loads(line) for line in output.read_text().splitlines()]
            self.assertEqual([entry["canonicalForm"]["text"]["value"] for entry in normalized], ["keep"])

    def test_ids_ignore_physical_line_and_semantic_duplicates_are_deduped(self):
        source = {"word": "stable", "lang_code": "xy", "senses": [{"glosses": ["same"]}]}
        self.assertEqual(
            MODULE.stable_entry_id(source, "xy", line_number=1),
            MODULE.stable_entry_id(source, "xy", line_number=999),
        )
        lines = io.StringIO(
            json.dumps(source, ensure_ascii=False, separators=(",", ":"))
            + "\n"
            + json.dumps({"senses": source["senses"], "lang_code": "xy", "word": "stable"})
            + "\n"
        )
        records = list(
            MODULE.normalized_records(
                lines,
                language="xy",
                definition_language="en",
                source_id="source",
                source_name="Source",
                attribution="Attribution",
                license_name="License",
                wiktionary_base_url="https://example.invalid/wiki",
            )
        )
        self.assertEqual(len(records), 1)

    def test_filters_placeholder_forms_and_marks_romanizations_as_another_language(self):
        # A romanization is not a spelling in the entry's language. Lookups filter by
        # COALESCE(form language, entry language), so a missing language made "ja" Ukrainian
        # (ja -> я, my -> ми). An undetermined language keeps it out of them and in the pack.
        result = MODULE.normalize_entry(
            {
                "word": "word",
                "lang_code": "xy",
                "forms": [
                    {"form": "-", "tags": ["inflected"]},
                    {"form": "wurd", "tags": ["romanization"]},
                ],
            },
            language="xy",
            definition_language="en",
            line_number=1,
            source_id="source",
            source_name="Source",
            attribution="Attribution",
            license_name="License",
            wiktionary_base_url="https://example.invalid/wiki",
        )
        self.assertEqual([form["text"]["value"] for form in result["forms"]], ["wurd"])
        self.assertEqual(result["forms"][0]["kind"], "romanization")
        self.assertEqual(result["forms"][0]["text"]["language"], "und-Latn")
        self.assertNotEqual(result["forms"][0]["text"]["language"].split("-")[0], "xy")

    def test_only_combining_mark_codepoints_can_be_stripped(self):
        self.assertEqual(MODULE.parse_codepoint("U+0301"), 0x0301)
        with self.assertRaises(Exception):
            MODULE.parse_codepoint("U+0061")

    def test_tatoeba_bzip2_enrichment_is_bounded_generic_and_scalar_exact(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "source.jsonl.gz"
            corpus = root / "sentences.tsv.bz2"
            output = root / "output.jsonl"
            entry = {
                "word": "cafe",
                "lang_code": "xy",
                "senses": [{"id": "drink", "glosses": ["a cafe"]}],
            }
            with gzip.open(source, "wt", encoding="utf-8") as handle:
                handle.write(json.dumps(entry) + "\n")
            with bz2.open(corpus, "wt", encoding="utf-8") as handle:
                handle.write("10\txyz\t🙂 cafe\u0301 works.\n")
                handle.write("11\txyz\t🙂 cafe\u0301 works.\n")  # exact duplicate content
                handle.write("12\txyz\tAnother cafe\u0301 works.\n")
                handle.write("13\tother\tcafe should be filtered.\n")

            code = MODULE.main(
                [
                    "--input",
                    str(source),
                    "--output",
                    str(output),
                    "--language",
                    "xy",
                    "--tatoeba",
                    str(corpus),
                    "--tatoeba-language",
                    "xyz",
                    "--tatoeba-max-examples",
                    "1",
                    "--strip-combining-codepoint",
                    "U+0301",
                ]
            )
            self.assertEqual(code, 0)
            normalized = json.loads(output.read_text(encoding="utf-8").strip())
            examples = normalized["senses"][0]["examples"]
            self.assertEqual(len(examples), 1)
            example = examples[0]
            self.assertEqual(example["text"], {"value": "🙂 cafe\u0301 works.", "language": "xy"})
            self.assertEqual(example["target"]["exactText"], "cafe\u0301")
            self.assertEqual(example["target"]["scalarRange"], {"location": 2, "length": 5})
            self.assertEqual(example["provenance"]["sourceID"], "tatoeba")
            self.assertEqual(example["provenance"]["recordID"], "10")
            self.assertTrue(example["provenance"]["sourceURL"].endswith("/10"))


OPTIONS = dict(
    language="uk",
    definition_language="en",
    source_id="source",
    source_name="Source",
    attribution="Attribution",
    license_name="License",
    wiktionary_base_url="https://example.invalid/wiki",
)


def lines(*records):
    return [json.dumps(record, ensure_ascii=False) + "\n" for record in records]


def merged(*records):
    plan = MODULE.plan_form_of_merges(lines(*records), **OPTIONS)
    return plan, list(MODULE.normalized_records(lines(*records), form_of_plan=plan, **OPTIONS))


def form_of(word, target, tags, pos="noun", gloss=None, key="form_of"):
    return {
        "word": word,
        "lang_code": "uk",
        "pos": pos,
        "forms": [{"form": word, "tags": ["canonical"]}],
        "senses": [{"tags": ["form-of", *tags], key: [{"word": target}], "glosses": [gloss or f"form of {target}"]}],
    }


def lemma(word, pos="noun", forms=()):
    return {
        "word": word,
        "lang_code": "uk",
        "pos": pos,
        "forms": [{"form": form, "tags": ["declension"]} for form in forms],
        "senses": [{"glosses": [f"meaning of {word}"]}],
    }


def by_word(records):
    result = {}
    for record in records:
        result.setdefault(record["canonicalForm"]["text"]["value"], []).append(record)
    return result


def form_values(record):
    return [form["text"]["value"] for form in record["forms"]]


class FormOfResolutionTests(unittest.TestCase):
    def test_form_of_entry_merges_into_its_lemma_with_sense_tags_as_features(self):
        # The form-of entry comes first: resolution needs the planning pass.
        лісі = form_of("лісі", "ліс", ["locative", "singular"])
        лісі["forms"] = [{"form": "лі́сі", "tags": ["canonical"]}, {"form": "lísi", "tags": ["romanization"]}]
        plan, records = merged(лісі, lemma("ліс", forms=["лі́су"]))

        words = by_word(records)
        self.assertEqual(sorted(words), ["ліс"])
        self.assertEqual(plan.merged, 1)
        added = words["ліс"][0]["forms"][-1]
        self.assertEqual(added["text"], {"value": "лі́сі", "language": "uk"})
        self.assertEqual(added["kind"], "inflected")
        self.assertEqual(
            added["grammaticalFeatures"],
            [{"name": "tag", "value": "locative"}, {"name": "tag", "value": "singular"},
             {"name": "source", "value": "form-of"}],
        )
        self.assertEqual(added["provenance"]["recordID"], MODULE.stable_entry_id(лісі, "uk"))
        self.assertTrue(added["provenance"]["sourceURL"].endswith("/%D0%BB%D1%96%D1%81%D1%96"))

    def test_form_already_listed_by_its_lemma_only_drops_the_entry(self):
        plan, records = merged(
            form_of("руками", "рука́", ["instrumental", "plural"]),
            lemma("рука", forms=["рука́ми", "ру́ки"]),
        )
        self.assertEqual(list(by_word(records)), ["рука"])
        self.assertEqual(form_values(records[0]), ["рука́ми", "ру́ки"])
        self.assertEqual((plan.merged, plan.already_listed), (0, 1))

    def test_same_part_of_speech_is_preferred_and_homographs_stay_ambiguous(self):
        plan, records = merged(
            form_of("лиса", "ли́сий", ["feminine", "nominative", "singular"], pos="adj"),
            form_of("лиса", "лис", ["genitive", "singular"], pos="noun"),
            lemma("лисий", pos="adj"),
            lemma("лис", pos="noun"),
            lemma("лис", pos="name"),
        )
        words = by_word(records)
        self.assertEqual(sorted(words), ["лис", "лисий"])
        self.assertEqual(form_values(words["лисий"][0]), ["лиса"])
        nouns = {record["canonicalForm"]["grammaticalFeatures"][0]["value"]: record for record in words["лис"]}
        self.assertEqual(form_values(nouns["noun"]), ["лиса"])
        self.assertEqual(form_values(nouns["name"]), [])

    def test_other_part_of_speech_is_used_when_no_lemma_shares_it(self):
        _, records = merged(form_of("мене", "я", ["genitive"], pos="pron"), lemma("я", pos="character"))
        self.assertEqual(form_values(by_word(records)["я"][0]), ["мене"])

    def test_alternative_spelling_merges_as_a_variant(self):
        _, records = merged(
            form_of("уже", "вже", ["alternative"], pos="adv", key="alt_of"),
            lemma("вже", pos="adv"),
        )
        self.assertEqual(list(by_word(records)), ["вже"])
        added = records[0]["forms"][0]
        self.assertEqual(added["kind"], "variant")
        self.assertIn({"name": "source", "value": "alt-of"}, added["grammaticalFeatures"])

    def test_derivational_links_keep_their_own_entries(self):
        derived = [
            form_of("лісок", "ліс", ["diminutive"]),
            form_of("лісочок", "ліс", ["endearing", "diminutive"]),
            form_of("литий", "лити", ["passive", "adjectival", "past", "participle"], pos="verb"),
            form_of("лісніше", "лісний", ["comparative"], pos="adj"),
            form_of("ЛЗ", "ліс", ["abbreviation"], key="alt_of"),
            form_of("ліс-", "ліс", ["morpheme"], key="alt_of"),
            form_of("лісниця", "лісник", [], gloss="female equivalent of лісник"),
        ]
        plan, records = merged(*derived, lemma("ліс"), lemma("лити", pos="verb"), lemma("лісний", pos="adj"),
                               lemma("лісник"))
        words = by_word(records)
        for entry in derived:
            self.assertIn(entry["word"], words)
        self.assertEqual(form_values(words["ліс"][0]), [])
        self.assertEqual(plan.derivational, len(derived))
        self.assertEqual(plan.merged_entry_ids, set())

    def test_passive_possessive_aspect_and_gender_partners_are_separate_words(self):
        derived = [
            form_of("вважатися", "вважа́ти", ["passive"], pos="verb"),
            form_of("батьків", "батько", ["masculine", "possessive"], pos="adj", gloss="masculine possessive of батько"),
            form_of("спалахувати", "спалахну́ти", ["imperfective"], pos="verb",
                    gloss="imperfective form of спалахну́ти"),
            form_of("горожанка", "горожа́нин", ["feminine"], gloss="feminine of горожа́нин"),
        ]
        plan, records = merged(*derived, lemma("вважати", pos="verb"), lemma("батько"),
                               lemma("спалахнути", pos="verb"), lemma("горожанин"))
        self.assertEqual(len(by_word(records)), 8)
        self.assertEqual(plan.derivational, 4)

    def test_feminine_inflection_is_not_mistaken_for_a_feminine_noun(self):
        _, records = merged(
            form_of("лиса", "ли́сий", ["feminine", "nominative", "singular"], pos="adj",
                    gloss="feminine nominative singular of ли́сий"),
            lemma("лисий", pos="adj"),
        )
        self.assertEqual(list(by_word(records)), ["лисий"])

    def test_possessive_determiner_spelling_is_not_a_possessive_adjective(self):
        _, records = merged(
            form_of("наший", "наш", ["alternative", "possessive"], pos="adj", key="alt_of",
                    gloss="alternative form of наш"),
            lemma("наш", pos="adj"),
        )
        self.assertEqual(list(by_word(records)), ["наш"])

    def test_a_link_to_another_form_of_entry_reaches_its_lemma(self):
        plan, records = merged(
            form_of("усі", "уве́сь", ["nominative", "plural"], pos="pron"),
            form_of("увесь", "весь", ["alternative"], pos="pron", key="alt_of"),
            lemma("весь", pos="pron"),
        )
        self.assertEqual(list(by_word(records)), ["весь"])
        self.assertEqual(sorted(form_values(records[0])), ["увесь", "усі"])
        self.assertEqual(plan.merged, 2)

    def test_merged_entry_brings_the_forms_it_lists_to_the_lemma(self):
        alternative = form_of("вмирати", "умира́ти", ["alternative"], pos="verb", key="alt_of")
        alternative["forms"] += [
            {"form": "вмира́ючи", "tags": ["adverbial", "present"], "source": "conjugation"},
            {"form": "умира́ю", "tags": ["first-person", "present"], "source": "conjugation"},
            {"form": "vmyráty", "tags": ["romanization"]},
        ]
        plan, records = merged(alternative, lemma("умирати", pos="verb", forms=["умира́ю"]))
        self.assertEqual(list(by_word(records)), ["умирати"])
        forms = records[0]["forms"]
        self.assertEqual(form_values(records[0]), ["умира́ю", "вмирати", "вмира́ючи"])
        self.assertEqual([form["kind"] for form in forms[1:]], ["variant", "inflected"])
        self.assertIn({"name": "source", "value": "alt-of"}, forms[2]["grammaticalFeatures"])
        self.assertEqual(plan.merged, 1)

    def test_form_of_entry_without_its_lemma_is_kept(self):
        plan, records = merged(form_of("ліси", "ліс", ["plural"]), lemma("гай"))
        self.assertEqual(sorted(by_word(records)), ["гай", "ліси"])
        self.assertEqual(plan.missing_target, 1)

    def test_forms_of_an_archaic_pronoun_keep_their_entry_and_join_the_lemma(self):
        сей = lemma("сей", pos="det")
        сей["senses"][0]["tags"] = ["archaic", "demonstrative", "poetic"]
        plan, records = merged(form_of("ся", "сей", ["feminine", "nominative", "singular"], pos="det"), сей)
        words = by_word(records)
        self.assertEqual(sorted(words), ["сей", "ся"], "ся is also the detached reflexive particle.")
        self.assertIn("ся", form_values(words["сей"][0]))
        self.assertEqual(plan.kept_archaic, 1)
        # A lemma with a sense of its own that is not archaic still absorbs its forms.
        plan, records = merged(form_of("ця", "цей", ["feminine"], pos="det"), lemma("цей", pos="det"))
        self.assertEqual(sorted(by_word(records)), ["цей"])
        self.assertEqual(plan.kept_archaic, 0)

    def test_forms_of_an_archaic_noun_merge_into_it(self):
        вуста = lemma("вуста", pos="noun")
        вуста["senses"][0]["tags"] = ["archaic", "plural"]
        plan, records = merged(form_of("вустами", "вуста", ["instrumental", "plural"], pos="noun"), вуста)
        self.assertEqual(list(by_word(records)), ["вуста"], "Only pronouns and determiners keep archaic forms.")
        self.assertIn("вустами", form_values(records[0]))
        self.assertEqual(plan.kept_archaic, 0)

    def test_entry_is_kept_unless_every_sense_finds_its_lemma(self):
        його = {
            "word": "його",
            "lang_code": "uk",
            "pos": "pron",
            "senses": [
                {"tags": ["form-of", "genitive"], "form_of": [{"word": "він"}]},
                {"tags": ["form-of", "genitive"], "form_of": [{"word": "воно́"}]},
            ],
        }
        plan, records = merged(його, lemma("він", pos="pron"))
        self.assertEqual(set(by_word(records)), {"він", "його"})
        self.assertEqual(form_values(by_word(records)["він"][0]), [])

        plan, records = merged(його, lemma("він", pos="pron"), lemma("воно", pos="pron"))
        words = by_word(records)
        self.assertEqual(set(words), {"він", "воно"})
        self.assertEqual(form_values(words["він"][0]), ["його"])
        self.assertEqual(form_values(words["воно"][0]), ["його"])

    def test_entry_with_a_sense_of_its_own_is_not_a_form_of_entry(self):
        mixed = form_of("кола", "коло", ["plural"])
        mixed["senses"].append({"glosses": ["cola"]})
        _, records = merged(mixed, lemma("коло"))
        self.assertEqual(sorted(by_word(records)), ["кола", "коло"])

    def test_target_grammar_labels_are_not_part_of_the_lemma(self):
        self.assertEqual(MODULE.form_of_target("ску́чити pf"), "скучити")
        self.assertEqual(MODULE.form_of_target("ро́бити impf or pf"), "робити")
        self.assertEqual(MODULE.form_of_target("вну́ка f"), "внука")
        self.assertEqual(MODULE.form_of_target("валю́тний фо́нд"), "валютний фонд")
        self.assertEqual(MODULE.form_of_target("м’я́со"), "м'ясо")

    def test_without_a_plan_form_of_entries_are_kept(self):
        records = list(MODULE.normalized_records(
            lines(form_of("лісі", "ліс", ["locative"]), lemma("ліс")), **OPTIONS))
        self.assertEqual(sorted(by_word(records)), ["ліс", "лісі"])

    def test_path_api_and_command_line_merge_by_default(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "source.jsonl.gz"
            with gzip.open(source, "wt", encoding="utf-8") as handle:
                handle.writelines(lines(form_of("м'яса", "м'я́со", ["genitive", "singular"]), lemma("м'ясо")))

            records = list(MODULE.normalized_records_from_path(source, **OPTIONS))
            self.assertEqual(list(by_word(records)), ["м'ясо"])
            self.assertEqual(form_values(records[0]), ["м'яса"])

            for flags, expected in (([], ["м'ясо"]), (["--keep-form-of-entries"], ["м'ясо", "м'яса"])):
                output = root / f"output{len(flags)}.jsonl"
                self.assertEqual(
                    MODULE.main(["--input", str(source), "--output", str(output), "--language", "uk", *flags]), 0)
                written = [json.loads(line) for line in output.read_text(encoding="utf-8").splitlines()]
                self.assertEqual(sorted(by_word(written)), sorted(expected))


def pronoun_row(form, case, *identity):
    return {"form": form, "tags": [case, "personal", "pronoun", *identity], "source": "declension"}


# The shared Wiktionary table that every Ukrainian personal pronoun entry lists.
PRONOUN_TABLE = [
    {"form": "no-table-tags", "source": "declension", "tags": ["table-tags"]},
    pronoun_row("я", "nominative", "first-person", "singular"),
    pronoun_row("мене́", "genitive", "first-person", "singular"),
    pronoun_row("мені́", "dative", "first-person", "singular"),
    pronoun_row("ти", "nominative", "informal", "second-person", "singular"),
    pronoun_row("тобі́", "dative", "informal", "second-person", "singular"),
    pronoun_row("Ви", "nominative", "formal", "second-person", "singular"),
    pronoun_row("Вам", "dative", "formal", "second-person", "singular"),
    pronoun_row("він", "nominative", "masculine", "singular", "third-person"),
    pronoun_row("його́", "genitive", "masculine", "singular", "third-person"),
    pronoun_row("ним", "instrumental", "masculine", "singular", "third-person"),
    pronoun_row("воно́", "nominative", "neuter", "singular", "third-person"),
    pronoun_row("ним", "instrumental", "neuter", "singular", "third-person"),
    pronoun_row("ми", "nominative", "first-person", "plural"),
    pronoun_row("нас", "genitive", "first-person", "plural"),
    pronoun_row("ви", "nominative", "plural", "second-person"),
    pronoun_row("вас", "genitive", "plural", "second-person"),
    pronoun_row("-", "nominative", "reflexive"),
    pronoun_row("себе́", "genitive", "reflexive"),
    pronoun_row("собі́", "dative", "reflexive"),
]


class PronounTableTests(unittest.TestCase):
    def forms_of(self, word, extra=()):
        source = {
            "word": word,
            "lang_code": "uk",
            "pos": "pron",
            "forms": [{"form": "ja", "tags": ["romanization"]}, *extra, *PRONOUN_TABLE],
            "senses": [{"glosses": [word]}],
        }
        result = MODULE.normalize_entry(source, line_number=1, **OPTIONS)
        return [form["text"]["value"] for form in result["forms"] if form["kind"] != "romanization"]

    def test_a_personal_pronoun_keeps_only_its_own_row(self):
        self.assertEqual(self.forms_of("я"), ["я", "мене́", "мені́"])
        self.assertEqual(self.forms_of("ти"), ["ти", "тобі́"])
        self.assertEqual(self.forms_of("ми"), ["ми", "нас"])
        self.assertEqual(self.forms_of("він"), ["він", "його́", "ним"])
        self.assertEqual(self.forms_of("воно"), ["воно́", "ним"])

    def test_case_tells_the_formal_singular_row_from_the_plural(self):
        self.assertEqual(self.forms_of("ви"), ["ви", "вас"])

    def test_a_row_without_a_nominative_belongs_to_its_listed_headword(self):
        self.assertEqual(self.forms_of("себе"), ["себе́", "собі́"])

    def test_an_oblique_form_entry_keeps_none_of_the_table(self):
        self.assertEqual(self.forms_of("його"), [])

    def test_forms_outside_the_pronoun_table_are_untouched(self):
        extra = [{"form": "мя", "tags": ["alternative"]}, {"form": "мною", "tags": ["instrumental"]}]
        self.assertEqual(self.forms_of("я", extra), ["мя", "мною", "я", "мене́", "мені́"])

    def test_adjective_paradigms_with_several_nominatives_are_untouched(self):
        source = {
            "word": "лисий",
            "lang_code": "uk",
            "pos": "adj",
            "forms": [
                {"form": "ли́сий", "tags": ["masculine", "nominative", "singular"], "source": "declension"},
                {"form": "ли́са", "tags": ["feminine", "nominative", "singular"], "source": "declension"},
                {"form": "ли́се", "tags": ["neuter", "nominative", "singular"], "source": "declension"},
                {"form": "ли́сі", "tags": ["nominative", "plural"], "source": "declension"},
            ],
        }
        result = MODULE.normalize_entry(source, line_number=1, **OPTIONS)
        self.assertEqual(form_values(result), ["ли́сий", "ли́са", "ли́се", "ли́сі"])


if __name__ == "__main__":
    unittest.main()
