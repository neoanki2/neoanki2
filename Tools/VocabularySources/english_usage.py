"""Usage counts, function words and letter senses for English packs.

Pure selection logic over already-downloaded inputs; no network access. The generator
(Scripts/generate-english-usage-data.py) downloads and pins the inputs, and the tests in
tests/test_english_usage.py exercise these rules with small inline samples.

Inputs:
- Lingevo's OANC written word list: CSV rows ``lemma,pos,count,...`` with POS tags
  NOUN VERB ADJ ADV (open classes) and DET PRON PREP CONJ MODAL PART INTJ EX (closed).
- Princeton WordNet 3.1 ``cntlist.rev``: ``sense_key sense_number tag_count`` (SemCor).
- Open English WordNet (OEWN) LMF XML, gzipped.
"""

from __future__ import annotations

import csv
import gzip
import re
import xml.etree.ElementTree as ET
from collections import defaultdict

# OANC open-class tags and the OEWN part of speech each one counts for. OEWN satellite
# adjectives ("s") count as adjectives ("a").
OPEN_CLASSES = {"NOUN": "n", "VERB": "v", "ADJ": "a", "ADV": "r"}
# OANC closed-class tags and the label a reader sees. Existential "there" (EX) is a dummy
# pronoun in most grammars.
CLOSED_CLASSES = {
    "DET": "determiner",
    "PRON": "pronoun",
    "PREP": "preposition",
    "CONJ": "conjunction",
    "MODAL": "modal verb",
    "PART": "particle",
    "INTJ": "interjection",
    "EX": "pronoun",
}
# OANC tags be/have/do as VERB, so these labels only apply through this override if one of
# them ever qualifies; their OEWN verb entries normally keep their coverage high.
AUXILIARIES = {"be", "have", "do"}
# A word is a function word when closed-class tags carry at least this share of its OANC
# count (research: "closed-class POS are >=50% of its count") ...
CLOSED_SHARE_MIN = 0.5
# ... and the OANC count of the POS that OEWN has entries for is below this share.
OEWN_COVERAGE_MAX = 0.2
# Below this coverage a reader gets no automatic meaning (research §1.4); recorded so the
# consumer and the tests agree on the boundary.
NO_MEANING_COVERAGE_MAX = 0.05
# OANC splits clitics (can't -> ca n't, won't -> wo n't, gonna -> gon na) and keeps the
# fragments as MODAL/PREP lemmas. They never stand alone in running text.
TOKEN_FRAGMENTS = {"ca", "wo", "na"}
WORDNET_POS = {"1": "n", "2": "v", "3": "a", "4": "r", "5": "a"}
OEWN_POS = {"n": "n", "v": "v", "a": "a", "s": "a", "r": "r"}
# JavaScript's \w is ASCII, so match the client regex exactly with re.ASCII.
LETTER_SENSE = re.compile(r"\bletter of the [\w ]*alphabet\b", re.IGNORECASE | re.ASCII)


def is_letter_sense(definition: str) -> bool:
    """True when a gloss describes a letter ("the 1st letter of the Roman alphabet")."""
    return bool(LETTER_SENSE.search(definition or ""))


def read_oanc(lines):
    """OANC CSV lines -> {lemma: {OANC POS: count}}, lowercase lemmas, summed duplicates."""
    counts: dict[str, dict[str, int]] = defaultdict(dict)
    for row in csv.DictReader(lines):
        lemma = row["lemma"].strip().lower()
        pos = row["pos"].strip().upper()
        if not lemma or not pos:
            continue
        counts[lemma][pos] = counts[lemma].get(pos, 0) + int(row["count"])
    return dict(counts)


def read_semcor(lines):
    """cntlist.rev lines -> {lemma: {OEWN POS: tag count}}, summed over senses."""
    counts: dict[str, dict[str, int]] = defaultdict(dict)
    for line in lines:
        parts = line.split()
        if len(parts) != 3 or "%" not in parts[0]:
            continue
        lemma, rest = parts[0].split("%", 1)
        pos = WORDNET_POS.get(rest[:1])
        if not pos:
            continue
        lemma = lemma.replace("_", " ").lower()
        counts[lemma][pos] = counts[lemma].get(pos, 0) + int(parts[2])
    return dict(counts)


class OEWNIndex:
    """What the selection rules need from OEWN.

    - ``lemma_pos``: lowercase lemma -> set of OEWN POS (n v a r) of entries whose lemma is
      written in lowercase.
    - ``spellings``: every lemma and form spelling, lowercased (any capitalization).
    - ``inflections``: lowercased Form spellings of lowercase entries that differ from the
      lemma ("are" of "be").
    - ``letter_senses``: sense ids whose synset definition is a letter of an alphabet.
    """

    def __init__(self):
        self.lemma_pos: dict[str, set[str]] = defaultdict(set)
        self.spellings: set[str] = set()
        self.inflections: set[str] = set()
        self.letter_senses: list[str] = []

    def add_entry(self, lemma, pos, forms=(), senses=(), definitions=None):
        """Add one entry. ``senses`` are (sense id, synset id); ``definitions`` maps synsets."""
        folded = lemma.lower()
        self.spellings.add(folded)
        for shape in forms:
            self.spellings.add(shape.lower())
        if lemma == folded and pos in OEWN_POS:
            self.lemma_pos[folded].add(OEWN_POS[pos])
            self.inflections.update(shape.lower() for shape in forms if shape.lower() != folded)
        for sense_id, synset_id in senses:
            if any(is_letter_sense(text) for text in (definitions or {}).get(synset_id, ())):
                self.letter_senses.append(sense_id)

    @classmethod
    def from_xml(cls, path):
        """Stream an OEWN LMF file (.xml or .xml.gz)."""
        opener = gzip.open if str(path).endswith(".gz") else open
        definitions: dict[str, list[str]] = {}
        entries = []
        with opener(path, "rb") as source:
            for _, element in ET.iterparse(source):
                if element.tag == "Synset":
                    definitions[element.attrib["id"]] = [
                        node.text.strip() for node in element.findall("Definition") if node.text
                    ]
                    element.clear()
                elif element.tag == "LexicalEntry":
                    lemma = element.find("Lemma")
                    entries.append((
                        lemma.attrib["writtenForm"],
                        lemma.attrib["partOfSpeech"],
                        [node.attrib["writtenForm"] for node in element.findall("Form")],
                        [(node.attrib["id"], node.attrib["synset"]) for node in element.findall("Sense")],
                    ))
                    element.clear()
        index = cls()
        for lemma, pos, forms, senses in entries:
            index.add_entry(lemma, pos, forms, senses, definitions)
        index.letter_senses.sort()
        return index


def usage_counts(oanc, semcor, oewn):
    """Per (lowercase OEWN lemma, OEWN POS) counts.

    Returns ``{"oanc": {lemma: {pos: count}}, "semcor": {lemma: {pos: count}}}``: OANC
    written counts are the usage signal, SemCor tag counts the tie-breaker. Only POS that
    OEWN has a lowercase entry for are kept, and only non-zero counts.
    """
    result = {"oanc": {}, "semcor": {}}
    for lemma, poses in sorted(oewn.lemma_pos.items()):
        counts = {}
        for tag, count in oanc.get(lemma, {}).items():
            pos = OPEN_CLASSES.get(tag)
            if pos in poses and count > 0:
                counts[pos] = counts.get(pos, 0) + count
        if counts:
            result["oanc"][lemma] = dict(sorted(counts.items()))
        tags = {pos: count for pos, count in semcor.get(lemma, {}).items() if pos in poses and count > 0}
        if tags:
            result["semcor"][lemma] = dict(sorted(tags.items()))
    return result


def usage_order(counts, lemma, poses):
    """Rank POS of one lemma by OANC count, then SemCor count, then POS letter."""
    oanc = counts["oanc"].get(lemma, {})
    semcor = counts["semcor"].get(lemma, {})
    return sorted(poses, key=lambda pos: (-oanc.get(pos, 0), -semcor.get(pos, 0), pos))


def is_inflection(word, oewn):
    """An OEWN form of another lemma, or a regular -s/-es form of an OEWN verb."""
    if word in oewn.inflections:
        return True
    if word in oewn.lemma_pos or not word.endswith("s"):
        return False
    stems = [word[:-1]] + ([word[:-2]] if word.endswith("es") else [])
    return any("v" in oewn.lemma_pos.get(stem, ()) for stem in stems)


def function_words(oanc, oewn):
    """Words whose closed-class use dominates and that OEWN barely covers.

    Returns ``{word: {"class", "count", "closedShare", "oewnCoverage"}}`` ordered by OANC
    count (descending) then word. ``oewnCoverage`` is the share of the word's OANC count
    that falls on POS OEWN has a lowercase entry for. Skipped as OANC lemma noise:
    clitic fragments (TOKEN_FRAGMENTS), and inflections of another OEWN lemma, either listed
    as an OEWN form ("are", "was" of "be") or a regular third-person verb form ("affords"),
    because the reader resolves those through their lemma.
    """
    selected = []
    for word, tags in oanc.items():
        total = sum(tags.values())
        closed = {tag: count for tag, count in tags.items() if tag in CLOSED_CLASSES}
        if not total or not closed or word in TOKEN_FRAGMENTS or is_inflection(word, oewn):
            continue
        closed_share = sum(closed.values()) / total
        poses = oewn.lemma_pos.get(word, set())
        covered = sum(count for tag, count in tags.items() if OPEN_CLASSES.get(tag) in poses)
        coverage = covered / total
        if closed_share < CLOSED_SHARE_MIN or coverage >= OEWN_COVERAGE_MAX:
            continue
        dominant = min(closed, key=lambda tag: (-closed[tag], tag))
        label = "auxiliary" if word in AUXILIARIES else CLOSED_CLASSES[dominant]
        selected.append((word, {
            "class": label,
            "count": total,
            "closedShare": round(closed_share, 4),
            "oewnCoverage": round(coverage, 4),
        }))
    selected.sort(key=lambda item: (-item[1]["count"], item[0]))
    return dict(selected)
