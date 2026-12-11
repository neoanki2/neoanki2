"""Archaic and variant English spellings from Kaikki's English Wiktionary extract.

Pure selection logic; no network access. A blanket alt-of table is dangerous (Wiktionary
lists "our" as a pronunciation spelling of "are", "their" of "there"), so a pair
``variant -> target`` is kept only when:

- every sense of the variant, across all its part-of-speech records, is an alternative
  spelling tagged archaic, obsolete or dated (by tags, or by a gloss such as
  "Dated spelling of today." when ``alt_of`` is empty), and none is a misspelling;
- all those senses point to one target, which is an OEWN spelling (lemma or form);
- the variant itself is not an OEWN spelling, is lowercase, has at least 3 characters,
  and is not on the deny list.

Records for names, symbols, letters, affixes and proverbs are ignored.
"""

from __future__ import annotations

import json
import re
from collections import defaultdict

ACCEPTED_TAGS = {"archaic", "obsolete", "dated"}
IGNORED_POS = {"name", "symbol", "character", "prefix", "suffix", "proverb"}
MIN_LENGTH = 3
GLOSS = re.compile(
    r"^(Archaic|Obsolete|Dated)(?: [a-z]+)* (?:spelling|form) of ([^ .;,(]+(?: [^ .;,(]+)?)",
    re.IGNORECASE,
)
# Variants never mapped, even if a later Wiktionary edit makes them pass the filter: function
# words and common forms whose Wiktionary alt-of senses are pronunciation spellings,
# contractions or homophones.
DENY = frozenset({
    "our", "their", "there", "women", "don't", "'s", "to", "too", "two", "of", "off",
    "then", "than", "your", "you're", "its", "it's", "were", "where", "wear", "whose",
    "who's", "an", "and", "are", "ain't", "won't", "can't",
})


def sense_targets(sense):
    """(target, tags) for an alternative-spelling sense, or None."""
    glosses = sense.get("glosses") or [""]
    tags = set(sense.get("tags") or ())
    targets = [alt["word"] for alt in sense.get("alt_of") or () if alt.get("word")]
    if not targets and (match := GLOSS.match(glosses[0])):
        targets = [match.group(2)]
        tags.add(match.group(1).lower())
    if targets and tags & ACCEPTED_TAGS and "misspelling" not in tags:
        return targets[0].strip().lower(), tags & ACCEPTED_TAGS
    return None


class VariantCollector:
    """Accumulates Kaikki records and selects the variant table."""

    def __init__(self):
        self._words = defaultdict(lambda: {"targets": set(), "tags": set(), "rejected": False})

    def add(self, record):
        if record.get("lang_code") != "en":
            return
        word = record.get("word") or ""
        if word != word.lower() or record.get("pos") in IGNORED_POS:
            return
        state = self._words[word]
        for sense in record.get("senses") or ():
            result = sense_targets(sense)
            if result is None:
                state["rejected"] = True
            else:
                state["targets"].add(result[0])
                state["tags"] |= result[1]

    def add_lines(self, lines):
        for line in lines:
            self.add(json.loads(line))
        return self

    def select(self, oewn_spellings, deny=DENY):
        """``{variant: {"target", "tags"}}`` sorted by variant."""
        table = {}
        for word, state in sorted(self._words.items()):
            if state["rejected"] or len(state["targets"]) != 1:
                continue
            (target,) = state["targets"]
            if (len(word) < MIN_LENGTH or word in deny or word in oewn_spellings
                    or target not in oewn_spellings or target == word):
                continue
            table[word] = {"target": target, "tags": sorted(state["tags"])}
        return table
