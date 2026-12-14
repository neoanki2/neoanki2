#!/usr/bin/env python3
"""Convert local Open English WordNet or JMdict example XML into NeoAnki entries."""

from __future__ import annotations

import argparse
import bz2
import csv
import gzip
import io
import json
import re
import sys
import tarfile
import zipfile
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from english_usage import OEWN_POS, is_letter_sense  # noqa: E402
import normalize_japanese_sources as japanese_sources  # noqa: E402


WORDNET = {
    "sourceID": "open-english-wordnet",
    "sourceName": "Open English WordNet",
    "attribution": "Open English WordNet Community, derived from Princeton WordNet",
    "license": "CC BY 4.0",
    "sourceURL": "https://en-word.net/downloads",
}
# Committed English usage data (Scripts/generate-english-usage-data.py): OANC and SemCor usage
# counts and archaic Wiktionary spellings, see data/english/manifest.json and NOTICE.txt.
ENGLISH_DATA = Path(__file__).resolve().parent / "data/english"
# Traits on the canonical form of a lowercase OEWN entry: the OANC written count of the lemma
# in the entry's part of speech, and its SemCor sense tag count, which breaks ties. Reading Mode
# ranks homographs by them (come: the verb, 4,067 uses, before the noun, 36). They stay traits
# because they are per part of speech; the pack's `frequency` is per word (`word_frequencies`).
USAGE_COUNT = "neoanki.usageCount"
SENSE_TAG_COUNT = "neoanki.senseTagCount"
WIKTIONARY = {
    "sourceID": "kaikki-wiktionary",
    "sourceName": "Kaikki.org extraction of English Wiktionary",
    "attribution": "Wiktionary contributors, extracted by Kaikki.org (Tatu Ylonen, wiktextract)",
    "license": "CC BY-SA 4.0 and GFDL",
}
# The license of a pack built with the English data: name every source whose data it holds.
WORDNET_PACK_LICENSE = (
    "Open English WordNet CC BY 4.0; usage counts from the OANC written word list by Lingevo "
    "(unrestricted use) and Princeton WordNet 3.1 SemCor counts (WordNet 3.1 license); archaic "
    "spellings from English Wiktionary via Kaikki.org, CC BY-SA 4.0 and GFDL"
)
JMDICT = {
    "sourceID": "edrdg-jmdict",
    "sourceName": "JMdict",
    "attribution": "Electronic Dictionary Research and Development Group (EDRDG)",
    "license": "CC BY-SA 4.0",
    "sourceURL": "https://www.edrdg.org/wiki/index.php/JMdict-EDICT_Dictionary_Project",
}
BCCWJ = {
    "sourceID": "ninjal-bccwj-suw",
    "sourceName": "BCCWJ short-unit word frequency list, version 1.0",
    "attribution": "National Institute for Japanese Language and Linguistics (NINJAL), "
                   "Balanced Corpus of Contemporary Written Japanese (BCCWJ) frequency list",
    "license": "CC BY-NC-ND 3.0 (NINJAL repository record 3234); free for research and educational use",
    "sourceURL": "https://doi.org/10.15084/00003218",
}
XML_LANGUAGE = "{http://www.w3.org/XML/1998/namespace}lang"
PARTS_OF_SPEECH = dict(n="noun", v="verb", a="adjective", s="adjective", r="adverb")


def elements(path, tags, parent_tag):
    """Stream whole records while releasing each record from its shared parent."""
    with gzip.open(path, "rb") as source:
        parent = None
        for event, element in ET.iterparse(source, events=("start", "end")):
            if event == "start" and element.tag == parent_tag:
                parent = element
            if event == "end" and element.tag in tags:
                yield element
                parent.remove(element)


def values(element, path):
    return [node.text.strip() for node in element.findall(path) if node.text and node.text.strip()]


def localized(text, language):
    return {"value": text, "language": language}


def form(text, language, kind, part_of_speech=None):
    result = {"text": localized(text, language), "kind": kind, "grammaticalFeatures": []}
    if part_of_speech:
        result["grammaticalFeatures"] = [{"name": "partOfSpeech", "value": part_of_speech}]
    return result


def unique_target(sentence, spellings, language):
    clean = [spelling for spelling in dict.fromkeys(spellings) if spelling]
    if not clean:
        return None
    pattern = "|".join(map(re.escape, sorted(clean, key=len, reverse=True)))
    if language == "en":
        pattern = rf"(?<!\w)(?:{pattern})(?!\w)"
    matches = list(re.finditer(pattern, sentence, re.IGNORECASE if language == "en" else 0))
    if len(matches) != 1:
        return None
    target = matches[0]
    if not any(character.isalpha() for character in sentence[:target.start()] + sentence[target.end():]):
        return None
    return {"exactText": target[0], "scalarRange": {"location": target.start(), "length": len(target[0])}}


def english_data(directory=ENGLISH_DATA):
    """The committed usage counts and archaic variants: ``{"usage": ..., "variants": ...}``."""
    directory = Path(directory)
    with gzip.open(directory / "usage-counts.json.gz", "rt", encoding="utf-8") as source:
        usage = json.load(source)
    with gzip.open(directory / "archaic-variants.json.gz", "rt", encoding="utf-8") as source:
        variants = json.load(source)
    return {"usage": usage, "variants": variants}


def usage_traits(headword, part_of_speech, usage):
    """The usage-count traits of a lowercase entry, from ``usage_counts()`` output."""
    pos = OEWN_POS.get(part_of_speech)
    if not usage or not pos or headword != headword.lower():
        return []
    traits = []
    for name, table in ((USAGE_COUNT, "oanc"), (SENSE_TAG_COUNT, "semcor")):
        if count := usage.get(table, {}).get(headword, {}).get(pos):
            traits.append({"name": name, "value": str(count)})
    return traits


def variant_forms(variants):
    """Archaic spellings by the OEWN spelling they stand for: target -> [variant form].

    The table maps variant -> [target, tags]; a target that is a lowercase headword gets the
    variant on its entries; another target (an inflected form) on the entries listing it."""
    table = (variants or {}).get("variants", {})
    url = (variants or {}).get("sourceURL", "https://en.wiktionary.org/wiki/{variant}")
    result = {}
    for variant, (target, _tags) in sorted(table.items()):
        value = form(variant, "en", "variant")
        value["provenance"] = {**WIKTIONARY, "recordID": variant, "sourceURL": url.replace("{variant}", variant)}
        result.setdefault(target, []).append(value)
    return result


def usage_count(entry):
    """An entry's ``neoanki.usageCount`` trait, or 0."""
    for trait in entry["canonicalForm"]["grammaticalFeatures"]:
        if trait["name"] == USAGE_COUNT:
            return int(trait["value"])
    return 0


def word_frequencies(entries, usage, totals=None):
    """Give each lowercase word one ``frequency``: its OANC written count summed over its parts of
    speech (``totals`` when given, else the committed open-class ``usage``), on its most used entry
    by usage count (the first one on a tie). Frequency bands list a pack's entries, so one entry per
    word keeps a word from appearing once per part of speech (come: 4,103 on the verb, none on the
    noun), and the entry that carries it is the one Reading Mode ranks first."""
    if totals is None:
        totals = {word: sum(counts.values()) for word, counts in (usage or {}).get("oanc", {}).items()}
    best = {}
    for index, entry in enumerate(entries):
        headword = entry["canonicalForm"]["text"]["value"]
        count = usage_count(entry)
        if headword == headword.lower() and count and count > best.get(headword, (0, None))[0]:
            best[headword] = (count, index)
    for headword, (_, index) in best.items():
        if totals.get(headword):
            entries[index]["frequency"] = float(totals[headword])
    return entries


def wordnet_entries(path, data=None):
    """Normalized OEWN entries. With ``data`` (``english_data()``), lowercase entries carry
    usage-count traits, archaic spellings as `variant` forms, and one `frequency` per word
    (``word_frequencies``); letter senses ("the 1st letter of the Roman alphabet") are labelled
    ``letter`` either way."""
    entries = list(wordnet_records(path, data))
    if (data or {}).get("usage"):
        return word_frequencies(entries, data["usage"])
    return entries


def wordnet_records(path, data=None):
    """OEWN entries as ``wordnet_entries`` makes them, before frequencies are assigned."""
    synsets = {}
    headwords = set()
    for synset in elements(path, {"LexicalEntry", "Synset"}, "Lexicon"):
        if synset.tag == "Synset":
            synsets[synset.attrib["id"]] = (values(synset, "Definition"), values(synset, "Example"))
        else:
            headwords.add(synset.find("Lemma").attrib["writtenForm"])
    usage = (data or {}).get("usage")
    variants = variant_forms((data or {}).get("variants"))
    for entry in elements(path, {"LexicalEntry", "Synset"}, "Lexicon"):
        if entry.tag != "LexicalEntry":
            continue
        lemma = entry.find("Lemma")
        headword = lemma.attrib["writtenForm"]
        entry_id = entry.attrib["id"]
        shapes = list(dict.fromkeys(node.attrib["writtenForm"] for node in entry.findall("Form")))
        senses = []
        for sense in entry.findall("Sense"):
            synset_id = sense.attrib["synset"]
            definitions, examples = synsets[synset_id]
            if not definitions:
                continue
            provenance = {**WORDNET, "recordID": synset_id, "sourceURL": f"https://en-word.net/id/{synset_id}"}
            linked = []
            for sentence in sorted(dict.fromkeys(examples), key=lambda text: len(text.split()) < 5):
                if target := unique_target(sentence, [headword, *shapes], "en"):
                    linked.append({"text": localized(sentence, "en"), "target": target, "provenance": provenance})
            senses.append({"id": sense.attrib["id"], "definitions": [
                {"text": localized(definition, "en"), "provenance": provenance} for definition in definitions
            ], "examples": linked, "labels": ["letter"] if any(map(is_letter_sense, definitions)) else []})
        if not senses:
            continue
        pronunciation = []
        for node in lemma.findall("Pronunciation"):
            if node.text and node.text.strip():
                pronunciation.append({
                    "scheme": "ipa",
                    "label": node.attrib.get("variety", "IPA"),
                    "representations": [{"text": {"_0": {"value": node.text.strip()}}}],
                })
        part_of_speech = lemma.attrib["partOfSpeech"]
        canonical = form(headword, "en", "lemma", PARTS_OF_SPEECH.get(part_of_speech))
        canonical["grammaticalFeatures"] += usage_traits(headword, part_of_speech, usage)
        archaic = list(variants.get(headword, [])) if headword == headword.lower() else []
        for shape in shapes:
            if shape != headword and shape not in headwords:
                archaic += variants.get(shape, [])
        yield {
            "id": entry_id,
            "language": "en",
            "canonicalForm": canonical,
            "forms": [form(shape, "en", "inflected") for shape in shapes if shape != headword] + archaic,
            "senses": senses,
            "pronunciations": pronunciation,
            "provenance": {**WORDNET, "recordID": entry_id},
        }


def tatoeba_metadata(details, cc0):
    with bz2.open(details, "rt", encoding="utf-8") as source:
        owners = {}
        for line in source:
            sentence_id, _, _, username, *_ = line.rstrip("\n").split("\t")
            if username and username != r"\N":
                owners[sentence_id] = username
    with bz2.open(cc0, "rt", encoding="utf-8") as source:
        open_ids = {line.split("\t", 1)[0] for line in source}
    return owners, open_ids


# A word of a Tanaka corpus index line (Tatoeba jpn_indices): its dictionary form, then optionally
# its reading, its JMdict entry (#1008490), its JMdict sense number, the form the sentence uses, and
# ~ when the sentence was checked as a good example of the word.
TANAKA_WORD = re.compile(
    r"^(?P<head>[^()\[\]{}~]+)(?:\((?P<reading>[^)#]+)\))?(?:\(#(?P<seq>\d+)\))?"
    r"(?:\[(?P<sense>\d+)\])?(?:\{(?P<surface>[^}]+)\})?(?P<good>~)?$")
MAX_TANAKA_EXAMPLES_PER_SENSE = 5


def tanaka_words(line):
    """The words of a B-line as dicts of TANAKA_WORD's groups."""
    return [match.groupdict() for token in line.split() if (match := TANAKA_WORD.match(token))]


def _reading_pairs(entry, written):
    """The (kanji spelling or None, reading) pairs JMdict allows (re_restr, re_nokanji)."""
    pairs = set()
    for reading in entry.findall("r_ele"):
        kana = reading.findtext("reb")
        writings = (None,) if reading.find("re_nokanji") is not None else values(reading, "re_restr") or written or (None,)
        pairs.update((kanji, kana) for kanji in writings)
    return pairs


def _sense_members(sense, pairs, spellings):
    """The spellings a sense applies to under its stagk and stagr restrictions."""
    kanji_limits, kana_limits = set(values(sense, "stagk")), set(values(sense, "stagr"))
    return {spelling for kanji, kana in pairs
            if (not kanji_limits or kanji in kanji_limits) and (not kana_limits or kana in kana_limits)
            for spelling in (kanji, kana) if spelling in spellings}


def jmdict_spellings(path):
    """An index of all of JMdict for linking Tatoeba sentences: ``by_spelling`` {spelling: {ent_seq}},
    ``by_pair`` {(spelling, reading): {ent_seq}}, ``kana_only`` {kana: {ent_seq}} of entries without
    kanji, and for exact-spelling links ``classes`` {spelling: word class} of the spellings of one
    entry whose first sense is not a phrase, ``multi`` (those with several senses), ``common``
    (spellings with a JMdict priority tag) and ``stems`` (the kanji part and dictionary ending of
    every verb and adjective spelling: 支払, う)."""
    by_spelling, by_pair, kana_only, single, inflecting, common, stems = {}, {}, {}, {}, {}, set(), []
    for entry in elements(path, {"entry"}, "JMdict"):
        seq = entry.findtext("ent_seq")
        kanji, kana = values(entry, "k_ele/keb"), values(entry, "r_ele/reb")
        for spelling in kanji + kana:
            by_spelling.setdefault(spelling, set()).add(seq)
        for spelling in kanji or kana:
            for reading in kana:
                by_pair.setdefault((spelling, reading), set()).add(seq)
        if not kanji:
            for spelling in kana:
                kana_only.setdefault(spelling, set()).add(seq)
        for node in entry.findall("k_ele") + entry.findall("r_ele"):
            if node.find("ke_pri") is not None or node.find("re_pri") is not None:
                common.add(node.findtext("keb") or node.findtext("reb"))
        pairs, members = _reading_pairs(entry, kanji), {}
        for sense in entry.findall("sense"):
            if not values(sense, "gloss"):
                continue
            kind = japanese_sources.part_of_speech(values(sense, "pos"))
            for spelling in _sense_members(sense, pairs, set(kanji + kana)):
                members.setdefault(spelling, []).append(kind)
        for spelling, kinds in members.items():
            single[spelling] = len(kinds)
            inflecting[spelling] = kinds[0]
            if kinds[0] in ("verb", "adjective") and spelling in kanji:
                if match := re.fullmatch(r"(.*[\u4e00-\u9fff\u3005])([\u3041-\u309f]+)", spelling):
                    stems.append(match.groups())
    classes, multi = {}, set()
    for spelling, count in single.items():
        if len(by_spelling[spelling]) != 1 or inflecting[spelling] in ("phrase", "interjection", None):
            continue
        if kind := japanese_sources.ExactLinker.word_class(spelling, inflecting[spelling] in ("verb", "adjective")):
            classes[spelling] = kind
            if count > 1:
                multi.add(spelling)
    return {"by_spelling": by_spelling, "by_pair": by_pair, "kana_only": kana_only, "classes": classes,
            "multi": multi, "common": common, "stems": stems}


def tanaka_entry(word, index):
    """The JMdict entry a Tanaka index word names, or None: its #seq; else the one entry with its
    spelling and reading, or with its spelling. A hiragana word without either names the one
    kana-only entry spelled so when there is one (に the particle, not 二 or 荷): the index writes a
    word with kanji under its kanji (彼の for あの), and on JMdict's own examples this choice agrees
    with JMdict's entry 239 of 239 times (its 4 disagreements were katakana, which is left out)."""
    if word["seq"]:
        return word["seq"]
    head = word["head"]
    seqs = index["by_pair"].get((head, word["reading"]), set()) if word["reading"] else index["by_spelling"].get(head, set())
    if len(seqs) > 1 and not word["reading"] and all("\u3041" <= character <= "\u309f" for character in head):
        seqs = index["kana_only"].get(head, set())
    return next(iter(seqs)) if len(seqs) == 1 else None


def tatoeba_example(sentence_id, sentence, target, owners, open_ids, translations, source_name):
    provenance = {
        "sourceID": "tatoeba", "sourceName": source_name, "recordID": sentence_id,
        "license": "CC0 1.0" if sentence_id in open_ids else "CC BY 2.0 FR (Tatoeba default)",
        "sourceURL": f"https://tatoeba.org/en/sentences/show/{sentence_id}",
    }
    if owner := owners.get(sentence_id):
        provenance["attribution"] = owner
    example = {"text": localized(sentence, "ja"), "provenance": provenance, "target": target}
    if translations:
        example["translations"] = [localized(text, "en") for text in translations]
    return example


def tanaka_examples(indices, jpn_details, jpn_cc0, eng_details, spellings, translations=None, exact=False):
    """Tanaka corpus examples by JMdict entry: {ent_seq: [link]}, each link a dict with the sense
    number the index gives (or None), whether the index checked it (~), the example, the word's
    spelling and reading, and its source: "index", or "exact" for an exact-spelling link.

    A word links to the entry ``tanaka_entry`` names. Each example keeps its Tatoeba sentence, owner
    and license, its exact target (the form the sentence uses, when it occurs once), and as its
    translations the English sentence the index pairs it with, then the other English sentences
    Tatoeba links to it (``translations``, from japanese_sources.english_translations). With
    ``exact``, Japanese sentences the index does not cover that have an English translation link the
    words ``ExactLinker`` finds; ``add_tanaka_examples`` keeps those only for a single sense and,
    unless a common all-kanji word, only with English-gloss evidence."""
    translations = translations or {}
    rows = []
    with tarfile.open(indices, "r:bz2") as archive:
        member = next(item for item in archive.getmembers() if item.name.endswith("jpn_indices.csv"))
        for line in archive.extractfile(member).read().decode("utf-8").splitlines():
            columns = line.split("\t")
            if len(columns) == 3:
                rows.append(columns)
    wanted_jpn, wanted_eng = {row[0] for row in rows}, {row[1] for row in rows}
    japanese, owners = {}, {}
    with bz2.open(jpn_details, "rt", encoding="utf-8") as source:
        for line in source:
            sentence_id, _, text, username, *_ = line.rstrip("\n").split("\t")
            if sentence_id in wanted_jpn or (exact and sentence_id in translations):
                japanese[sentence_id] = text
                if username and username != r"\N":
                    owners[sentence_id] = username
    with bz2.open(jpn_cc0, "rt", encoding="utf-8") as source:
        open_ids = {line.split("\t", 1)[0] for line in source}
    english = {}
    with bz2.open(eng_details, "rt", encoding="utf-8") as source:
        for line in source:
            sentence_id, _, text, *_ = line.rstrip("\n").split("\t")
            if sentence_id in wanted_eng:
                english[sentence_id] = text
    result = {}
    for japanese_id, english_id, line in rows:
        sentence = japanese.get(japanese_id)
        if not sentence:
            continue
        texts = japanese_sources.unique_texts(([english[english_id]] if english_id in english else [])
                                              + translations.get(japanese_id, []))
        for word in tanaka_words(line):
            seq = tanaka_entry(word, spellings)
            if seq is None:
                continue
            target = unique_target(sentence, [word["surface"] or word["head"]], "ja")
            if not target:
                continue
            example = tatoeba_example(japanese_id, sentence, target, owners, open_ids, texts, "Tatoeba (Tanaka Corpus index)")
            result.setdefault(seq, []).append({
                "sense": int(word["sense"]) if word["sense"] else None, "good": bool(word["good"]), "example": example,
                "spelling": word["head"], "reading": word["reading"], "source": "index"})
    if exact:
        linker = japanese_sources.ExactLinker(set(spellings["by_spelling"]), spellings["stems"])
        for japanese_id, sentence in japanese.items():
            if japanese_id in wanted_jpn or japanese_id not in translations:
                continue
            for spelling, start, kind in linker.find(sentence, spellings["classes"]):
                target = unique_target(sentence, [spelling], "ja")
                if not target:
                    continue
                example = tatoeba_example(japanese_id, sentence, target, owners, open_ids,
                                          translations[japanese_id], "Tatoeba")
                trusted = (kind == "kanji" and spelling in spellings["common"] and spelling not in spellings["multi"]
                           and not linker.before_honorific(sentence, start, spelling))
                seq, = spellings["by_spelling"][spelling]
                result.setdefault(seq, []).append({
                    "sense": None, "good": False, "example": example, "spelling": spelling, "reading": None,
                    "source": "exact", "evidence": not trusted})
    return result


def add_tanaka_examples(record_id, senses, examples, applicable=None, glosses=None):
    """Adds an entry's Tanaka examples (``tanaka_examples``) to their sense, at most
    MAX_TANAKA_EXAMPLES_PER_SENSE per sense, none the entry already has: indexed before exact links,
    then checked (~) and shorter sentences first.

    ``applicable(spelling, reading)`` gives the IDs of the senses JMdict allows for the word's
    spelling and ``glosses`` each sense's English glosses, by JMdict sense number. The sense is:
    - the one the index numbers, unless JMdict does not allow it for the spelling, or the English
      translations name exactly one other sense (`gloss_evidence`): the index then says one sense and
      the English another, and on the index's numbered words such conflicts are right about half the
      time;
    - the only sense the spelling allows;
    - for an unnumbered word of several senses, the first, when the English names it and no other:
      the index leaves about 22% of such words in a later sense, and the English names the first
      sense for 92% of words in it and for 8% of words in later ones, so about 97.6% of these are right.
    An exact link (Tatoeba or KFTT, ``japanese_sources.kftt_examples``) takes the only sense of its
    spelling, with ``evidence`` only when the English names that sense, or for a spelling of several
    senses the first, only when the English names it and no other. A Wiktionary example (``japanese_sources.wiktionary_examples``) takes
    the only sense of its spelling when the Wiktionary word has one sense too or its Wiktionary
    definition names that sense; else the one sense its definition names, unless its English
    translation names another."""
    by_id = {sense["id"]: sense for sense in senses}
    seen = {example["text"]["value"] for sense in senses for example in sense["examples"]}
    added = {}
    sources = {"index": 0, "wiktionary": 1, "exact": 2, "kftt": 3}
    order = sorted(examples, key=lambda link: (sources[link["source"]], not link["good"],
                                               len(link["example"]["text"]["value"])))
    for link in order:
        example, number = link["example"], link["sense"]
        if example["text"]["value"] in seen:
            continue
        allowed = applicable(link["spelling"], link["reading"]) if applicable else None
        evidence = (japanese_sources.gloss_evidence(glosses, [text["value"] for text in example.get("translations", [])])
                    if glosses else [])
        if link["source"] == "wiktionary":
            definition = japanese_sources.gloss_evidence(glosses, link["definition"]) if glosses else []
            if allowed and len(allowed) == 1:
                sense_id, = allowed
                if not link["one sense"] and int(sense_id.rsplit(":", 1)[1]) not in definition:
                    continue
            elif (len(definition) == 1 and (not allowed or f"{record_id}:{definition[0]}" in allowed)
                  and evidence in ([], definition)):
                sense_id = f"{record_id}:{definition[0]}"
            else:
                continue
        elif number:
            sense_id = f"{record_id}:{number}"
            if (allowed and sense_id not in allowed) or (len(evidence) == 1 and evidence[0] != number):
                continue
        elif allowed and len(allowed) == 1:
            sense_id, = allowed
            if link.get("evidence") and int(sense_id.rsplit(":", 1)[1]) not in evidence:
                continue
        elif link["source"] in ("exact", "kftt"):
            # A spelling of several senses: the first, when the English names it alone (as for
            # unnumbered index words below).
            if evidence != [1] or not allowed or f"{record_id}:1" not in allowed:
                continue
            sense_id = f"{record_id}:1"
        elif not allowed and len(senses) == 1:
            sense_id = senses[0]["id"]
        elif evidence == [1] and (not allowed or f"{record_id}:1" in allowed):
            sense_id = f"{record_id}:1"
        else:
            continue
        sense = by_id.get(sense_id)
        if sense is None or added.get(sense_id, 0) >= MAX_TANAKA_EXAMPLES_PER_SENSE:
            continue
        sense["examples"].append(example)
        seen.add(example["text"]["value"])
        added[sense_id] = added.get(sense_id, 0) + 1


def japanese_example(example, owners, open_ids, translations=None):
    """A JMdict example with the English sentence JMdict prints, then the other English sentences
    Tatoeba links to it (``translations``: {sentence ID: [English]})."""
    sentence = example.findtext(f"ex_sent[@{XML_LANGUAGE}='jpn']", "").strip()
    if not sentence:
        return None
    source_id = example.findtext("ex_srce[@exsrc_type='tat']", "").strip()
    owner = owners.get(source_id)
    provenance = {
        "sourceID": "tatoeba",
        "sourceName": "Tatoeba via JMdict",
        "license": "CC0 1.0" if source_id in open_ids else "CC BY 2.0 FR (Tatoeba default)",
        "sourceURL": f"https://tatoeba.org/en/sentences/show/{source_id}" if source_id.isdecimal()
            else "https://tatoeba.org/en/downloads",
    }
    if source_id:
        provenance["recordID"] = source_id
    if owner:
        provenance["attribution"] = owner
    result = {"text": localized(sentence, "ja"), "provenance": provenance}
    # The Tatoeba pair's English sentence, which JMdict prints with the Japanese one.
    english = list(dict.fromkeys(
        node.text.strip() for node in example.findall("ex_sent")
        if node.attrib.get(XML_LANGUAGE) == "eng" and node.text and node.text.strip()))
    english = japanese_sources.unique_texts(english + (translations or {}).get(source_id, []))
    if english:
        result["translations"] = [localized(text, "en") for text in english]
    if target := unique_target(sentence, values(example, "ex_text"), "ja"):
        result["target"] = target
    return result


# JMdict priority tags: news/ichi/spec/gai mark common words (1 = more common), and nfNN gives the
# word's band of 500 in a newspaper frequency count (nf01 is the most frequent band).
def jmdict_priority(tags):
    """A word's commonness from its JMdict priority tags, or None when it has none.

    Each first-tier tag scores 8 and each second-tier tag 4; band nfNN adds 49 - NN, so nf01 adds 48.
    The value is a rank signal, not a corpus count."""
    score = 0
    for tag in set(tags):
        if band := re.fullmatch(r"nf(\d\d)", tag):
            score += 49 - int(band.group(1))
        elif re.fullmatch(r"(news|ichi|spec|gai)1", tag):
            score += 8
        elif re.fullmatch(r"(news|ichi|spec|gai)2", tag):
            score += 4
    return score or None


def hiragana(text):
    """Katakana as hiragana (アル → ある); other characters as they are."""
    return "".join(chr(ord(character) - 0x60) if "\u30a1" <= character <= "\u30f6" else character for character in text)


def is_kana(text):
    return bool(text) and all("\u3041" <= character <= "\u30ff" or character == "ー" for character in text)


def bccwj_frequencies(path):
    """Corpus counts by (lemma, hiragana reading) and part-of-speech family from the BCCWJ
    short-unit list (TSV, or its zip): {("付く", "つく"): {"動詞": 44047, ...}}.

    The family is the first part of the BCCWJ part of speech (動詞-一般 is 動詞)."""
    path = Path(path)
    if path.suffix == ".zip":
        with zipfile.ZipFile(path) as archive:
            name, = [name for name in archive.namelist() if name.endswith(".tsv")]
            return _bccwj_counts(io.TextIOWrapper(archive.open(name), encoding="utf-8"))
    with path.open(encoding="utf-8") as text:
        return _bccwj_counts(text)


def _bccwj_counts(text):
    counts = {}
    for row in csv.DictReader(text, delimiter="\t", quoting=csv.QUOTE_NONE):
        family = row["pos"].split("-")[0]
        families = counts.setdefault((row["lemma"], hiragana(row["lForm"])), {})
        families[family] = families.get(family, 0) + int(row["frequency"])
    return counts


AFFIXES = {"接尾辞", "接頭辞"}
AFFIX_LABELS = {"suffix", "prefix", "counter"}


def bccwj_families(labels):
    """The BCCWJ part-of-speech families a JMdict entry's labels allow; empty allows any.

    A word read on its own is not its affix use: 性 counts its 3,660 uses as a noun, not the
    75,759 of the suffix 〜性. An entry that is only an affix keeps them."""
    families = set().union(*map(_label_families, labels)) if labels else set()
    if any(label not in AFFIX_LABELS and _label_families(label) for label in labels):
        families -= AFFIXES
    return families


def _label_families(label):
    families = set()
    if "noun or verb acting prenominally" in label or "pre-noun adjectival" in label:
        families.add("連体詞")
    elif "keiyodoshi" in label or "'taru' adjective" in label:
        families.update(("形状詞", "名詞"))
    elif label == "pronoun":
        families.add("代名詞")
    elif "noun" in label or label == "numeric":
        # BCCWJ files some JMdict nouns as auxiliary stems (様 in 降るような is 形状詞).
        families.update(("名詞", "形状詞"))
    elif label.startswith("adverb"):
        families.add("副詞")
    elif "keiyoushi" in label:
        families.add("形容詞")
    elif label.startswith("auxiliary") or label == "copula":
        families.update(("助動詞", "動詞", "形容詞"))
    elif "verb" in label:
        families.add("動詞")
    elif label == "conjunction":
        families.add("接続詞")
    elif label.startswith("interjection"):
        families.add("感動詞")
    elif label == "particle":
        families.add("助詞")
    elif label == "prefix":
        families.add("接頭辞")
    elif label in ("suffix", "counter"):
        families.update(("接尾辞", "名詞"))
    return families


def corpus_frequency(spellings, pairs, counts, labels=(), usually_kana=False, kanji_entry=True):
    """How often the BCCWJ corpus uses a JMdict entry, in its parts of speech, as (total, {spelling:
    count}): each kanji spelling with the readings JMdict pairs with it (付く read つく: 44,047),
    credited to that spelling and that reading only. 涙 has 6,050 uses, all read なみだ, so the reading
    なんだ has none. A group of kana spellings split off a kanji entry (きょう of 今日) counts its
    readings with the entry's kanji.

    BCCWJ files some words usually written in kana under the kana (然う as そう, 副詞), so such an
    entry, or one without kanji, falls back to its kana spellings as lemmas. Kana verbs and
    adjectives are left out of that fallback: BCCWJ's kana つく (114,674) is any of 付く, 点く and
    突く written in kana, not the 点く that JMdict marks as usually kana."""
    families = bccwj_families(labels)

    def count(key, ambiguous=()):
        return sum(value for family, value in counts.get(key, {}).items()
                   if (not families or family in families) and family not in ambiguous)

    kanji = [spelling for spelling in spellings if not is_kana(spelling)]
    total, readings, counted = 0, {}, set()
    # A katakana reading (キる of 切る) is the same BCCWJ row as its hiragana one: counted once.
    for written, kana in sorted(pairs, key=lambda pair: (pair[0] or "", pair[1])):
        if written and (written in kanji or (not kanji and kana in spellings)):
            key = (written, hiragana(kana))
            value = count(key)
            if kana in spellings:
                readings[kana] = readings.get(kana, 0) + value
            if key in counted:
                continue
            counted.add(key)
            total += value
            if written in spellings and written != kana:
                readings[written] = readings.get(written, 0) + value
    if not total and (usually_kana or not kanji_entry):
        ambiguous = ("動詞", "形容詞") if kanji_entry else ()
        for spelling in spellings:
            if is_kana(spelling):
                value = count((spelling, hiragana(spelling)), ambiguous)
                total += value
                readings[spelling] = readings.get(spelling, 0) + value
    return total, readings


KANJIUM = {
    "sourceID": "kanjium",
    "sourceName": "Kanjium pitch accent data",
    "attribution": "Uros O. (mifunetoshiro), Kanjium",
    "license": "CC BY-SA 4.0",
    "sourceURL": "https://github.com/mifunetoshiro/kanjium",
}
# Kanjium's part-of-speech notes on an accent ("(副)0,(名)3": 0 as an adverb, 3 as a noun).
ACCENT_PARTS_OF_SPEECH = {
    "名": "noun", "副": "adverb", "形動": "na-adjective", "形": "adjective", "動": "verb", "代": "pronoun",
    "感": "interjection", "接": "conjunction", "連体": "pre-noun adjectival", "助": "particle",
    "助動": "auxiliary verb", "接尾": "suffix", "接頭": "prefix", "数": "numeral",
}
SMALL_KANA = set("ゃゅょぁぃぅぇぉゎャュョァィゥェォヮ")


def morae(kana):
    """Kana split into morae: a small ゃ/ュ/ァ joins the kana before it; っ, ん and ー are morae."""
    result = []
    for character in kana:
        if character in SMALL_KANA and result:
            result[-1] += character
        else:
            result.append(character)
    return result


def accent_notation(kana, downstep):
    """A reading with its pitch drop marked: はꜜし [1] (atamadaka), はし [0] (heiban),
    はしꜜ [2] (odaka: the drop falls on a following particle). None when the number does not fit."""
    units = morae(kana)
    if not 0 <= downstep <= len(units):
        return None
    marked = "".join(unit + ("ꜜ" if index + 1 == downstep else "") for index, unit in enumerate(units))
    return f"{marked} [{downstep}]"


def parse_accents(value):
    """Kanjium accent cells as (downstep, parts of speech): "(副)1,(形動)0" -> [(1, ("adverb",)), (0, ("na-adjective",))].
    A note applies to the numbers after it until the next note ("(名)2,(代)2,0": 0 is a pronoun too)."""
    result, notes = [], ()
    for item in value.split(","):
        item = item.strip()
        if match := re.fullmatch(r"\(([^)]*)\)(.*)", item):
            notes = tuple(ACCENT_PARTS_OF_SPEECH.get(note, note) for note in match.group(1).split(";") if note)
            item = match.group(2)
        if item.isdecimal():
            result.append((int(item), notes))
    return result


def kanjium_accents(path):
    """Kanjium accents.txt as {(spelling, hiragana reading): [(downstep, parts of speech)]}. A kana word
    has no reading column, so its own spelling is its reading."""
    accents = {}
    with open(path, encoding="utf-8") as source:
        for line in source:
            columns = line.rstrip("\n").split("\t")
            if len(columns) < 3 or not columns[0]:
                continue
            spelling, reading, cell = columns[0], columns[1] or columns[0], columns[2]
            if parsed := parse_accents(cell):
                accents.setdefault((spelling, hiragana(reading)), []).extend(
                    value for value in parsed if value not in accents.get((spelling, hiragana(reading)), []))
    return accents


def reading_pronunciations(entry, pairs, accents, unidic=None, families=()):
    """Kana readings (scheme ``kana``) and, with ``accents`` (``kanjium_accents``), their Tokyo pitch
    accent (scheme ``pitch-accent``) for an entry group. Each applies to the reading's form and to the
    written forms JMdict pairs it with, so choosing 箸 offers はꜜし [1] and 橋 offers はしꜜ [2]. A
    reading that JMdict gives a written form but that sense restrictions put in another group (鳶 read
    とび) applies to that written form alone.

    Kanjium comes first. For a spelling and reading it lacks, ``unidic``
    (``japanese_sources.unidic_accents``) supplies UniDic's accent types of the same part-of-speech
    families (``bccwj_families``: UniDic and BCCWJ share NINJAL's scheme); on the 72,254 pairs both
    list, they share an accent 99.2% of the time."""
    ids = {entry["canonicalForm"]["text"]["value"]: entry["canonicalForm"]["id"]}
    for value in entry["forms"]:
        if value["kind"] in ("reading", "variant"):
            ids.setdefault(value["text"]["value"], value["id"])
    readings = {kana for _, kana in pairs}
    kana_forms = [spelling for spelling in ids if spelling in readings or (is_kana(spelling) and not readings)]
    # Readings paired only with written forms of this group: 鳶's とび when とび is another group.
    paired = list(dict.fromkeys(kana for kanji, kana in sorted(pairs, key=lambda pair: (pair[0] or "", pair[1]))
                                if kanji in ids and kanji not in readings and kana not in ids))
    result, accented = [], {}

    def accent(spelling, kana, written):
        found = accents.get((spelling, hiragana(kana))) if accents else None
        if found:
            return found, KANJIUM
        # UniDic lists a kana spelling under every word written so (はし: 箸 1, 橋 2), so a reading
        # of written forms takes their accents only.
        if unidic and (spelling != kana or not written):
            found = [(downstep, ()) for downstep, family in unidic.get((spelling, hiragana(kana)), ())
                     if not families or family in families]
            if found:
                return list(dict.fromkeys(found)), japanese_sources.UNIDIC
        return None, None

    for kana in kana_forms + paired:
        written = [kanji for kanji, reading in pairs if reading == kana and kanji in ids and kanji != kana]
        own = [kana] if kana in ids else []
        form_ids = [ids[spelling] for spelling in [*written, *own]]
        result.append({"scheme": "kana", "label": "Reading",
                       "representations": [{"text": {"_0": {"value": kana, "language": "ja"}}}],
                       "formIDs": form_ids, "provenance": {**JMDICT, "recordID": entry["provenance"]["recordID"]}})
        if not accents and not unidic:
            continue
        # A reading's own accent, or a kana word's, is listed under its kanji or under itself.
        for spelling in [*written, *own] if written else own:
            found, source = accent(spelling, kana, written)
            if not found:
                continue
            targets = [ids[spelling]] + ([ids[kana]] if own and spelling != kana else [])
            for downstep, parts in found:
                if notation := accent_notation(kana, downstep):
                    label = "Pitch accent" + (f" ({', '.join(parts)})" if parts else "")
                    if same := accented.get((label, notation)):
                        same["formIDs"] = list(dict.fromkeys(same["formIDs"] + targets))
                        continue
                    accented[(label, notation)] = {
                        "scheme": "pitch-accent", "label": label,
                        "representations": [{"text": {"_0": {"value": notation, "language": "ja"}}}],
                        "formIDs": list(dict.fromkeys(targets)),
                        "provenance": {**source, "recordID": f"{spelling}\t{kana}"}}
                    result.append(accented[(label, notation)])
    return result


def jmdict_entries(path, owners, open_ids, frequencies=None, accents=None, tanaka=None, long_units=None,
                   unidic=None, translations=None):
    """Normalized JMdict entries, with JMdict's priority score as their frequency or, with
    `frequencies` (`bccwj_frequencies`), their BCCWJ count (`corpus_frequency`). Each reading
    and variant form then also carries its own count as a `frequency` trait, which ranks a lookup
    of that spelling: BCCWJ files 向う under 向こう and 向かう, so neither gains from it.

    BCCWJ files some words under another lemma: its 返る (24,094) also counts 帰る, which it
    does not list under any reading. An entry the list lacks so, which JMdict ranks above the most
    frequent matched entry with the same reading, part of speech, and conjugation (帰る 24, 返る 19;
    替える takes 変える's count, not 返る's), takes that entry's count: the corpus cannot tell them apart, so the ranking's other evidence decides.
    (付く, 8, keeps its count over 点く, also 8.) Any other entry the list does not match (BCCWJ files the
    kana entry いい under 良い) takes the median count of the matched entries with its priority
    score, so it keeps its place among them instead of ranking below every corpus word.

    ``long_units`` (``japanese_sources.long_unit_frequencies``) counts, by the same rules, an entry
    the short-unit list does not (お客さん, which it splits into お, 客 and さん), before those
    fallbacks. ``unidic`` adds UniDic pitch accents (``reading_pronunciations``) and ``translations``
    Tatoeba's other English translations of JMdict's examples."""
    if frequencies is None:
        for record in _jmdict_records(path, owners, open_ids, None, accents, tanaka, None, unidic, translations):
            yield {**record["entry"], **({"frequency": float(record["score"])} if record["score"] else {})}
        return
    records = list(_jmdict_records(path, owners, open_ids, frequencies, accents, tanaka, long_units, unidic,
                                   translations))
    matched = {}
    for record in records:
        if record["score"] and record["count"]:
            matched.setdefault(record["score"], []).append(record["count"])
    median = {score: sorted(counts)[len(counts) // 2] for score, counts in matched.items()}
    lemmas = {lemma for lemma, _ in frequencies}
    by_reading = {}
    for record in records:
        for kana, count in record["readings"].items():
            if count:
                by_reading.setdefault(kana, []).append(record)
    for record in records:
        # Only a word BCCWJ lists under no reading at all (背 is there as せ, so it is not せい).
        if record["count"] or not record["score"] or not record["kanji"] or lemmas & set(record["kanji"]):
            continue
        for kana in record["kana"]:
            rivals = [other for other in by_reading.get(kana, ()) if other["kanji"] and (
                not record["families"] or not other["families"] or record["families"] & other["families"])
                and (not _conjugations(record) or _conjugations(record) & _conjugations(other))]
            top = max(rivals, key=lambda other: other["readings"][kana], default=None)
            if top and top["score"] < record["score"] and top["readings"][kana] > record["count"]:
                record["count"] = top["readings"][kana]
        if record["count"]:
            record["readings"] = {spelling: record["count"] for spelling in record["kana"] + record["kanji"]}
    for record in records:
        entry, frequency = record["entry"], record["count"] or median.get(record["score"])
        readings = record["readings"] if record["count"] else {
            spelling: frequency for spelling in record["kana"] + record["kanji"]}
        for form in entry["forms"]:
            if form["kind"] in ("reading", "variant"):
                count = round(readings.get(form["text"]["value"]) or 0)
                form["grammaticalFeatures"] = [{"name": "frequency", "value": str(count)}]
        yield {**entry, **({"frequency": float(round(frequency))} if frequency else {})}


def _conjugations(record):
    """The JMdict conjugation classes of a record's senses (Ichidan verb, Godan verb with 'ru'
    ending): BCCWJ files 替える under 変える, which conjugates like it, not under 返る."""
    return {label for sense in record["entry"]["senses"] for label in sense.get("labels", [])
            if label.startswith(("Ichidan verb", "Godan verb", "Kuru verb", "Yodan verb", "Nidan verb",
                                 "adjective (keiyoushi)"))}


def _jmdict_records(path, owners, open_ids, frequencies, accents=None, tanaka=None, long_units=None, unidic=None,
                    translations=None):
    """Each JMdict entry group without its frequency, with its JMdict priority score, BCCWJ count
    and counts by kana spelling, kana spellings, whether it has kanji, and BCCWJ families.

    The group's canonical form has the ``partOfSpeech`` trait of its first sense
    (``japanese_sources.part_of_speech``: noun, verb, adjective, na-adjective, ...)."""
    for entry in elements(path, {"entry"}, "JMdict"):
        record_id = entry.findtext("ent_seq")
        provenance = {**JMDICT, "recordID": record_id}
        written = values(entry, "k_ele/keb")
        readings = values(entry, "r_ele/reb")
        priority = {}
        for node in entry.findall("k_ele"):
            priority[node.findtext("keb")] = jmdict_priority(values(node, "ke_pri"))
        for node in entry.findall("r_ele"):
            priority.setdefault(node.findtext("reb"), jmdict_priority(values(node, "re_pri")))
        pairs = _reading_pairs(entry, written)

        senses, glosses, kinds = [], [], []
        membership = {spelling: [] for spelling in dict.fromkeys([*written, *readings])}
        for index, sense in enumerate(entry.findall("sense"), start=1):
            sense_glosses = list(dict.fromkeys(
                node.text.strip() for node in sense.findall("gloss")
                if node.attrib.get(XML_LANGUAGE, "eng") == "eng" and node.text and node.text.strip()
            ))
            glosses.append(sense_glosses)
            if not sense_glosses:
                continue
            members = _sense_members(sense, pairs, membership)
            examples = [result for example in sense.findall("example")
                        if (result := japanese_example(example, owners, open_ids, translations)) is not None]
            meaning = ", ".join(sense_glosses)
            senses.append({
                "id": f"{record_id}:{index}",
                "definitions": [{"text": localized(meaning, "en"), "provenance": provenance}],
                "examples": examples,
                "labels": values(sense, "pos") + values(sense, "misc"),
            })
            kinds.append(japanese_sources.part_of_speech(values(sense, "pos")))
            for spelling in members:
                membership[spelling].append(len(senses) - 1)

        if tanaka and record_id in tanaka:
            def applicable(spelling, reading):
                """The IDs of the senses JMdict allows for a spelling (and reading), or None."""
                allowed = None
                for value in (spelling, reading):
                    if value in membership:
                        ids = {senses[position]["id"] for position in membership[value]}
                        allowed = ids if allowed is None else allowed & ids
                return allowed

            add_tanaka_examples(record_id, senses, tanaka[record_id], applicable, glosses)
        for sense in senses:
            sense["examples"].sort(key=japanese_sources.example_order)
        by_sense = {}
        for spelling, indexes in membership.items():
            if indexes:
                by_sense.setdefault(tuple(indexes), []).append(spelling)
        for index, (indexes, spellings) in enumerate(by_sense.items()):
            headword, *variants = spellings
            group_senses = [senses[sense_index] for sense_index in indexes]
            forms = [{**form(value, "ja", "reading" if value in readings else "variant"), "id": f"form-{position}"}
                     for position, value in enumerate(variants, start=1)]
            attested = dict.fromkeys(example["target"]["exactText"] for sense in group_senses
                                    for example in sense["examples"] if "target" in example)
            forms.extend(form(value, "ja", "inflected") for value in attested if value not in membership)
            score = max((priority.get(spelling) or 0 for spelling in spellings), default=0)
            count, reading_counts, labels = 0, {}, [label for sense in group_senses for label in sense["labels"]]
            for counts in (frequencies, long_units):
                if counts is not None and not count:
                    count, reading_counts = corpus_frequency(
                        spellings, pairs, counts, labels,
                        usually_kana="word usually written using kana alone" in labels,
                        kanji_entry=bool(written))
            entry = {
                "id": f"jmdict:{record_id}:{index}",
                "language": "ja",
                "canonicalForm": {**form(headword, "ja", "lemma", kinds[indexes[0]]), "id": "canonical"},
                "forms": forms,
                "senses": group_senses,
                "pronunciations": [],
                "provenance": provenance,
            }
            families = bccwj_families(labels)
            entry["pronunciations"] = reading_pronunciations(entry, pairs, accents, unidic, families)
            yield {"entry": entry, "score": score, "count": count, "readings": reading_counts,
                   "kana": [spelling for spelling in spellings if is_kana(spelling)],
                   "kanji": [spelling for spelling in spellings if not is_kana(spelling)],
                   "families": families}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dictionary", choices=["wordnet", "jmdict"])
    parser.add_argument("--input", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--tatoeba-details", type=Path)
    parser.add_argument("--tatoeba-cc0", type=Path)
    parser.add_argument("--english-data", type=Path, default=ENGLISH_DATA,
                        help="English usage data directory for OEWN (default: the committed data/english)")
    parser.add_argument("--no-english-data", action="store_true",
                        help="Build OEWN entries without usage counts and archaic spellings")
    parser.add_argument("--bccwj", type=Path,
                        help="BCCWJ short-unit frequency list (TSV or zip) for JMdict entry frequencies")
    parser.add_argument("--accents", type=Path,
                        help="Kanjium accents.txt for JMdict pitch accent pronunciations")
    parser.add_argument("--tanaka-indices", type=Path,
                        help="Tatoeba jpn_indices.tar.bz2: sense-linked JMdict examples (needs --tatoeba-english)")
    parser.add_argument("--tatoeba-english", type=Path,
                        help="Tatoeba eng_sentences_detailed.tsv.bz2, for the English translations of Tanaka examples")
    parser.add_argument("--tatoeba-links", type=Path,
                        help="Tatoeba jpn-eng_links.tsv.bz2: every English translation of a Japanese example "
                             "(needs --tatoeba-english)")
    parser.add_argument("--exact-links", action="store_true",
                        help="Link JMdict words in Tatoeba sentences the Tanaka index lacks (needs --tanaka-indices "
                             "and --tatoeba-links)")
    parser.add_argument("--bccwj-long-units", type=Path,
                        help="BCCWJ long-unit frequency list (zip or TSV) for entries the short-unit list lacks")
    parser.add_argument("--unidic", type=Path,
                        help="UniDic CWJ zip (lex_3_1.csv) for pitch accents Kanjium lacks")
    parser.add_argument("--wiktionary", type=Path,
                        help="Kaikki.org English Wiktionary Japanese JSONL (gzip) for usage examples")
    parser.add_argument("--kftt", type=Path,
                        help="KFTT kftt-data-1.0.tar.gz: Kyoto Wikipedia sentence pairs as exact-spelling examples")
    args = parser.parse_args()
    if args.dictionary == "jmdict" and (not args.tatoeba_details or not args.tatoeba_cc0):
        parser.error("JMdict requires both Japanese Tatoeba attribution exports.")
    if (args.tanaka_indices or args.tatoeba_links) and not args.tatoeba_english:
        parser.error("--tanaka-indices and --tatoeba-links require --tatoeba-english.")
    if args.exact_links and not (args.tanaka_indices and args.tatoeba_links):
        parser.error("--exact-links requires --tanaka-indices and --tatoeba-links.")
    if args.dictionary == "wordnet":
        entries = wordnet_entries(args.input, None if args.no_english_data else english_data(args.english_data))
    else:
        index = (jmdict_spellings(args.input)
                 if args.tanaka_indices or args.bccwj_long_units or args.unidic or args.wiktionary or args.kftt
                 else None)
        translations = (japanese_sources.english_translations(args.tatoeba_links, args.tatoeba_english)
                        if args.tatoeba_links else None)
        links = (tanaka_examples(args.tanaka_indices, args.tatoeba_details, args.tatoeba_cc0, args.tatoeba_english,
                                 index, translations, exact=args.exact_links) if args.tanaka_indices else {})
        if args.wiktionary:
            for seq, values in japanese_sources.wiktionary_examples(args.wiktionary, index["by_pair"]).items():
                links.setdefault(seq, []).extend(values)
        if args.kftt:
            for seq, values in japanese_sources.kftt_examples(args.kftt, index).items():
                links.setdefault(seq, []).extend(values)
        entries = jmdict_entries(
            args.input, *tatoeba_metadata(args.tatoeba_details, args.tatoeba_cc0),
            frequencies=bccwj_frequencies(args.bccwj) if args.bccwj else None,
            accents=kanjium_accents(args.accents) if args.accents else None,
            tanaka=links or None,
            long_units=japanese_sources.long_unit_frequencies(args.bccwj_long_units, set(index["by_spelling"]))
            if args.bccwj_long_units else None,
            unidic=japanese_sources.unidic_accents(args.unidic, set(index["by_spelling"])) if args.unidic else None,
            translations=translations)
    with args.output.open("x", encoding="utf-8") as output:
        for entry in entries:
            output.write(json.dumps(entry, ensure_ascii=False, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    main()
