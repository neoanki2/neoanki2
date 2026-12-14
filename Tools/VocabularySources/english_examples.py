"""Sense-linked English examples for the NeoAnki English Dictionary.

Reads local, already-downloaded files only; performs no network access.

- SemCor 3.0 (``semcor.zip`` from NLTK data): Brown Corpus sentences whose words Princeton tagged by
  hand with a WordNet sense, mapped to WordNet 3.0 sense keys by Rada Mihalcea. A tagged word gives
  its sentence to the Open English WordNet sense with that key (OEWN sense IDs are escaped WordNet
  sense keys: ``poet%1:18:00::`` is ``oewn-poet__1.18.00..``).
- The Princeton WordNet Gloss Corpus (``WordNet-3.0-glosstag.tar.bz2``): WordNet 3.0 definitions whose
  words were tagged by hand with their sense. Its usage examples carry only automatic tags of the
  synset's own words, which OEWN already shows, so only hand-tagged words in definitions are used: the
  definition of *atoll* ("an island consisting of a circular coral reef surrounding a lagoon") is a use
  of *lagoon* in its sense. Such a definition is the last resort, for a sense with no other example.
- Plain sentences (Tatoeba, Wikipedia sentences from the Leipzig Corpora Collection) carry no sense, so
  ``add_matched_examples`` gives one only to an entry with a single sense whose spelling no other sense
  in the pack shares (``SpellingIndex``): a sentence with *lagoon* shows under *lagoon* only because the
  pack has no other *lagoon*, no form of another word spelled so, and no phrase such as *Blue Lagoon*
  containing it in that sentence.

Every example keeps its exact surface form as its cloze target, with its Unicode scalar range.
"""

from __future__ import annotations

import bz2
import io
import re
import tarfile
import xml.etree.ElementTree as ET
import zipfile

SEMCOR = {"sourceID": "semcor", "sourceName": "SemCor 3.0",
          "attribution": "Princeton University semantic concordance of the Brown Corpus; WordNet 3.0 mapping by Rada Mihalcea",
          "license": "WordNet license"}
GLOSS_CORPUS = {"sourceID": "wordnet-gloss-corpus", "sourceName": "Princeton WordNet Gloss Corpus",
                "license": "WordNet license"}
MAX_SEMCOR_EXAMPLES_PER_SENSE = 3
MAX_GLOSS_EXAMPLES_PER_SENSE = 2
# A sense that already shows this many examples gains no more from SemCor.
MAX_EXAMPLES_PER_SENSE = 6
# SemCor sentences of a readable length: 5 to 40 words, at most 300 characters.
MIN_WORDS, MAX_WORDS, MAX_CHARACTERS = 5, 40, 300
# Corpus sentences matched by spelling: at most this many, and phrases of up to this many words.
MAX_PHRASE_WORDS = 5
WORD = re.compile(r"[^\W_](?:[\w'’.-]*[^\W_])?")


# --- OEWN sense keys -----------------------------------------------------------------------------

_ESCAPES = {"--": "-", "-apos-": "'", "-sol-": "/", "-plus-": "+", "-excl-": "!", "-comma-": ",",
            "-lpar-": "(", "-rpar-": ")", "-colon-": ":", "-period-": ".", "-num-": "#", "-amp-": "&",
            "-ast-": "*", "-quot-": '"', "-lsqb-": "[", "-rsqb-": "]", "-sp-": "_"}
_ESCAPE = re.compile("|".join(map(re.escape, sorted(_ESCAPES, key=len, reverse=True))))


def _unescape(text):
    return _ESCAPE.sub(lambda match: _ESCAPES[match[0]], text)


def sense_key(oewn_sense_id):
    """The WordNet sense key an OEWN sense ID escapes, or None: ``oewn-poet__1.18.00..`` ->
    ``poet%1:18:00::``; ``oewn-new__5.00.00.unaccustomed-sp-to.00`` -> ``new%5:00:00:unaccustomed_to:00``."""
    if not oewn_sense_id.startswith("oewn-") or "__" not in oewn_sense_id:
        return None
    lemma, _, rest = oewn_sense_id[len("oewn-"):].rpartition("__")
    fields = rest.split(".")
    if len(fields) != 5:
        return None
    fields[3] = _unescape(fields[3])
    return f"{_unescape(lemma).lower()}%{':'.join(fields)}"


def oewn_senses(entries):
    """{WordNet sense key: (entry, sense)} for the OEWN senses of ``entries``."""
    result = {}
    for entry in entries:
        for sense in entry["senses"]:
            key = sense_key(sense.get("id") or "")
            if key:
                result.setdefault(key, (entry, sense))
    return result


# --- Detokenized corpus text ---------------------------------------------------------------------

_OPENING = {"``": "“", "`": "‘", "(": "(", "[": "[", "{": "{", "$": "$"}
_CLOSING = {"''": "”", "'": "’"}
_ATTACH_LEFT = set(".,;:!?)]}%") | {"...", "n't", "'s", "'re", "'ve", "'ll", "'d", "'m", "''", "'"}


def detokenize(tokens):
    """Tokens joined as written: (text, [(start, end)] per token). Opening quotes and brackets attach
    to the next token, closing ones, punctuation and clitics (*'s*, *n't*) to the previous one."""
    text, spans, attach_next = "", [], True
    for token in tokens:
        surface = (_OPENING.get(token) or _CLOSING.get(token) or ("—" if token == "--" else token)).replace("_", " ")
        if text and not attach_next and token.lower() not in _ATTACH_LEFT:
            text += " "
        start = len(text)
        text += surface
        spans.append((start, len(text)))
        attach_next = token in _OPENING
    return text, spans


def readable(text):
    """A sentence a learner can read on its own: starts with a capital or a quote, ends a sentence,
    has 5 to 40 words, at most 300 characters, and balanced brackets and quotes."""
    words = len(WORD.findall(text))
    if not MIN_WORDS <= words <= MAX_WORDS or len(text) > MAX_CHARACTERS or any(mark in text for mark in "*|=<>{}"):
        return False
    if not re.match(r"[“‘(\"']?[A-Z0-9]", text) or not re.search(r"[.!?][”’)\"']?$", text):
        return False
    return text.count("(") == text.count(")") and text.count("“") == text.count("”") and text.count('"') % 2 == 0


# --- SemCor ---------------------------------------------------------------------------------------

def semcor_sentences(path):
    """(record ID, [(token, attributes or None)]) for each sentence of SemCor's tag files."""
    with zipfile.ZipFile(path) as archive:
        for name in sorted(archive.namelist()):
            if "/tagfiles/" not in name or not name.endswith(".xml"):
                continue
            root = ET.fromstring(archive.read(name))
            document = root.find("context").attrib.get("filename", name.rsplit("/", 1)[-1][:-4])
            corpus = name.split("/")[-3]
            for sentence in root.iter("s"):
                tokens = []
                for node in sentence:
                    if node.text is None:
                        continue
                    tokens.append((node.text.strip(), dict(node.attrib) if node.tag == "wf" else None))
                if tokens:
                    yield f"{corpus}/{document}#{sentence.attrib.get('snum')}", tokens


def semcor_examples(sentences):
    """(sense key, text, start, end, record ID) for each word SemCor tags with exactly one WordNet
    3.0 sense in a readable sentence. Proper names tagged with a category (Fulton County Grand Jury
    as *group*) are skipped: their surface is not the tagged word."""
    for record_id, tokens in sentences:
        text, spans = detokenize([token for token, _ in tokens])
        if not readable(text):
            continue
        for (token, attributes), (start, end) in zip(tokens, spans):
            if not attributes or attributes.get("cmd") != "done" or "pn" in attributes or "rdf" in attributes:
                continue
            lemma, lexsn, wnsn = attributes.get("lemma"), attributes.get("lexsn"), attributes.get("wnsn", "")
            if not lemma or not lexsn or ";" in lexsn or ";" in wnsn or wnsn in ("", "0"):
                continue
            yield f"{lemma.lower()}%{lexsn}", text, start, end, record_id


SENSE_KEY_POS = {"1": "noun", "2": "verb", "3": "adjective", "4": "adverb", "5": "adjective"}


def semcor_tag_counts(sentences):
    """{(lowercase lemma, part of speech): words SemCor tags with a sense of it}, counting tags whose
    WordNet 1.6 sense WordNet 3.0 dropped (``wnsn=0``): SemCor tags two uses of *wherefore* as an
    adverb, a part of speech OEWN no longer lists for it."""
    counts = {}
    for _, tokens in sentences:
        for _, attributes in tokens:
            if not attributes or attributes.get("cmd") != "done" or "pn" in attributes:
                continue
            lemma, lexsn = attributes.get("lemma"), attributes.get("lexsn") or ""
            pos = SENSE_KEY_POS.get(lexsn[:1])
            if lemma and pos and ";" not in lexsn:
                key = (lemma.replace("_", " ").lower(), pos)
                counts[key] = counts.get(key, 0) + 1
    return counts


# --- Princeton WordNet Gloss Corpus ---------------------------------------------------------------

def gloss_definitions(path):
    """(synset ID, first term, [(surface, separator, [sense keys] or None)]) for each WordNet 3.0
    definition in the Gloss Corpus's merged files; a word's keys are given only when tagged by hand."""
    with tarfile.open(path, "r:bz2") as archive:
        for member in archive:
            if not re.search(r"/merged/(noun|verb|adj|adv)\.xml$", member.name):
                continue
            source = archive.extractfile(member)
            for _, element in ET.iterparse(source):
                if element.tag != "synset":
                    continue
                definition = element.find("gloss[@desc='wsd']/def")
                term = element.findtext("terms/term") or ""
                if definition is not None:
                    tokens = []
                    for node in definition.iter():
                        if node.tag not in ("wf", "cf"):
                            continue
                        surface = "".join(node.itertext()).strip()
                        keys = None
                        if node.tag == "wf" and node.attrib.get("tag") == "man":
                            keys = [identifier.attrib["sk"] for identifier in node.findall("id") if identifier.attrib.get("sk")]
                        tokens.append((surface, node.attrib.get("sep", " "), keys))
                    yield element.attrib["id"], term, tokens
                element.clear()


def gloss_examples(definitions):
    """(sense key, text, start, end, synset ID, defined term) for each hand-tagged word with one
    sense key in a WordNet 3.0 definition of at least five words."""
    for synset_id, term, tokens in definitions:
        text, spans = "", []
        for surface, separator, _ in tokens:
            start = len(text)
            text += surface
            spans.append((start, len(text)))
            text += separator
        text = text.rstrip()
        if text.endswith(";"):
            text = text[:-1].rstrip()
        if len(WORD.findall(text)) < MIN_WORDS or len(text) > MAX_CHARACTERS:
            continue
        for (_, _, keys), (start, end) in zip(tokens, spans):
            if keys and len(keys) == 1 and end <= len(text):
                yield keys[0], text, start, end, synset_id, term


# --- Attaching sense-tagged examples ----------------------------------------------------------------

def _example(text, start, end, provenance):
    return {"text": {"value": text, "language": "en"},
            "target": {"exactText": text[start:end], "scalarRange": {"location": start, "length": end - start}},
            "provenance": provenance}


def tagged_surface_fits(surface, key, entry):
    """Whether a tagged word is written as the sense's lemma could be: as many words (a Gloss Corpus
    tag of *have young* on "have" alone is not a use of the phrase), and in capitals only when the
    entry is (SemCor tags "ABO", the blood groups, with the sense of *Abo*)."""
    lemma = key.split("%", 1)[0]
    if len(surface.split()) != len(lemma.split("_")):
        return False
    headword = entry["canonicalForm"]["text"]["value"]
    return not (len(surface) > 1 and surface.isupper() and not headword.isupper())


def add_tagged_examples(senses, examples, provenance, maximum, only_empty=False):
    """Adds ``examples`` (sense key, text, start, end, record ID[, attribution]) to the OEWN sense
    with that key, at most ``maximum`` per sense and never past ``MAX_EXAMPLES_PER_SENSE``; with
    ``only_empty``, only to senses without an example. The target is the tagged word as the corpus
    writes it (*poets*, *took off*). Sentences of 8 to 25 words come first, then shorter ones.
    Returns (senses that gained their first example, examples added)."""
    candidates = {}
    for key, text, start, end, record_id, *rest in examples:
        if key not in senses:
            continue
        entry, sense = senses[key]
        if only_empty and sense["examples"] or not tagged_surface_fits(text[start:end], key, entry):
            continue
        words = len(WORD.findall(text))
        candidates.setdefault(id(sense), (sense, []))[1].append(((not 8 <= words <= 25, len(text)), text, start, end, record_id, rest))
    gained = added = 0
    for sense, found in candidates.values():
        known = {example["text"]["value"] for example in sense["examples"]}
        room = min(maximum, MAX_EXAMPLES_PER_SENSE - len(sense["examples"]))
        had = bool(sense["examples"])
        new = []
        for _, text, start, end, record_id, rest in sorted(found, key=lambda item: item[0]):
            if len(new) >= room:
                break
            if text in known:
                continue
            known.add(text)
            source = {**provenance, "recordID": record_id}
            if rest:
                source["attribution"] = rest[0]
            new.append(_example(text, start, end, source))
        if new:
            sense["examples"] += new
            added += len(new)
            gained += not had
    return gained, added


def gloss_attribution(term, synset_id):
    """Where a Gloss Corpus example comes from: the WordNet 3.0 definition of a term."""
    return f"WordNet 3.0 definition of “{term}” (synset {synset_id})"


# --- Spelling-matched examples ---------------------------------------------------------------------

def _spellings(entry):
    yield entry["canonicalForm"]["text"]["value"]
    for form in entry["forms"]:
        yield form["text"]["value"]


class SpellingIndex:
    """How many senses each spelling (ignoring case) names across a pack's entries, counting the
    canonical form and every inflected and variant form, and which spellings are phrases."""

    def __init__(self, entries):
        self.senses = {}
        self.phrases = set()
        for entry in entries:
            for spelling in set(map(str.lower, _spellings(entry))):
                self.senses[spelling] = self.senses.get(spelling, 0) + max(1, len(entry["senses"]))
                if " " in spelling:
                    self.phrases.add(spelling)

    def unambiguous(self, spelling):
        return self.senses.get(spelling.lower(), 0) == 1


def _case_fits(surface, spelling):
    """A spelling matches only as written: *lagoon* in lowercase, *Lagoon* inside a sentence is a
    name, and a capitalized first word could be one too, so it is not matched either."""
    return surface == spelling


def part_of_speech(entry):
    return next((trait["value"] for trait in entry["canonicalForm"]["grammaticalFeatures"]
                 if trait["name"] == "partOfSpeech"), None)


def matchable(entry, spelling):
    """Whether plain text can show an entry's spelling only in its one sense:
    - a lowercase single word, or a phrase that names something (a capitalized word in it:
      *Republican Party*, *King of France*). A lowercase phrase is often its words' plain sense in
      a sentence: "Some fish fly." is not the *fish fly*, "Does this insect bite?" not an *insect
      bite*, "Here, ladies wear dresses." not *ladies wear*, and *run across* in "run across the
      street" not the phrasal verb (meet by chance), so verb phrases are never matched;
    - not a capitalized word or an abbreviation: names are shared far beyond a dictionary (Wikipedia's
      *Arava* is an aircraft, the pack's the drug; its *PIDs* are displays, the pack's an illness);
    - no digits: *April 14* in "released on April 14" is a date, not the holiday."""
    headword = entry["canonicalForm"]["text"]["value"]
    if any(character.isdigit() for character in headword):
        return False
    if " " in spelling:
        return part_of_speech(entry) != "verb" and any(word[:1].isupper() for word in spelling.split())
    return headword == headword.lower() and spelling == spelling.lower()


def matching_candidates(entries, index):
    """{lowercase spelling: [(entry, spelling)]} for entries with one sense and no example whose
    spelling no other sense in the pack shares."""
    wanted = {}
    for entry in entries:
        if len(entry["senses"]) != 1 or entry["senses"][0]["examples"]:
            continue
        for spelling in dict.fromkeys(_spellings(entry)):
            if (index.unambiguous(spelling) and WORD.search(spelling) and len(spelling.split()) <= MAX_PHRASE_WORDS
                    and matchable(entry, spelling)):
                wanted.setdefault(spelling.lower(), []).append((entry, spelling))
    return wanted


def _inside_phrase(lowered, position, length, index):
    """Whether the words at ``position`` belong to a longer phrase the pack lists in this sentence."""
    for size in range(length + 1, MAX_PHRASE_WORDS + 1):
        for first in range(max(0, position + length - size), min(position, len(lowered) - size) + 1):
            if " ".join(lowered[first:first + size]) in index.phrases:
                return True
    return False


def sentence_matches(text, wanted, index, first_words=None):
    """{lowercase spelling: [(start, end, inside a longer phrase)]} for the spellings of ``wanted``
    in ``text``, as whole words; a phrase's words must be separated by single spaces.
    ``first_words`` (the first words of ``wanted``'s phrases) only speeds the search up."""
    tokens = [(match.start(), match.end()) for match in WORD.finditer(text)]
    lowered = [text[start:end].lower() for start, end in tokens]
    found = {}
    for position in range(len(tokens)):
        longest = MAX_PHRASE_WORDS if first_words is None or lowered[position] in first_words else 1
        for length in range(1, min(longest, len(tokens) - position) + 1):
            start, end = tokens[position][0], tokens[position + length - 1][1]
            key = " ".join(lowered[position:position + length])
            if length > 1 and text[start:end].lower() != key:
                continue
            if key in wanted:
                found.setdefault(key, []).append((start, end, _inside_phrase(lowered, position, length, index)))
    return found


def add_matched_examples(entries, sentences, provenance_of, maximum=3, index=None):
    """Gives each entry of ``matching_candidates`` up to ``maximum`` ``sentences`` ((text, record) in
    corpus order) in which its spellings occur exactly once, written as the entry writes them and
    outside a longer phrase the pack lists. Sentences of 6 to 25 words come first, then shorter ones.
    ``provenance_of(record)`` is an example's provenance. Returns the number of entries that gained one."""
    index = index or SpellingIndex(entries)
    wanted = matching_candidates(entries, index)
    first_words = {key.split(" ", 1)[0] for key in wanted if " " in key}
    found = {}
    for text, record in sentences:
        if len(text) > MAX_CHARACTERS * 2:
            continue
        matches = sentence_matches(text, wanted, index, first_words)
        if not matches:
            continue
        places = {}
        for key, occurrences in matches.items():
            for entry, spelling in wanted[key]:
                places.setdefault(id(entry), (entry, spelling, []))[2].extend(occurrences)
        for entry, spelling, occurrences in places.values():
            if len(occurrences) != 1:
                continue
            start, end, inside = occurrences[0]
            if inside or not _case_fits(text[start:end], spelling) and not any(
                    _case_fits(text[start:end], other) for other in _spellings(entry)):
                continue
            bucket = found.setdefault(id(entry), (entry, []))[1]
            if len(bucket) < maximum * 4 and all(text != other for other, _, _, _ in bucket):
                bucket.append((text, start, end, record))
    gained = 0
    for entry, bucket in found.values():
        sense = entry["senses"][0]
        if sense["examples"]:
            continue
        ranked = sorted(bucket, key=lambda item: (not 6 <= len(WORD.findall(item[0])) <= 25, len(item[0])))
        sense["examples"] = [_example(text, start, end, provenance_of(record)) for text, start, end, record in ranked[:maximum]]
        gained += 1
    return gained


def leipzig_sentences(path, member_suffix="-sentences.txt"):
    """(text, sentence number) from a Leipzig Corpora Collection archive's ``*-sentences.txt``."""
    with tarfile.open(path, "r:*") as archive:
        for member in archive:
            if member.name.endswith(member_suffix):
                with io.TextIOWrapper(archive.extractfile(member), encoding="utf-8") as source:
                    for line in source:
                        number, _, text = line.rstrip("\n").partition("\t")
                        if text:
                            yield text, number
                return
    raise ValueError(f"no {member_suffix} in {path}")


def bz2_lines(path):
    with bz2.open(path, "rt", encoding="utf-8") as source:
        yield from source
