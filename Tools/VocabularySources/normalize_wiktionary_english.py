#!/usr/bin/env python3
"""Open English WordNet merged with English Wiktionary (Kaikki.org) and Tatoeba English.

Reads local, already-downloaded files only; performs no network access.

- OEWN entries (``normalize_learning_dictionaries.wordnet_records``) keep their senses, examples,
  IPA, usage-count traits, letter labels and archaic variant forms, and come first.
- A Wiktionary entry with the same headword and part of speech adds its IPA (labelled by accent),
  enPR respellings, inflected and alternative forms with their grammatical tags, and every sense
  that is not a near-duplicate of an OEWN definition, each with its own examples and quotations.
  A near-duplicate gives its examples to the OEWN sense it repeats instead.
- Wiktionary entries for words or parts of speech OEWN lacks (pronoun "it", determiner "the",
  interjection "come", proper nouns, phrases, affixes) become entries of their own, with the OANC
  written count of the matching OANC tag as their ``neoanki.usageCount`` trait.
- Form-of and alt-of entries ("came: simple past of come", "develope: archaic spelling of develop")
  become inflected and variant forms of the word they name.
- Proper nouns that are only "A surname" or "A town in ..." are left out (``GENERIC_NAME``).
- A single-sense entry with no example gains up to ``--tatoeba-max-examples`` Tatoeba sentences
  that contain one of its spellings exactly once; a word with several senses gets none, so a
  sentence is never shown under the wrong meaning.
- An entry without IPA takes its spelling's IPA from other entries when they all agree, else a
  CMU Pronouncing Dictionary pronunciation converted to IPA (``--cmudict``).
- Each lowercase word gets one ``frequency``: its total OANC written count over every OANC tag.

Wikimedia Commons pronunciation audio is not included: Kaikki lists one URL per recording, and
downloading hundreds of thousands of individual Commons files was intentionally avoided.
"""

from __future__ import annotations

import argparse
import bz2
import csv
import gzip
import hashlib
import json
import re
import sys
import tarfile
import urllib.parse
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from english_examples import (GLOSS_CORPUS, MAX_GLOSS_EXAMPLES_PER_SENSE, MAX_SEMCOR_EXAMPLES_PER_SENSE,  # noqa: E402
                              SEMCOR, SpellingIndex, add_matched_examples, add_tagged_examples, gloss_attribution,
                              gloss_definitions, gloss_examples, leipzig_sentences, oewn_senses, readable,
                              semcor_examples, semcor_sentences, semcor_tag_counts)
from english_frequency import wordfreq_frequencies, wordfreq_table  # noqa: E402
from english_senses import Synsets, paraphrased_sense  # noqa: E402
from english_usage import LETTER_SENSE  # noqa: E402
from normalize_kaikki import STRUCTURAL_FORM_TAGS, is_lexical_surface, valid_bold_target  # noqa: E402
from normalize_learning_dictionaries import (SENSE_TAG_COUNT, USAGE_COUNT, english_data, localized,  # noqa: E402
                                             unique_target, usage_count, word_frequencies, wordnet_records)

WIKTIONARY_LICENSE = "CC BY-SA 4.0 and GFDL"
WIKTIONARY = {
    "sourceID": "kaikki-wiktionary-en",
    "sourceName": "English Wiktionary via Kaikki.org",
    "attribution": "Wiktionary contributors, extracted by Kaikki.org (Tatu Ylonen, wiktextract)",
    "license": WIKTIONARY_LICENSE,
}
# Record-level provenance stays short: nearly a million records repeat it, and the pack manifest
# names every source's attribution and license.
WIKTIONARY_SOURCE = {"sourceID": "kaikki-wiktionary-en"}
EXAMPLE_SOURCE = {"sourceID": "kaikki-wiktionary-en", "sourceName": "Wiktionary"}
TATOEBA = {"sourceID": "tatoeba", "sourceName": "Tatoeba"}

# Kaikki parts of speech that are an OEWN part of speech; a proper noun (name) also merges into a
# capitalized OEWN noun (London).
OEWN_CLASSES = {"noun": "n", "name": "n", "verb": "v", "adj": "a", "adv": "r"}
OEWN_POS_CLASS = {"n": "n", "v": "v", "a": "a", "s": "a", "r": "r"}
# The partOfSpeech trait of a Wiktionary-only entry. Closed classes use the names Reading Mode
# recognizes as a function word's own entry (ReadingEntryRanking.closedClasses).
PARTS_OF_SPEECH = {
    "noun": "noun", "name": "proper noun", "verb": "verb", "adj": "adjective", "adv": "adverb",
    "pron": "pronoun", "det": "determiner", "article": "article", "prep": "preposition",
    "postp": "postposition", "conj": "conjunction", "intj": "interjection", "particle": "particle",
    "contraction": "contraction", "num": "numeral", "phrase": "phrase", "prep_phrase": "prepositional phrase",
    "adv_phrase": "adverbial phrase", "proverb": "proverb", "prefix": "prefix", "suffix": "suffix",
    "infix": "infix", "interfix": "interfix", "circumfix": "circumfix", "symbol": "symbol",
    "character": "character",
}
SKIPPED_POS = {"punct"}
# The OANC tags a Wiktionary part of speech is counted under.
OANC_TAGS = {
    "noun": ("NOUN",), "verb": ("VERB", "MODAL"), "adj": ("ADJ",), "adv": ("ADV",), "pron": ("PRON", "EX"),
    "det": ("DET",), "article": ("DET",), "prep": ("PREP",), "conj": ("CONJ",), "particle": ("PART",),
    "intj": ("INTJ",),
}
# Accent tags as a reader names them.
ACCENTS = {
    "Received-Pronunciation": "UK (RP)", "General-American": "US (General American)", "UK": "UK", "US": "US",
    "Canada": "Canada", "Canadian": "Canada", "Australia": "Australia", "General-Australian": "Australia",
    "New-Zealand": "New Zealand", "Ireland": "Ireland", "Scotland": "Scotland", "Northern-England": "Northern England",
    "Southern-England": "Southern England", "Standard": "standard", "Estuary-English": "Estuary English",
    "Cockney": "Cockney", "Wales": "Wales", "Welsh": "Wales", "South-Africa": "South Africa", "India": "India",
}
# A proper noun whose every sense only says what kind of name it is ("A surname.", "A town in
# Essex, England.") is left out: hundreds of thousands of them would crowd the pack's size limit
# without telling a learner anything about the word.
GENERIC_NAME = re.compile(
    r"^(?:an? )(?:(?:habitational |patronymic |occupational )?surname|(?:male |female |unisex )?given name|"
    r"placename|place name|town|village|city|hamlet|river|county|township|census-designated place|"
    r"unincorporated community|neighbourhood|neighborhood|suburb|locality|parish|municipality)\b", re.IGNORECASE)
DEFINITION_STOPWORDS = frozenset(
    "a an the of to in on for or and with by as at from that which who whom this these those is are be "
    "being been it its something someone somebody one ones any used use etc especially".split())
DUPLICATE_SIMILARITY = 0.5
MAX_EXAMPLES_PER_SENSE = 6
MAX_EXAMPLE_CODEPOINTS = 600
MAX_ATTRIBUTION_CODEPOINTS = 300
# Kaikki lists some relation notes as examples ("Near-synonyms: lockkeeper, locktender"); they are
# not uses of the word.
RELATION_NOTE = re.compile(r"^(?:Near-)?(?:synonyms?|antonyms?|meronyms?|holonyms?|hypernyms?|hyponyms?|"
                           r"coordinate terms?|troponyms?)\s*:", re.IGNORECASE)


def content_words(text):
    return {word for word in re.findall(r"[a-z]+", text.lower()) if word not in DEFINITION_STOPWORDS}


def similarity(a, b):
    """Jaccard similarity of two glosses' content words."""
    if not a or not b:
        return 0.0
    return len(a & b) / len(a | b)


def accent_label(sound):
    names = list(dict.fromkeys(ACCENTS.get(tag, tag.replace("-", " ")) for tag in sound.get("tags", [])
                               if isinstance(tag, str)))
    if isinstance(sound.get("note"), str) and sound["note"].strip():
        names.append(sound["note"].strip())
    return ", ".join(names)


def bare_ipa(value):
    return re.sub(r"[/\[\]\s]", "", value)


def wiktionary_pronunciations(sounds, record_id):
    """IPA by accent and enPR respellings from Kaikki ``sounds``, without duplicates."""
    result, seen = [], set()
    for sound in sounds:
        if not isinstance(sound, dict):
            continue
        for scheme, key, default in (("ipa", "ipa", "IPA"), ("enpr", "enpr", "enPR")):
            value = sound.get(key)
            if not isinstance(value, str) or not value.strip():
                continue
            label = accent_label(sound)
            label = f"{default}, {label}" if scheme == "enpr" and label else label or default
            identity = (scheme, label, value.strip())
            if identity in seen:
                continue
            seen.add(identity)
            result.append({"scheme": scheme, "label": label,
                           "representations": [{"text": {"_0": {"value": value.strip()}}}],
                           "provenance": {**WIKTIONARY_SOURCE, "recordID": record_id}})
    return result


# Early modern typography: long s, VV for W, u for v between vowels (liue, haue, loue), v for u
# at the start of a word (vnto, vpon). A quotation dated before 1700 is early modern too.
EARLY_MODERN_TEXT = re.compile(r"ſ|VV|\b[a-z]*[aeio]u[aeio][a-z]*\b|\b[Vv][np][a-z]")
EARLY_MODERN_YEAR = 1700


def early_modern(example):
    """Whether an example is an early modern quotation: its text uses early modern typography, or
    its reference starts with a year before 1700 ("1611, The Holy Bible ...")."""
    text = example["text"]["value"]
    if EARLY_MODERN_TEXT.search(text) and not re.search(r"\b(?:queue|queued|queues|onomatopoeia)\b", text, re.IGNORECASE):
        return True
    reference = (example.get("provenance") or {}).get("attribution") or ""
    year = re.match(r"\s*(?:[ac]\.\s*)?(\d{3,4})\b", reference)
    return bool(year) and int(year[1]) < EARLY_MODERN_YEAR


def order_examples(entries):
    """Puts each sense's examples with a cloze target first, then modern ones before early modern
    quotations, keeping the order otherwise; no text is changed."""
    for entry in entries:
        for sense in entry["senses"]:
            sense["examples"].sort(key=lambda example: ("target" not in example, early_modern(example)))


def sense_examples(sense, spellings):
    """A Wiktionary sense's examples: short usage examples before quotations, with an exact cloze
    target from Wiktionary's bold span or, failing that, the one occurrence of a spelling."""
    candidates = []
    for example in sense.get("examples", []):
        text = example.get("text") if isinstance(example, dict) else None
        if not isinstance(text, str) or not text.strip() or len(text) > MAX_EXAMPLE_CODEPOINTS or RELATION_NOTE.match(text):
            continue
        result = {"text": localized(text, "en"), "provenance": dict(EXAMPLE_SOURCE)}
        target = valid_bold_target(example, text) or unique_target(text, spellings, "en")
        if target:
            result["target"] = target
        reference = example.get("ref")
        if isinstance(reference, str) and reference.strip():
            result["provenance"]["attribution"] = reference.strip()[:MAX_ATTRIBUTION_CODEPOINTS]
        quotation = example.get("type") == "quotation"
        candidates.append(((target is None, early_modern(result), quotation, len(text)), result))
    candidates.sort(key=lambda item: item[0])
    return [result for _, result in candidates[:MAX_EXAMPLES_PER_SENSE]]


def wiktionary_senses(record, spellings):
    """Senses of a Kaikki record that have a meaning of their own (form-of senses are forms)."""
    result = []
    for sense in record.get("senses", []):
        tags = [tag for tag in sense.get("tags", []) if isinstance(tag, str)]
        glosses = [gloss for gloss in sense.get("glosses", []) if isinstance(gloss, str) and gloss.strip()]
        if link_kind(sense) or not glosses:
            continue
        gloss = glosses[-1].strip()
        labels = [tag for tag in tags if tag not in ("alt-of",)]
        if LETTER_SENSE.search(gloss):
            labels.append("letter")
        sense_id = sense.get("id") if isinstance(sense.get("id"), str) else None
        identifier = "wikt-" + hashlib.sha256(f"{record['word']}|{record['pos']}|{sense_id}|{gloss}".encode()).hexdigest()[:20]
        result.append({
            "id": identifier,
            "definitions": [{"text": localized(gloss, "en")}],
            "examples": sense_examples(sense, spellings),
            "labels": list(dict.fromkeys(labels)),
            "provenance": {"sourceID": WIKTIONARY["sourceID"], "recordID": sense_id or identifier},
        })
    return result


def wiktionary_forms(record):
    """Inflected and alternative spellings with their grammatical tags."""
    result = []
    for value in record.get("forms", []):
        text = value.get("form") if isinstance(value, dict) else None
        tags = [tag for tag in value.get("tags", []) if isinstance(tag, str)] if isinstance(value, dict) else []
        if (not is_lexical_surface(text) or text == record["word"] or STRUCTURAL_FORM_TAGS.intersection(tags)
                or {"canonical", "romanization"} & set(tags)):
            continue
        kind = "variant" if "alternative" in tags else "inflected"
        result.append((text.strip(), kind, tuple(tag for tag in tags if tag != "alternative")))
    return result


def link_kind(sense):
    """``inflected`` for a form-of sense, ``variant`` for an alt-of one (develope: archaic spelling
    of develop), None for a sense with a meaning of its own."""
    tags = sense.get("tags") or []
    if "form-of" in tags and sense.get("form_of"):
        return "inflected"
    if "alt-of" in tags and sense.get("alt_of"):
        return "variant"
    return None


def form_of_targets(record):
    """(target word, kind, tags) for each form-of or alt-of sense of a record whose senses are all
    links, else None: such a record is a spelling of another word, not a word of its own."""
    senses = record.get("senses", [])
    if not senses or not all(link_kind(sense) for sense in senses):
        return None
    result = []
    for sense in senses:
        kind = link_kind(sense)
        tags = tuple(tag for tag in sense.get("tags", []) if tag not in ("form-of", "alt-of", "alternative"))
        for target in sense.get("form_of" if kind == "inflected" else "alt_of", []) or []:
            if isinstance(target, dict) and is_lexical_surface(target.get("word")):
                result.append((target["word"].strip(), kind, tags))
    return result


class Wiktionary:
    """Kaikki English records grouped by (headword, Kaikki part of speech)."""

    def __init__(self):
        self.groups = {}
        self.folded = {}  # (target word, pos) -> [(form, kind, tags)]
        # word -> [pronunciations of one form-of record]: the IPA Wiktionary gives a spelling on a
        # page whose entries are all forms of other words (bombing: the verb form of bomb).
        self.form_pronunciations = {}
        self.records = 0
        self.form_of_records = 0

    def add(self, record):
        word, pos = record.get("word"), record.get("pos")
        if record.get("lang_code") != "en" or not is_lexical_surface(word) or pos in SKIPPED_POS:
            return
        self.records += 1
        targets = form_of_targets(record)
        if targets is not None:
            self.form_of_records += 1
            pronunciations = wiktionary_pronunciations(record.get("sounds", []), f"{word}|{pos}|{record.get('etymology_number', 1)}")
            if any(pronunciation["scheme"] == "ipa" for pronunciation in pronunciations):
                self.form_pronunciations.setdefault(word, []).append(pronunciations)
            for target, kind, tags in targets:
                self.folded.setdefault((target, pos), []).append((word, kind, tags))
            return
        record_id = f"{word}|{pos}|{record.get('etymology_number', 1)}"
        spellings = [word] + [form for form, _, _ in wiktionary_forms(record)]
        group = self.groups.setdefault((word, pos), {"senses": [], "pronunciations": [], "forms": [], "ids": []})
        group["ids"].append(record_id)
        known = {sense["id"] for sense in group["senses"]}
        for sense in wiktionary_senses(record, spellings):
            # Two etymologies can repeat a sense word for word; it is the same sense once.
            if sense["id"] not in known:
                known.add(sense["id"])
                group["senses"].append(sense)
        group["pronunciations"] += wiktionary_pronunciations(record.get("sounds", []), record_id)
        group["forms"] += wiktionary_forms(record)

    @classmethod
    def read(cls, path):
        result = cls()
        with gzip.open(path, "rt", encoding="utf-8") if str(path).endswith(".gz") else open(path, encoding="utf-8") as source:
            for line in source:
                if line.strip():
                    result.add(json.loads(line))
        return result


def oanc_counts(path):
    """Lingevo's OANC written list as {lemma: {tag: count}}."""
    counts = {}
    with open(path, encoding="utf-8", newline="") as source:
        for row in csv.DictReader(source):
            counts.setdefault(row["lemma"], {})[row["pos"]] = counts.get(row["lemma"], {}).get(row["pos"], 0) + int(row["count"])
    return counts


def add_pronunciations(entry, pronunciations):
    seen = {bare_ipa(representation["text"]["_0"]["value"]) for pronunciation in entry["pronunciations"]
            for representation in pronunciation["representations"] if "text" in representation}
    for pronunciation in pronunciations:
        value = bare_ipa(pronunciation["representations"][0]["text"]["_0"]["value"])
        if value in seen:
            continue
        seen.add(value)
        entry["pronunciations"].append(pronunciation)


def add_forms(entry, forms):
    headword = entry["canonicalForm"]["text"]["value"]
    existing = {(form["text"]["value"], form["kind"]): form for form in entry["forms"]}
    for text, kind, tags in forms:
        if text == headword:
            continue
        features = [{"name": "tag", "value": tag} for tag in tags]
        if (text, kind) in existing:
            known = existing[(text, kind)]["grammaticalFeatures"]
            known += [feature for feature in features if feature not in known]
            continue
        if kind == "inflected" and (text, "variant") in existing:
            continue
        form = {"text": localized(text, "en"), "kind": kind, "grammaticalFeatures": features}
        existing[(text, kind)] = form
        entry["forms"].append(form)


def add_senses(entry, senses, synsets=None, pos=None):
    """Appends senses that do not repeat an OEWN definition; a repeat lends its examples instead. A
    repeat shares at least half its content words with the definition, or names a synonym only that
    OEWN sense has (``english_senses.paraphrased_sense``: portent's "...; an omen.")."""
    own = [(sense, content_words(" ".join(definition["text"]["value"] for definition in sense["definitions"])))
           for sense in entry["senses"]]
    headword = entry["canonicalForm"]["text"]["value"]
    added = duplicates = 0
    for sense in senses:
        gloss = sense["definitions"][0]["text"]["value"]
        words = content_words(gloss)
        match = max(own, key=lambda item: similarity(words, item[1]), default=None)
        repeated = match[0] if match and similarity(words, match[1]) >= DUPLICATE_SIMILARITY else None
        if repeated is None and synsets is not None and pos:
            repeated = paraphrased_sense(gloss, [item[0] for item in own], headword, pos, synsets)
        if repeated is not None:
            duplicates += 1
            known = {example["text"]["value"] for example in repeated["examples"]}
            repeated["examples"] += [example for example in sense["examples"] if example["text"]["value"] not in known]
            continue
        entry["senses"].append(sense)
        added += 1
    return added, duplicates


# Wiktionary senses with these labels come after a word's other Wiktionary senses: a reader looking
# a word up wants its current meaning first (may: "To be able to" before obsolete "To be strong").
LATER_LABELS = frozenset({"obsolete", "archaic", "dated", "rare"})


def current_first(senses):
    return sorted(senses, key=lambda sense: bool(LATER_LABELS.intersection(sense["labels"])))


def merged_entries(wordnet, wiktionary, oanc=None, stats=None, synsets=None):
    """OEWN entries enriched from Wiktionary, then Wiktionary-only entries."""
    stats = stats if stats is not None else {}
    used = set()
    by_key = {}
    for entry in wordnet:
        part = next((trait["value"] for trait in entry["canonicalForm"]["grammaticalFeatures"]
                     if trait["name"] == "partOfSpeech"), None)
        letter = {"noun": "n", "verb": "v", "adjective": "a", "adverb": "r"}.get(part)
        by_key.setdefault((entry["canonicalForm"]["text"]["value"], letter), []).append(entry)
    for (word, letter), entries in by_key.items():
        target = entries[0]
        for pos, cls in OEWN_CLASSES.items():
            if cls != letter:
                continue
            # A spelling of this word (develope) folds in even when Wiktionary has no entry of it.
            add_forms(target, wiktionary.folded.get((word, pos), []))
            if (word, pos) not in wiktionary.groups:
                continue
            group = wiktionary.groups[(word, pos)]
            used.add((word, pos))
            add_pronunciations(target, group["pronunciations"])
            add_forms(target, group["forms"])
            added, duplicates = add_senses(target, current_first(group["senses"]), synsets, letter)
            stats["senses_added_to_oewn"] = stats.get("senses_added_to_oewn", 0) + added
            stats["senses_repeating_oewn"] = stats.get("senses_repeating_oewn", 0) + duplicates
            stats["oewn_entries_enriched"] = stats.get("oewn_entries_enriched", 0) + 1
        yield from entries
    for (word, pos), group in wiktionary.groups.items():
        if (word, pos) in used or not group["senses"]:
            continue
        if pos == "name" and all(GENERIC_NAME.search(sense["definitions"][0]["text"]["value"]) for sense in group["senses"]):
            stats["generic_names_left_out"] = stats.get("generic_names_left_out", 0) + 1
            continue
        stats["wiktionary_only_entries"] = stats.get("wiktionary_only_entries", 0) + 1
        traits = [{"name": "partOfSpeech", "value": PARTS_OF_SPEECH.get(pos, pos)}]
        count = sum((oanc or {}).get(word, {}).get(tag, 0) for tag in OANC_TAGS.get(pos, ())) if word == word.lower() else 0
        if count:
            traits.append({"name": USAGE_COUNT, "value": str(count)})
        entry = {
            "id": "wiktionary:" + hashlib.sha256(f"{word}|{pos}".encode()).hexdigest()[:24],
            "language": "en",
            "canonicalForm": {"text": localized(word, "en"), "kind": "lemma", "grammaticalFeatures": traits},
            "forms": [],
            "senses": current_first(group["senses"]),
            "pronunciations": [],
            "provenance": {**WIKTIONARY_SOURCE, "recordID": group["ids"][0],
                           "sourceURL": "https://en.wiktionary.org/wiki/" + urllib.parse.quote(word, safe="")},
        }
        add_pronunciations(entry, group["pronunciations"])
        add_forms(entry, group["forms"])
        add_forms(entry, wiktionary.folded.get((word, pos), []))
        yield entry


CMUDICT = {"sourceID": "cmudict", "sourceName": "CMU Pronouncing Dictionary"}
ARPABET_VOWELS = {
    "AA": "ɑ", "AE": "æ", "AH": "ʌ", "AO": "ɔ", "AW": "aʊ", "AY": "aɪ", "EH": "ɛ", "ER": "ɝ", "EY": "eɪ",
    "IH": "ɪ", "IY": "i", "OW": "oʊ", "OY": "ɔɪ", "UH": "ʊ", "UW": "u",
}
# Unstressed AH and ER are the reduced vowels.
ARPABET_REDUCED = {"AH": "ə", "ER": "ɚ"}
ARPABET_CONSONANTS = {
    "B": "b", "CH": "tʃ", "D": "d", "DH": "ð", "F": "f", "G": "ɡ", "HH": "h", "JH": "dʒ", "K": "k", "L": "l",
    "M": "m", "N": "n", "NG": "ŋ", "P": "p", "R": "ɹ", "S": "s", "SH": "ʃ", "T": "t", "TH": "θ", "V": "v",
    "W": "w", "Y": "j", "Z": "z", "ZH": "ʒ",
}
# English syllable onsets of more than one consonant; with every single consonant but NG, they place
# a stress mark before its syllable by the maximal onset principle (serendipity: ˌsɛɹənˈdɪpɪti).
LEGAL_ONSETS = {tuple(onset.split()) for onset in """
    P L|P R|P Y|B L|B R|B Y|T R|T W|D R|D W|K L|K R|K W|K Y|G L|G R|G W|F L|F R|F Y|TH R|TH W|SH R|V Y|M Y|HH Y|
    S P|S T|S K|S M|S N|S L|S W|S F|S P L|S P R|S P Y|S T R|S K L|S K R|S K W|S K Y""".replace("\n", " ").split("|")}


def is_onset(consonants):
    return len(consonants) == 1 and consonants[0] != "NG" or tuple(consonants) in LEGAL_ONSETS


def arpabet_ipa(phones):
    """A CMUdict pronunciation in IPA (General American), with ˈ and ˌ before stressed syllables of
    words with more than one: S EH2 R AH0 N D IH1 P IH0 T IY0 -> /ˌsɛɹənˈdɪpɪti/."""
    vowels = [index for index, phone in enumerate(phones) if phone[-1].isdigit()]
    if not vowels:
        return None
    marks = {}
    if len(vowels) > 1:
        previous = -1
        for vowel in vowels:
            stress = phones[vowel][-1]
            cluster = phones[previous + 1:vowel]
            start = previous + 1
            if previous >= 0:
                for split in range(len(cluster) + 1):
                    if not cluster[split:] or is_onset(cluster[split:]):
                        start = previous + 1 + split
                        break
            if stress in "12":
                marks[start] = "ˈ" if stress == "1" else "ˌ"
            previous = vowel
    result = []
    for index, phone in enumerate(phones):
        result.append(marks.get(index, ""))
        base = phone.rstrip("012")
        if phone[-1].isdigit():
            result.append(ARPABET_REDUCED.get(base, ARPABET_VOWELS.get(base, "")) if phone[-1] == "0"
                          else ARPABET_VOWELS.get(base, ""))
        else:
            if base not in ARPABET_CONSONANTS:
                return None
            result.append(ARPABET_CONSONANTS[base])
    return "/" + "".join(result) + "/"


def cmudict_pronunciations(path):
    """CMUdict as {word: [IPA]}, variants in file order."""
    result = {}
    with open(path, encoding="utf-8", errors="replace") as source:
        for line in source:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            word, *phones = line.split()
            word = re.sub(r"\(\d+\)$", "", word)
            if ipa := arpabet_ipa(phones):
                result.setdefault(word, [])
                if ipa not in result[word]:
                    result[word].append(ipa)
    return result


def has_ipa(entry):
    return any(pronunciation["scheme"] == "ipa" for pronunciation in entry["pronunciations"])


def ipa_set(pronunciations):
    return frozenset(bare_ipa(representation["text"]["_0"]["value"]) for pronunciation in pronunciations
                     if pronunciation["scheme"] == "ipa" for representation in pronunciation["representations"])


def fill_pronunciations(entries, cmudict=None, form_pronunciations=None):
    """Gives an entry without IPA its spelling's IPA from other entries, and from Wiktionary's form-of
    records of the same spelling (``form_pronunciations``), when they all agree (few: its noun and
    adjective share /fju/; bombing: the noun takes the IPA of the verb form; the noun and verb record
    differ, so neither lends), then a CMUdict pronunciation: every variant when the entry is its
    spelling's only one, else one when CMUdict has one. Returns (shared, from CMUdict)."""
    by_word = {}
    for entry in entries:
        by_word.setdefault(entry["canonicalForm"]["text"]["value"], []).append(entry)
    shared = cmu = 0
    for word, group in by_word.items():
        records = (form_pronunciations or {}).get(word, [])
        sets = {ipa_set(entry["pronunciations"]) for entry in group if has_ipa(entry)} | {ipa_set(record) for record in records}
        lender = next((entry["pronunciations"] for entry in group if has_ipa(entry)), None) or (records[0] if records else None)
        # An all-caps headword is usually an initialism (IT, SET), which CMUdict does not spell out.
        variants = (cmudict or {}).get(word.lower(), []) if " " not in word and not word.isupper() else []
        for entry in group:
            if has_ipa(entry):
                continue
            if len(sets) == 1:
                entry["pronunciations"] += [pronunciation for pronunciation in lender
                                            if pronunciation["scheme"] in ("ipa", "enpr")]
                shared += 1
            elif not sets and variants and (len(group) == 1 or len(variants) == 1):
                entry["pronunciations"] += [{"scheme": "ipa", "label": "US (CMUdict)",
                                             "representations": [{"text": {"_0": {"value": value}}}],
                                             "provenance": dict(CMUDICT)} for value in variants]
                cmu += 1
    return shared, cmu


BRITFONE = {"sourceID": "britfone", "sourceName": "Britfone", "attribution": "Britfone by Jose Llarena",
            "license": "MIT"}
# Britfone's consonants; every other phone is a vowel or diphthong, which may carry a stress mark.
IPA_CONSONANTS = set(ARPABET_CONSONANTS.values()) | {"g"}
IPA_ONSETS = {tuple(ARPABET_CONSONANTS[phone] for phone in onset) for onset in LEGAL_ONSETS}


def britfone_ipa(phones):
    """A Britfone pronunciation in IPA with ˈ and ˌ moved from the stressed vowel, where Britfone puts
    them, to the start of its syllable by the maximal onset principle, as ``arpabet_ipa`` places them:
    ɹ ˈeɪ n b ˌəʊ -> /ˈɹeɪnˌbəʊ/, ə f ˈɛ n s -> /əˈfɛns/; a word of one syllable has no mark."""
    phones = ["ɡ" if phone == "g" else phone for phone in phones]
    marks, bare = [], []
    for phone in phones:
        mark = phone[0] if phone[:1] in "ˈˌ" else ""
        marks.append(mark)
        bare.append(phone[len(mark):])
    if not all(bare):
        return None
    vowels = [index for index, phone in enumerate(bare) if phone not in IPA_CONSONANTS]
    if not vowels:
        return None
    placed = {}
    if len(vowels) > 1:
        previous = -1
        for vowel in vowels:
            cluster = bare[previous + 1:vowel]
            start = previous + 1
            if previous >= 0:
                for split in range(len(cluster) + 1):
                    rest = tuple(cluster[split:])
                    if not rest or len(rest) == 1 and rest[0] != "ŋ" or rest in IPA_ONSETS:
                        start = previous + 1 + split
                        break
            if marks[vowel]:
                placed[start] = marks[vowel]
            previous = vowel
    return "/" + "".join(placed.get(index, "") + phone for index, phone in enumerate(bare)) + "/"


def britfone_pronunciations(path):
    """Britfone as {lowercase word or phrase: [IPA]}, variants in file order."""
    result = {}
    with open(path, encoding="utf-8") as source:
        for line in source:
            word, _, phones = line.strip().partition(",")
            word = re.sub(r"\(\d+\)$", "", word.strip()).replace("_", " ").lower()
            if word and phones.strip() and (ipa := britfone_ipa(phones.split())):
                if ipa not in result.setdefault(word, []):
                    result[word].append(ipa)
    return result


def add_britfone(entries, britfone):
    """Gives a UK Britfone pronunciation to entries of a spelling that neither OEWN nor Wiktionary
    pronounce (their only IPA, if any, is CMUdict's): every variant when the entry is its spelling's
    only one, else one when Britfone has one. Returns the number of entries that gained one."""
    by_word = {}
    for entry in entries:
        by_word.setdefault(entry["canonicalForm"]["text"]["value"], []).append(entry)
    gained = 0
    for word, group in by_word.items():
        if word.isupper() or any(pronunciation["scheme"] == "ipa" and pronunciation.get("provenance", {}).get("sourceID") != "cmudict"
                                 for entry in group for pronunciation in entry["pronunciations"]):
            continue
        variants = britfone.get(word.lower(), [])
        if not variants or len(group) > 1 and len(variants) > 1:
            continue
        for entry in group:
            entry["pronunciations"] += [{"scheme": "ipa", "label": "UK (Britfone)",
                                         "representations": [{"text": {"_0": {"value": value}}}],
                                         "provenance": dict(BRITFONE)} for value in variants]
            gained += 1
    return gained


def tatoeba_sentences(details, cc0):
    """English Tatoeba sentences as (id, text, owner, license)."""
    with bz2.open(cc0, "rt", encoding="utf-8") as source:
        open_ids = {line.split("\t", 1)[0] for line in source}
    with bz2.open(details, "rt", encoding="utf-8") as source:
        for line in source:
            columns = line.rstrip("\n").split("\t")
            if len(columns) >= 4 and columns[1] == "eng" and columns[2]:
                owner = columns[3] if columns[3] != r"\N" else None
                yield columns[0], columns[2], owner, "CC0 1.0" if columns[0] in open_ids else "CC BY 2.0 FR"


def tatoeba_provenance(record):
    sentence_id, owner, license_name = record
    provenance = {**TATOEBA, "recordID": sentence_id, "license": license_name,
                  "sourceURL": f"https://tatoeba.org/en/sentences/show/{sentence_id}"}
    if owner:
        provenance["attribution"] = owner
    return provenance


def add_tatoeba_examples(entries, sentences, maximum=3, index=None):
    """Gives a single-sense entry with no example, whose spelling no other sense in the pack shares,
    up to ``maximum`` Tatoeba sentences that contain it once (``english_examples.add_matched_examples``).
    Returns the number of entries that gained one."""
    return add_matched_examples(entries, ((text, (sentence_id, owner, license_name))
                                          for sentence_id, text, owner, license_name in sentences),
                                tatoeba_provenance, maximum, index)


LEIPZIG = {"sourceID": "leipzig-wikipedia", "sourceName": "Wikipedia (Leipzig Corpora Collection)",
           "attribution": "Wikipedia contributors; sentences compiled by the Leipzig Corpora Collection",
           "license": "CC BY-SA"}


def leipzig_sources(path):
    """{sentence number: Wikipedia article URL} from a Leipzig archive's ``-inv_so`` and ``-sources``."""
    urls, sentence_source = {}, {}
    with tarfile.open(path, "r:*") as archive:
        for member in archive:
            if member.name.endswith("-sources.txt") or member.name.endswith("-inv_so.txt"):
                for line in archive.extractfile(member).read().decode("utf-8").splitlines():
                    first, _, second = line.partition("\t")
                    if member.name.endswith("-sources.txt"):
                        urls[first] = second.split("\t")[0]
                    else:
                        sentence_source[second] = first
    return {sentence: urls[source] for sentence, source in sentence_source.items() if source in urls}


def add_leipzig_examples(entries, path, maximum=3, index=None):
    """``add_tatoeba_examples`` for the Wikipedia sentences of a Leipzig Corpora Collection archive;
    each example links its Wikipedia article. Returns the number of entries that gained one."""
    urls = leipzig_sources(path)

    def provenance(number):
        result = {**LEIPZIG, "recordID": number}
        url = urls.get(number, "")
        if url.startswith("http://en.wikipedia.org/"):
            url = "https://" + url[len("http://"):]
        if url.startswith("https://en.wikipedia.org/"):
            result["sourceURL"] = url
        return result

    return add_matched_examples(entries, ((text, number) for text, number in leipzig_sentences(path) if clean_wikipedia(text)),
                                provenance, maximum, index)


def clean_wikipedia(text):
    """A readable Wikipedia sentence of at most 30 words, with at most one parenthesis and without
    leftovers of article markup: templates ("... fell by 2.2%. citation United Kingdom During ...",
    "Click here for more information. main infobox Fermium is ..."), a section heading run into the
    sentence ("Application software The subroutine concept ..."), or a sentence break before a
    lowercase word."""
    return (readable(text) and len(text.split()) <= 30 and text.count("(") <= 1
            and not re.search(r"\b(?:citation|infobox|main|Click here)\b|ISBN|\[|\]|[.!?] [a-z]", text)
            and not re.search(r"[a-z] (?:The|A|An|In|On|At|This|These|It|He|She|They|During|After|Since|When) ", text))


def add_semcor_counts(entries, counts):
    """Gives a lowercase Wiktionary-only entry of an open part of speech the number of words SemCor
    tags with that lemma and part of speech (``english_examples.semcor_tag_counts``) as its
    ``neoanki.senseTagCount``: the same SemCor evidence the OEWN entries' counts come from, so
    Reading Mode ranks the adverb *wherefore* (2 tags) before the noun (none). Returns the number of
    entries that gained one."""
    gained = 0
    for entry in entries:
        canonical = entry["canonicalForm"]
        word, traits = canonical["text"]["value"], canonical["grammaticalFeatures"]
        if not entry["id"].startswith("wiktionary:") or word != word.lower() or any(t["name"] == SENSE_TAG_COUNT for t in traits):
            continue
        part = next((trait["value"] for trait in traits if trait["name"] == "partOfSpeech"), None)
        if count := counts.get((word, part)):
            traits.append({"name": SENSE_TAG_COUNT, "value": str(count)})
            gained += 1
    return gained


def add_sense_tagged_examples(entries, semcor=None, gloss_corpus=None, stats=None):
    """SemCor sentences for the OEWN senses they tag, then Gloss Corpus definitions for OEWN senses
    still without an example (``english_examples``)."""
    stats = stats if stats is not None else {}
    senses = oewn_senses(entries)
    if semcor:
        stats["wiktionary_entries_with_semcor_counts"] = add_semcor_counts(entries, semcor_tag_counts(semcor_sentences(semcor)))
        stats["senses_gaining_semcor_examples"], stats["semcor_examples"] = add_tagged_examples(
            senses, semcor_examples(semcor_sentences(semcor)), SEMCOR, MAX_SEMCOR_EXAMPLES_PER_SENSE)
    if gloss_corpus:
        examples = ((key, text, start, end, synset_id, gloss_attribution(term, synset_id))
                    for key, text, start, end, synset_id, term in gloss_examples(gloss_definitions(gloss_corpus)))
        stats["senses_gaining_gloss_examples"], stats["gloss_examples"] = add_tagged_examples(
            senses, examples, GLOSS_CORPUS, MAX_GLOSS_EXAMPLES_PER_SENSE, only_empty=True)
    return stats


def oanc_sample_size(path):
    """The number of tokens in OANC's written sample: a lemma's count over its count per million."""
    with open(path, encoding="utf-8", newline="") as source:
        for row in csv.DictReader(source):
            if float(row["per_million"]) > 1000:
                return round(int(row["count"]) * 1_000_000 / float(row["per_million"]))
    raise ValueError(f"no frequent lemma in {path}")


def inflections_of_others(entries):
    """Lowercase spellings that are an inflected form of another lowercase entry (putting: put)."""
    result = set()
    for entry in entries:
        headword = entry["canonicalForm"]["text"]["value"]
        if headword == headword.lower():
            result.update(form["text"]["value"] for form in entry["forms"]
                          if form["kind"] == "inflected" and form["text"]["value"] != headword)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--wordnet", type=Path, required=True, help="english-wordnet-2025.xml.gz")
    parser.add_argument("--wiktionary", type=Path, required=True, help="kaikki.org-dictionary-English.jsonl(.gz)")
    parser.add_argument("--oanc", type=Path, required=True, help="Lingevo oanc_wordfreq_written.csv")
    parser.add_argument("--tatoeba-details", type=Path, help="eng_sentences_detailed.tsv.bz2")
    parser.add_argument("--tatoeba-cc0", type=Path, help="eng_sentences_CC0.tsv.bz2")
    parser.add_argument("--tatoeba-max-examples", type=int, default=3)
    parser.add_argument("--cmudict", type=Path, help="cmudict.dict: US IPA for entries Wiktionary and OEWN leave without")
    parser.add_argument("--britfone", type=Path, help="britfone.main.3.0.1.csv: UK IPA for entries Wiktionary and OEWN leave without")
    parser.add_argument("--semcor", type=Path, help="NLTK semcor.zip (SemCor 3.0): sense-tagged Brown Corpus sentences")
    parser.add_argument("--gloss-corpus", type=Path, help="WordNet-3.0-glosstag.tar.bz2 (Princeton WordNet Gloss Corpus)")
    parser.add_argument("--leipzig", type=Path, help="eng_wikipedia_2016_1M.tar.gz (Leipzig Corpora Collection)")
    parser.add_argument("--wordfreq", type=Path, help="wordfreq large_en.msgpack.gz: frequencies for words OANC lacks")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    data = english_data()
    oanc = oanc_counts(args.oanc)
    wiktionary = Wiktionary.read(args.wiktionary)
    stats = {"wiktionary_records": wiktionary.records, "wiktionary_form_of_records": wiktionary.form_of_records}
    entries = list(merged_entries(wordnet_records(args.wordnet, data), wiktionary, oanc, stats, Synsets.read(args.wordnet)))
    add_sense_tagged_examples(entries, args.semcor, args.gloss_corpus, stats)
    index = SpellingIndex(entries)
    if args.tatoeba_details and args.tatoeba_cc0:
        stats["entries_with_tatoeba_examples"] = add_tatoeba_examples(
            entries, tatoeba_sentences(args.tatoeba_details, args.tatoeba_cc0), args.tatoeba_max_examples, index)
    if args.leipzig:
        stats["entries_with_leipzig_examples"] = add_leipzig_examples(entries, args.leipzig, args.tatoeba_max_examples, index)
    order_examples(entries)
    stats["entries_sharing_ipa"], stats["entries_with_cmudict_ipa"] = fill_pronunciations(
        entries, cmudict_pronunciations(args.cmudict) if args.cmudict else None, wiktionary.form_pronunciations)
    if args.britfone:
        stats["entries_with_britfone_ipa"] = add_britfone(entries, britfone_pronunciations(args.britfone))
    totals = {word: sum(counts.values()) for word, counts in oanc.items()}
    word_frequencies(entries, data["usage"], totals)
    if args.wordfreq:
        stats["entries_with_wordfreq_frequency"] = wordfreq_frequencies(
            entries, wordfreq_table(args.wordfreq), oanc_sample_size(args.oanc), usage_count, inflections_of_others(entries))
    with args.output.open("x", encoding="utf-8") as output:
        for entry in entries:
            output.write(json.dumps(entry, ensure_ascii=False, separators=(",", ":")) + "\n")
    senses = sum(len(entry["senses"]) for entry in entries)
    stats.update({
        "entries": len(entries),
        "entries_with_ipa": sum(any(p["scheme"] == "ipa" for p in entry["pronunciations"]) for entry in entries),
        "senses": senses,
        "senses_with_examples": sum(bool(sense["examples"]) for entry in entries for sense in entry["senses"]),
        "examples": sum(len(sense["examples"]) for entry in entries for sense in entry["senses"]),
        "entries_with_frequency": sum("frequency" in entry for entry in entries),
    })
    print(json.dumps(stats, indent=1), file=sys.stderr)


if __name__ == "__main__":
    main()
