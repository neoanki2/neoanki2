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
import zipfile
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from english_usage import OEWN_POS, is_letter_sense  # noqa: E402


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
# ranks homographs by them (come: the verb, 4,067 uses, before the noun, 36). They are traits,
# not `frequency`, which would change the pack's frequency bands.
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


def wordnet_entries(path, data=None):
    """Normalized OEWN entries. With ``data`` (``english_data()``), lowercase entries carry
    usage-count traits and archaic spellings as `variant` forms; letter senses ("the 1st letter
    of the Roman alphabet") are labelled ``letter`` either way."""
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


def japanese_example(example, owners, open_ids):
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


def jmdict_entries(path, owners, open_ids, frequencies=None):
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
    score, so it keeps its place among them instead of ranking below every corpus word."""
    if frequencies is None:
        for record in _jmdict_records(path, owners, open_ids, None):
            yield {**record["entry"], **({"frequency": float(record["score"])} if record["score"] else {})}
        return
    records = list(_jmdict_records(path, owners, open_ids, frequencies))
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


def _jmdict_records(path, owners, open_ids, frequencies):
    """Each JMdict entry group without its frequency, with its JMdict priority score, BCCWJ count
    and counts by kana spelling, kana spellings, whether it has kanji, and BCCWJ families."""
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
        pairs = set()
        for reading in entry.findall("r_ele"):
            kana = reading.findtext("reb")
            writings = (None,) if reading.find("re_nokanji") is not None else values(reading, "re_restr") or written or (None,)
            pairs.update((kanji, kana) for kanji in writings)

        senses = []
        membership = {spelling: [] for spelling in dict.fromkeys([*written, *readings])}
        for index, sense in enumerate(entry.findall("sense"), start=1):
            glosses = list(dict.fromkeys(
                node.text.strip() for node in sense.findall("gloss")
                if node.attrib.get(XML_LANGUAGE, "eng") == "eng" and node.text and node.text.strip()
            ))
            if not glosses:
                continue
            kanji_limits, kana_limits = set(values(sense, "stagk")), set(values(sense, "stagr"))
            members = {
                spelling for kanji, kana in pairs
                if (not kanji_limits or kanji in kanji_limits) and (not kana_limits or kana in kana_limits)
                for spelling in (kanji, kana) if spelling in membership
            }
            examples = [result for example in sense.findall("example")
                        if (result := japanese_example(example, owners, open_ids)) is not None]
            meaning = ", ".join(glosses)
            senses.append({
                "id": f"{record_id}:{index}",
                "definitions": [{"text": localized(meaning, "en"), "provenance": provenance}],
                "examples": examples,
                "labels": values(sense, "pos") + values(sense, "misc"),
            })
            for spelling in members:
                membership[spelling].append(len(senses) - 1)

        by_sense = {}
        for spelling, indexes in membership.items():
            if indexes:
                by_sense.setdefault(tuple(indexes), []).append(spelling)
        for index, (indexes, spellings) in enumerate(by_sense.items()):
            headword, *variants = spellings
            group_senses = [senses[sense_index] for sense_index in indexes]
            forms = [form(value, "ja", "reading" if value in readings else "variant") for value in variants]
            attested = dict.fromkeys(example["target"]["exactText"] for sense in group_senses
                                    for example in sense["examples"] if "target" in example)
            forms.extend(form(value, "ja", "inflected") for value in attested if value not in membership)
            score = max((priority.get(spelling) or 0 for spelling in spellings), default=0)
            count, reading_counts, labels = 0, {}, [label for sense in group_senses for label in sense["labels"]]
            if frequencies is not None:
                count, reading_counts = corpus_frequency(
                    spellings, pairs, frequencies, labels,
                    usually_kana="word usually written using kana alone" in labels,
                    kanji_entry=bool(written))
            entry = {
                "id": f"jmdict:{record_id}:{index}",
                "language": "ja",
                "canonicalForm": form(headword, "ja", "lemma"),
                "forms": forms,
                "senses": group_senses,
                "pronunciations": [],
                "provenance": provenance,
            }
            yield {"entry": entry, "score": score, "count": count, "readings": reading_counts,
                   "kana": [spelling for spelling in spellings if is_kana(spelling)],
                   "kanji": [spelling for spelling in spellings if not is_kana(spelling)],
                   "families": bccwj_families(labels)}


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
    args = parser.parse_args()
    if args.dictionary == "jmdict" and (not args.tatoeba_details or not args.tatoeba_cc0):
        parser.error("JMdict requires both Japanese Tatoeba attribution exports.")
    entries = (wordnet_entries(args.input, None if args.no_english_data else english_data(args.english_data))
               if args.dictionary == "wordnet"
               else jmdict_entries(args.input, *tatoeba_metadata(args.tatoeba_details, args.tatoeba_cc0),
                                   frequencies=bccwj_frequencies(args.bccwj) if args.bccwj else None))
    with args.output.open("x", encoding="utf-8") as output:
        for entry in entries:
            output.write(json.dumps(entry, ensure_ascii=False, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    main()
