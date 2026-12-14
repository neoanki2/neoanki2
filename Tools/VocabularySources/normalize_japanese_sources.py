"""Japanese sources added to JMdict for the NeoAnki Japanese–English Dictionary.

- UniDic short-unit lexicon accent types (``aType``): Tokyo pitch accent for words Kanjium lacks.
- BCCWJ long-unit word list: corpus counts for compounds the short-unit list splits (お客さん).
- Tatoeba Japanese–English links: every English translation of a Japanese example.
- English-gloss evidence: which JMdict sense an example's English translation names.
- Exact-spelling links: JMdict words in Tatoeba sentences the Tanaka index does not cover.
- English Wiktionary (Kaikki.org) usage examples with English translations.
- Kyoto Free Translation Task (KFTT) sentence pairs, linked by exact spelling with gloss evidence.
- The part of speech of an entry's first sense, as its canonical ``partOfSpeech`` trait.

normalize_learning_dictionaries.py calls these; each is measured and documented in README.md."""

from __future__ import annotations

import bz2
import csv
import gzip
import io
import json
import re
import tarfile
import urllib.parse
import zipfile
from pathlib import Path

UNIDIC = {
    "sourceID": "unidic-cwj",
    "sourceName": "UniDic for contemporary written Japanese 3.1.1",
    "attribution": "National Institute for Japanese Language and Linguistics (NINJAL), UniDic",
    "license": "BSD 3-Clause, LGPL or GPL (UniDic triple license)",
    "sourceURL": "https://clrd.ninjal.ac.jp/unidic/",
}
# UniDic lex_3_1.csv columns (feature.def): 0 surface, 4-7 part of speech, 9 conjugation form,
# 14 base spelling (orthBase), 25 base kana (kanaBase), 28 accent type (aType).
_UNIDIC_POS, _UNIDIC_POS2, _UNIDIC_CFORM, _UNIDIC_ORTH_BASE, _UNIDIC_KANA_BASE, _UNIDIC_ATYPE = 4, 5, 9, 14, 25, 28


def hiragana(text):
    """Katakana as hiragana (アル → ある); other characters as they are."""
    return "".join(chr(ord(character) - 0x60) if "ァ" <= character <= "ヶ" else character for character in text)


def _zip_member(path, suffix):
    archive = zipfile.ZipFile(path)
    name, = [name for name in archive.namelist() if name.endswith(suffix)]
    return io.TextIOWrapper(archive.open(name), encoding="utf-8", newline="")


def unidic_accents(path, wanted=None):
    """UniDic accent types as {(spelling, hiragana reading): [(downstep, part-of-speech family)]}.

    ``path`` is the UniDic CWJ zip (its lex_3_1.csv) or that CSV. Only dictionary forms count
    (no conjugation, or 終止形-一般), keyed by their base spelling and base kana, so 食べる is
    (食べる, たべる) with 2 and rendaku rows (バシ of 橋) count as their base reading. Proper nouns are
    left out: the surname 森 is not the noun. The family is UniDic's first part-of-speech level, the
    scheme BCCWJ uses (名詞, 動詞, ...), so a JMdict entry takes only accents of its own parts of
    speech. ``wanted`` limits the result to those spellings."""
    path = Path(path)
    source = _zip_member(path, "lex_3_1.csv") if path.suffix == ".zip" else path.open(encoding="utf-8", newline="")
    accents = {}
    with source:
        for row in csv.reader(source):
            if len(row) <= _UNIDIC_ATYPE or row[_UNIDIC_POS2] == "固有名詞":
                continue
            if row[_UNIDIC_CFORM] not in ("*", "終止形-一般"):
                continue
            spelling, kana, value = row[_UNIDIC_ORTH_BASE], row[_UNIDIC_KANA_BASE], row[_UNIDIC_ATYPE]
            if not spelling or spelling == "*" or not kana or kana == "*" or (wanted is not None and spelling not in wanted):
                continue
            values = accents.setdefault((spelling, hiragana(kana)), [])
            for item in value.split(","):
                if item.strip().isdecimal() and (pair := (int(item), row[_UNIDIC_POS])) not in values:
                    values.append(pair)
    return {key: value for key, value in accents.items() if value}


def long_unit_frequencies(path, wanted=None):
    """The BCCWJ long-unit word list (zip or TSV) in ``bccwj_frequencies``'s shape:
    {(lemma, hiragana reading): {part-of-speech family: count}}, for the lemmas in ``wanted``."""
    path = Path(path)
    source = _zip_member(path, ".tsv") if path.suffix == ".zip" else path.open(encoding="utf-8", newline="")
    counts = {}
    with source:
        for row in csv.DictReader(source, delimiter="\t", quoting=csv.QUOTE_NONE):
            if wanted is not None and row["lemma"] not in wanted:
                continue
            families = counts.setdefault((row["lemma"], hiragana(row["lForm"])), {})
            family = row["pos"].split("-")[0]
            families[family] = families.get(family, 0) + int(row["frequency"])
    return counts


MAX_TRANSLATIONS = 32


def unique_texts(texts, limit=MAX_TRANSLATIONS):
    """``texts`` without repeats, ignoring case, spacing and punctuation (JMdict prints a pair's
    English as it was, Tatoeba may since have fixed a comma), at most ``limit``."""
    seen, result = set(), []
    for text in texts:
        key = re.sub(r"\W+", "", text.casefold())
        if text and key not in seen:
            seen.add(key)
            result.append(text)
    return result[:limit]


def english_translations(links, english_details, japanese_ids=None):
    """{Japanese sentence ID: [English sentences]} from Tatoeba's jpn-eng links, at most
    MAX_TRANSLATIONS each, in English sentence ID order (older, usually the reviewed pair, first)."""
    linked = {}
    with bz2.open(links, "rt", encoding="utf-8") as source:
        for line in source:
            columns = line.split()
            if len(columns) == 2 and (japanese_ids is None or columns[0] in japanese_ids):
                linked.setdefault(columns[0], []).append(columns[1])
    wanted = {english for values in linked.values() for english in values}
    english = {}
    with bz2.open(english_details, "rt", encoding="utf-8") as source:
        for line in source:
            sentence_id, _, text, *_ = line.rstrip("\n").split("\t")
            if sentence_id in wanted and text.strip():
                english[sentence_id] = text.strip()
    result = {}
    for japanese_id, values in linked.items():
        if texts := unique_texts(english[value] for value in sorted(values, key=int) if value in english):
            result[japanese_id] = texts
    return result


# English-gloss evidence. On the Tanaka index's numbered words it names their sense 91% of the
# time when it names exactly one (69,795 of 76,879), so it is used only with the index: to confirm
# the first sense of an unnumbered word (about 97.6% right, see README.md), to reject a numbered
# sense it contradicts, and to vouch for exact-spelling links.
_GENERIC = {"a", "an", "the", "to", "be", "of", "in", "on", "at", "it", "one", "do", "get", "go", "have",
            "make", "take", "put", "set", "come", "give", "see", "say"}
_PATTERNS = {}


def gloss_pattern(gloss):
    """A regex for a JMdict gloss in lowercase English text: without parentheses and a leading
    "to", its last word with a regular ending (eat, eats, eating; story, stories). None for glosses
    too short or generic to be evidence."""
    if gloss in _PATTERNS:
        return _PATTERNS[gloss]
    text = re.sub(r"\([^)]*\)", " ", gloss.lower())
    text = re.sub(r"\s+", " ", re.sub(r"^\s*to\s+", "", text)).strip(" .,;!?\"'")
    pattern = None
    if len(text) >= 3 and text not in _GENERIC:
        *head, last = text.split(" ")
        ending = rf"{re.escape(last)}(?:s|es|ed|d|ing|er|ers)?"
        if last.endswith(("e", "y")):
            ending = rf"(?:{ending}|{re.escape(last[:-1])}(?:ing|ies|ied))"
        prefix = "".join(re.escape(word) + " " for word in head)
        pattern = re.compile(rf"(?<![a-z]){prefix}{ending}(?![a-z])")
    _PATTERNS[gloss] = pattern
    return pattern


def gloss_evidence(sense_glosses, translations):
    """The positions (from 1) of the senses with a gloss in any of the English ``translations``."""
    texts = [text.lower() for text in translations]
    return [position for position, glosses in enumerate(sense_glosses, start=1)
            if any((pattern := gloss_pattern(gloss)) and any(pattern.search(text) for text in texts)
                   for gloss in glosses)]


def is_kanji(character):
    return "一" <= character <= "鿿" or "㐀" <= character <= "䶿" or character in "々〆ヶ"


def is_katakana(character):
    return "ァ" <= character <= "ヺ" or character in "ー・"


def is_hiragana(character):
    return "ぁ" <= character <= "ゟ"


DIGITS = set("0123456789０１２３４５６７８９")
LATIN = re.compile(r"[A-Za-zＡ-Ｚａ-ｚ]")
HONORIFICS = ("さん", "様", "さま", "氏", "君", "くん", "ちゃん", "先生", "夫人")
# The kana a conjugation of a verb or adjective starts with after its kanji, by its dictionary
# ending: 支払う's 支払 is followed by わ, い, う, え, お or っ (支払った).
_CONJUGATION_KANA = dict(う="わいうえおっ", く="かきくけこい", ぐ="がぎぐげごい", す="さしすせそ", つ="たちつてとっ",
                         ぬ="なにぬねのん", ぶ="ばびぶべぼん", む="まみむめもん", る="らりるれろっ")
# What follows a verb's or adjective's dictionary form when it is that form (帰るまで, 美しいの).
_AFTER_DICTIONARY_FORM = set("のがはをにともかよなねこまだでべらしわぞぜさやほくけためとそ")


class ExactLinker:
    """Finds JMdict words in sentences the Tanaka index does not cover, by exact spelling.

    A spelling is found when it belongs to one JMdict entry and one of its senses, occurs exactly
    once, no longer JMdict spelling covers it, and it is a whole word by its script: an all-kanji
    word of two or more kanji not inside a longer kanji run and not the stem of a conjugated verb
    (支払 in 支払った), a katakana word of three or more not inside a longer katakana run or next to
    kanji, Latin letters or digits, or a verb or adjective in its dictionary form before a particle
    or punctuation. Measured on the indexed sentences (README.md), all-kanji words agree with the
    index 98.2% of the time and 98.7% with gloss evidence, mostly omitted names and longer index
    phrases (約束を破る); the others need gloss evidence to be used."""

    def __init__(self, spellings, inflecting_stems, max_length=24):
        """``spellings`` is every JMdict spelling; ``inflecting_stems`` maps the kanji part of each
        verb and adjective spelling (支払 of 支払う) to its dictionary ending kana (う)."""
        self.spellings = spellings
        self.max_length = min(max_length, max(map(len, spellings), default=1))
        self.stems = {}
        for stem, okurigana in inflecting_stems:
            kana = ("いくかけさそすきみげ" if okurigana == "い" else
                    _CONJUGATION_KANA.get(okurigana, okurigana) if len(okurigana) == 1 else okurigana[0])
            self.stems.setdefault(stem, set()).update(kana)

    @staticmethod
    def word_class(spelling, inflecting):
        if all(map(is_kanji, spelling)):
            return "kanji" if len(spelling) >= 2 else None
        if all(map(is_katakana, spelling)):
            return "katakana" if len(spelling.strip("ー・")) >= 3 else None
        if inflecting and is_kanji(spelling[0]) and spelling[-1] in "うくぐすつぬぶむるい":
            return "inflecting"
        return None

    def spans(self, sentence):
        length = len(sentence)
        return [(start, end) for start in range(length)
                for end in range(start + 1, min(length, start + self.max_length) + 1)
                if sentence[start:end] in self.spellings]

    def find(self, sentence, classes):
        """[(spelling, start, word class)] for the spellings in ``classes`` ({spelling: class})."""
        spans = self.spans(sentence)
        occurrences = {}
        for start, end in spans:
            occurrences.setdefault(sentence[start:end], []).append(start)
        found = []
        for start, end in spans:
            spelling = sentence[start:end]
            kind = classes.get(spelling)
            if kind is None or len(occurrences[spelling]) != 1:
                continue
            if any(other_start <= start and end <= other_end and other_end - other_start > end - start
                   for other_start, other_end in spans):
                continue
            before = sentence[start - 1] if start else ""
            after = sentence[end] if end < len(sentence) else ""
            if before in DIGITS:
                continue
            if kind == "kanji":
                if (before and is_kanji(before)) or (after and is_kanji(after)):
                    continue
                if after and is_hiragana(after) and any(
                        after in self.stems.get(spelling[index:], ()) for index in range(len(spelling))):
                    continue
            elif kind == "katakana":
                if any(character and (is_katakana(character) or is_kanji(character) or character in DIGITS
                                      or LATIN.match(character)) for character in (before, after)):
                    continue
            elif kind == "inflecting":
                if (before and is_kanji(before)) or (after and is_hiragana(after) and after not in _AFTER_DICTIONARY_FORM):
                    continue
            found.append((spelling, start, kind))
        return found

    @staticmethod
    def before_honorific(sentence, start, spelling):
        return sentence[start + len(spelling):].startswith(HONORIFICS)


# The part of speech of a JMdict label: a class of its own, or a note that names one only when
# the sense has no other (a noun that takes する is a noun; a transitive verb is a verb).
_PART_OF_SPEECH = [
    ("noun, used as a suffix", "suffix"), ("noun, used as a prefix", "prefix"),
    ("noun or verb acting prenominally", "pre-noun adjectival"), ("pre-noun adjectival", "pre-noun adjectival"),
    ("noun (common)", "noun"), ("adverbial noun", "noun"), ("noun (temporal)", "noun"), ("proper noun", "noun"),
    ("numeric", "numeral"), ("counter", "counter"), ("pronoun", "pronoun"),
    ("auxiliary verb", "auxiliary verb"), ("auxiliary adjective", "auxiliary adjective"), ("auxiliary", "auxiliary"),
    ("copula", "copula"), ("keiyodoshi", "na-adjective"), ("na-adjective", "na-adjective"),
    ("'taru' adjective", "taru-adjective"), ("keiyoushi", "adjective"), ("'ku' adjective", "adjective"),
    ("'shiku' adjective", "adjective"), ("adverb", "adverb"), ("conjunction", "conjunction"),
    ("interjection", "interjection"), ("particle", "particle"), ("expressions", "phrase"),
    ("prefix", "prefix"), ("suffix", "suffix"), ("verb", "verb"),
]
_NOTES = [("takes the aux. verb suru", "noun"), ("genitive case particle 'no'", "noun"),
          ("transitive verb", "verb"), ("intransitive verb", "verb")]


def part_of_speech(labels):
    """A sense's part of speech from its JMdict part-of-speech labels, in JMdict's order, or None."""
    notes = None
    for label in labels:
        if notes is None:
            notes = next((value for key, value in _NOTES if key in label), None)
        if any(key in label for key, _ in _NOTES):
            continue
        value = next((value for key, value in _PART_OF_SPEECH if key in label), None)
        if value:
            return value
    return notes


WIKTIONARY = {
    "sourceID": "kaikki-wiktionary",
    "sourceName": "Kaikki.org extraction of English Wiktionary",
    "attribution": "Wiktionary contributors, extracted by Kaikki.org (Tatu Ylonen, wiktextract)",
    "license": "CC BY-SA 4.0 and GFDL",
}
_LATIN = re.compile(r"[A-Za-z]")


def _ruby_reading(form):
    """The kana reading of a Kaikki form from its ruby: 食べる with [[食, た]] is たべる."""
    text, reading, position = form.get("form", ""), "", 0
    for base, kana in form.get("ruby") or []:
        found = text.find(base, position)
        if found < 0:
            return None
        reading, position = reading + text[position:found] + kana, found + len(base)
    reading += text[position:]
    return reading if reading and all("ぁ" <= character <= "ヿ" for character in reading) else None


def _example_target(text, offsets, word):
    """The example's bold span as a target when it is one span and a form of ``word``: it starts with
    the word's kanji part (帰 of 帰る: 帰った) or, for a kana word, all but its last kana."""
    if not offsets or len(offsets) != 1:
        return None
    start, end = offsets[0]
    if not 0 <= start < end <= len(text):
        return None
    found = text[start:end]
    stem = re.sub(r"[\u3041-\u309f]+$", "", word) if any(map(is_kanji, word)) else word[:-1] or word
    if not found.startswith(stem):
        return None
    return {"exactText": found, "scalarRange": {"location": start, "length": end - start}}


def wiktionary_examples(path, by_pair):
    """Usage examples of English Wiktionary's Japanese entries (the Kaikki.org JSONL, gzipped) with
    an English translation, by JMdict entry: {ent_seq: [link]} in ``tanaka_examples``' shape, source
    "wiktionary", with the Wiktionary sense's ``definition`` glosses and whether the Wiktionary word
    has ``one sense``. A word links when its spelling and ruby reading belong to one JMdict entry and
    the example shows it (its bold span starts with the word's kanji part, or the word occurs once);
    ``add_tanaka_examples`` then chooses the sense. Romanized and pre-1900 quotations and
    untranslated examples are left out."""
    result = {}
    with gzip.open(path, "rt", encoding="utf-8") as source:
        for line in source:
            record = json.loads(line)
            if record.get("pos") in ("name", "romanization", "soft-redirect", "character", "syllable"):
                continue
            senses = [sense for sense in record.get("senses", []) if sense.get("glosses")]
            if not any(example.get("english") for sense in senses for example in sense.get("examples", [])):
                continue
            word = record.get("word", "")
            canonical = next((form for form in record.get("forms", []) if "canonical" in form.get("tags", [])),
                             {"form": word})
            reading = _ruby_reading(canonical) if canonical.get("ruby") else _ruby_reading({"form": word})
            seqs = (by_pair.get((word, reading)) or by_pair.get((word, hiragana(reading))) or set()) if reading else set()
            reading = reading if (word, reading) in by_pair else hiragana(reading or "")
            if len(seqs) != 1:
                continue
            seq, = seqs
            for sense in senses:
                for example in sense.get("examples", []):
                    text, english = (example.get("text") or "").strip(), (example.get("english") or "").strip()
                    if not text or not english or _LATIN.search(text) or len(text) > 300 or "please add" in english.lower():
                        continue
                    if not re.search(r"[\u3041-\u30ff]", text):
                        continue
                    if (year := re.match(r"\s*(\d{3,4})\b", example.get("ref") or "")) and int(year.group(1)) < 1900:
                        continue
                    provenance = {**WIKTIONARY, "recordID": sense.get("id") or word,
                                  "sourceURL": "https://en.wiktionary.org/wiki/" + urllib.parse.quote(word) + "#Japanese"}
                    value = {"text": {"value": text, "language": "ja"}, "provenance": provenance,
                             "translations": [{"value": english, "language": "en"}]}
                    # The example must show the word: its bold span, or the word itself once.
                    target = _example_target(text, example.get("bold_text_offsets"), word)
                    if target is None and text.count(word) == 1:
                        target = {"exactText": word, "scalarRange": {"location": text.index(word), "length": len(word)}}
                    if target is None:
                        continue
                    value["target"] = target
                    result.setdefault(seq, []).append({
                        "sense": None, "good": False, "example": value, "spelling": word, "reading": reading,
                        "source": "wiktionary", "definition": sense["glosses"], "one sense": len(senses) == 1})
    return result



KFTT = {
    "sourceID": "kftt",
    "sourceName": "Kyoto Free Translation Task (KFTT) 1.0",
    "attribution": "Graham Neubig, KFTT; from the NICT Japanese-English Bilingual Corpus of Wikipedia's Kyoto Articles "
                   "(Wikipedia contributors)",
    "license": "CC BY-SA 3.0",
    "sourceURL": "https://www.phontron.com/kftt/",
}
MAX_KFTT_LENGTH = 60


def kftt_examples(path, index):
    """Examples from the KFTT training pairs (kftt-data-1.0.tar.gz, data/orig): Japanese Wikipedia
    sentences about Kyoto with NICT's English translations. Only whole sentences (ending in 。) of
    at most MAX_KFTT_LENGTH characters; each word ``ExactLinker`` finds links as an exact link that
    needs English-gloss evidence, so names (雪舟) and words the English does not render are left out.
    Returns {ent_seq: [link]} in ``tanaka_examples``' shape, source "kftt"."""
    with tarfile.open(path, "r:gz") as archive:
        def lines(suffix):
            member = next(item for item in archive.getmembers() if item.name.endswith("data/orig/kyoto-train." + suffix))
            return archive.extractfile(member).read().decode("utf-8").splitlines()
        japanese, english = lines("ja"), lines("en")
    linker = ExactLinker(set(index["by_spelling"]), index["stems"])
    result = {}
    for number, (sentence, translation) in enumerate(zip(japanese, english), start=1):
        sentence, translation = sentence.strip(), translation.strip()
        if not translation or len(sentence) > MAX_KFTT_LENGTH or not sentence.endswith("。"):
            continue
        for spelling, start, _ in linker.find(sentence, index["classes"]):
            seq, = index["by_spelling"][spelling]
            example = {"text": {"value": sentence, "language": "ja"},
                       "provenance": {**KFTT, "recordID": f"kyoto-train:{number}"},
                       "target": {"exactText": spelling, "scalarRange": {"location": start, "length": len(spelling)}},
                       "translations": [{"value": translation, "language": "en"}]}
            result.setdefault(seq, []).append({
                "sense": None, "good": False, "example": example, "spelling": spelling, "reading": None,
                "source": "kftt", "evidence": True})
    return result


_SENTENCE_END = ("。", "！", "？", "!", "?", "」", "』", "…")


def example_order(example):
    """A sort key that puts short, natural modern sentences first: translated before untranslated,
    Tatoeba's everyday sentences (JMdict's, the Tanaka index's, exact links) before Wiktionary's
    phrases and quotations and KFTT's encyclopedic Kyoto sentences, whole sentences before
    fragments, then shorter before longer."""
    provenance = example.get("provenance") or {}
    tier = {"tatoeba": 0, "kaikki-wiktionary": 1, "kftt": 2}.get(provenance.get("sourceID"), 1)
    text = example["text"]["value"].strip()
    return (not example.get("translations"), tier, not text.endswith(_SENTENCE_END), len(text))
