#!/usr/bin/env python3
"""Build the combined Ukrainian-only NeoAnki dictionary from local, locked sources.

The program performs no network access. It joins every Ukrainian-language source that the
locked snapshot provides into one LexicalEntry JSONL file for `neoanki-vocab compile`:

- meanings: СУМ-11 first, then Ukrainian Wiktionary senses for headwords or meanings
  СУМ-11 lacks, the dictionary of foreign words (Мельничук), the phraseological dictionary
  and the dictionary of ancient mythology from the same StarDict bundle;
- grammar: part of speech, gender, animacy and aspect from the СУМ-11 header, ВЕСУМ
  (dict_uk) lemma lists, Ukrainian Wiktionary templates and Kaikki tags; every ВЕСУМ form
  (via UniMorph) with its grammatical analyses and, where known, its stressed spelling;
- pronunciation: stressed headword, stress-dictionary and heteronym variants, IPA from
  ipa-uk, Ukrainian Wiktionary and English Wiktionary, and MFA phone sequences;
- examples: СУМ-11 literary quotations, then Ukrainian Wiktionary examples linked to the
  same meaning, then Kaikki (Ukrainian text only), Tatoeba, UD, Brown and Leipzig corpus
  sentences as capped fallbacks with exact cloze targets and per-sentence provenance;
- frequency: UberText 2 lemma counts.

English glosses are never copied: Kaikki contributes only Ukrainian text, tags and IPA.
Corpus sentences are matched by word form and are never attached to one meaning of a
word that has several; such entries keep them in a separate definition-less
`corpus-example` sense, as the Kaikki adapter does.
"""

from __future__ import annotations

import argparse
import bz2
import collections
import gzip
import html
import io
import json
import lzma
import pathlib
import re
import sys
import tarfile
import unicodedata
import xml.etree.ElementTree as ET
import zipfile
from collections.abc import Iterable, Iterator
from typing import Any

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

from normalize_stardict_ukrainian import (  # noqa: E402
    CYRILLIC_RE,
    EXAMPLE_WORD_RE,
    SUM_DICT_SUFFIX,
    SUM_INDEX_SUFFIX,
    clean_html,
    find_member,
    normalize_sum_entry,
    plain_inline,
    stable_id,
    stardict_records,
)

ACUTE = "́"
LANGUAGE = "uk"
MAX_ADDED_EXAMPLES = 5
CORPUS_LABEL = "corpus-example"

# --------------------------------------------------------------------------------------
# Keys and small helpers


def key(word: str) -> str:
    """The lookup key: NFC, no stress marks, lowercase, ASCII apostrophe."""
    decomposed = unicodedata.normalize("NFD", word)
    stripped = "".join(c for c in decomposed if c not in "́̀")
    return (
        unicodedata.normalize("NFC", stripped)
        .lower()
        .replace("’", "'")
        .replace("ʼ", "'")
        .strip()
    )


def text_key(sentence: str) -> str:
    """A de-duplication key for example sentences."""
    return re.sub(r"[^0-9a-zа-яіїєґ']+", " ", key(sentence)).strip()


def localized(value: str, language: str | None = LANGUAGE) -> dict[str, str]:
    return {"value": value, "language": language} if language else {"value": value}


def text_representation(value: str, language: str | None) -> dict[str, Any]:
    return {"text": {"_0": localized(value, language)}}


def vowel_count(word: str) -> int:
    return sum(1 for c in key(word) if c in "аеєиіїоуюя")


def lower_stressed(stressed: str, canonical: str) -> str:
    """СУМ-11 prints headwords in capitals; use the canonical spelling's case."""
    value = unicodedata.normalize("NFC", stressed)
    if canonical[:1].isupper() and not canonical[1:2].isupper():
        return value[:1].upper() + value[1:].lower()
    return value if canonical.isupper() else value.lower()


def stress_matches(stressed: str, canonical: str) -> bool:
    return key(stressed) == key(canonical)


def open_text(path: pathlib.Path) -> io.TextIOBase:
    if path.suffix == ".xz":
        return lzma.open(path, "rt", encoding="utf-8")
    if path.suffix == ".bz2":
        return bz2.open(path, "rt", encoding="utf-8")
    if path.suffix == ".gz":
        return gzip.open(path, "rt", encoding="utf-8")
    return path.open(encoding="utf-8")


def provenance(source_id: str, record_id: str | None = None, **extra: str) -> dict[str, str]:
    result = {"sourceID": source_id}
    if record_id:
        result["recordID"] = record_id
    result.update({name: value for name, value in extra.items() if value})
    return result


def example_target_for(sentence: str, canonical: str, spellings: set[str]) -> dict[str, Any] | None:
    """The single occurrence of a word form, or of a multi-word headword, in a sentence."""
    matches = [m for m in EXAMPLE_WORD_RE.finditer(sentence) if key(m.group()) in spellings]
    if len(matches) == 1:
        match = matches[0]
        return {"exactText": match.group(), "scalarRange": {"location": match.start(), "length": len(match.group())}}
    if " " in canonical or "-" in canonical:
        folded = key(sentence)
        needle = key(canonical)
        if len(folded) == len(sentence) and folded.count(needle) == 1:
            start = folded.index(needle)
            return {"exactText": sentence[start:start + len(needle)], "scalarRange": {"location": start, "length": len(needle)}}
    return None


def example_record(sentence: str, spellings: set[str], source: dict[str, str],
                   target: dict[str, Any] | None = None) -> dict[str, Any] | None:
    """An example with an exact cloze target: the given one, or the single matching word."""
    if target is None:
        matches = [m for m in EXAMPLE_WORD_RE.finditer(sentence) if key(m.group()) in spellings]
        if len(matches) != 1:
            return None
        match = matches[0]
        target = {"exactText": match.group(), "scalarRange": {"location": match.start(), "length": len(match.group())}}
    identity = stable_id("example", [source.get("sourceID"), source.get("recordID"), sentence])
    return {"id": identity, "text": localized(sentence), "target": target, "provenance": source}


# --------------------------------------------------------------------------------------
# Grammar: СУМ-11 header labels, ВЕСУМ lemma lists, UniMorph analyses

SUM_GENDER = {"ч.": "masculine", "ж.": "feminine", "с.": "neuter"}
SUM_POS = {
    "прикм.": "adj", "присл.": "adv", "спол.": "conj", "част.": "particle", "виг.": "intj",
    "прийм.": "prep", "займ.": "pron", "числ.": "num", "дієприкм.": "participle",
    "дієпр.": "participle", "присудк.": "predicative",
}


def sum_header_traits(header: str) -> dict[str, str]:
    """Part of speech, gender and aspect from labels after a СУМ-11 headword."""
    traits: dict[str, str] = {}
    tokens = re.findall(r"[а-яіїєґ]+\.", header.lower())
    genders = [SUM_GENDER[token] for token in tokens if token in SUM_GENDER]
    if genders:
        traits["gender"] = "common" if len(set(genders)) > 1 else genders[-1]
        traits["partOfSpeech"] = "noun"
    elif "мн." in tokens and tokens[-1:] == ["мн."]:
        traits["number"] = "plural only"
        traits["partOfSpeech"] = "noun"
    if "док." in tokens and "недок." in tokens:
        traits["aspect"] = "biaspectual"
    elif "недок." in tokens:
        traits["aspect"] = "imperfective"
    elif "док." in tokens:
        traits["aspect"] = "perfective"
    if "aspect" in traits:
        traits["partOfSpeech"] = "verb"
    for token in tokens:
        if token in SUM_POS and "partOfSpeech" not in traits:
            traits["partOfSpeech"] = SUM_POS[token]
    return traits


VESUM_FILES = (
    "base.lst", "base-compound.lst", "base-composite.lst", "slang.lst", "colors.lst",
    "lang.lst", "alt.lst", "arch.lst", "rare.lst", "base-abbr.lst", "pharm.lst",
)
VESUM_UNINFLECTED_POS = {
    "adv": "adv", "intj": "intj", "conj": "conj", "prep": "prep", "part": "particle",
    "numr": "num", "noun": "noun", "adj": "adj", "verb": "verb", "noninfl": "particle",
    "onomat": "intj", "predic": "predicative",
}
VESUM_GENDER = {"m": "masculine", "f": "feminine", "n": "neuter", "p": None}


def vesum_flag_traits(flags: str, tags: str) -> dict[str, str]:
    traits: dict[str, str] = {}
    head = flags.split(".", 1)[0]
    parts = flags.split(".")
    if head.startswith("/np"):
        traits.update(partOfSpeech="noun", number="plural only")
    elif head.startswith("/n2adj"):
        traits["partOfSpeech"] = "noun"
    elif head.startswith("/n"):
        traits["partOfSpeech"] = "noun"
        if re.match(r"/n1", head) or re.match(r"/n3", head):
            traits["gender"] = "feminine"
        elif head == "/n2n":
            traits["gender"] = "neuter"
        elif re.match(r"/n2\d", head):
            traits["gender"] = "masculine"
        elif re.match(r"/n4", head):
            traits["gender"] = "neuter"
    elif head.startswith("/v"):
        traits["partOfSpeech"] = "verb"
    elif head.startswith("/adj"):
        traits["partOfSpeech"] = "adj"
    if traits.get("partOfSpeech") == "noun":
        if "<" in parts or "<>" in parts or any(p.startswith("<+") for p in parts):
            traits["animacy"] = "animate"
        elif "<>>" not in parts:
            traits["animacy"] = "inanimate"
    tag_set = set(re.split(r"[:\s]+", tags))
    if "perf" in tag_set and "imperf" in tag_set:
        traits["aspect"] = "biaspectual"
    elif "perf" in tag_set:
        traits["aspect"] = "perfective"
    elif "imperf" in tag_set:
        traits["aspect"] = "imperfective"
    if "+m" in tag_set and traits.get("gender") == "feminine":
        traits["gender"] = "common"
    return traits


def vesum_uninflected_traits(tags: str) -> dict[str, str]:
    segments = tags.split(":")
    traits: dict[str, str] = {}
    pos = VESUM_UNINFLECTED_POS.get(segments[0])
    if not pos:
        return traits
    traits["partOfSpeech"] = pos
    if pos == "noun":
        for segment in segments[1:]:
            if segment in VESUM_GENDER and VESUM_GENDER[segment]:
                traits["gender"] = VESUM_GENDER[segment]
        traits["animacy"] = "animate" if "anim" in segments else "inanimate"
    if "pron" in segments:
        traits["partOfSpeech"] = "pron"
    return traits


def load_vesum(directory: pathlib.Path) -> dict[str, list[dict[str, str]]]:
    lemmas: dict[str, list[dict[str, str]]] = collections.defaultdict(list)
    for name in VESUM_FILES:
        path = directory / name
        if not path.is_file():
            continue
        with path.open(encoding="utf-8") as source:
            for line in source:
                line = line.split("#", 1)[0].strip().rstrip("\\").strip()
                if not line:
                    continue
                fields = line.split()
                lemma = fields[0]
                rest = " ".join(fields[1:])
                if rest.startswith("/"):
                    flags, _, tags = rest.partition(" ")
                    traits = vesum_flag_traits(flags, tags)
                elif len(fields) == 2:
                    traits = vesum_uninflected_traits(fields[1])
                else:
                    continue
                if traits:
                    lemmas[key(lemma)].append(traits)
    return lemmas


UNIMORPH_FEATURES = {
    "NOM": "nominative", "GEN": "genitive", "DAT": "dative", "ACC": "accusative",
    "INS": "instrumental", "ESS": "locative", "VOC": "vocative",
    "SG": "singular", "PL": "plural",
    "MASC": "masculine", "FEM": "feminine", "NEUT": "neuter",
    "ANIM": "animate", "INAN": "inanimate",
    "1": "first-person", "2": "second-person", "3": "third-person",
    "PRS": "present", "PST": "past", "FUT": "future", "IMP": "imperative",
    "NFIN": "infinitive", "IMPRS": "impersonal", "CMPR": "comparative", "SPRL": "superlative",
}
UNIMORPH_ORDER = [
    "NFIN", "IMPRS", "PRS", "PST", "FUT", "IMP", "CMPR", "SPRL", "1", "2", "3",
    "NOM", "GEN", "DAT", "ACC", "INS", "ESS", "VOC", "MASC", "FEM", "NEUT", "SG", "PL",
    "ANIM", "INAN",
]
UNIMORPH_POS = {"N": "noun", "V": "verb", "ADJ": "adj", "ADV": "adv"}


def unimorph_analysis(form: str, tags: str) -> str:
    """A readable analysis such as `genitive plural` or `past feminine singular`."""
    values = [tag for tag in tags.split(";") if tag in UNIMORPH_FEATURES]
    if "PST" in values:
        # UniMorph tags every Ukrainian past form as third person and drops its gender.
        values = [tag for tag in values if tag not in {"1", "2", "3"}]
        if "SG" in values and not {"MASC", "FEM", "NEUT"} & set(values):
            word = key(form).split()[-1].removesuffix("ся").removesuffix("сь")
            values.append("FEM" if word.endswith("ла") else "NEUT" if word.endswith("ло") else "MASC")
    ordered = sorted(set(values), key=UNIMORPH_ORDER.index)
    return " ".join(UNIMORPH_FEATURES[tag] for tag in ordered)


UNIMORPH_LEMMA_FEATURES = {
    "MASC": ("gender", "masculine"), "FEM": ("gender", "feminine"), "NEUT": ("gender", "neuter"),
    "ANIM": ("animacy", "animate"), "INAN": ("animacy", "inanimate"),
    "IPFV": ("aspect", "imperfective"), "PFV": ("aspect", "perfective"),
}


def unimorph_lemma_traits(pos: str, features: str) -> dict[str, str]:
    """Lemma-level ВЕСУМ features in UniMorph's fourth column: `INAN;MASC`, `IPFV`."""
    traits = {"partOfSpeech": UNIMORPH_POS[pos]} if pos in UNIMORPH_POS else {}
    for feature in features.split(";"):
        if feature in UNIMORPH_LEMMA_FEATURES:
            name, value = UNIMORPH_LEMMA_FEATURES[feature]
            traits[name] = value
    return traits


def load_unimorph(path: pathlib.Path, wanted: set[str]) -> tuple[dict[str, dict[str, list[str]]], dict[str, set[str]], dict[str, list[dict[str, str]]]]:
    """For wanted lemmas: {form: [analysis]}, UniMorph parts of speech and lemma traits."""
    forms: dict[str, dict[str, list[str]]] = {}
    pos: dict[str, set[str]] = collections.defaultdict(set)
    lemma_traits: dict[str, list[dict[str, str]]] = collections.defaultdict(list)
    with open_text(path) as source:
        for line in source:
            fields = line.rstrip("\n").split("\t")
            if len(fields) < 3 or not fields[1]:
                continue
            lemma_key = key(fields[0])
            if lemma_key not in wanted:
                continue
            form = unicodedata.normalize("NFC", fields[1])
            analysis = unimorph_analysis(form, fields[2])
            head = fields[2].split(";", 1)[0]
            if head in UNIMORPH_POS:
                pos[lemma_key].add(UNIMORPH_POS[head])
                traits = unimorph_lemma_traits(head, fields[3] if len(fields) > 3 else "")
                if traits not in lemma_traits[lemma_key]:
                    lemma_traits[lemma_key].append(traits)
            analyses = forms.setdefault(lemma_key, {}).setdefault(form, [])
            if analysis and analysis not in analyses:
                analyses.append(analysis)
    return forms, pos, lemma_traits


# --------------------------------------------------------------------------------------
# Stress, IPA and phones


def load_stress(path: pathlib.Path) -> dict[str, list[str]]:
    variants: dict[str, list[str]] = {}
    with path.open(encoding="utf-8") as source:
        for line in source:
            stressed = unicodedata.normalize("NFC", line.strip())
            if not stressed or ACUTE not in unicodedata.normalize("NFD", stressed):
                continue
            entry = variants.setdefault(key(stressed), [])
            if stressed not in entry:
                entry.append(stressed)
    return variants


def load_heteronyms(path: pathlib.Path) -> dict[str, list[str]]:
    result: dict[str, list[str]] = {}
    with path.open(encoding="utf-8") as source:
        for line in source:
            word, _, values = line.rstrip("\n").partition("\t")
            if values:
                result[key(word)] = [unicodedata.normalize("NFC", v.strip()) for v in values.split(",") if v.strip()]
    return result


def load_mfa(path: pathlib.Path) -> dict[str, str]:
    """Word -> the most probable MFA phone sequence."""
    best: dict[str, tuple[float, str]] = {}
    with path.open(encoding="utf-8") as source:
        for line in source:
            fields = line.rstrip("\n").split("\t")
            if len(fields) < 2 or fields[0].startswith("<"):
                continue
            word = key(fields[0])
            phones = fields[-1].strip()
            try:
                probability = float(fields[1]) if len(fields) > 2 else 1.0
            except ValueError:
                probability = 1.0
            if phones and (word not in best or probability > best[word][0]):
                best[word] = (probability, phones)
    return {word: phones for word, (_, phones) in best.items()}


class IPA:
    """ipa-uk (MIT), loaded from its locked checkout."""

    def __init__(self, checkout: pathlib.Path | None) -> None:
        self.function = None
        if checkout:
            sys.path.insert(0, str(checkout))
            from ipa_uk import ipa  # type: ignore

            self.function = ipa

    def __call__(self, stressed: str) -> str | None:
        if not self.function:
            return None
        if vowel_count(stressed) > 1 and ACUTE not in unicodedata.normalize("NFD", stressed):
            return None
        try:
            value = self.function(stressed.lower())
        except Exception:  # noqa: BLE001 - a rare input the module cannot transcribe
            return None
        return value.strip() or None


# --------------------------------------------------------------------------------------
# Ukrainian Wiktionary


def find_templates(text: str) -> list[tuple[int, int]]:
    """Top-level `{{...}}` spans."""
    spans, depth, start, index = [], 0, 0, 0
    while index < len(text) - 1:
        pair = text[index:index + 2]
        if pair == "{{":
            if depth == 0:
                start = index
            depth += 1
            index += 2
        elif pair == "}}" and depth:
            depth -= 1
            index += 2
            if depth == 0:
                spans.append((start, index))
        else:
            index += 1
    return spans


def split_arguments(inner: str) -> list[str]:
    parts, depth, current, index = [], 0, [], 0
    while index < len(inner):
        pair = inner[index:index + 2]
        if pair in ("{{", "[["):
            depth += 1
            current.append(pair)
            index += 2
            continue
        if pair in ("}}", "]]") and depth:
            depth -= 1
            current.append(pair)
            index += 2
            continue
        if inner[index] == "|" and depth == 0:
            parts.append("".join(current))
            current = []
        else:
            current.append(inner[index])
        index += 1
    parts.append("".join(current))
    return parts


def template(text: str, start: int, end: int) -> tuple[str, list[str], dict[str, str]]:
    arguments = split_arguments(text[start + 2:end - 2])
    name = arguments[0].strip()
    positional, named = [], {}
    for argument in arguments[1:]:
        if "=" in argument and re.match(r"^\s*[\w\s-]+=", argument):
            field, _, value = argument.partition("=")
            named[field.strip()] = value
        else:
            positional.append(argument)
    return name, positional, named


TARGET_OPEN, TARGET_CLOSE = "\x01", "\x02"


def clean_wikitext(text: str, keep_target: bool = False) -> str:
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    text = re.sub(r"<ref[^>]*/>|<ref[^>]*>.*?</ref>", "", text, flags=re.S)
    while True:
        spans = find_templates(text)
        if not spans:
            break
        pieces, last = [], 0
        for start, end in spans:
            pieces.append(text[last:start])
            name, positional, named = template(text, start, end)
            if name == "виділ" and positional:
                inner = clean_wikitext(positional[0])
                pieces.append(f"{TARGET_OPEN}{inner}{TARGET_CLOSE}" if keep_target else inner)
            elif name in ("позначка", "помітка") and positional:
                pieces.append(positional[0])
            elif name in ("-", "--", "—"):
                pieces.append("—")
            elif name == "склади":
                pieces.append("".join(positional))
            elif name.endswith(".") and len(name) < 20:
                pieces.append(name)
            last = end
        pieces.append(text[last:])
        text = "".join(pieces)
    text = re.sub(r"\[\[(?:Файл|File|Зображення|Image|Категорія|Category):[^\]]*\]\]", "", text)
    text = re.sub(r"\[\[([^\]|]*)\|([^\]]*)\]\]", r"\2", text)
    text = re.sub(r"\[\[([^\]]*)\]\]", r"\1", text)
    text = re.sub(r"\[https?://\S+\s*([^\]]*)\]", r"\1", text)
    text = text.replace("'''", "").replace("''", "")
    text = re.sub(r"<[^>]+>", " ", text)
    text = html.unescape(html.unescape(text)).replace("\xa0", " ")
    return " ".join(text.split()).strip(" ;,")


def cleaned_with_target(raw: str) -> tuple[str, dict[str, Any] | None]:
    marked = clean_wikitext(raw, keep_target=True)
    if marked.count(TARGET_OPEN) != 1 or marked.count(TARGET_CLOSE) != 1:
        return marked.replace(TARGET_OPEN, "").replace(TARGET_CLOSE, ""), None
    start = marked.index(TARGET_OPEN)
    end = marked.index(TARGET_CLOSE)
    exact = marked[start + 1:end]
    sentence = marked.replace(TARGET_OPEN, "").replace(TARGET_CLOSE, "")
    if not exact.strip() or end < start:
        return sentence, None
    return sentence, {"exactText": exact, "scalarRange": {"location": start, "length": len(exact)}}


UK_SECTION_RE = re.compile(r"\{\{=uk=\}\}|^=\s*\{\{-uk-\}\}\s*=", re.M)
OTHER_SECTION_RE = re.compile(r"\{\{=(?!uk=)[\w-]+=\}\}|^=\s*\{\{-(?!uk-)[\w-]+-\}\}\s*=", re.M)
HOMONYM_RE = re.compile(r"^==\s*([^=].*?)\s*==\s*$", re.M)
HEADING_RE = re.compile(r"^(=+)\s*(.*?)\s*=+\s*$", re.M)
MORPH_TEMPLATE_RE = re.compile(
    r"^(імен|прикм|дієсл|присл|дієприкм|вигук|займ|числ\S*|спол|прийм|частка|прізв|Прізв)\s+uk\b"
)
WIKI_POS = {
    "імен": "noun", "прикм": "adj", "дієсл": "verb", "присл": "adv", "дієприкм": "participle",
    "вигук": "intj", "займ": "pron", "спол": "conj", "прийм": "prep", "частка": "particle",
    "прізв": "noun", "Прізв": "noun",
}
WIKI_GENDER = {"m": "masculine", "f": "feminine", "n": "neuter", "mf": "common"}
RELATION_NAMES = {"синоніми": "синоніми", "антоніми": "антоніми", "гіпероніми": "гіпероніми", "гіпоніми": "гіпоніми"}


def wiki_sections(block: str) -> list[tuple[str, str]]:
    headings = list(HEADING_RE.finditer(block))
    result = []
    for index, heading in enumerate(headings):
        end = headings[index + 1].start() if index + 1 < len(headings) else len(block)
        result.append((heading.group(2).strip().lower(), block[heading.end():end]))
    return result


def wiki_examples(line: str, page: str) -> tuple[str, list[dict[str, Any]], dict[str, list[str]]]:
    examples, relations, remainder, last = [], {}, [], 0
    for start, end in find_templates(line):
        remainder.append(line[last:start])
        last = end
        name, positional, named = template(line, start, end)
        if name.startswith("приклад") and positional:
            sentence, target = cleaned_with_target(positional[0])
            if not CYRILLIC_RE.search(sentence) or len(sentence) < 3:
                continue
            author = clean_wikitext(positional[1]) if len(positional) > 1 else ""
            work = clean_wikitext(positional[2]) if name == "приклад2" and len(positional) > 2 else ""
            date = clean_wikitext(positional[3]) if name == "приклад2" and len(positional) > 3 else ""
            attribution = ", ".join(part for part in (author, f"«{work}»" if work else "", date) if part)
            examples.append({"text": sentence, "target": target, "attribution": attribution,
                             "fromSUM": "СУМ" in named.get("джерело", "")})
        elif name == "семантика":
            for field, value in named.items():
                if field in RELATION_NAMES:
                    items = [clean_wikitext(item) for item in re.split(r",|;", value)]
                    items = [item for item in items if item]
                    if items:
                        relations[RELATION_NAMES[field]] = items
        else:
            remainder.append(line[start:end])
    remainder.append(line[last:])
    return "".join(remainder), examples, relations


def parse_wiktionary_block(title: str, block: str) -> dict[str, Any] | None:
    result: dict[str, Any] = {"title": title, "traits": {}, "stressed": [], "ipa": [], "senses": [],
                              "etymology": "", "phrases": [], "related": [], "unlinked": []}
    for start, end in find_templates(block):
        name, positional, named = template(block, start, end)
        match = MORPH_TEMPLATE_RE.match(name)
        if match and not result["traits"]:
            words = name.split()
            pos = WIKI_POS.get(match.group(1))
            traits = {"partOfSpeech": pos} if pos else {}
            for word in words[2:]:
                if word in WIKI_GENDER and pos == "noun":
                    traits["gender"] = WIKI_GENDER[word]
                if word in ("a", "an") and pos == "noun":
                    traits["animacy"] = "animate"
                if word in ("una", "ina") and pos == "noun":
                    traits["animacy"] = "inanimate"
                if word == "нед":
                    traits["aspect"] = "imperfective"
                if word == "док":
                    traits["aspect"] = "perfective"
                if word in ("двовид", "дв"):
                    traits["aspect"] = "biaspectual"
            result["traits"] = traits
            syllables = named.get("склади")
            if syllables:
                stressed = clean_wikitext(syllables).replace("-", "").replace(" ", "")
                if ACUTE in unicodedata.normalize("NFD", stressed) and stress_matches(stressed, title):
                    result["stressed"].append(unicodedata.normalize("NFC", stressed))
        elif name in ("transcription", "transcriptions") and positional:
            for value in positional:
                value = clean_wikitext(value)
                if value and not CYRILLIC_RE.search(value):
                    result["ipa"].append(value)
        elif name in ("transcription-uk", "transcriptions-uk") and positional:
            value = unicodedata.normalize("NFC", clean_wikitext(positional[0]))
            if ACUTE in unicodedata.normalize("NFD", value) and stress_matches(value, title):
                result["stressed"].append(value)

    for heading, body in wiki_sections(block):
        if heading.startswith("значення"):
            current = None
            for line in body.splitlines():
                stripped = line.strip()
                if stripped.startswith("#") and not stripped.startswith(("#:", "#*")):
                    content, examples, relations = wiki_examples(stripped.lstrip("#").strip(), title)
                    definition = clean_wikitext(content)
                    if sum(1 for _ in re.finditer(r"[а-яіїєґА-ЯІЇЄҐ]{2,}", definition)) >= 2:
                        current = {"definition": definition, "examples": examples, "relations": relations}
                        result["senses"].append(current)
                    else:
                        current = None
                        result["unlinked"].extend(examples)
                elif "{{приклад" in stripped:
                    _, examples, _ = wiki_examples(stripped, title)
                    (current["examples"] if current else result["unlinked"]).extend(examples)
        elif heading in ("синоніми", "антоніми", "гіпероніми", "гіпоніми"):
            items = [line.strip().lstrip("#").strip() for line in body.splitlines() if line.strip().startswith("#")]
            for index, item in enumerate(items):
                values = [clean_wikitext(value) for value in re.split(r",|;", item)]
                values = [value for value in values if value and len(value) < 60]
                if values and index < len(result["senses"]):
                    result["senses"][index]["relations"].setdefault(heading, [])
                    for value in values:
                        if value not in result["senses"][index]["relations"][heading]:
                            result["senses"][index]["relations"][heading].append(value)
        elif heading.startswith("етимологія"):
            value = re.sub(r"^Від\s+від\s+", "Від ", clean_wikitext(body))
            if len(value) > 8 and not re.fullmatch(r"Від\.?", value):
                result["etymology"] = value[:2000]
        elif "фразеологізми" in heading or "словосполучення" in heading:
            for line in body.splitlines():
                if line.strip().startswith("*"):
                    value = clean_wikitext(line.strip().lstrip("*"))
                    if value and CYRILLIC_RE.search(value) and len(value) < 120:
                        result["phrases"].append(value)
        elif heading.startswith("споріднені"):
            for start, end in find_templates(body):
                _, _, named = template(body, start, end)
                for field, value in named.items():
                    for item in re.split(r",|;", value):
                        item = clean_wikitext(item)
                        if item and CYRILLIC_RE.search(item) and len(item) < 60:
                            result["related"].append(item)
    if not (result["senses"] or result["traits"] or result["stressed"] or result["ipa"]):
        return None
    return result


def wiktionary_pages(path: pathlib.Path) -> Iterator[tuple[str, str]]:
    namespace = None
    with bz2.open(path, "rb") as source:
        for _, element in ET.iterparse(source, events=("end",)):
            tag = element.tag.rsplit("}", 1)[-1]
            if tag != "page":
                continue
            title = element.findtext("{*}title") or ""
            namespace = element.findtext("{*}ns")
            text = element.findtext("{*}revision/{*}text") or ""
            element.clear()
            if namespace == "0" and text:
                yield title, text


def parse_wiktionary(path: pathlib.Path) -> Iterator[dict[str, Any]]:
    for title, text in wiktionary_pages(path):
        start = UK_SECTION_RE.search(text)
        if not start:
            continue
        rest = text[start.end():]
        other = OTHER_SECTION_RE.search(rest)
        section = rest[:other.start()] if other else rest
        homonyms = list(HOMONYM_RE.finditer(section))
        blocks = []
        if homonyms:
            for index, heading in enumerate(homonyms):
                end = homonyms[index + 1].start() if index + 1 < len(homonyms) else len(section)
                blocks.append(section[heading.end():end])
        else:
            blocks.append(section)
        for block in blocks:
            parsed = parse_wiktionary_block(unicodedata.normalize("NFC", title), block)
            if parsed:
                yield parsed


# --------------------------------------------------------------------------------------
# Other Ukrainian-language StarDict dictionaries in the locked bundle

FOREIGN_BASE = "ukr-ukr_slovnyk_inshomovnykh_sliv/MelnUkUk"
PHRASE_BASE = "ukr-ukr_frazeolohicnhyi_slovnyk/fl.frasesUkUk"
MYTH_BASE = "ukr-ukr_AntichnaMifologia_v1_0/ukr-ukr_AntichnaMifologia_v1_0"
DIV_RE = re.compile(r'<div\s+style="margin-left:(\d)em">(.*?)</div>', re.S | re.I)
SEC_RE = re.compile(r'<span\s+class="sec">(.*?)</span>', re.S | re.I)
ORIGIN_RE = re.compile(r"^\(?\s*(?:лат|грец|гр|фр|англ|нім|італ|ісп|араб|тюрк|перс|староєвр|давньоєвр|голл|санскр|польськ|д\.-грец|сер\.-лат)\.")
STARDICT_STRESS_RE = re.compile(r"\{?\[(?:'|&#x27;)\]\}?(.)\{?\[/(?:'|&#x27;)\]\}?")


def stardict_stress(value: str) -> str:
    return unicodedata.normalize("NFC", STARDICT_STRESS_RE.sub(lambda m: m.group(1) + ACUTE, value))


def read_stardict(archive: zipfile.ZipFile, base: str) -> Iterator[tuple[str, str, int, int]]:
    yield from stardict_records(archive.read(base + ".idx"), archive.read(base + ".dict"))


def sense(identity: Any, definition: str, source: dict[str, str], labels: list[str] | None = None) -> dict[str, Any]:
    return {
        "id": stable_id("sense", identity),
        "definitions": [{"id": stable_id("definition", [identity, definition]), "text": localized(definition), "provenance": source}],
        "examples": [],
        "labels": labels or [],
        "provenance": source,
    }


def foreign_words(archive: zipfile.ZipFile) -> Iterator[dict[str, Any]]:
    """Словник іншомовних слів: stressed headword, origin and Ukrainian definitions."""
    for word, article, offset, size in read_stardict(archive, FOREIGN_BASE):
        word = unicodedata.normalize("NFC", word.strip())
        divs = DIV_RE.findall(article)
        secs = [plain_inline(s) for s in SEC_RE.findall(divs[0][1])] if divs else []
        stressed = unicodedata.normalize("NFC", secs[0]) if secs else ""
        if not stressed or not stress_matches(stressed, word):
            continue
        source = provenance("stardict-foreign-words", f"melnychuk:{offset}:{size}",
                            sourceName="Словник іншомовних слів (за ред. О. С. Мельничука)")
        origin, definitions = "", []
        for indent, markup in divs[1:]:
            text = plain_inline(markup)
            if not text or text in ("♀", "♂", "⚲") or text.startswith("Див. також") or "<a " in markup:
                continue
            if ORIGIN_RE.match(text) and not origin:
                origin = text.strip("() ")
                continue
            text = re.sub(r"^\(\d+\)\s*", "", text)
            if len(re.findall(r"[а-яіїєґ]{2,}", text.lower())) >= 2 and not ORIGIN_RE.match(text):
                definitions.append(text)
        if not definitions:
            continue
        yield {
            "word": word, "stressed": stressed, "origin": origin, "source": source,
            "senses": [sense(["foreign", offset, index], value, source, ["іншомовне"]) for index, value in enumerate(definitions)],
        }


def phraseology(archive: zipfile.ZipFile) -> Iterator[dict[str, Any]]:
    """Фразеологічний словник: idiom entries with meanings and attributed quotations."""
    for word, article, offset, size in read_stardict(archive, PHRASE_BASE):
        stressed = stardict_stress(re.sub(r"\s*\{\{</?fras>\}\}\s*", " ", word)).strip()
        stressed = " ".join(stressed.split())
        canonical = key(stressed)
        if not CYRILLIC_RE.search(canonical) or len(canonical) > 200:
            continue
        source = provenance("stardict-phraseology", f"phraseology:{offset}:{size}",
                            sourceName="Фразеологічний словник української мови")
        senses, current, header = [], None, ""
        for index, (indent, markup) in enumerate(DIV_RE.findall(article)):
            if index == 0:
                header = plain_inline(stardict_stress(html.unescape(markup)))
                continue
            text = plain_inline(stardict_stress(html.unescape(markup))).replace("≤", "[").replace("≥", "]")
            if not text:
                continue
            if indent == "2":
                meaning = re.sub(r"^\d+\.\s*", "", text)
                current = sense(["phrase", offset, index], meaning, source)
                senses.append(current)
            elif current is not None and CYRILLIC_RE.search(text):
                citation = re.search(r"\(([^()]*)\)\s*[;.]?\s*$", text)
                sentence = text[:citation.start()].strip(" ;") if citation else text.strip(" ;")
                bold = re.findall(r"<b>(.*?)</b>", html.unescape(markup), flags=re.S)
                target = None
                if len(bold) == 1:
                    exact = plain_inline(bold[0])
                    location = sentence.find(exact)
                    if exact and location >= 0 and sentence.count(exact) == 1:
                        target = {"exactText": exact, "scalarRange": {"location": location, "length": len(exact)}}
                record = dict(source)
                record["recordID"] = f"{source['recordID']}:{len(current['examples'])}"
                if citation:
                    record["attribution"] = citation.group(1).strip()
                example = {"id": stable_id("example", [record["recordID"], sentence]), "text": localized(sentence), "provenance": record}
                if target:
                    example["target"] = target
                current["examples"].append(example)
        if senses:
            yield {"word": canonical, "stressed": stressed if ACUTE in unicodedata.normalize("NFD", stressed) else "",
                   "header": header, "source": source, "senses": senses}


def mythology(archive: zipfile.ZipFile) -> Iterator[dict[str, Any]]:
    """Словник античної міфології: names with origin and Ukrainian description."""
    for word, article, offset, size in read_stardict(archive, MYTH_BASE):
        word = unicodedata.normalize("NFC", re.sub(r"\{.*?\}", "", word).strip())
        if not word or not CYRILLIC_RE.search(word):
            continue
        source = provenance("stardict-mythology", f"mythology:{offset}:{size}", sourceName="Словник античної міфології")
        divs = [plain_inline(markup) for _, markup in DIV_RE.findall(article)]
        origin = next((d.strip("() ") for d in divs[1:3] if d.startswith("(")), "")
        definitions = [d for d in divs[1:] if d and not d.startswith("(") and len(d) > 3]
        if definitions:
            yield {"word": word, "origin": origin, "source": source,
                   "senses": [sense(["myth", offset, i], d, source, ["міфологія"]) for i, d in enumerate(definitions[:20])]}


# --------------------------------------------------------------------------------------
# Kaikki (English Wiktionary): Ukrainian text, tags and IPA only

KAIKKI_TRAITS = {
    "masculine": ("gender", "masculine"), "feminine": ("gender", "feminine"), "neuter": ("gender", "neuter"),
    "animate": ("animacy", "animate"), "inanimate": ("animacy", "inanimate"),
    "perfective": ("aspect", "perfective"), "imperfective": ("aspect", "imperfective"),
}
KAIKKI_POS = {"noun": "noun", "verb": "verb", "adj": "adj", "adv": "adv", "pron": "pron", "prep": "prep",
              "conj": "conj", "particle": "particle", "intj": "intj", "num": "num", "name": "noun"}
KAIKKI_IGNORED_FORM_TAGS = {"table-tags", "inflection-template", "class", "romanization"}


def parse_kaikki(path: pathlib.Path) -> dict[str, list[dict[str, Any]]]:
    result: dict[str, list[dict[str, Any]]] = collections.defaultdict(list)
    with open_text(path) as source:
        for line_number, line in enumerate(source, 1):
            record = json.loads(line)
            if record.get("lang_code") != "uk" or not isinstance(record.get("word"), str):
                continue
            senses = [s for s in record.get("senses", []) if isinstance(s, dict) and not s.get("form_of") and not s.get("alt_of")]
            if not senses:
                continue
            tags = collections.Counter()
            for s in senses:
                for tag in s.get("tags", []) or []:
                    if tag in KAIKKI_TRAITS:
                        tags[KAIKKI_TRAITS[tag]] += 1
            traits: dict[str, str] = {}
            for (name, value), _ in tags.most_common():
                traits.setdefault(name, value)
            if record.get("pos") in KAIKKI_POS:
                traits["partOfSpeech"] = KAIKKI_POS[record["pos"]]
            stressed_forms: dict[str, set[str]] = collections.defaultdict(set)
            canonical_stressed = []
            for form in record.get("forms", []) or []:
                value = form.get("form")
                form_tags = set(form.get("tags", []) or [])
                if not isinstance(value, str) or form_tags & KAIKKI_IGNORED_FORM_TAGS or not CYRILLIC_RE.search(value):
                    continue
                value = unicodedata.normalize("NFC", value)
                if ACUTE not in unicodedata.normalize("NFD", value):
                    continue
                if "canonical" in form_tags:
                    canonical_stressed.append(value)
                else:
                    stressed_forms[key(value)].add(value)
            examples = []
            for s in senses:
                for example in s.get("examples", []) or []:
                    text = example.get("text")
                    if isinstance(text, str) and CYRILLIC_RE.search(text) and 10 <= len(text) <= 300:
                        examples.append({"text": unicodedata.normalize("NFC", text.strip()), "ref": example.get("ref") or ""})
            ipa = [sound["ipa"] for sound in record.get("sounds", []) or [] if isinstance(sound, dict) and isinstance(sound.get("ipa"), str)]
            result[key(record["word"])].append({
                "line": line_number, "traits": traits, "stressed": canonical_stressed,
                "forms": stressed_forms, "examples": examples, "ipa": ipa,
            })
    return result


# --------------------------------------------------------------------------------------
# Frequency


UPOS = {
    "noun": {"NOUN", "PROPN"}, "verb": {"VERB", "AUX"}, "adj": {"ADJ", "DET"}, "adv": {"ADV"},
    "pron": {"PRON", "DET"}, "prep": {"ADP"}, "conj": {"CCONJ", "SCONJ"}, "particle": {"PART"},
    "intj": {"INTJ"}, "num": {"NUM"}, "participle": {"ADJ", "VERB"}, "predicative": {"ADV", "ADJ"},
}


def load_ubertext(path: pathlib.Path) -> dict[str, dict[str, int]]:
    counts: dict[str, dict[str, int]] = collections.defaultdict(dict)
    with open_text(path) as source:
        next(source)
        for line in source:
            fields = line.rstrip("\n").split(",")
            if len(fields) < 3:
                continue
            try:
                count = int(fields[2])
            except ValueError:
                continue
            lemma = key(fields[0])
            counts[lemma][fields[1]] = counts[lemma].get(fields[1], 0) + count
    return counts


def entry_frequency(counts: dict[str, int] | None, pos: str | None) -> float | None:
    if not counts:
        return None
    if pos and pos in UPOS:
        matched = sum(count for tag, count in counts.items() if tag in UPOS[pos])
        if matched:
            return float(matched)
    return float(max(counts.values()))


# --------------------------------------------------------------------------------------
# Corpora


def acceptable_sentence(sentence: str) -> bool:
    if not 20 <= len(sentence) <= 180:
        return False
    if not re.match(r"^[«\"—–(-]?\s*[А-ЯІЇЄҐ]", sentence) or not re.search(r"[.!?…»\"]$", sentence):
        return False
    if re.search(r"https?:|www\.|@|\||\[|\]|\{|\}|#", sentence):
        return False
    if len(re.findall(r"[A-Za-z]", sentence)) > 3 or len(re.findall(r"\d", sentence)) > 4:
        return False
    if re.search(r"[ыэъё]", sentence.lower()):
        return False
    return True


def tatoeba_sentences(path: pathlib.Path) -> Iterator[tuple[str, dict[str, str], dict[str, str] | None]]:
    with open_text(path) as source:
        for line in source:
            fields = line.rstrip("\n").split("\t")
            if len(fields) >= 3 and fields[1] == "ukr":
                yield unicodedata.normalize("NFC", fields[2].strip()), provenance(
                    "tatoeba", f"tatoeba:{fields[0]}", sourceName="Tatoeba",
                    sourceURL=f"https://tatoeba.org/uk/sentences/show/{fields[0]}"), None


def conllu_sentences(directory: pathlib.Path, source_id: str, source_name: str) -> Iterator[tuple[str, dict[str, str], dict[str, str]]]:
    for path in sorted(directory.glob("*.conllu")):
        text, sentence_id, tokens = None, None, []
        with path.open(encoding="utf-8") as source:
            for line in source:
                line = line.rstrip("\n")
                if line.startswith("# text = "):
                    text = unicodedata.normalize("NFC", line[9:].strip())
                elif line.startswith("# sent_id = "):
                    sentence_id = line[12:].strip()
                elif line and not line.startswith("#"):
                    fields = line.split("\t")
                    if len(fields) > 3 and fields[0].isdigit():
                        tokens.append((fields[1], fields[2]))
                elif not line and text:
                    yield text, provenance(source_id, f"{path.name}:{sentence_id}", sourceName=source_name), dict(tokens)
                    text, sentence_id, tokens = None, None, []


def detokenize(tokens: list[str]) -> str:
    text = ""
    for token in tokens:
        if not text:
            text = token
        elif token in ",.!?:;…)»" or token.startswith("'") or text.endswith(("(", "«", "„")):
            text += token
        elif token == "—" or token == "-":
            text += " " + token
        else:
            text += " " + token
    return text


def brown_sentences(directory: pathlib.Path) -> Iterator[tuple[str, dict[str, str], dict[str, str]]]:
    for path in sorted((directory / "data" / "disambig").glob("*.xml")):
        try:
            root = ET.parse(path).getroot()
        except ET.ParseError:
            continue
        for index, sentence in enumerate(root.iter("sentence")):
            tokens = [(t.get("value") or "", t.get("lemma") or "") for t in sentence.iter("token")]
            if not tokens:
                continue
            text = unicodedata.normalize("NFC", detokenize([value for value, _ in tokens]))
            yield text, provenance("brown-uk", f"{path.stem}:{index}", sourceName="Корпус BRUK (brown-uk)"), dict(tokens)


def leipzig_sentences(path: pathlib.Path) -> Iterator[tuple[str, dict[str, str], dict[str, str] | None]]:
    with tarfile.open(path, "r:gz") as archive:
        member = next(m for m in archive.getmembers() if m.name.endswith("-sentences.txt"))
        handle = archive.extractfile(member)
        assert handle is not None
        for line in io.TextIOWrapper(handle, encoding="utf-8"):
            number, _, sentence = line.rstrip("\n").partition("\t")
            if sentence:
                yield unicodedata.normalize("NFC", sentence.strip()), provenance(
                    "leipzig-news-2020", f"ukr_news_2020_1M:{number}", sourceName="Leipzig Corpora Collection, Ukrainian news 2020"), None


# --------------------------------------------------------------------------------------
# The dictionary


class Dictionary:
    def __init__(self) -> None:
        self.entries: list[dict[str, Any]] = []
        self.by_key: dict[str, list[int]] = collections.defaultdict(list)
        self.stats: collections.Counter[str] = collections.Counter()
        self._spellings: dict[int, set[str]] = {}

    def add(self, entry: dict[str, Any]) -> int:
        index = len(self.entries)
        self.entries.append(entry)
        self.by_key[key(entry["canonicalForm"]["text"]["value"])].append(index)
        return index

    def traits(self, entry: dict[str, Any]) -> dict[str, str]:
        return {t["name"]: t["value"] for t in entry["canonicalForm"]["grammaticalFeatures"]}

    def set_trait(self, entry: dict[str, Any], name: str, value: str, replace: bool = False) -> bool:
        features = entry["canonicalForm"]["grammaticalFeatures"]
        for feature in features:
            if feature["name"] == name:
                if replace:
                    feature["value"] = value
                return False
        features.append({"name": name, "value": value})
        return True

    def add_trait_value(self, entry: dict[str, Any], name: str, value: str) -> None:
        features = entry["canonicalForm"]["grammaticalFeatures"]
        if not any(f["name"] == name and f["value"] == value for f in features):
            features.append({"name": name, "value": value})

    def spellings(self, index: int) -> set[str]:
        if index not in self._spellings:
            entry = self.entries[index]
            values = {key(entry["canonicalForm"]["text"]["value"])}
            values.update(key(form["text"]["value"]) for form in entry["forms"])
            self._spellings[index] = {value for value in values if value and " " not in value}
        return self._spellings[index]

    def example_count(self, entry: dict[str, Any]) -> int:
        return sum(len(s["examples"]) for s in entry["senses"])

    def example_keys(self, entry: dict[str, Any]) -> set[str]:
        return {text_key(e["text"]["value"]) for s in entry["senses"] for e in s["examples"]}

    def add_unlinked(self, index: int, example: dict[str, Any]) -> bool:
        """An example whose meaning is unknown: the single sense, or the corpus-example sense."""
        entry = self.entries[index]
        if text_key(example["text"]["value"]) in self.example_keys(entry):
            return False
        defined = [s for s in entry["senses"] if s["definitions"]]
        if len(defined) == 1 and len(entry["senses"]) == 1:
            destination = defined[0]
        else:
            destination = next((s for s in entry["senses"] if CORPUS_LABEL in s["labels"]), None)
            if destination is None:
                destination = {
                    "id": stable_id("sense", [entry["id"], CORPUS_LABEL]), "definitions": [], "examples": [],
                    "labels": [CORPUS_LABEL], "provenance": provenance("neoanki-corpus-examples"),
                }
                entry["senses"].append(destination)
        destination["examples"].append(example)
        return True


def new_entry(word: str, source: dict[str, str], identity: Any, senses: list[dict[str, Any]] | None = None) -> dict[str, Any]:
    return {
        "id": stable_id("neoanki-uk", identity),
        "language": LANGUAGE,
        "canonicalForm": {"id": "canonical", "text": localized(word), "kind": "lemma", "grammaticalFeatures": []},
        "forms": [],
        "pronunciations": [],
        "senses": senses or [],
        "provenance": source,
    }


def definition_tokens(value: str) -> set[str]:
    return {w for w in re.findall(r"[а-яіїєґ']{3,}", key(value)) if w not in {"який", "яка", "яке", "які", "що", "або", "для", "так", "той", "інш"}}


def similarity(a: str, b: str) -> float:
    left, right = definition_tokens(a), definition_tokens(b)
    if not left or not right:
        return 0.0
    return len(left & right) / len(left | right)


def stem_overlap(a: str, b: str) -> float:
    """Shared five-letter stems relative to the shorter definition: catches paraphrases."""
    left = {w[:5] for w in definition_tokens(a)}
    right = {w[:5] for w in definition_tokens(b)}
    if not left or not right:
        return 0.0
    return len(left & right) / min(len(left), len(right))


ENDING_ONLY_SENSE_RE = re.compile(r"^[А-Яа-яІіЇїЄєҐґ'’́-]+,\s*[а-яіїєґ́]{1,4},\s*[а-яіїєґ́]{1,4}\.?$")
FORM_OF_DEFINITION_RE = re.compile(
    r"^(?:дієприкметник|дієприслівник|дія за знач|стан за знач|властивість за знач|зменш|пестл|збільш|"
    r"жін\. до|чол\. до|прикм\. до|присл\. до|те саме, що|див\.|однокр\.|док\. до|недок\. до)",
    re.IGNORECASE,
)


def sense_definition(sense_record: dict[str, Any]) -> str:
    return " ".join(d["text"]["value"] for d in sense_record["definitions"])


class Builder:
    def __init__(self, args: argparse.Namespace) -> None:
        self.args = args
        self.dictionary = Dictionary()
        self.stats = self.dictionary.stats
        self.ipa = IPA(args.ipa_uk)

    # ---- meanings -------------------------------------------------------------------

    def load_sum(self) -> None:
        with zipfile.ZipFile(self.args.stardict) as archive:
            names = archive.namelist()
            index = archive.read(find_member(names, suffix=SUM_INDEX_SUFFIX))
            data = archive.read(find_member(names, suffix=SUM_DICT_SUFFIX))
        for word, article, offset, size in stardict_records(index, data):
            entry = normalize_sum_entry(word, article, offset, size, "")
            if entry is None:
                continue
            entry["provenance"]["sourceName"] = "Словник української мови в 11 томах (СУМ-11)"
            entry["canonicalForm"].setdefault("grammaticalFeatures", [])
            for form in entry["forms"]:
                if form.get("kind") == "stressed":
                    form["text"]["value"] = lower_stressed(form["text"]["value"], entry["canonicalForm"]["text"]["value"])
            for pronunciation in entry["pronunciations"]:
                representation = pronunciation["representations"][0]["text"]["_0"]
                representation["value"] = lower_stressed(representation["value"], entry["canonicalForm"]["text"]["value"])
                pronunciation["label"] = "Stressed headword (СУМ-11)"
            # A comparative or ending list the header parser left behind is not a meaning.
            entry["senses"] = [s for s in entry["senses"] if not ENDING_ONLY_SENSE_RE.match(sense_definition(s))]
            header = next((t["value"] for t in entry["canonicalForm"]["grammaticalFeatures"] if t["name"] == "dictionaryHeader"), "")
            for name, value in sum_header_traits(header).items():
                self.dictionary.set_trait(entry, name, value)
            self.dictionary.add(entry)
            self.stats["sum11.entries"] += 1
            self.stats["sum11.examples"] += self.dictionary.example_count(entry)
        if self.args.supplement:
            with self.args.supplement.open(encoding="utf-8") as source:
                for line in source:
                    entry = json.loads(line)
                    if key(entry["canonicalForm"]["text"]["value"]) in self.dictionary.by_key:
                        continue
                    entry["canonicalForm"].setdefault("id", "canonical")
                    entry["canonicalForm"].setdefault("kind", "lemma")
                    entry["canonicalForm"]["text"].setdefault("language", LANGUAGE)
                    self.dictionary.add(entry)
                    self.stats["supplement.entries"] += 1

    def wiki_example(self, record: dict[str, Any], title: str, index: int, spellings: set[str]) -> dict[str, Any] | None:
        source = provenance("uk-wiktionary", f"{title}:{index}", sourceName="Вікісловник (uk.wiktionary.org)",
                            attribution=record["attribution"],
                            sourceURL="https://uk.wiktionary.org/wiki/" + title.replace(" ", "_"))
        return example_record(record["text"], spellings, source, record["target"])

    def merge_wiktionary(self) -> None:
        if not self.args.wiktionary:
            return
        dictionary = self.dictionary
        for parsed in parse_wiktionary(self.args.wiktionary):
            self.stats["wiktionary.blocks"] += 1
            if self.stats["wiktionary.blocks"] % 5000 == 0:
                print(f"  wiktionary: {self.stats['wiktionary.blocks']:,} blocks", file=sys.stderr, flush=True)
            title = parsed["title"]
            candidates = dictionary.by_key.get(key(title), [])
            if candidates:
                scored = []
                for index in candidates:
                    entry = dictionary.entries[index]
                    stressed = {key(f["text"]["value"]) + f["text"]["value"] for f in entry["forms"] if f.get("kind") == "stressed"}
                    stress_bonus = 1.0 if any(key(s) + s in stressed for s in parsed["stressed"]) else 0.0
                    sense_score = sum(max((similarity(ws["definition"], sense_definition(s)) for s in entry["senses"]), default=0.0)
                                      for ws in parsed["senses"])
                    scored.append((stress_bonus + sense_score, -index, index))
                index = max(scored)[2]
                entry = dictionary.entries[index]
                self.stats["wiktionary.matched"] += 1
            else:
                source = provenance("uk-wiktionary", title, sourceName="Вікісловник (uk.wiktionary.org)",
                                    sourceURL="https://uk.wiktionary.org/wiki/" + title.replace(" ", "_"))
                if not parsed["senses"]:
                    continue
                entry = new_entry(title, source, ["uk-wiktionary", title, len(dictionary.entries)])
                index = dictionary.add(entry)
                self.stats["wiktionary.new_entries"] += 1
            spellings = {key(title)}
            for name, value in parsed["traits"].items():
                if value and dictionary.set_trait(entry, name, value):
                    self.stats[f"wiktionary.trait.{name}"] += 1
            for stressed in parsed["stressed"]:
                entry.setdefault("_stressed", []).append(("Stressed spelling (Ukrainian Wiktionary)", stressed))
            for value in parsed["ipa"]:
                entry.setdefault("_ipa", []).append(("IPA (Ukrainian Wiktionary)", value))
            if parsed["etymology"]:
                dictionary.set_trait(entry, "etymology", parsed["etymology"])
            for phrase in parsed["phrases"][:40]:
                dictionary.add_trait_value(entry, "phrase", phrase)
            for related in dict.fromkeys(parsed["related"][:60]):
                dictionary.add_trait_value(entry, "relatedWord", related)
            seen = dictionary.example_keys(entry)
            existing = [s for s in entry["senses"] if s["definitions"]]
            for number, wiki_sense in enumerate(parsed["senses"]):
                best, best_score = None, 0.0
                for candidate in existing:
                    score = similarity(wiki_sense["definition"], sense_definition(candidate))
                    if score > best_score:
                        best, best_score = candidate, score
                if best is not None and best_score >= 0.4:
                    destination = best
                    self.stats["wiktionary.senses_matched"] += 1
                elif best is None or (
                        best_score < 0.15
                        and max(stem_overlap(wiki_sense["definition"], sense_definition(c)) for c in existing) < 0.25
                        and not FORM_OF_DEFINITION_RE.match(wiki_sense["definition"])):
                    source = provenance("uk-wiktionary", f"{title}:{number}", sourceName="Вікісловник (uk.wiktionary.org)",
                                        sourceURL="https://uk.wiktionary.org/wiki/" + title.replace(" ", "_"))
                    destination = sense(["uk-wiktionary", entry["id"], number], wiki_sense["definition"], source,
                                        ["Вікісловник"] if existing else [])
                    entry["senses"].insert(len([s for s in entry["senses"] if s["definitions"]]), destination)
                    self.stats["wiktionary.senses_added"] += 1
                else:
                    self.stats["wiktionary.senses_ambiguous"] += 1
                    for record in wiki_sense["examples"]:
                        if text_key(record["text"]) not in seen:
                            parsed["unlinked"].append(record)
                    continue
                for relation, values in wiki_sense["relations"].items():
                    label = f"{relation}: {', '.join(values[:20])}"
                    if label not in destination["labels"]:
                        destination["labels"].append(label)
                        self.stats["wiktionary.relations"] += 1
                added = 0
                for number2, record in enumerate(wiki_sense["examples"]):
                    if text_key(record["text"]) in seen:
                        self.stats["wiktionary.examples_duplicate"] += 1
                        continue
                    if len(destination["examples"]) >= MAX_ADDED_EXAMPLES and added == 0 and destination["examples"]:
                        break
                    if added >= MAX_ADDED_EXAMPLES:
                        break
                    example = self.wiki_example(record, title, number * 100 + number2, spellings | dictionary.spellings(index))
                    if example:
                        destination["examples"].append(example)
                        seen.add(text_key(record["text"]))
                        added += 1
                        self.stats["wiktionary.examples_linked"] += 1
            entry.setdefault("_unlinked", []).extend(("wiki", title, record) for record in parsed["unlinked"])

    def merge_stardict_extras(self) -> None:
        dictionary = self.dictionary
        with zipfile.ZipFile(self.args.stardict) as archive:
            for record in foreign_words(archive):
                candidates = dictionary.by_key.get(key(record["word"]), [])
                if candidates:
                    entry = dictionary.entries[candidates[0]]
                    if record["origin"] and dictionary.set_trait(entry, "origin", record["origin"]):
                        self.stats["foreign.origin_added"] += 1
                    if not any(s["definitions"] for s in entry["senses"]):
                        entry["senses"][:0] = record["senses"]
                        self.stats["foreign.senses_added"] += len(record["senses"])
                    continue
                entry = new_entry(record["word"], record["source"], ["foreign", record["word"]], record["senses"])
                entry["_stressed"] = [("Stressed headword (Словник іншомовних слів)", record["stressed"])]
                if record["origin"]:
                    dictionary.set_trait(entry, "origin", record["origin"])
                dictionary.add(entry)
                self.stats["foreign.new_entries"] += 1
            for record in phraseology(archive):
                candidates = dictionary.by_key.get(record["word"], [])
                if candidates:
                    entry = dictionary.entries[candidates[0]]
                    seen = dictionary.example_keys(entry)
                    for item in record["senses"]:
                        best = max((similarity(sense_definition(item), sense_definition(s)) for s in entry["senses"]), default=0)
                        if best < 0.4:
                            item["examples"] = [e for e in item["examples"] if text_key(e["text"]["value"]) not in seen]
                            entry["senses"].append(item)
                            self.stats["phraseology.senses_added"] += 1
                    continue
                entry = new_entry(record["word"], record["source"], ["phrase", record["word"]], record["senses"])
                if record["stressed"]:
                    entry["_stressed"] = [("Stressed phrase (Фразеологічний словник)", record["stressed"])]
                dictionary.set_trait(entry, "partOfSpeech", "phrase")
                if record["header"]:
                    dictionary.set_trait(entry, "dictionaryHeader", record["header"])
                dictionary.add(entry)
                self.stats["phraseology.new_entries"] += 1
                self.stats["phraseology.examples"] += dictionary.example_count(entry)
            for record in mythology(archive):
                if dictionary.by_key.get(key(record["word"])):
                    self.stats["mythology.skipped_existing"] += 1
                    continue
                entry = new_entry(record["word"], record["source"], ["myth", record["word"]], record["senses"])
                dictionary.set_trait(entry, "partOfSpeech", "noun")
                if record["origin"]:
                    dictionary.set_trait(entry, "origin", record["origin"])
                dictionary.add(entry)
                self.stats["mythology.new_entries"] += 1

    # ---- grammar, forms and pronunciation --------------------------------------------

    def add_vesum_only_entries(self, unimorph_pos: dict[str, set[str]], frequency: dict[str, dict[str, int]]) -> None:
        minimum = self.args.minimum_unlisted_count
        for lemma_key in sorted(unimorph_pos):
            if lemma_key in self.dictionary.by_key:
                continue
            counts = frequency.get(lemma_key)
            if not counts or max(counts.values()) < minimum:
                continue
            entry = new_entry(lemma_key, provenance("vesum-unimorph", f"lemma:{lemma_key}",
                                                    sourceName="ВЕСУМ (dict_uk) via UniMorph"), ["vesum", lemma_key])
            self.dictionary.add(entry)
            self.stats["vesum.new_entries"] += 1

    def enrich(self) -> None:
        args, dictionary = self.args, self.dictionary
        wanted = set(dictionary.by_key)
        print("loading UniMorph…", file=sys.stderr)
        all_pos_keys: set[str] = set()
        with open_text(args.unimorph) as source:
            for line in source:
                lemma = line.split("\t", 1)[0]
                if lemma:
                    all_pos_keys.add(key(lemma))
        print("loading UberText frequencies…", file=sys.stderr)
        frequency = load_ubertext(args.ubertext) if args.ubertext else {}
        self.add_vesum_only_entries({k: set() for k in all_pos_keys}, frequency)
        del all_pos_keys
        wanted = set(dictionary.by_key)
        forms, unimorph_pos, unimorph_traits = load_unimorph(args.unimorph, wanted)
        print("loading ВЕСУМ, stress, heteronyms, MFA, Kaikki…", file=sys.stderr)
        vesum = load_vesum(args.vesum) if args.vesum else {}
        stress = load_stress(args.stress) if args.stress else {}
        heteronyms = load_heteronyms(args.heteronyms) if args.heteronyms else {}
        mfa = load_mfa(args.mfa) if args.mfa else {}
        kaikki = parse_kaikki(args.kaikki) if args.kaikki else {}

        for index, entry in enumerate(dictionary.entries):
            if index % 50000 == 0:
                print(f"  enriching: {index:,}/{len(dictionary.entries):,}", file=sys.stderr, flush=True)
            canonical = entry["canonicalForm"]["text"]["value"]
            lemma_key = key(canonical)
            homographs = len(dictionary.by_key[lemma_key])
            traits = dictionary.traits(entry)
            pos = traits.get("partOfSpeech")

            # Grammar traits: ВЕСУМ lemma features via UniMorph, then ВЕСУМ lemma lists, then Kaikki,
            # each only when it has one reading for this part of speech.
            readings = unimorph_traits.get(lemma_key, [])
            if pos:
                readings = [r for r in readings if r.get("partOfSpeech") == pos]
            elif homographs > 1:
                readings = []
            if len(readings) == 1:
                for name, value in readings[0].items():
                    if dictionary.set_trait(entry, name, value):
                        self.stats[f"unimorph.trait.{name}"] += 1
            pos = dictionary.traits(entry).get("partOfSpeech")
            infos = vesum.get(lemma_key, [])
            if pos:
                infos = [info for info in infos if info.get("partOfSpeech") == pos] or ([] if homographs > 1 else infos)
            if len({info.get("partOfSpeech") for info in infos}) == 1:
                for name, value in infos[0].items():
                    if dictionary.set_trait(entry, name, value):
                        self.stats[f"vesum.trait.{name}"] += 1
            if "partOfSpeech" not in dictionary.traits(entry) and len(unimorph_pos.get(lemma_key, ())) == 1:
                dictionary.set_trait(entry, "partOfSpeech", next(iter(unimorph_pos[lemma_key])))
                self.stats["unimorph.trait.partOfSpeech"] += 1
            pos = dictionary.traits(entry).get("partOfSpeech")
            kaikki_records = kaikki.get(lemma_key, [])
            if pos:
                kaikki_records = [r for r in kaikki_records if r["traits"].get("partOfSpeech") == pos] or (
                    [] if homographs > 1 else kaikki_records)
            if len(kaikki_records) == 1:
                for name, value in kaikki_records[0]["traits"].items():
                    if dictionary.set_trait(entry, name, value):
                        self.stats[f"kaikki.trait.{name}"] += 1
            pos = dictionary.traits(entry).get("partOfSpeech")

            # Frequency.
            if homographs == 1 or pos:
                value = entry_frequency(frequency.get(lemma_key), pos)
                if value is not None:
                    entry["frequency"] = value
                    self.stats["ubertext.frequency"] += 1

            # Forms with analyses and stress.
            kaikki_stress: dict[str, set[str]] = collections.defaultdict(set)
            for record in kaikki_records[:1] if len(kaikki_records) == 1 else []:
                for form_key, values in record["forms"].items():
                    kaikki_stress[form_key].update(values)
            existing = {f["text"]["value"].lower() for f in entry["forms"]} | {canonical.lower()}
            lemma_forms = forms.get(lemma_key, {}) if homographs == 1 or pos in unimorph_pos.get(lemma_key, set()) else {}
            if lemma_forms:
                self.stats["vesum.entries_with_forms"] += 1
            for form, analyses in lemma_forms.items():
                features = [{"name": "analysis", "value": analysis} for analysis in analyses]
                form_key = key(form)
                variants = sorted(kaikki_stress.get(form_key) or stress.get(form_key) or [])
                if vowel_count(form) > 1:
                    for variant in variants[:4]:
                        features.append({"name": "stressed", "value": variant})
                    if variants:
                        self.stats["stress.forms_stressed"] += 1
                if form.lower() == canonical.lower():
                    if analyses:
                        for analysis in analyses:
                            dictionary.add_trait_value(entry, "lemmaAnalysis", analysis)
                    continue
                if form.lower() in existing:
                    continue
                entry["forms"].append({
                    "text": localized(form), "kind": "inflected", "grammaticalFeatures": features[:200],
                    "provenance": provenance("vesum-unimorph", f"ukr:{lemma_key}"),
                })
                existing.add(form.lower())
                self.stats["vesum.forms"] += 1

            # Pronunciations: stressed spellings, then IPA and phones.
            stressed: list[tuple[str, str]] = []
            sum_stressed = [f["text"]["value"] for f in entry["forms"] if f.get("kind") == "stressed"]
            for value in sum_stressed:
                stressed.append(("Stressed headword (СУМ-11)", value))
            for label, value in entry.pop("_stressed", []):
                stressed.append((label, value))
            for record in kaikki_records[:1] if len(kaikki_records) == 1 else []:
                for value in record["stressed"]:
                    if stress_matches(value, canonical):
                        stressed.append(("Stressed spelling (English Wiktionary via Kaikki)", value))
            dictionary_variants = stress.get(lemma_key, [])
            hetero = heteronyms.get(lemma_key, [])
            if len(dictionary_variants) == 1 and not hetero:
                stressed.append(("Stressed spelling (ULIF stress dictionary)", dictionary_variants[0]))
            else:
                for value in dict.fromkeys(dictionary_variants + hetero):
                    stressed.append(("Stress variant (heteronym)", value))
            seen_stress: set[str] = set()
            pronunciations = entry["pronunciations"]
            has_sum_pronunciation = {p["representations"][0]["text"]["_0"]["value"] for p in pronunciations}
            primary_stress: list[str] = []
            for label, value in stressed:
                value = lower_stressed(value, canonical) if value.isupper() else unicodedata.normalize("NFC", value)
                if vowel_count(value) <= 1:
                    value = canonical if " " not in canonical else value
                apostrophe = "’" if "’" in canonical else "ʼ" if "ʼ" in canonical else "'"
                value = re.sub("['’ʼ]", apostrophe, value)
                if not stress_matches(value, canonical) or value in seen_stress:
                    continue
                seen_stress.add(value)
                primary_stress.append(value)
                if value in has_sum_pronunciation:
                    continue
                pronunciations.append({
                    "id": stable_id("pronunciation", ["orthographic-respelling", value, label]),
                    "scheme": "orthographic-respelling", "label": label,
                    "representations": [text_representation(value, LANGUAGE)], "formIDs": ["canonical"],
                    "provenance": provenance("ulif-stress-dictionary" if "ULIF" in label or "heteronym" in label else
                                             "uk-wiktionary" if "Ukrainian Wiktionary" in label else
                                             "kaikki-wiktionary" if "Kaikki" in label else "stardict-sum11"),
                })
                self.stats["pronunciation.stressed"] += 1
            if not primary_stress and vowel_count(canonical) == 1:
                primary_stress.append(canonical)
            ipa_values: set[str] = set()
            for value in primary_stress[:3]:
                if " " in value and len(value) > 40:
                    continue
                ipa = self.ipa(value)
                if ipa and ipa not in ipa_values:
                    ipa_values.add(ipa)
                    pronunciations.append({
                        "id": stable_id("pronunciation", ["ipa", ipa]), "scheme": "ipa",
                        "label": f"IPA (ipa-uk, from {value})",
                        "representations": [text_representation(f"[{ipa}]", None)], "formIDs": ["canonical"],
                        "provenance": provenance("ipa-uk"),
                    })
                    self.stats["pronunciation.ipa_generated"] += 1
            external_ipa = list(entry.pop("_ipa", []))
            for record in kaikki_records[:1] if len(kaikki_records) == 1 else []:
                external_ipa.extend(("IPA (English Wiktionary via Kaikki)", value) for value in record["ipa"])
            for label, value in external_ipa:
                bare = value.strip("[]/ ")
                if not bare or bare in ipa_values:
                    continue
                ipa_values.add(bare)
                pronunciations.append({
                    "id": stable_id("pronunciation", ["ipa", value, label]), "scheme": "ipa", "label": label,
                    "representations": [text_representation(value, None)], "formIDs": ["canonical"],
                    "provenance": provenance("kaikki-wiktionary" if "Kaikki" in label else "uk-wiktionary"),
                })
                self.stats["pronunciation.ipa_external"] += 1
            phones = mfa.get(lemma_key)
            if phones:
                pronunciations.append({
                    "id": stable_id("pronunciation", ["mfa", phones]), "scheme": "mfa-phones",
                    "label": "Phones (Montreal Forced Aligner Ukrainian dictionary)",
                    "representations": [text_representation(phones, None)], "formIDs": ["canonical"],
                    "provenance": provenance("mfa-ukrainian"),
                })
                self.stats["pronunciation.mfa"] += 1
            del entry["pronunciations"][1000:]

            # Kaikki's Ukrainian example text joins the unlinked pool.
            for record in kaikki_records[:1] if len(kaikki_records) == 1 else []:
                entry.setdefault("_unlinked", []).extend(("kaikki", record["line"], example) for example in record["examples"])

    # ---- examples ------------------------------------------------------------------

    def add_unlinked_examples(self) -> None:
        """Wiktionary and Kaikki examples whose meaning is unknown, before corpus sentences."""
        dictionary = self.dictionary
        for index, entry in enumerate(dictionary.entries):
            pending = entry.pop("_unlinked", [])
            added = 0
            for kind, origin, record in pending:
                if dictionary.example_count(entry) >= MAX_ADDED_EXAMPLES or added >= MAX_ADDED_EXAMPLES:
                    break
                if kind == "wiki":
                    example = self.wiki_example(record, origin, 9000 + added, dictionary.spellings(index))
                else:
                    source = provenance("kaikki-wiktionary", f"kaikki-uk:{origin}:{added}",
                                        sourceName="English Wiktionary via Kaikki.org (Ukrainian text only)",
                                        attribution=str(record.get("ref") or "")[:500])
                    example = example_record(record["text"], dictionary.spellings(index), source)
                if example and dictionary.add_unlinked(index, example):
                    added += 1
                    self.stats[f"{'wiktionary' if kind == 'wiki' else 'kaikki'}.examples_unlinked"] += 1

    def add_corpus_examples(self) -> None:
        dictionary = self.dictionary
        unique: dict[str, int] = {}
        ambiguous: set[str] = set()
        for lemma_key, indices in dictionary.by_key.items():
            if len(indices) != 1:
                continue
            for spelling in dictionary.spellings(indices[0]):
                if spelling in ambiguous:
                    continue
                if spelling in unique and unique[spelling] != indices[0]:
                    ambiguous.add(spelling)
                    del unique[spelling]
                else:
                    unique[spelling] = indices[0]
        need = {i for i, e in enumerate(dictionary.entries) if dictionary.example_count(e) < MAX_ADDED_EXAMPLES}
        print(f"corpus examples: {len(need):,} entries need examples", file=sys.stderr)
        added_by_entry: collections.Counter[int] = collections.Counter()
        sources: list[tuple[str, Iterable[tuple[str, dict[str, str], dict[str, str] | None]]]] = []
        if self.args.tatoeba:
            sources.append(("tatoeba", tatoeba_sentences(self.args.tatoeba)))
        for directory, source_id, name in ((self.args.ud_iu, "ud-uk-iu", "UD Ukrainian-IU"),
                                           (self.args.ud_parlamint, "ud-uk-parlamint", "UD Ukrainian-ParlaMint")):
            if directory:
                sources.append((source_id, conllu_sentences(directory, source_id, name)))
        if self.args.brown:
            sources.append(("brown-uk", brown_sentences(self.args.brown)))
        if self.args.leipzig:
            sources.append(("leipzig", leipzig_sentences(self.args.leipzig)))
        for name, sentences in sources:
            used = 0
            for sentence, source, lemmas in sentences:
                if not need:
                    break
                if not acceptable_sentence(sentence):
                    continue
                candidates: set[int] = set()
                if lemmas:
                    for surface, lemma in lemmas.items():
                        indices = dictionary.by_key.get(key(lemma), [])
                        if len(indices) == 1 and indices[0] in need and key(surface) in dictionary.spellings(indices[0]):
                            candidates.add(indices[0])
                else:
                    for match in EXAMPLE_WORD_RE.finditer(sentence):
                        index = unique.get(key(match.group()))
                        if index is not None and index in need:
                            candidates.add(index)
                for index in candidates:
                    entry = dictionary.entries[index]
                    example = example_record(sentence, dictionary.spellings(index), source)
                    if example is None or not dictionary.add_unlinked(index, example):
                        continue
                    added_by_entry[index] += 1
                    used += 1
                    self.stats[f"corpus.{name}.examples"] += 1
                    if dictionary.example_count(entry) >= MAX_ADDED_EXAMPLES:
                        need.discard(index)
            print(f"  {name}: {used:,} examples", file=sys.stderr)
        self.stats["corpus.entries_with_examples"] = len(added_by_entry)

    # ---- output --------------------------------------------------------------------

    @staticmethod
    def entry_spellings(entry: dict[str, Any]) -> set[str]:
        values = {key(entry["canonicalForm"]["text"]["value"])}
        values.update(key(form["text"]["value"]) for form in entry["forms"])
        return {value for value in values if value and " " not in value}

    def write(self, output: pathlib.Path) -> None:
        temporary = output.with_name(output.name + ".part")
        with temporary.open("w", encoding="utf-8", newline="\n") as destination:
            for entry in self.dictionary.entries:
                for private in [name for name in entry if name.startswith("_")]:
                    del entry[private]
                entry["senses"] = [s for s in entry["senses"] if s["definitions"] or s["examples"]]
                if not entry["senses"] and not entry["forms"] and not entry["pronunciations"]:
                    self.stats["output.skipped_empty"] += 1
                    continue
                spellings = None
                for sense_record in entry["senses"]:
                    sense_record["examples"] = list({e["id"]: e for e in sense_record["examples"]}.values())
                    for example in sense_record["examples"]:
                        if "target" in example and example["target"]:
                            continue
                        example.pop("target", None)
                        if spellings is None:
                            spellings = self.entry_spellings(entry)
                        target = example_target_for(example["text"]["value"], entry["canonicalForm"]["text"]["value"], spellings)
                        if target:
                            example["target"] = target
                            self.stats["output.targets_recomputed"] += 1
                # Homonym sections of one Wiktionary page can add senses with the same identity.
                for records in (entry["senses"], entry["pronunciations"], entry["forms"]):
                    seen_ids: set[str] = {"canonical"} if records is entry["forms"] else set()
                    for record in records:
                        identity = record.get("id")
                        if identity is None:
                            continue
                        suffix = 1
                        while record["id"] in seen_ids:
                            suffix += 1
                            record["id"] = f"{identity}-{suffix}"
                        seen_ids.add(record["id"])
                destination.write(json.dumps(entry, ensure_ascii=False, separators=(",", ":")) + "\n")
                self.stats["output.entries"] += 1
                self.stats["output.forms"] += len(entry["forms"])
                self.stats["output.senses"] += sum(1 for s in entry["senses"] if s["definitions"])
                self.stats["output.examples"] += self.dictionary.example_count(entry)
                self.stats["output.pronunciations"] += len(entry["pronunciations"])
                if entry.get("frequency") is not None:
                    self.stats["output.with_frequency"] += 1
                if self.dictionary.example_count(entry):
                    self.stats["output.with_examples"] += 1
        temporary.replace(output)

    def run(self) -> collections.Counter[str]:
        print("loading СУМ-11…", file=sys.stderr)
        self.load_sum()
        print("merging Ukrainian Wiktionary…", file=sys.stderr)
        self.merge_wiktionary()
        print("merging foreign-word, phraseological and mythology dictionaries…", file=sys.stderr)
        self.merge_stardict_extras()
        self.enrich()
        self.add_unlinked_examples()
        self.add_corpus_examples()
        print("writing…", file=sys.stderr)
        self.write(self.args.output)
        return self.stats


def parse_arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n", 1)[0])
    path = pathlib.Path
    parser.add_argument("--stardict", required=True, type=path, help="Stardict.Ukr.zip")
    parser.add_argument("--unimorph", required=True, type=path, help="UniMorph ukr.xz")
    parser.add_argument("--output", required=True, type=path)
    parser.add_argument("--supplement", type=path)
    parser.add_argument("--wiktionary", type=path, help="ukwiktionary pages-articles .xml.bz2")
    parser.add_argument("--vesum", type=path, help="dict_uk data/dict directory")
    parser.add_argument("--stress", type=path, help="ukrainian-word-stress-dictionary stress.txt")
    parser.add_argument("--heteronyms", type=path)
    parser.add_argument("--ipa-uk", type=path, help="ipa-uk checkout")
    parser.add_argument("--mfa", type=path, help="ukrainian_mfa.dict")
    parser.add_argument("--ubertext", type=path, help="UberText 2 lemma frequency .csv.xz")
    parser.add_argument("--kaikki", type=path)
    parser.add_argument("--tatoeba", type=path)
    parser.add_argument("--ud-iu", type=path)
    parser.add_argument("--ud-parlamint", type=path)
    parser.add_argument("--brown", type=path, help="brown-uk/corpus checkout")
    parser.add_argument("--leipzig", type=path)
    parser.add_argument("--minimum-unlisted-count", type=int, default=200,
                        help="UberText count needed to add a ВЕСУМ lemma that no dictionary defines")
    parser.add_argument("--stats", type=path, help="write coverage statistics as JSON")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_arguments(sys.argv[1:] if argv is None else argv)
    if args.output.exists():
        raise SystemExit(f"output already exists: {args.output}")
    stats = Builder(args).run()
    report = dict(sorted(stats.items()))
    if args.stats:
        args.stats.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    for name, value in report.items():
        print(f"{name}: {value:,}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
