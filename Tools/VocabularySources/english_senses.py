"""Which Wiktionary sense repeats an Open English WordNet sense in other words.

Reads a local, already-downloaded OEWN file only; performs no network access.

``normalize_wiktionary_english.add_senses`` drops a Wiktionary sense that repeats an OEWN definition
and moves its examples onto the OEWN sense. Word overlap finds a near-copy, but not a paraphrase:
Wiktionary's *portent* "Something that portends an event about to occur, especially an unfortunate or
evil event; an omen" shares no content word with OEWN's "a sign of something about to happen".
Wiktionary often names a synonym as a gloss of its own ("; an omen", "; a why"), and OEWN puts the
synonyms of a sense in its synset (portent, omen, presage, prognostic, prodigy). ``paraphrased_sense``
treats a Wiktionary sense as an OEWN sense when one of its gloss segments is a synonym in that synset
that has no other sense in OEWN: *omen* is only this sign, so "; an omen" names this sense, while
*prodigy* is also a marvel and a gifted child, so "a marvel; prodigy" names none.
"""

from __future__ import annotations

import gzip
import re
import xml.etree.ElementTree as ET

ARTICLE = re.compile(r"^(?:a|an|the|to|one's|something|someone)\s+", re.IGNORECASE)
SEGMENT = re.compile(r"\s*[;,:()]\s*")


class Synsets:
    """OEWN synset members and how many senses each lemma has in its part of speech."""

    def __init__(self):
        self.members = {}  # synset ID -> [lemma]
        self.senses = {}  # (lowercase lemma, part of speech letter) -> number of senses
        self.hypernyms = {}  # synset ID -> [hypernym synset ID]

    @classmethod
    def read(cls, path):
        result = cls()
        lemmas, members = {}, {}
        opener = gzip.open if str(path).endswith(".gz") else open
        with opener(path, "rb") as source:
            for _, element in ET.iterparse(source):
                if element.tag == "LexicalEntry":
                    lemma = element.find("Lemma")
                    lemmas[element.attrib["id"]] = lemma.attrib["writtenForm"]
                    pos = {"s": "a"}.get(lemma.attrib["partOfSpeech"], lemma.attrib["partOfSpeech"])
                    key = (lemma.attrib["writtenForm"].lower(), pos)
                    result.senses[key] = result.senses.get(key, 0) + len(element.findall("Sense"))
                    element.clear()
                elif element.tag == "Synset":
                    members[element.attrib["id"]] = element.attrib.get("members", "").split()
                    result.hypernyms[element.attrib["id"]] = [relation.attrib["target"] for relation in element.findall("SynsetRelation")
                                                              if relation.attrib.get("relType") in ("hypernym", "instance_hypernym")]
                    element.clear()
        result.members = {synset: [lemmas[member] for member in entries if member in lemmas]
                          for synset, entries in members.items()}
        return result

    def add(self, synset, lemmas, pos, hypernyms=()):
        """Adds a synset (for tests)."""
        self.members[synset] = list(lemmas)
        self.hypernyms[synset] = list(hypernyms)
        for lemma in lemmas:
            key = (lemma.lower(), pos)
            self.senses[key] = self.senses.get(key, 0) + 1

    def synonyms(self, synset, headword, pos):
        """Lowercase lemmas of ``synset`` other than ``headword`` that have only this sense in OEWN."""
        return {lemma.lower() for lemma in self.members.get(synset, ())
                if lemma.lower() != headword.lower() and self.senses.get((lemma.lower(), pos)) == 1}

    def broader(self, synset):
        """Lowercase lemmas of the synsets ``synset`` is a kind of."""
        return {lemma.lower() for hypernym in self.hypernyms.get(synset, ()) for lemma in self.members.get(hypernym, ())}


def gloss_segments(gloss):
    """A gloss's parts that could each be a synonym, split at ``; , : ( )``; a part "X or Y" of one or
    two words on each side gives both: "An intent or purpose; a why." -> intent, purpose, why. A
    longer part keeps its "or" ("A state that excites detestation or abhorrence" names neither)."""
    result = set()
    for part in SEGMENT.split(gloss.strip().rstrip(".")):
        part = ARTICLE.sub("", part.strip()).strip(" .\"'‘’“”").lower()
        pair = re.fullmatch(r"(\S+(?: \S+)?) or (?:an? |the )?(\S+(?: \S+)?)", part)
        for piece in (pair.groups() if pair else (part,)):
            if piece:
                result.add(piece)
    return result


def synset_of(sense):
    """The OEWN synset ID of a merged OEWN sense, from its definition's provenance."""
    for definition in sense.get("definitions", []):
        record = (definition.get("provenance") or {}).get("recordID", "")
        if record.startswith("oewn-"):
            return record
    return None


def paraphrased_sense(gloss, oewn_senses, headword, pos, synsets):
    """The one OEWN sense among ``oewn_senses`` that ``gloss`` names, or None (also when several
    would match): a segment of the gloss is a synonym in its synset that has no other sense in OEWN
    ("; an omen"), or, for a word OEWN gives one sense, the whole gloss is a word its synset is a
    kind of (Wiktionary's *mom*: "Mother.", OEWN's "informal terms for a mother", a kind of mother)."""
    segments = gloss_segments(gloss)
    matches = []
    for sense in oewn_senses:
        synset = synset_of(sense)
        if synset and segments & synsets.synonyms(synset, headword, pos):
            matches.append(sense)
    if not matches and len(oewn_senses) == 1 and (synset := synset_of(oewn_senses[0])):
        whole = ARTICLE.sub("", re.sub(r"^\([^)]*\)\s*", "", gloss.strip()).rstrip(".").strip()).lower()
        if whole and whole in synsets.broader(synset):
            matches.append(oewn_senses[0])
    return matches[0] if len(matches) == 1 else None
