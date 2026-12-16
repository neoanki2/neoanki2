#!/usr/bin/env python3
"""A NeoAnki ‹Target›–English dictionary from English Wiktionary (Kaikki.org), Tatoeba, wordfreq and UD.

Language-neutral: every language-specific value is an argument (Kaikki `lang_code`, Tatoeba ISO 639-3
code, the UD treebank files), and build_language_pack.py reads them from a language's lock file.
Reads local, pinned files only; performs no network access.

1. **Entries** come from the language's Kaikki extract through normalize_kaikki.py: senses with
   English glosses, IPA labelled by accent, inflected and variant forms (form-of entries merge into
   their lemma), Wiktionary usage examples with their English translation and quotations with their
   reference. Examples without an English translation are dropped (`keep_untranslated`), and an
   example without Wiktionary's bold span gets the one occurrence of the entry's spelling or a
   form as its cloze target. Entries without a gloss are dropped. Within an entry, form-of senses
   and obsolete, archaic, dated and rare senses follow the others.
2. **Grammar.** The canonical form keeps Kaikki's `partOfSpeech` and gains a `gender` trait when
   the noun's senses name one gender (or "masculine or feminine").
3. **Pronunciation.** An entry without IPA takes the IPA of the other entries with its spelling
   when they all agree.
4. **Frequency** (`allocate_frequencies`). wordfreq counts surface spellings; an entry's count is
   the sum over its spelling and its forms. A spelling several entries share (fue: ser and ir; era:
   ser and the noun era) is split by how often the UD treebank tags that spelling with each entry's
   lemma and part of speech, counting first an entry spelled like the word (ella, which UD
   lemmatizes as él), and equally when UD does not have it. Each lowercase spelling's total
   is the `frequency` (uses per million words) of its most used entry, so frequency bands list a
   word once. Entries spelled alike are numbered by use in their IDs, because lookups order such
   entries by ID: the most used comes first (como the conjunction before the adverb).
5. **Tatoeba examples** (`link_tatoeba`). A sentence with an English translation (all of them,
   unique, at most 32) links to an entry through its spelling or a form, which must occur once in
   it. Its sense is the one sense whose English gloss the translation names (`gloss_evidence`);
   with no such evidence, a one-sense entry takes it, and an entry of several senses keeps it in a
   definition-less `corpus-example` sense after its meanings, so no sentence shows under a meaning
   it may not have. A spelling several entries share links only with gloss evidence for an entry
   with at least `MIN_EVIDENCE_SHARE` of UD's uses, or to the
   entry UD gives at least `DOMINANT_SHARE` of the spelling's uses, counting first the entries spelled
   like the word (UD lemmatizes ella as él; Wiktionary's ella is the entry a lookup shows). Short
   sentences come first, at most `MAX_TATOEBA_PER_SENSE` per sense.
6. **Parallel corpora** (`link_parallel`, Europarl): for the words Tatoeba does not reach, a
   sentence pair links by the same rules, but only to an entry with fewer than three examples, at
   most three each, after the Tatoeba and Wiktionary examples.
"""

from __future__ import annotations

import argparse
import bz2
import collections
import json
import pathlib
import re
import sys
import unicodedata
from typing import Any, Iterable, Iterator, NamedTuple

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import normalize_kaikki as kaikki  # noqa: E402
from english_frequency import wordfreq_table  # noqa: E402
from normalize_japanese_sources import MAX_TRANSLATIONS, gloss_pattern, unique_texts  # noqa: E402

# Kaikki part of speech -> the Universal POS tags UD gives the same word.
KAIKKI_UPOS = {
    "noun": {"NOUN"}, "name": {"PROPN"}, "verb": {"VERB", "AUX"}, "adj": {"ADJ"}, "adv": {"ADV"},
    "prep": {"ADP"}, "postp": {"ADP"}, "conj": {"CCONJ", "SCONJ"}, "pron": {"PRON"}, "det": {"DET"},
    "article": {"DET"}, "num": {"NUM"}, "intj": {"INTJ"}, "particle": {"PART"}, "contraction": {"ADP"},
}
# Parts of speech whose English glosses are function words, so gloss evidence cannot tell their
# senses apart (por: "by", "for", "through"); their Tatoeba sentences never pick a sense.
CLOSED_CLASSES = frozenset({"prep", "postp", "conj", "pron", "det", "article", "particle", "contraction"})
LATER_SENSE_LABELS = frozenset({"obsolete", "archaic", "dated", "rare"})
GENDERS = ("masculine", "feminine", "neuter")
# English words that are no evidence of a sense on their own: a gloss part made only of these
# ("for", "out of", "by means of") names no sense.
ENGLISH_FUNCTION_WORDS = frozenset(
    "a an the to of in on at by for from with without about as into onto out over under up down off "
    "through across after before since until than then that this these those what which who whom how "
    "why when where there here it its one ones some any all no not or and but if so very much many more "
    "most less least be is are was were been being have has had do does did make get go come give take "
    "put set see say means way kind sort thing something someone somebody used use form".split())
MAX_TATOEBA_PER_SENSE = 5
# The share of a spelling's UD uses an entry needs for a Tatoeba sentence to link to it without
# gloss evidence when other entries share the spelling (era: ser in 99% of AnCora's uses).
DOMINANT_SHARE = 0.9
# Gloss evidence cannot give a sentence to an entry UD gives less than this share of the spelling's
# uses: "Merece la pena ser considerado" ("It's worth considering") names the noun ser's "value,
# worth", but AnCora tags ser as the verb 99% of the time.
MIN_EVIDENCE_SHARE = 0.1
MAX_SENTENCE_CODEPOINTS = 200
MIN_SENTENCE_TOKENS, MAX_SENTENCE_TOKENS = 3, 25
MAX_PHRASE_TOKENS = 4
TATOEBA_SENTENCE_URL = "https://tatoeba.org/en/sentences/show/"


def canonical(entry: dict[str, Any]) -> str:
    return entry["canonicalForm"]["text"]["value"]


def part_of_speech(entry: dict[str, Any]) -> str | None:
    return next((t["value"] for t in entry["canonicalForm"].get("grammaticalFeatures", [])
                 if t["name"] == "partOfSpeech"), None)


def key(text: str) -> str:
    return unicodedata.normalize("NFC", text).casefold()


def defined_senses(entry: dict[str, Any]) -> list[dict[str, Any]]:
    """Senses with a meaning of their own: a gloss, and not a form of another word."""
    return [s for s in entry["senses"] if s["definitions"] and "form-of" not in s.get("labels", [])
            and "corpus-example" not in s.get("labels", [])]


def spellings(entry: dict[str, Any]) -> list[str]:
    """The entry's canonical spelling and its inflected and variant forms, in order, once each."""
    values = [canonical(entry)] + [f["text"]["value"] for f in entry["forms"]
                                   if f.get("kind") in ("inflected", "variant", "canonical")]
    return list(dict.fromkeys(values))


# --- Entry clean-up -----------------------------------------------------------------------------

def token_spans(text: str) -> list[tuple[int, int, str]]:
    return list(kaikki.unicode_word_tokens(text))


def unique_occurrence(text: str, values: Iterable[str]) -> dict[str, Any] | None:
    """The cloze target of the one span of `text` that is one of `values` (whole words, any case)."""
    wanted = {key(v) for v in values if v.strip()}
    tokens = token_spans(text)
    hits = []
    for value in wanted:
        n = len(token_spans(value))
        if n == 0:
            continue
        for i in range(len(tokens) - n + 1):
            start, end = tokens[i][0], tokens[i + n - 1][0] + tokens[i + n - 1][1]
            if key(text[start:end]) == value:
                hits.append((start, end))
    hits = sorted(set(hits))
    if len(hits) != 1:
        return None
    start, end = hits[0]
    return {"exactText": text[start:end], "scalarRange": {"location": start, "length": end - start}}


def clean_entry(entry: dict[str, Any], *, keep_untranslated: bool = False) -> dict[str, Any] | None:
    """Drops untranslated examples, fills missing cloze targets, orders senses, adds gender.
    None when the entry has no gloss."""
    if not any(s["definitions"] for s in entry["senses"]):
        return None
    values = spellings(entry)
    for sense in entry["senses"]:
        examples = []
        for example in sense["examples"]:
            if not keep_untranslated and not example.get("translations"):
                continue
            if "target" not in example and (target := unique_occurrence(example["text"]["value"], values)):
                example["target"] = target
            examples.append(example)
        # Usage examples before quotations (a quotation names its reference as its attribution).
        examples.sort(key=lambda x: ("target" not in x, x.get("provenance", {}).get("attribution", "").startswith(("1", "2", "c."))))
        sense["examples"] = examples
    entry["senses"].sort(key=lambda s: ("form-of" in s.get("labels", []),
                                        bool(LATER_SENSE_LABELS.intersection(s.get("labels", [])))))
    if part_of_speech(entry) == "noun":
        named = [set(GENDERS).intersection(s.get("labels", [])) for s in defined_senses(entry)]
        genders = set().union(*named) if named else set()
        if len(genders) == 1:
            value = next(iter(genders))
        elif genders == {"masculine", "feminine"}:
            value = "masculine or feminine"
        else:
            value = None
        if value:
            entry["canonicalForm"]["grammaticalFeatures"].append({"name": "gender", "value": value})
    return entry


def compact_forms(entry: dict[str, Any]) -> None:
    """One form per spelling and kind, as the other NeoAnki dictionaries store them: each Kaikki tag
    set becomes an `analysis` trait ("first-person singular present indicative"), a form of the
    entry's own record has no provenance of its own, and a form merged from a form-of record keeps
    that record's ID. A form spelled like the headword is left out: the headword finds it."""
    head = canonical(entry)
    merged: dict[tuple[str, str], dict[str, Any]] = {}
    for form in entry["forms"]:
        text = form["text"]["value"]
        if text == head and form.get("kind") != "romanization":
            continue
        identity = (text, form.get("kind"))
        result = merged.get(identity)
        if result is None:
            result = merged[identity] = {"text": form["text"], "kind": form.get("kind"), "grammaticalFeatures": []}
            source = form.get("provenance") or {}
            if source and source.get("recordID") != entry["provenance"].get("recordID"):
                result["provenance"] = {"sourceID": source["sourceID"], "recordID": source["recordID"]}
        analysis = " ".join(t["value"] for t in form.get("grammaticalFeatures", []) if t["name"] == "tag")
        trait = {"name": "analysis", "value": analysis}
        if analysis and trait not in result["grammaticalFeatures"]:
            result["grammaticalFeatures"].append(trait)
    entry["forms"] = list(merged.values())


def share_ipa(entries: list[dict[str, Any]]) -> int:
    """An entry without IPA takes the IPA of the entries with its spelling when they all agree."""
    by_spelling = collections.defaultdict(list)
    for entry in entries:
        by_spelling[canonical(entry)].append(entry)
    added = 0
    for group in by_spelling.values():
        with_ipa = [e for e in group if any(p["scheme"] == "ipa" for p in e["pronunciations"])]
        if not with_ipa or len(with_ipa) == len(group):
            continue
        sets = {tuple(p["representations"][0]["text"]["_0"]["value"] for p in e["pronunciations"] if p["scheme"] == "ipa")
                for e in with_ipa}
        if len(sets) != 1:
            continue
        donor = [p for p in with_ipa[0]["pronunciations"] if p["scheme"] == "ipa"]
        for entry in group:
            if entry not in with_ipa:
                entry["pronunciations"].extend(json.loads(json.dumps(donor)))
                added += 1
    return added


# --- Frequency ----------------------------------------------------------------------------------

def ud_counts(paths: Iterable[pathlib.Path]) -> dict[str, collections.Counter]:
    """{lowercase form: Counter{(lowercase lemma, UPOS): uses}} from CoNLL-U files (word lines only;
    multiword token ranges such as del = de + el are skipped)."""
    result: dict[str, collections.Counter] = collections.defaultdict(collections.Counter)
    for path in paths:
        with open(path, encoding="utf-8") as source:
            for line in source:
                if not line or line[0] == "#" or line == "\n":
                    continue
                columns = line.rstrip("\n").split("\t")
                if len(columns) < 4 or not columns[0].isdigit():
                    continue
                result[key(columns[1])][(key(columns[2]), columns[3])] += 1
    return result


def spelling_index(entries: list[dict[str, Any]]) -> dict[str, list[int]]:
    """{lowercase single-word spelling: indexes of the lowercase entries that have it}."""
    index: dict[str, list[int]] = collections.defaultdict(list)
    for i, entry in enumerate(entries):
        head = canonical(entry)
        if head != head.lower():
            continue
        for value in spellings(entry):
            if len(token_spans(value)) == 1 and value == value.lower() and i not in index[key(value)]:
                index[key(value)].append(i)
    return index


def spelling_shares(spelling: str, candidates: list[int], entries: list[dict[str, Any]],
                    ud: dict[str, collections.Counter], prefer_headword: bool = False) -> dict[int, float]:
    """How the uses of a spelling divide among the entries that have it (see the module notes).

    UD's uses of the spelling with a part of speech go to the entries of that part of speech whose
    lemma is UD's, else to all entries of that part of speech. With `prefer_headword` they go first
    to the entries spelled like the word, which a lookup shows first: UD lemmatizes ella as él, but
    Wiktionary gives ella an entry of its own, so its sentences belong there."""
    if len(candidates) == 1:
        return {candidates[0]: 1.0}
    weights: dict[int, float] = collections.defaultdict(float)
    for (lemma, upos), uses in (ud.get(spelling) or {}).items():
        tagged = [i for i in candidates if upos in KAIKKI_UPOS.get(part_of_speech(entries[i]) or "", ())]
        headwords = [i for i in tagged if key(canonical(entries[i])) == spelling] if prefer_headword else []
        matched = headwords or [i for i in tagged if key(canonical(entries[i])) == lemma] or tagged
        for i in matched:
            weights[i] += uses / len(matched)
    total = sum(weights.values())
    if total:
        return {i: w / total for i, w in weights.items()}
    return {i: 1.0 / len(candidates) for i in candidates}


def allocate_frequencies(entries: list[dict[str, Any]], wordfreq: dict[str, float],
                         ud: dict[str, collections.Counter], index: dict[str, list[int]],
                         scale: float = 1e6, prefer_headword: bool = True) -> tuple[list[float], dict[str, dict[int, float]]]:
    """Sets `frequency` (uses per `scale` words) on the most used entry of each lowercase spelling;
    returns every entry's own count and each shared spelling's shares."""
    counts = [0.0] * len(entries)
    shares: dict[str, dict[int, float]] = {}
    for spelling, candidates in index.items():
        split = spelling_shares(spelling, candidates, entries, ud, prefer_headword=prefer_headword)
        if len(candidates) > 1:
            shares[spelling] = split
        frequency = wordfreq.get(spelling)
        if frequency:
            for i, share in split.items():
                counts[i] += frequency * share
    by_head: dict[str, list[int]] = collections.defaultdict(list)
    for i, entry in enumerate(entries):
        head = canonical(entry)
        if head == head.lower():
            by_head[head].append(i)
    for group in by_head.values():
        total = sum(counts[i] for i in group)
        if total > 0:
            best = max(group, key=lambda i: (counts[i], -i))
            entries[best]["frequency"] = round(total * scale, 4)
    return counts, shares


def rank_ids(entries: list[dict[str, Any]], counts: list[float]) -> None:
    """Number entries spelled alike by use (01 most used) in their IDs, which order lookups."""
    groups: dict[str, list[int]] = collections.defaultdict(list)
    for i, entry in enumerate(entries):
        groups[canonical(entry).casefold()].append(i)
    for group in groups.values():
        for rank, i in enumerate(sorted(group, key=lambda i: (-counts[i], i)), start=1):
            prefix, _, digest = entries[i]["id"].rpartition(":")
            entries[i]["id"] = f"{prefix}:{rank:02d}-{digest}"


# --- Tatoeba --------------------------------------------------------------------------------------

class Sentence(NamedTuple):
    id: str
    text: str
    owner: str | None
    cc0: bool
    translations: list[str]


def tatoeba_sentences(details: pathlib.Path, cc0: pathlib.Path | None, links: pathlib.Path,
                      english: pathlib.Path, language: str) -> list[Sentence]:
    """Sentences in `language` with at least one English translation, from Tatoeba's exports."""
    linked: dict[str, list[str]] = collections.defaultdict(list)
    with bz2.open(links, "rt", encoding="utf-8") as source:
        for line in source:
            columns = line.split()
            if len(columns) == 2:
                linked[columns[0]].append(columns[1])
    wanted = {e for values in linked.values() for e in values}
    english_text: dict[str, str] = {}
    with bz2.open(english, "rt", encoding="utf-8") as source:
        for line in source:
            sentence_id, _, text, *_ = line.rstrip("\n").split("\t")
            if sentence_id in wanted and text.strip():
                english_text[sentence_id] = text.strip()
    open_ids: set[str] = set()
    if cc0 is not None:
        with bz2.open(cc0, "rt", encoding="utf-8") as source:
            open_ids = {line.split("\t", 1)[0] for line in source}
    result = []
    with bz2.open(details, "rt", encoding="utf-8") as source:
        for line in source:
            columns = line.rstrip("\n").split("\t")
            if len(columns) < 4 or columns[1] != language or columns[0] not in linked:
                continue
            sentence_id, _, text, owner = columns[:4]
            translations = unique_texts(english_text[e] for e in sorted(linked[sentence_id], key=int) if e in english_text)
            if text.strip() and translations:
                result.append(Sentence(sentence_id, text.strip(), owner if owner and owner != r"\N" else None,
                                       sentence_id in open_ids, translations[:MAX_TRANSLATIONS]))
    return result


def english_stem(word: str) -> str:
    for ending in ("ing", "ed", "es", "s"):
        if len(word) > len(ending) + 3 and word.endswith(ending):
            return word[: -len(ending)]
    return word


def content_words(text: str) -> set[str]:
    """Stems of the English words of `text` that are not function words."""
    return {english_stem(w) for w in re.findall(r"[a-z]+", text.lower())} - ENGLISH_FUNCTION_WORDS


def gloss_parts(sense: dict[str, Any]) -> list[tuple[re.Pattern, set[str]]]:
    """A regex and the content words of each English gloss part of a sense (glosses split at commas,
    semicolons and colons, without parentheses), leaving out parts made only of function words."""
    result = []
    for definition in sense["definitions"]:
        text = re.sub(r"\([^)]*\)", " ", definition["text"]["value"])
        for part in re.split(r"[;,:]", text):
            words = re.findall(r"[a-z']+", part.lower())
            if not words or all(w in ENGLISH_FUNCTION_WORDS for w in words):
                continue
            if (pattern := gloss_pattern(part.strip())) is not None:
                result.append((pattern, content_words(part)))
    return result


def gloss_patterns(sense: dict[str, Any]) -> list[re.Pattern]:
    return [pattern for pattern, _ in gloss_parts(sense)]


class SenseEvidence:
    """Which of several senses an English translation names. A sense is named by a gloss part whose
    content words no other of the senses' glosses use (parentheses included), so near-synonymous
    senses (cerrar: "to close, to shut" and "to close off") name neither. On Wiktionary's own
    translated examples of Spanish entries with several senses this names the example's sense 95.7%
    of the time when it names exactly one (2,218 of 2,317), against 89.6% for any gloss part."""

    def __init__(self) -> None:
        self.parts: dict[int, list[tuple[re.Pattern, set[str]]]] = {}
        self.words: dict[int, set[str]] = {}
        self.distinctive: dict[tuple[int, ...], list[list[re.Pattern]]] = {}

    def patterns(self, senses: list[dict[str, Any]]) -> list[list[re.Pattern]]:
        identity = tuple(id(s) for s in senses)
        if identity not in self.distinctive:
            for sense in senses:
                if id(sense) not in self.parts:
                    self.parts[id(sense)] = gloss_parts(sense)
                    self.words[id(sense)] = content_words(" ".join(d["text"]["value"] for d in sense["definitions"]))
            result = []
            for sense in senses:
                others = set().union(*(self.words[id(o)] for o in senses if o is not sense))
                result.append([pattern for pattern, words in self.parts[id(sense)] if not words & others])
            self.distinctive[identity] = result
        return self.distinctive[identity]

    def named(self, senses: list[dict[str, Any]], translations: list[str]) -> list[dict[str, Any]]:
        texts = [t.lower() for t in translations]
        return [sense for sense, patterns in zip(senses, self.patterns(senses))
                if any(p.search(t) for p in patterns for t in texts)]


def measure_gloss_evidence(entries: list[dict[str, Any]]) -> dict[str, int]:
    """Gloss evidence measured on Wiktionary's own translated examples of entries with several
    senses, whose sense is known: how often it names exactly one sense, and how often that one is right."""
    evidence, result = SenseEvidence(), collections.Counter()
    for entry in entries:
        senses = defined_senses(entry)
        if len(senses) < 2 or part_of_speech(entry) in CLOSED_CLASSES:
            continue
        for sense in senses:
            for example in sense["examples"]:
                translations = [t["value"] for t in example.get("translations", [])]
                if not translations:
                    continue
                result["examples"] += 1
                named = evidence.named(senses, translations)
                if len(named) == 1:
                    result["one sense named"] += 1
                    result["right sense"] += named[0] is sense
    return dict(result)


def corpus_sense(entry: dict[str, Any]) -> dict[str, Any]:
    for sense in entry["senses"]:
        if "corpus-example" in sense.get("labels", []):
            return sense
    sense = {"id": kaikki.stable_id("sense", {"entry": entry["id"], "kind": "corpus-examples"}),
             "definitions": [], "examples": [], "labels": ["corpus-example"], "provenance": entry["provenance"]}
    entry["senses"].append(sense)
    return sense


def tatoeba_example(sentence: Sentence, start: int, end: int, language: str) -> dict[str, Any]:
    provenance = {"sourceID": "tatoeba", "sourceName": "Tatoeba", "recordID": sentence.id,
                  "license": "CC0 1.0" if sentence.cc0 else "CC BY 2.0 FR (Tatoeba default)",
                  "sourceURL": TATOEBA_SENTENCE_URL + sentence.id}
    if sentence.owner:
        provenance["attribution"] = sentence.owner
    return {"id": kaikki.stable_id("example", {"sourceID": "tatoeba", "recordID": sentence.id, "start": start}),
            "text": kaikki.localized(sentence.text, language),
            "target": {"exactText": sentence.text[start:end], "scalarRange": {"location": start, "length": end - start}},
            "translations": [kaikki.localized(t, "en") for t in sentence.translations],
            "provenance": provenance}


def sentence_order(sentence: Sentence) -> tuple:
    """Sentences of 4 to 12 words first, then shorter ones first, then older ones (Tatoeba ID)."""
    n = len(token_spans(sentence.text))
    return (0 if 4 <= n <= 12 else 1, len(sentence.text), int(sentence.id) if sentence.id.isdigit() else 0)


def link_tatoeba(entries: list[dict[str, Any]], sentences: list[Sentence], index: dict[str, list[int]],
                 shares: dict[str, dict[int, float]], language: str) -> collections.Counter:
    """Adds Tatoeba examples to entries (see the module notes); returns counts of each decision."""
    stats: collections.Counter = collections.Counter()
    evidence = SenseEvidence()
    capitalized: dict[str, list[int]] = collections.defaultdict(list)
    phrases: dict[str, list[tuple[str, int]]] = collections.defaultdict(list)
    for i, entry in enumerate(entries):
        head = canonical(entry)
        words = token_spans(head)
        if len(words) == 1 and head != head.lower() and head[0].isupper() and not head.isupper():
            capitalized[head].append(i)
        elif 2 <= len(words) <= MAX_PHRASE_TOKENS and head == head.lower():
            phrases[key(words[0][2])].append((key(head), i))
    used: dict[int, collections.Counter] = collections.defaultdict(collections.Counter)  # entry -> sense -> examples
    shown: dict[int, set[str]] = collections.defaultdict(set)  # entry -> sentence IDs
    meanings: dict[int, list[dict[str, Any]]] = {}

    def own(i: int) -> list[dict[str, Any]]:
        if i not in meanings:
            meanings[i] = defined_senses(entries[i])
        return meanings[i]

    for sentence in sorted(sentences, key=sentence_order):
        text = sentence.text
        tokens = token_spans(text)
        if len(text) > MAX_SENTENCE_CODEPOINTS or not MIN_SENTENCE_TOKENS <= len(tokens) <= MAX_SENTENCE_TOKENS:
            continue
        stats["sentences"] += 1
        keys = [key(t[2]) for t in tokens]
        counts = collections.Counter(keys)
        matches: list[tuple[int, int, list[int], str | None]] = []  # start, end, candidates, spelling
        for position, (start, length, token) in enumerate(tokens):
            k = keys[position]
            if counts[k] == 1:
                titled = token[0].isupper() and token[1:] == token[1:].lower()
                if (token == token.lower() or (position == 0 and titled)) and k in index:
                    matches.append((start, start + length, index[k], k))
                elif titled and token in capitalized:
                    matches.append((start, start + length, capitalized[token], None))
            for phrase, i in phrases.get(k, ()):
                n = len(token_spans(phrase))
                if position + n <= len(tokens):
                    end = tokens[position + n - 1][0] + tokens[position + n - 1][1]
                    if key(text[start:end]) == phrase and key(text).count(phrase) == 1:
                        matches.append((start, end, [i], None))
        for start, end, candidates, spelling in matches:
            i, sense, reason = choose_sense(entries, candidates, sentence.translations, evidence,
                                            shares.get(spelling) if spelling else None, own)
            stats[reason] += 1
            if i is None:
                continue
            quota = "corpus" if sense is CORPUS else sense["id"]
            if sentence.id in shown[i] or used[i][quota] >= MAX_TATOEBA_PER_SENSE:
                stats["over the limit or already shown"] += 1
                continue
            if sense is CORPUS:
                sense = corpus_sense(entries[i])
            shown[i].add(sentence.id)
            used[i][quota] += 1
            sense["examples"].append(tatoeba_example(sentence, start, end, language))
            stats["linked"] += 1
    return stats


CORPUS = {"id": "corpus-example"}  # a choice that names the entry's corpus-example sense


def choose_sense(entries, candidates, translations, evidence, split, own=None):
    """(entry index, sense or CORPUS, reason) for a sentence linked through a spelling that the
    `candidates` entries have, or (None, None, reason). `split` is the spelling's UD shares; `own`
    gives an entry's meanings by index (defined_senses, cached by link_tatoeba)."""
    own = own or (lambda i: defined_senses(entries[i]))
    if len(candidates) == 1:
        senses = own(candidates[0])
        if not senses:
            return None, None, "no meaning"
        if len(senses) == 1:
            return candidates[0], senses[0], "one sense"
    pairs = [(i, s) for i in candidates if part_of_speech(entries[i]) not in CLOSED_CLASSES for s in own(i)]
    named = evidence.named([s for _, s in pairs], translations) if pairs else []
    if len(named) == 1:
        i = next(i for i, s in pairs if s is named[0])
        if len(candidates) == 1 or (split or {}).get(i, 0.0) >= MIN_EVIDENCE_SHARE:
            return i, named[0], "gloss evidence"
        named = []  # UD says the spelling is almost never this entry (ser the noun, "worth")
    if len(candidates) == 1:
        return candidates[0], CORPUS, "corpus-example sense"
    dominant = [i for i, share in (split or {}).items() if share >= DOMINANT_SHARE]
    if not dominant or not own(dominant[0]):
        return None, None, "shared spelling without evidence"
    if len(own(dominant[0])) == 1:
        return dominant[0], own(dominant[0])[0], "dominant entry, one sense"
    return dominant[0], CORPUS, "dominant entry, corpus-example sense"


# --- Parallel corpora ----------------------------------------------------------------------------

MAX_PARALLEL_PER_ENTRY = 3
# A parallel-corpus sentence only goes to an entry with fewer examples than this.
PARALLEL_BELOW = 3
MAX_TRANSLATION_CODEPOINTS = 300


def parallel_pairs(path: pathlib.Path, target_member: str, english_member: str) -> list[Sentence]:
    """Line-aligned sentence pairs from a .tgz holding the two members (Europarl's Moses files), as
    Sentences numbered by line, keeping pairs short enough for examples."""
    import tarfile
    kept: dict[int, str] = {}
    pairs: dict[int, str] = {}
    with tarfile.open(path, "r:gz") as archive:
        for member in archive:
            if member.name not in (target_member, english_member) or not member.isfile():
                continue
            source = archive.extractfile(member)
            target = member.name == target_member
            for number, raw in enumerate(source, start=1):
                text = raw.decode("utf-8", "replace").strip()
                if target and 20 <= len(text) <= MAX_SENTENCE_CODEPOINTS:
                    kept[number] = text
                elif not target and 10 <= len(text) <= MAX_TRANSLATION_CODEPOINTS:
                    pairs[number] = text
    return [Sentence(str(number), text, None, False, [pairs[number]]) for number, text in kept.items() if number in pairs]


def link_parallel(entries: list[dict[str, Any]], pairs: list[Sentence], index: dict[str, list[int]],
                  shares: dict[str, dict[int, float]], language: str, source: dict[str, Any]) -> collections.Counter:
    """Adds sentences of a parallel corpus to entries with fewer than PARALLEL_BELOW examples, at
    most MAX_PARALLEL_PER_ENTRY each, choosing the sense as for Tatoeba (`choose_sense`). The
    spelling must occur once, as a lowercase word (or the capitalized first word)."""
    stats: collections.Counter = collections.Counter()
    def count(entry):
        return sum(len(s["examples"]) for s in entry["senses"])
    needy = {i for i, entry in enumerate(entries) if count(entry) < PARALLEL_BELOW}
    wanted = {k for k, candidates in index.items() if needy.intersection(candidates)}
    added: collections.Counter = collections.Counter()
    evidence = SenseEvidence()
    meanings: dict[int, list[dict[str, Any]]] = {}

    def own(i: int) -> list[dict[str, Any]]:
        if i not in meanings:
            meanings[i] = defined_senses(entries[i])
        return meanings[i]

    word = re.compile(r"\w+")
    for sentence in sorted(pairs, key=sentence_order):
        if not wanted.intersection(word.findall(sentence.text.casefold())):
            continue
        tokens = token_spans(sentence.text)
        if not MIN_SENTENCE_TOKENS + 1 <= len(tokens) <= MAX_SENTENCE_TOKENS:
            continue
        stats["sentences"] += 1
        keys = [key(t[2]) for t in tokens]
        counts = collections.Counter(keys)
        for position, (start, length, token) in enumerate(tokens):
            k = keys[position]
            if k not in wanted or counts[k] != 1 or not needy.intersection(index[k]):
                continue
            if not (token == token.lower() or (position == 0 and token[1:] == token[1:].lower())):
                continue
            i, sense, reason = choose_sense(entries, index[k], sentence.translations, evidence, shares.get(k), own)
            stats[reason] += 1
            if i is None:
                continue
            if i not in needy:
                stats["entry has enough examples"] += 1
                continue
            example = tatoeba_example(sentence, start, start + length, language)
            example["id"] = kaikki.stable_id("example", {"sourceID": source["sourceID"], "recordID": sentence.id, "start": start})
            example["provenance"] = {name: source[name] for name in ("sourceID", "sourceName", "attribution", "license", "sourceURL")}
            example["provenance"]["recordID"] = f"{source['members']['target']}:{sentence.id}"
            (corpus_sense(entries[i]) if sense is CORPUS else sense)["examples"].append(example)
            added[i] += 1
            stats["linked"] += 1
            if added[i] >= MAX_PARALLEL_PER_ENTRY or count(entries[i]) >= PARALLEL_BELOW:
                needy.discard(i)
    return stats


# --- Pipeline -----------------------------------------------------------------------------------

def build_entries(kaikki_path: pathlib.Path, *, language: str, tatoeba_language: str | None = None,
                  tatoeba_details: pathlib.Path | None = None, tatoeba_cc0: pathlib.Path | None = None,
                  tatoeba_links: pathlib.Path | None = None, tatoeba_english: pathlib.Path | None = None,
                  wordfreq: pathlib.Path | None = None, ud: Iterable[pathlib.Path] = (),
                  parallel: Iterable[dict[str, Any]] = (),
                  inflectional_tags: Iterable[str] = (), merge_into_derivational: bool = False,
                  keep_untranslated: bool = False, stats: collections.Counter | None = None) -> list[dict[str, Any]]:
    """The pack's entries. `parallel` lists sentence-aligned corpora (`link_parallel`): each a dict
    with `path` (a .tgz), `members` (`target` and `english` member names), `sourceID`,
    `sourceName`, `attribution`, `license` and `sourceURL`. `inflectional_tags` are form-of tags that normalize_kaikki counts as
    derivational but that the language inflects (Spanish "participle"); with `merge_into_derivational`
    the forms of a derivational entry merge into it (see normalize_kaikki.plan_form_of_merges)."""
    stats = stats if stats is not None else collections.Counter()
    entries = []
    for record in kaikki.normalized_records_from_path(
            kaikki_path, derivational_tags=kaikki.DERIVATIONAL_LINK_TAGS - frozenset(inflectional_tags),
            merge_into_derivational=merge_into_derivational, language=language, definition_language="en", source_id="kaikki-wiktionary",
            source_name="English Wiktionary via Kaikki.org",
            attribution="Wiktionary contributors; extracted by Kaikki.org (wiktextract)",
            license_name="CC BY-SA 4.0 and GFDL", wiktionary_base_url="https://en.wiktionary.org/wiki",
            example_translation_language="en", example_references=True, labelled_pronunciations=True):
        compact_forms(record)
        entry = clean_entry(record, keep_untranslated=keep_untranslated)
        if entry is None:
            stats["entries without a gloss"] += 1
            continue
        entries.append(entry)
    stats["entries"] = len(entries)
    stats["wiktionary examples"] = sum(len(s["examples"]) for e in entries for s in e["senses"])
    stats["entries given IPA of their spelling"] = share_ipa(entries)
    for name, value in measure_gloss_evidence(entries).items():
        stats["gloss evidence on Wiktionary examples: " + name] = value
    index = spelling_index(entries)
    table = wordfreq_table(wordfreq) if wordfreq else {}
    observed = ud_counts(ud)
    counts, shares = allocate_frequencies(entries, table, observed, index)
    stats["entries with frequency"] = sum(1 for e in entries if e.get("frequency") is not None)
    rank_ids(entries, counts)
    lookup_shares = shares
    if tatoeba_details and tatoeba_links and tatoeba_english and tatoeba_language:
        sentences = tatoeba_sentences(tatoeba_details, tatoeba_cc0, tatoeba_links, tatoeba_english, tatoeba_language)
        stats["tatoeba sentences with English"] = len(sentences)
        for name, value in link_tatoeba(entries, sentences, index, lookup_shares, language).items():
            stats["tatoeba: " + name] = value
    for source in parallel:
        pairs = parallel_pairs(source["path"], source["members"]["target"], source["members"]["english"])
        stats[f"{source['sourceID']} pairs"] = len(pairs)
        for name, value in link_parallel(entries, pairs, index, lookup_shares, language, source).items():
            stats[f"{source['sourceID']}: {name}"] = value
    return entries


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Normalize a ‹Target›–English dictionary; no network access.")
    parser.add_argument("--kaikki", required=True, type=pathlib.Path)
    parser.add_argument("--language", required=True, help="Kaikki lang_code and pack language (es)")
    parser.add_argument("--tatoeba-language", help="Tatoeba ISO 639-3 code (spa)")
    parser.add_argument("--tatoeba-details", type=pathlib.Path)
    parser.add_argument("--tatoeba-cc0", type=pathlib.Path)
    parser.add_argument("--tatoeba-links", type=pathlib.Path, help="Tatoeba XXX-eng_links.tsv.bz2")
    parser.add_argument("--tatoeba-english", type=pathlib.Path, help="Tatoeba eng_sentences_detailed.tsv.bz2")
    parser.add_argument("--wordfreq", type=pathlib.Path, help="wordfreq large_XX.msgpack.gz")
    parser.add_argument("--ud", type=pathlib.Path, action="append", default=[], help="UD CoNLL-U file (repeatable)")
    parser.add_argument("--keep-untranslated", action="store_true")
    parser.add_argument("--inflectional-tag", action="append", default=[],
                        help="A form-of tag the language inflects, not derives (repeatable; Spanish: participle)")
    parser.add_argument("--merge-into-derivational", action="store_true")
    parser.add_argument("--output", required=True, type=pathlib.Path)
    parser.add_argument("--stats", type=pathlib.Path)
    args = parser.parse_args(argv)
    if args.output.exists():
        parser.error(f"output already exists: {args.output}")
    stats: collections.Counter = collections.Counter()
    entries = build_entries(args.kaikki, language=args.language, tatoeba_language=args.tatoeba_language,
                            tatoeba_details=args.tatoeba_details, tatoeba_cc0=args.tatoeba_cc0,
                            tatoeba_links=args.tatoeba_links, tatoeba_english=args.tatoeba_english,
                            wordfreq=args.wordfreq, ud=args.ud, inflectional_tags=args.inflectional_tag,
                            merge_into_derivational=args.merge_into_derivational,
                            keep_untranslated=args.keep_untranslated, stats=stats)
    with args.output.open("x", encoding="utf-8", newline="\n") as output:
        for entry in entries:
            output.write(json.dumps(entry, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n")
    report = json.dumps(dict(stats), ensure_ascii=False, indent=1)
    if args.stats:
        args.stats.write_text(report + "\n", encoding="utf-8")
    print(report, file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
