#!/usr/bin/env python3
"""Normalize a local Kaikki/Wiktextract JSONL export for NeoAnki.

This program performs no network access. Inputs may be plain JSONL or gzip-compressed
JSONL. Output is newline-delimited NeoAnkiVocabularyKit LexicalEntry JSON.

Form-of resolution needs two passes over the input, because a form-of entry (лісі, "locative
singular of ліс") can come before or after its lemma:

- `plan_form_of_merges(lines, language=...)` is the first pass. It finds entries whose senses
  are all inflections or alternative spellings of another entry, and returns a `FormOfPlan`.
- `normalized_records(lines, form_of_plan=plan, ...)` is the second pass. It drops each planned
  form-of entry and adds its spelling, with its sense tags as features, and the forms it lists to
  the lemma entries (kind `inflected` for form-of, `variant` for alt-of).
- `normalized_records_from_path(path, ...)` opens a .jsonl or .jsonl.gz file twice and does both.
  It accepts the same keyword arguments as `normalized_records`.

Without a plan, `normalized_records` streams in one pass and keeps form-of entries as before.
Derivational links (diminutives, participles, comparatives, abbreviations, and so on) name a
separate word, so they stay separate entries. So does a form-of entry whose target is missing.
"""

from __future__ import annotations

import argparse
import bz2
import gzip
import hashlib
import json
import pathlib
import sys
import unicodedata
import urllib.parse
from collections.abc import Iterable, Iterator
from typing import Any, NamedTuple, TextIO


STRUCTURAL_FORM_TAGS = {"table-tags", "inflection-template", "class"}
PLACEHOLDER_FORMS = {"-"}
# A romanization is a Latin transliteration, not a spelling in the entry's language. It keeps an
# undetermined language subtag, so lookups that filter by the entry's language skip it (the
# resolvers read COALESCE(form language, entry language)), while it stays in the pack's data.
ROMANIZATION_LANGUAGE = "und-Latn"
ROMANIZATION_LANGUAGE_OTHER_SCRIPT = "und"
# Tags that identify whose row a form is in a Wiktionary personal-pronoun table. The table of
# every personal pronoun lists all persons (я, ти, він, ... with their cases); an entry keeps only
# the row of its own headword.
PRONOUN_IDENTITY_TAGS = frozenset(
    {
        "first-person",
        "second-person",
        "third-person",
        "singular",
        "plural",
        "masculine",
        "feminine",
        "neuter",
        "formal",
        "informal",
        "reflexive",
    }
)
# Sense tags of a form-of/alt-of link that names a different word, not a form of the same one.
DERIVATIONAL_LINK_TAGS = frozenset(
    {
        "diminutive",
        "endearing",
        "augmentative",
        "participle",
        "adverbial",
        "comparative",
        "superlative",
        "noun-from-verb",
        "passive",
        "abbreviation",
        "initialism",
        "acronym",
        "clipping",
        "ellipsis",
        "contraction",
        "morpheme",
    }
)
# Glosses of derivational links that Wiktextract leaves without a tag (or with a tag that real
# inflections share, such as "feminine" or "perfective").
DERIVATIONAL_GLOSS_PREFIXES = (
    "female equivalent of",
    "male equivalent of",
    "feminine of",
    "masculine of",
    "perfective form of",
    "imperfective form of",
)
# Gloss phrases of derived adjectives: "masculine possessive of батько", "relational of Богдан".
# The tag alone is not enough: possessive determiners (наший, alternative form of наш) share it.
DERIVATIONAL_GLOSS_PHRASES = ("possessive of ", "relational of ")
# Words after a form-of target that are grammar labels, not part of the lemma: "ску́чити pf",
# "вну́ка f", "ро́бити impf or pf".
TARGET_LABEL_WORDS = frozenset({"pf", "impf", "or", "f", "m", "n", "pl", "sg", "pers", "inan", "anim"})
FORM_OF_LABEL_TAGS = frozenset({"form-of", "alt-of"})
# A quotation's reference kept as its attribution is cut to this length (some name whole editions).
MAX_REFERENCE_CODEPOINTS = 600
MAX_TATOEBA_TOKENS_PER_SENTENCE = 512
MAX_TATOEBA_SENTENCE_CODEPOINTS = 10_000


class CorpusOccurrence(NamedTuple):
    sentence_id: str
    text: str
    target_start: int
    target_length: int
    target_text: str


def list_value(value: Any) -> list[Any]:
    """Treat missing or malformed collection fields as empty source data."""
    return value if isinstance(value, list) else []


def localized(value: str, language: str | None = None) -> dict[str, Any]:
    result: dict[str, Any] = {"value": value}
    if language:
        result["language"] = language
    return result


def provenance(
    *,
    source_id: str,
    source_name: str,
    record_id: str,
    attribution: str,
    license_name: str,
    source_url: str,
) -> dict[str, str]:
    return {
        "sourceID": source_id,
        "sourceName": source_name,
        "recordID": record_id,
        "attribution": attribution,
        "license": license_name,
        "sourceURL": source_url,
    }


def content_digest(value: Any) -> str:
    return hashlib.sha256(
        json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    ).hexdigest()[:24]


def stable_entry_id(source: dict[str, Any], language: str, line_number: int | None = None) -> str:
    # `line_number` remains accepted for adapter API compatibility but never participates in identity.
    digest = content_digest({"language": language, "source": source})
    return f"kaikki:{language}:{digest}"


def stable_id(kind: str, value: Any) -> str:
    return f"{kind}-{content_digest(value)}"


def parse_codepoint(value: str) -> int:
    normalized = value.strip().upper()
    if normalized.startswith("U+"):
        normalized = normalized[2:]
    elif normalized.startswith("0X"):
        normalized = normalized[2:]
    try:
        result = int(normalized, 16)
    except ValueError as error:
        raise argparse.ArgumentTypeError(f"invalid Unicode codepoint: {value}") from error
    if result < 0 or result > 0x10FFFF or 0xD800 <= result <= 0xDFFF:
        raise argparse.ArgumentTypeError(f"invalid Unicode scalar codepoint: {value}")
    if not unicodedata.category(chr(result)).startswith("M"):
        raise argparse.ArgumentTypeError(f"codepoint is not a Unicode combining mark: {value}")
    return result


def lookup_token(value: str, stripped_codepoints: frozenset[int]) -> str:
    decomposed = unicodedata.normalize("NFD", value)
    stripped = "".join(character for character in decomposed if ord(character) not in stripped_codepoints)
    return unicodedata.normalize("NFC", stripped).casefold()


def unicode_word_tokens(text: str) -> Iterator[tuple[int, int, str]]:
    """Yield scalar offsets for letter/number words with marks and connector punctuation."""
    start: int | None = None
    for index, character in enumerate(text):
        category = unicodedata.category(character)
        is_start = category[0] in {"L", "N"}
        is_continue = is_start or category[0] == "M" or category == "Pc"
        if start is None:
            if is_start:
                start = index
        elif not is_continue:
            yield start, index - start, text[start:index]
            start = index if is_start else None
    if start is not None:
        yield start, len(text) - start, text[start:]


def build_tatoeba_index(
    path: pathlib.Path,
    *,
    corpus_language: str,
    stripped_codepoints: frozenset[int],
    maximum_sentences: int,
    maximum_examples_per_token: int,
) -> dict[str, list[CorpusOccurrence]]:
    if maximum_sentences <= 0 or maximum_examples_per_token <= 0:
        raise ValueError("Tatoeba limits must be positive")
    result: dict[str, list[CorpusOccurrence]] = {}
    seen_sentence_digests: set[str] = set()
    accepted_sentences = 0
    with open_bzip2_or_text(path) as source:
        for line_number, line in enumerate(source, start=1):
            if accepted_sentences >= maximum_sentences:
                break
            columns = line.rstrip("\r\n").split("\t", 2)
            if len(columns) != 3:
                raise ValueError(f"Tatoeba line {line_number}: expected ID, language, and sentence")
            sentence_id, language, text = columns
            if language != corpus_language:
                continue
            if not sentence_id or not text or len(text) > MAX_TATOEBA_SENTENCE_CODEPOINTS:
                continue
            sentence_digest = content_digest({"language": language, "text": text})
            if sentence_digest in seen_sentence_digests:
                continue
            seen_sentence_digests.add(sentence_digest)
            tokens = list(unicode_word_tokens(text))
            if not tokens or len(tokens) > MAX_TATOEBA_TOKENS_PER_SENTENCE:
                continue
            accepted_sentences += 1
            seen_keys: set[str] = set()
            for start, length, token in tokens:
                key = lookup_token(token, stripped_codepoints)
                if not key or key in seen_keys:
                    continue
                seen_keys.add(key)
                bucket = result.setdefault(key, [])
                if len(bucket) < maximum_examples_per_token:
                    bucket.append(CorpusOccurrence(sentence_id, text, start, length, token))
    return result


def is_lexical_surface(value: Any) -> bool:
    return (
        isinstance(value, str)
        and bool(value.strip())
        and value.strip() not in PLACEHOLDER_FORMS
        and any(character.isalnum() for character in value)
    )


def lemma_key(value: str) -> str:
    """A spelling without stress marks and with one apostrophe, keeping case: ли́сий → лисий."""
    decomposed = unicodedata.normalize("NFD", value.strip())
    stripped = "".join(character for character in decomposed if character not in "\u0300\u0301")
    return unicodedata.normalize("NFC", stripped).replace("\u2019", "'").replace("\u02bc", "'")


def written_key(value: str) -> str:
    """A spelling as written, with one apostrophe and keeping case and accents: parlò, not parlo."""
    return unicodedata.normalize("NFC", value.strip()).replace("\u2019", "'").replace("\u02bc", "'")


def string_tags(value: Any) -> list[str]:
    return [tag for tag in value if isinstance(tag, str) and tag] if isinstance(value, list) else []


def romanization_language(value: str) -> str:
    letters = [character for character in value if character.isalpha()]
    if letters and all("LATIN" in unicodedata.name(character, "") for character in letters):
        return ROMANIZATION_LANGUAGE
    return ROMANIZATION_LANGUAGE_OTHER_SCRIPT


def personal_pronoun_identity(tags: Iterable[str]) -> frozenset[str] | None:
    """The row of a personal-pronoun table form (person, number, gender, register), or None."""
    tag_set = set(tags)
    if not {"personal", "pronoun"} <= tag_set:
        return None
    return frozenset(tag_set & PRONOUN_IDENTITY_TAGS)


def own_pronoun_rows(word: str, source_forms: list[dict[str, Any]]) -> set[frozenset[str]]:
    """The pronoun-table rows that belong to the headword itself.

    A row is the headword's own when its nominative is the headword (я, ми, ти, вона). A row with
    no nominative (себе: "-") is the headword's when one of its forms is the headword. Entries for
    oblique forms (його, її, їх) have no own row: their table is the paradigm of other lemmas.
    """
    rows: dict[frozenset[str], list[tuple[str, list[str]]]] = {}
    for source_form in source_forms:
        tags = string_tags(source_form.get("tags"))
        identity = personal_pronoun_identity(tags)
        value = source_form.get("form")
        if identity is not None and isinstance(value, str):
            rows.setdefault(identity, []).append((value, tags))
    key = lemma_key(word)
    own = set()
    for identity, forms in rows.items():
        nominatives = [value for value, tags in forms if "nominative" in tags and is_lexical_surface(value)]
        if nominatives:
            if any(lemma_key(value) == key for value in nominatives):
                own.add(identity)
        elif any(lemma_key(value) == key for value, _ in forms):
            own.add(identity)
    return own


class SourceForm(NamedTuple):
    value: str
    tags: list[str]
    source_kind: str | None
    roman: str | None


def lexical_source_forms(source: dict[str, Any]) -> list[SourceForm]:
    """The forms of a Kaikki entry worth keeping, without duplicates, in source order.

    Drops placeholders, table structure, and the rows of a personal-pronoun table that belong to
    other pronouns.
    """
    source_forms = [form for form in list_value(source.get("forms")) if isinstance(form, dict)]
    word = source.get("word") if isinstance(source.get("word"), str) else ""
    own_rows: set[frozenset[str]] | None = None
    result: list[SourceForm] = []
    seen: set[tuple[str, tuple[str, ...], str | None, str | None]] = set()
    for source_form in source_forms:
        value = source_form.get("form")
        form_tags = string_tags(source_form.get("tags"))
        if not is_lexical_surface(value) or STRUCTURAL_FORM_TAGS.intersection(form_tags):
            continue
        identity = personal_pronoun_identity(form_tags)
        if identity is not None:
            if own_rows is None:
                own_rows = own_pronoun_rows(word, source_forms)
            if identity not in own_rows:
                continue
        source_kind = source_form.get("source") if isinstance(source_form.get("source"), str) else None
        roman = source_form.get("roman") if isinstance(source_form.get("roman"), str) else None
        key = (value, tuple(sorted(form_tags)), source_kind, roman)
        if key in seen:
            continue
        seen.add(key)
        result.append(SourceForm(value, form_tags, source_kind, roman))
    return result


def traits(tags: Iterable[str], source_name: str | None = None, roman: str | None = None) -> list[dict[str, str]]:
    result = [{"name": "tag", "value": tag} for tag in tags if isinstance(tag, str) and tag]
    if source_name:
        result.append({"name": "source", "value": source_name})
    if roman:
        result.append({"name": "romanization", "value": roman})
    return result


def sound_label(sound: dict[str, Any]) -> str:
    """ "IPA", or "IPA, " and the sound's accent tags and note ("IPA, Spain", "IPA, Latin America")."""
    names = [tag.replace("-", " ") for tag in string_tags(sound.get("tags")) + string_tags(sound.get("raw_tags"))]
    if isinstance(sound.get("note"), str) and sound["note"].strip():
        names.append(sound["note"].strip())
    names = list(dict.fromkeys(names))
    return "IPA, " + ", ".join(names) if names else "IPA"


def text_representation(value: str, language: str | None) -> dict[str, Any]:
    return {"text": {"_0": localized(value, language)}}


def valid_bold_target(example: dict[str, Any], text: str) -> dict[str, Any] | None:
    offsets = example.get("bold_text_offsets")
    if not isinstance(offsets, list) or len(offsets) != 1:
        return None
    pair = offsets[0]
    if (
        not isinstance(pair, list)
        or len(pair) != 2
        or not all(isinstance(value, int) and not isinstance(value, bool) for value in pair)
    ):
        return None
    start, end = pair
    if start < 0 or end <= start or end > len(text):
        return None
    exact = text[start:end]
    if not exact:
        return None
    return {"exactText": exact, "scalarRange": {"location": start, "length": end - start}}


def normalize_entry(
    source: dict[str, Any],
    *,
    language: str,
    definition_language: str | None,
    line_number: int,
    source_id: str,
    source_name: str,
    attribution: str,
    license_name: str,
    wiktionary_base_url: str,
    example_translation_language: str | None = None,
    example_references: bool = False,
    labelled_pronunciations: bool = False,
) -> dict[str, Any] | None:
    """One Kaikki record as a LexicalEntry, or None for another language or a non-word.

    The keyword options default to the original output. `example_translation_language` keeps a
    usage example's translation (Kaikki `translation`, formerly `english`) as a translation in that
    language; `example_references` keeps a quotation's reference ("1605, Miguel de Cervantes, ...")
    as its provenance attribution; `labelled_pronunciations` labels IPA by its accent tags and note
    ("IPA, Spain") and keeps the same IPA once per label.
    """
    if source.get("lang_code") != language:
        return None
    word = source.get("word")
    if not is_lexical_surface(word):
        return None

    entry_id = stable_entry_id(source, language, line_number)
    page_url = wiktionary_base_url.rstrip("/") + "/" + urllib.parse.quote(word, safe="")
    entry_provenance = provenance(
        source_id=source_id,
        source_name=source_name,
        record_id=entry_id,
        attribution=attribution,
        license_name=license_name,
        source_url=page_url,
    )
    pos = source.get("pos")
    canonical_traits = []
    if isinstance(pos, str) and pos:
        canonical_traits.append({"name": "partOfSpeech", "value": pos})

    normalized_forms: list[dict[str, Any]] = []
    annotated_canonical_forms: list[tuple[str, str]] = []
    for value, form_tags, source_kind, roman in lexical_source_forms(source):
        form_id = stable_id(
            "form",
            {"value": value, "tags": sorted(form_tags), "source": source_kind, "roman": roman},
        )
        kind = "canonical" if "canonical" in form_tags else "romanization" if "romanization" in form_tags else "inflected"
        normalized_forms.append(
            {
                "id": form_id,
                "text": localized(value, romanization_language(value) if kind == "romanization" else language),
                "kind": kind,
                "grammaticalFeatures": traits(
                    form_tags,
                    source_kind,
                    roman,
                ),
                "provenance": entry_provenance,
            }
        )
        if "canonical" in form_tags and value != word:
            annotated_canonical_forms.append((form_id, value))

    pronunciations: list[dict[str, Any]] = []
    seen_pronunciations: set[tuple[str, str]] = set()
    for form_id, value in annotated_canonical_forms:
        key = ("orthographic-respelling", value)
        if key in seen_pronunciations:
            continue
        seen_pronunciations.add(key)
        pronunciations.append(
            {
                "id": stable_id("pronunciation", {"scheme": "orthographic-respelling", "value": value}),
                "scheme": "orthographic-respelling",
                "label": "Canonical annotated spelling",
                "representations": [text_representation(value, language)],
                "formIDs": ["canonical"],
                "senseIDs": [],
                "provenance": entry_provenance,
            }
        )
    for sound in list_value(source.get("sounds")):
        if not isinstance(sound, dict):
            continue
        ipa = sound.get("ipa")
        label = sound_label(sound) if labelled_pronunciations else "IPA"
        identity = ("ipa", ipa) if label == "IPA" else ("ipa", f"{label}\n{ipa}")
        if not isinstance(ipa, str) or not ipa or identity in seen_pronunciations:
            continue
        seen_pronunciations.add(identity)
        pronunciations.append(
            {
                "id": stable_id("pronunciation", {"scheme": "ipa", "value": ipa} if label == "IPA"
                                else {"scheme": "ipa", "value": ipa, "label": label}),
                "scheme": "ipa",
                "label": label,
                "representations": [text_representation(ipa, None)],
                "formIDs": ["canonical"],
                "senseIDs": [],
                "provenance": entry_provenance,
            }
        )

    normalized_senses: list[dict[str, Any]] = []
    seen_senses: set[str] = set()
    for source_sense in list_value(source.get("senses")):
        if not isinstance(source_sense, dict):
            continue
        source_sense_id = source_sense.get("id") if isinstance(source_sense.get("id"), str) else None
        sense_id = stable_id("sense", source_sense_id or source_sense)
        if sense_id in seen_senses:
            continue
        seen_senses.add(sense_id)
        sense_record_id = source_sense_id or f"{entry_id}:{sense_id}"
        sense_provenance = provenance(
            source_id=source_id,
            source_name=source_name,
            record_id=sense_record_id,
            attribution=attribution,
            license_name=license_name,
            source_url=page_url,
        )
        definitions = []
        seen_glosses: set[str] = set()
        for gloss in list_value(source_sense.get("glosses")):
            if isinstance(gloss, str) and gloss:
                definition_id = stable_id("definition", {"sense": sense_id, "text": gloss})
                if definition_id in seen_glosses:
                    continue
                seen_glosses.add(definition_id)
                definitions.append(
                    {
                        "id": definition_id,
                        "text": localized(gloss, definition_language),
                        "provenance": sense_provenance,
                    }
                )
        examples = []
        seen_examples: set[str] = set()
        for source_example in list_value(source_sense.get("examples")):
            if not isinstance(source_example, dict):
                continue
            text = source_example.get("text")
            if not isinstance(text, str) or not text:
                continue
            example_id = stable_id("example", {"sense": sense_id, "source": source_example})
            if example_id in seen_examples:
                continue
            seen_examples.add(example_id)
            example: dict[str, Any] = {
                "id": example_id,
                "text": localized(text, language),
                "provenance": sense_provenance,
            }
            target = valid_bold_target(source_example, text)
            if target is not None:
                example["target"] = target
            if example_translation_language:
                translation = source_example.get("translation") or source_example.get("english")
                if isinstance(translation, str) and translation.strip():
                    example["translations"] = [localized(translation.strip(), example_translation_language)]
            reference = source_example.get("ref")
            if example_references and isinstance(reference, str) and reference.strip():
                example["provenance"] = {**sense_provenance, "attribution": reference.strip()[:MAX_REFERENCE_CODEPOINTS]}
            examples.append(example)
        labels = []
        for key in ("tags", "raw_tags"):
            value = source_sense.get(key, [])
            if isinstance(value, list):
                labels.extend(tag for tag in value if isinstance(tag, str) and tag)
        normalized_senses.append(
            {
                "id": sense_id,
                "definitions": definitions,
                "examples": examples,
                "labels": list(dict.fromkeys(labels)),
                "provenance": sense_provenance,
            }
        )

    return {
        "id": entry_id,
        "language": language,
        "canonicalForm": {
            "id": "canonical",
            "text": localized(word, language),
            "kind": "lemma",
            "grammaticalFeatures": canonical_traits,
            "provenance": entry_provenance,
        },
        "forms": normalized_forms,
        "pronunciations": pronunciations,
        "senses": normalized_senses,
        "provenance": entry_provenance,
    }


class PlannedForm(NamedTuple):
    """A spelling that a form-of entry contributes to a lemma entry."""

    value: str
    tags: tuple[str, ...]
    kind: str  # "inflected" or "variant"
    link: str  # "form-of" or "alt-of": how the entry named its lemma
    source_word: str  # the form-of entry's headword, for provenance
    source_record_id: str


class FormOfPlan:
    """The result of `plan_form_of_merges`, consumed by `normalized_records(form_of_plan=...)`.

    `merged_entry_ids` are the form-of entries that are dropped; `additions` maps a lemma entry's
    ID to the spellings it gains. The counts describe the decision for every form-of-only entry:
    merged (the lemma gained a spelling), already_listed (the lemma had them all), and the kept
    ones: derivational and missing_target. kept_archaic counts merged entries that are also kept
    because every lemma they name is an archaic pronoun or determiner (see `plan_form_of_merges`).
    """

    def __init__(self) -> None:
        # A plain class: the fixture builder loads this file without registering it as a module,
        # which @dataclass needs on Python 3.9.
        self.merged_entry_ids: set[str] = set()
        self.additions: dict[str, list[PlannedForm]] = {}
        self.merged = 0
        self.already_listed = 0
        self.derivational = 0
        self.missing_target = 0
        self.kept_archaic = 0


def form_of_target(value: Any) -> str | None:
    """The lemma a form-of link names, without stress or trailing grammar labels."""
    if not isinstance(value, str) or not value.strip():
        return None
    words = value.split()
    while len(words) > 1 and words[-1] in TARGET_LABEL_WORDS:
        words.pop()
    return lemma_key(" ".join(words))


class FormOfLink(NamedTuple):
    targets: tuple[str, ...]
    tags: tuple[str, ...]
    kind: str


def form_of_links(source: dict[str, Any]) -> list[FormOfLink] | None:
    """The links of an entry whose every sense is a form-of/alt-of link, else None."""
    senses = [sense for sense in list_value(source.get("senses")) if isinstance(sense, dict)]
    if not senses:
        return None
    links = []
    for sense in senses:
        form_of = [item for item in list_value(sense.get("form_of")) if isinstance(item, dict)]
        alt_of = [item for item in list_value(sense.get("alt_of")) if isinstance(item, dict)]
        targets = tuple(
            dict.fromkeys(target for item in form_of or alt_of if (target := form_of_target(item.get("word"))))
        )
        if not targets:
            return None
        tags = tuple(tag for tag in string_tags(sense.get("tags")) if tag not in FORM_OF_LABEL_TAGS)
        links.append(FormOfLink(targets, tags, "inflected" if form_of else "variant"))
    return links


def is_derivational(source: dict[str, Any], derivational_tags: frozenset[str] = DERIVATIONAL_LINK_TAGS) -> bool:
    for sense in list_value(source.get("senses")):
        if not isinstance(sense, dict):
            continue
        if derivational_tags.intersection(string_tags(sense.get("tags"))):
            return True
        glosses = [gloss.casefold() for gloss in string_tags(sense.get("glosses"))]
        if any(
            gloss.startswith(DERIVATIONAL_GLOSS_PREFIXES) or any(phrase in gloss for phrase in DERIVATIONAL_GLOSS_PHRASES)
            for gloss in glosses
        ):
            return True
    return False


ARCHAIC_SENSE_TAGS = frozenset({"archaic", "obsolete"})
# Parts of speech whose archaic forms are short function words that modern text uses otherwise
# (ся, сих of сей). Archaic nouns, verbs, and adjectives (вуста, агнець) still absorb their forms.
ARCHAIC_KEPT_POS = frozenset({"pron", "det"})


def is_archaic_only(source: dict[str, Any]) -> bool:
    """Whether every sense of a non-form-of entry is tagged archaic or obsolete (сей "this")."""
    senses = [sense for sense in list_value(source.get("senses")) if isinstance(sense, dict)]
    return bool(senses) and all(ARCHAIC_SENSE_TAGS.intersection(string_tags(sense.get("tags"))) for sense in senses)


def plan_form_of_merges(
    source: Iterable[str],
    *,
    language: str,
    derivational_tags: frozenset[str] | None = None,
    merge_into_derivational: bool = False,
    written_spellings: bool = False,
    **_: Any,
) -> FormOfPlan:
    """First pass: decide which form-of entries merge into which lemma entries.

    An entry merges when every sense is an inflection (`form_of`) or alternative spelling
    (`alt_of`) of a lemma that exists as a non-form-of entry with the same spelling (stress
    ignored; same case first, then any case). Among those, lemmas with the entry's part of speech
    are preferred. A link to another merging entry (усі → уве́сь → весь) is followed to its lemma.
    Each lemma gains the entry's spelling and the forms the entry lists (ввесь brings its own
    declension to весь), except the ones it already lists. Derivational links and links whose
    lemma is missing keep their entry. So do forms of pronouns and determiners that are only
    archaic (ся, сих of сей), which also gain the spelling: the word stays ambiguous between the
    two. Forms of other archaic lemmas (вустами of вуста) merge as usual.

    Two options adapt the plan to a language. `derivational_tags` replaces DERIVATIONAL_LINK_TAGS:
    without "participle", a Spanish past participle (juzgado, "past participle of juzgar") and its
    gender and number forms merge into the verb, whose conjugation already lists them. With
    `merge_into_derivational`, a kept derivational entry is a lemma that its own forms merge into
    (muchísima, "feminine singular of muchísimo", joins the superlative muchísimo).
    `written_spellings` is for a language whose accents are spelling, not stress marks, while
    Wiktionary's conjugation tables mark stress (Italian pàrlo, facévo for parlo, facevo): a form-of
    entry then contributes its headword as written, and a lemma already lists a spelling only when
    it is spelled exactly alike, so parlo joins parlare beside pàrlo.

    Extra keyword arguments (the options of `normalized_records`) are accepted and ignored, so
    callers can pass one set of options to both passes.
    """
    derivational_tags = DERIVATIONAL_LINK_TAGS if derivational_tags is None else derivational_tags
    listed_key = written_key if written_spellings else lemma_key
    lemmas: dict[str, list[tuple[str, str | None]]] = {}
    lemmas_folded: dict[str, list[tuple[str, str | None]]] = {}
    archaic_ids: set[str] = set()
    listed: dict[str, set[str]] = {}
    candidates: list[tuple[str, str, str | None, str, list[FormOfLink], list[SourceForm]]] = []
    seen_ids: set[str] = set()
    plan = FormOfPlan()
    for line_number, line in enumerate(source, start=1):
        if not line.strip():
            continue
        try:
            raw = json.loads(line)
        except json.JSONDecodeError as error:
            raise ValueError(f"line {line_number}: malformed JSON: {error}") from error
        if not isinstance(raw, dict) or raw.get("lang_code") != language:
            continue
        word = raw.get("word")
        if not is_lexical_surface(word):
            continue
        entry_id = stable_entry_id(raw, language)
        if entry_id in seen_ids:
            continue
        seen_ids.add(entry_id)
        pos = raw.get("pos") if isinstance(raw.get("pos"), str) else None
        links = form_of_links(raw)
        if links is not None:
            if is_derivational(raw, derivational_tags):
                plan.derivational += 1
                if merge_into_derivational:
                    key = lemma_key(word)
                    lemmas.setdefault(key, []).append((entry_id, pos))
                    lemmas_folded.setdefault(key.casefold(), []).append((entry_id, pos))
                    listed[entry_id] = {listed_key(word)} | {listed_key(form.value) for form in lexical_source_forms(raw)}
                continue
            forms = lexical_source_forms(raw)
            spelling = word if written_spellings else next(
                (form.value for form in forms if "canonical" in form.tags and lemma_key(form.value) == lemma_key(word)),
                word,
            )
            listed_forms = [
                form for form in forms if "romanization" not in form.tags and listed_key(form.value) != listed_key(word)
            ]
            candidates.append((entry_id, word, pos, spelling, links, listed_forms))
            continue
        key = lemma_key(word)
        if pos in ARCHAIC_KEPT_POS and is_archaic_only(raw):
            archaic_ids.add(entry_id)
        lemmas.setdefault(key, []).append((entry_id, pos))
        lemmas_folded.setdefault(key.casefold(), []).append((entry_id, pos))
        listed[entry_id] = {listed_key(word)} | {listed_key(form.value) for form in lexical_source_forms(raw)}

    # Form-of entries by headword, to follow a link that names another form-of entry.
    linked: dict[str, list[tuple[str | None, list[FormOfLink]]]] = {}
    for _, word, pos, _, links, _ in candidates:
        linked.setdefault(lemma_key(word), []).append((pos, links))

    def lemma_ids(target: str, pos: str | None, depth: int = 0) -> list[str]:
        found = lemmas.get(target) or lemmas_folded.get(target.casefold()) or []
        if found:
            same_pos = [lemma_id for lemma_id, lemma_pos in found if pos is not None and lemma_pos == pos]
            return same_pos or [lemma_id for lemma_id, _ in found]
        if depth >= 2:
            return []
        result: list[str] = []
        for linked_pos, links in linked.get(target, []):
            for link in links:
                for next_target in link.targets:
                    result.extend(lemma_ids(next_target, linked_pos, depth + 1))
        return result

    for entry_id, word, pos, spelling, links, listed_forms in candidates:
        resolved: list[tuple[list[str], FormOfLink]] = []
        for link in links:
            targets = [lemma_id for target in link.targets for lemma_id in lemma_ids(target, pos)]
            if not targets:
                break
            resolved.append((list(dict.fromkeys(targets)), link))
        if len(resolved) != len(links):
            plan.missing_target += 1
            continue
        # The forms of a pronoun that is only archaic (сей) are often other words in modern or older
        # text: ся is above all the detached reflexive particle. Such an entry is kept beside the
        # spelling its lemma gains, so the word stays ambiguous rather than known through сей.
        if all(target in archaic_ids for targets, _ in resolved for target in targets):
            plan.kept_archaic += 1
        else:
            plan.merged_entry_ids.add(entry_id)
        added = False
        for targets, link in resolved:
            link_name = "form-of" if link.kind == "inflected" else "alt-of"
            contributions = [PlannedForm(spelling, link.tags, link.kind, link_name, word, entry_id)]
            contributions.extend(
                PlannedForm(
                    form.value,
                    tuple(form.tags),
                    "variant" if {"canonical", "alternative"}.intersection(form.tags) else "inflected",
                    link_name,
                    word,
                    entry_id,
                )
                for form in listed_forms
            )
            for target_id in targets:
                for contribution in contributions:
                    key = listed_key(contribution.value)
                    if key in listed[target_id]:
                        continue
                    listed[target_id].add(key)
                    plan.additions.setdefault(target_id, []).append(contribution)
                    added = True
        if added:
            plan.merged += 1
        else:
            plan.already_listed += 1
    return plan


def apply_form_of_additions(
    entry: dict[str, Any],
    additions: list[PlannedForm],
    *,
    source_id: str,
    source_name: str,
    attribution: str,
    license_name: str,
    wiktionary_base_url: str,
    **_: Any,
) -> None:
    """Add the planned spellings to a lemma entry, once per spelling, kind, and tags."""
    seen = {(form["text"]["value"], form["kind"], tuple(feature["value"] for feature in form["grammaticalFeatures"]))
            for form in entry["forms"]}
    for addition in additions:
        features = traits(addition.tags)
        features.append({"name": "source", "value": addition.link})
        key = (addition.value, addition.kind, tuple(feature["value"] for feature in features))
        if key in seen:
            continue
        seen.add(key)
        page_url = wiktionary_base_url.rstrip("/") + "/" + urllib.parse.quote(addition.source_word, safe="")
        entry["forms"].append(
            {
                "id": stable_id(
                    "form",
                    {"value": addition.value, "tags": sorted(addition.tags), "source": addition.link, "kind": addition.kind},
                ),
                "text": localized(addition.value, entry["language"]),
                "kind": addition.kind,
                "grammaticalFeatures": features,
                "provenance": provenance(
                    source_id=source_id,
                    source_name=source_name,
                    record_id=addition.source_record_id,
                    attribution=attribution,
                    license_name=license_name,
                    source_url=page_url,
                ),
            }
        )


def single_word_lookup_key(value: str, stripped_codepoints: frozenset[int]) -> str | None:
    tokens = list(unicode_word_tokens(value))
    if len(tokens) != 1:
        return None
    start, length, token = tokens[0]
    if value[:start].strip() or value[start + length :].strip():
        return None
    return lookup_token(token, stripped_codepoints)


def enrich_with_tatoeba(
    entry: dict[str, Any],
    *,
    index: dict[str, list[CorpusOccurrence]],
    stripped_codepoints: frozenset[int],
    maximum_examples: int,
    source_id: str,
    source_name: str,
    attribution: str,
    license_name: str,
    sentence_base_url: str,
) -> None:
    form_values = [entry["canonicalForm"]["text"]["value"]]
    form_values.extend(form["text"]["value"] for form in entry["forms"])
    keys = []
    seen_keys: set[str] = set()
    for value in form_values:
        key = single_word_lookup_key(value, stripped_codepoints)
        if key and key not in seen_keys:
            seen_keys.add(key)
            keys.append(key)

    candidates: list[CorpusOccurrence] = []
    seen_sentences: set[str] = set()
    for key in keys:
        for occurrence in index.get(key, []):
            sentence_digest = content_digest(occurrence.text)
            if sentence_digest in seen_sentences:
                continue
            seen_sentences.add(sentence_digest)
            candidates.append(occurrence)
            if len(candidates) >= maximum_examples:
                break
        if len(candidates) >= maximum_examples:
            break
    if not candidates:
        return

    senses = entry["senses"]
    if senses:
        destination_sense = next((sense for sense in senses if sense["definitions"]), senses[0])
    else:
        destination_sense = {
            "id": stable_id("sense", {"entry": entry["id"], "kind": "corpus-examples"}),
            "definitions": [],
            "examples": [],
            "labels": ["corpus-example"],
            "provenance": entry["provenance"],
        }
        senses.append(destination_sense)

    existing_ids = {example["id"] for example in destination_sense["examples"]}
    for occurrence in candidates:
        example_id = stable_id(
            "example",
            {
                "sourceID": source_id,
                "recordID": occurrence.sentence_id,
                "targetStart": occurrence.target_start,
                "targetLength": occurrence.target_length,
            },
        )
        if example_id in existing_ids:
            continue
        existing_ids.add(example_id)
        destination_sense["examples"].append(
            {
                "id": example_id,
                "text": localized(occurrence.text, entry["language"]),
                "target": {
                    "exactText": occurrence.target_text,
                    "scalarRange": {
                        "location": occurrence.target_start,
                        "length": occurrence.target_length,
                    },
                },
                "provenance": provenance(
                    source_id=source_id,
                    source_name=source_name,
                    record_id=occurrence.sentence_id,
                    attribution=attribution,
                    license_name=license_name,
                    source_url=sentence_base_url.rstrip("/") + "/" + urllib.parse.quote(occurrence.sentence_id),
                ),
            }
        )


def open_input(path: pathlib.Path) -> TextIO:
    if path.suffix.lower() == ".gz":
        return gzip.open(path, "rt", encoding="utf-8")
    return path.open("r", encoding="utf-8")


def open_bzip2_or_text(path: pathlib.Path) -> TextIO:
    if path.suffix.lower() == ".bz2":
        return bz2.open(path, "rt", encoding="utf-8")
    return path.open("r", encoding="utf-8")


def normalized_records(
    source: TextIO,
    *,
    tatoeba_index: dict[str, list[CorpusOccurrence]] | None = None,
    stripped_codepoints: frozenset[int] = frozenset(),
    maximum_tatoeba_examples: int = 3,
    tatoeba_source_id: str = "tatoeba",
    tatoeba_source_name: str = "Tatoeba",
    tatoeba_attribution: str = "Tatoeba contributors",
    tatoeba_license: str = "CC BY 2.0 FR; verify per-sentence metadata",
    tatoeba_sentence_base_url: str = "https://tatoeba.org/en/sentences/show",
    form_of_plan: FormOfPlan | None = None,
    **options: Any,
) -> Iterator[dict[str, Any]]:
    """Normalize JSONL lines. With a `form_of_plan` from the same lines, merge form-of entries."""
    seen_entry_ids: set[str] = set()
    for line_number, line in enumerate(source, start=1):
        if not line.strip():
            continue
        try:
            raw = json.loads(line)
        except json.JSONDecodeError as error:
            raise ValueError(f"line {line_number}: malformed JSON: {error}") from error
        if not isinstance(raw, dict):
            raise ValueError(f"line {line_number}: expected a JSON object")
        normalized = normalize_entry(raw, line_number=line_number, **options)
        if normalized is not None and normalized["id"] not in seen_entry_ids:
            seen_entry_ids.add(normalized["id"])
            if form_of_plan is not None:
                if normalized["id"] in form_of_plan.merged_entry_ids:
                    continue
                additions = form_of_plan.additions.get(normalized["id"])
                if additions:
                    apply_form_of_additions(normalized, additions, **options)
            if tatoeba_index is not None:
                enrich_with_tatoeba(
                    normalized,
                    index=tatoeba_index,
                    stripped_codepoints=stripped_codepoints,
                    maximum_examples=maximum_tatoeba_examples,
                    source_id=tatoeba_source_id,
                    source_name=tatoeba_source_name,
                    attribution=tatoeba_attribution,
                    license_name=tatoeba_license,
                    sentence_base_url=tatoeba_sentence_base_url,
                )
            yield normalized


def normalized_records_from_path(
    path: pathlib.Path | str,
    *,
    resolve_form_of: bool = True,
    derivational_tags: frozenset[str] | None = None,
    merge_into_derivational: bool = False,
    written_spellings: bool = False,
    **options: Any,
) -> Iterator[dict[str, Any]]:
    """Normalize a .jsonl or .jsonl.gz file, merging form-of entries (two reads of the file).

    `options` are the keyword arguments of `normalized_records` (language, source_id, ...).
    """
    path = pathlib.Path(path)
    plan = None
    if resolve_form_of:
        with open_input(path) as source:
            plan = plan_form_of_merges(source, derivational_tags=derivational_tags,
                                       merge_into_derivational=merge_into_derivational,
                                       written_spellings=written_spellings, **options)
    with open_input(path) as source:
        yield from normalized_records(source, form_of_plan=plan, **options)


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(
        description="Normalize a local Kaikki JSONL(.gz) export; performs no downloads."
    )
    result.add_argument("--input", required=True, type=pathlib.Path)
    result.add_argument("--output", required=True, type=pathlib.Path)
    result.add_argument("--language", required=True, help="Exact Kaikki lang_code to retain")
    result.add_argument("--definition-language", default="en")
    result.add_argument("--limit", type=int, help="Optional development/test entry limit")
    result.add_argument(
        "--keep-form-of-entries",
        action="store_true",
        help="Keep inflected-form entries (лісі) separate instead of merging them into their lemma (ліс)",
    )
    result.add_argument("--source-id", default="kaikki-wiktionary")
    result.add_argument("--source-name", default="Kaikki.org extraction of Wiktionary")
    result.add_argument(
        "--attribution",
        default="Wiktextract/Kaikki.org extraction of collaboratively authored Wiktionary content",
    )
    result.add_argument("--license", dest="license_name", default="CC BY-SA and GFDL; verify upstream terms")
    result.add_argument("--wiktionary-base-url", default="https://en.wiktionary.org/wiki")
    result.add_argument(
        "--tatoeba",
        type=pathlib.Path,
        help="Optional local Tatoeba per-language sentences TSV or TSV.BZ2",
    )
    result.add_argument(
        "--tatoeba-language",
        help="Exact language column to retain from the Tatoeba file (for example, ukr)",
    )
    result.add_argument("--tatoeba-max-sentences", type=int, default=1_000_000)
    result.add_argument("--tatoeba-max-examples", type=int, default=3)
    result.add_argument(
        "--strip-combining-codepoint",
        type=parse_codepoint,
        action="append",
        default=[],
        metavar="U+XXXX",
        help="Repeatable combining-mark scalar removed only from corpus lookup keys",
    )
    result.add_argument("--tatoeba-source-id", default="tatoeba")
    result.add_argument("--tatoeba-source-name", default="Tatoeba")
    result.add_argument("--tatoeba-attribution", default="Tatoeba contributors")
    result.add_argument(
        "--tatoeba-license",
        default="CC BY 2.0 FR; verify per-sentence metadata",
    )
    result.add_argument(
        "--tatoeba-sentence-base-url",
        default="https://tatoeba.org/en/sentences/show",
    )
    return result


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    if args.limit is not None and args.limit <= 0:
        parser().error("--limit must be positive")
    if args.tatoeba_max_sentences <= 0:
        parser().error("--tatoeba-max-sentences must be positive")
    if args.tatoeba_max_examples <= 0:
        parser().error("--tatoeba-max-examples must be positive")
    if not args.input.is_file():
        parser().error(f"input is not a local regular file: {args.input}")
    if args.tatoeba is not None and not args.tatoeba.is_file():
        parser().error(f"Tatoeba input is not a local regular file: {args.tatoeba}")
    if args.tatoeba is not None and not args.tatoeba_language:
        parser().error("--tatoeba-language is required with --tatoeba")
    if args.output.exists():
        parser().error(f"output already exists: {args.output}")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    stripped_codepoints = frozenset(args.strip_combining_codepoint)
    tatoeba_index = None
    if args.tatoeba is not None:
        tatoeba_index = build_tatoeba_index(
            args.tatoeba,
            corpus_language=args.tatoeba_language,
            stripped_codepoints=stripped_codepoints,
            maximum_sentences=args.tatoeba_max_sentences,
            maximum_examples_per_token=args.tatoeba_max_examples,
        )
    options = {
        "language": args.language,
        "definition_language": args.definition_language or None,
        "source_id": args.source_id,
        "source_name": args.source_name,
        "attribution": args.attribution,
        "license_name": args.license_name,
        "wiktionary_base_url": args.wiktionary_base_url,
    }
    try:
        with args.output.open("x", encoding="utf-8", newline="\n") as output:
            for record in normalized_records_from_path(
                args.input,
                resolve_form_of=not args.keep_form_of_entries,
                tatoeba_index=tatoeba_index,
                stripped_codepoints=stripped_codepoints,
                maximum_tatoeba_examples=args.tatoeba_max_examples,
                tatoeba_source_id=args.tatoeba_source_id,
                tatoeba_source_name=args.tatoeba_source_name,
                tatoeba_attribution=args.tatoeba_attribution,
                tatoeba_license=args.tatoeba_license,
                tatoeba_sentence_base_url=args.tatoeba_sentence_base_url,
                **options,
            ):
                output.write(json.dumps(record, ensure_ascii=False, separators=(",", ":"), sort_keys=True))
                output.write("\n")
                count += 1
                if args.limit is not None and count >= args.limit:
                    break
    except Exception:
        args.output.unlink(missing_ok=True)
        raise
    print(f"Normalized {count} {args.language} entries to {args.output}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
