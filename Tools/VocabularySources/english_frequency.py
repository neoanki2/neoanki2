"""Word frequencies for the NeoAnki English Dictionary from the wordfreq ``large_en`` list.

Reads a local, already-downloaded file only; performs no network access.

wordfreq (Robyn Speer, https://github.com/rspeer/wordfreq) estimates how often a word is used in
English from many corpora: Wikipedia, OpenSubtitles 2018, SUBTLEX-US and SUBTLEX-UK, Google Books
Ngrams, the Leeds Internet Corpus, ParaCrawl, Reddit and Twitter. Its data is CC BY-SA 4.0. The
``large_en.msgpack.gz`` file is a "cBpack": gzipped MessagePack holding a header
``{"format": "cB", "version": 1}`` and then one list of words per centibel step, the list at index
``i`` holding the words whose frequency is ``10 ** (-i / 100)`` of all tokens.

The pack's ``frequency`` is the OANC written count of a word's lemma (``word_frequencies``). OANC's
list stops at the words its 11-million-word sample attests, so it leaves out most of the pack's words
(theatre, smartphone). ``wordfreq_frequencies`` gives a lowercase word OANC lacks the count wordfreq's
frequency predicts in a sample of OANC's size: its ordering value is on the same scale as OANC's own
counts, the words OANC counts keep their counts, and the frequency bands list both together.
"""

from __future__ import annotations

import gzip
import struct

WORDFREQ = {
    "sourceID": "wordfreq",
    "sourceName": "wordfreq large English list",
    "attribution": "wordfreq by Robyn Speer, with data from Wikipedia, OpenSubtitles 2018, SUBTLEX-US and SUBTLEX-UK "
                   "(Marc Brysbaert et al.), Google Books Ngrams, the Leeds Internet Corpus, ParaCrawl, Reddit and Twitter",
    "license": "CC BY-SA 4.0",
    "sourceURL": "https://github.com/rspeer/wordfreq",
}
# The derived count is rounded to this many decimals: wordfreq's smallest frequencies (1e-8) give an
# OANC-sized sample a fraction of one use, which still orders them.
DECIMALS = 3


class MessagePack:
    """The MessagePack subset cBpack files use (arrays, maps, strings, integers, nil, booleans)."""

    def __init__(self, data):
        self.data, self.offset = data, 0

    def take(self, count):
        chunk = self.data[self.offset:self.offset + count]
        if len(chunk) != count:
            raise ValueError("truncated MessagePack data")
        self.offset += count
        return chunk

    def unsigned(self, size):
        return int.from_bytes(self.take(size), "big")

    def value(self):
        byte = self.take(1)[0]
        if byte <= 0x7F:
            return byte
        if byte >= 0xE0:
            return byte - 0x100
        if 0xA0 <= byte <= 0xBF:
            return self.take(byte & 0x1F).decode("utf-8")
        if 0x90 <= byte <= 0x9F:
            return [self.value() for _ in range(byte & 0x0F)]
        if 0x80 <= byte <= 0x8F:
            return self.mapping(byte & 0x0F)
        if byte == 0xC0:
            return None
        if byte in (0xC2, 0xC3):
            return byte == 0xC3
        if byte in (0xD9, 0xDA, 0xDB):
            return self.take(self.unsigned({0xD9: 1, 0xDA: 2, 0xDB: 4}[byte])).decode("utf-8")
        if byte in (0xDC, 0xDD):
            return [self.value() for _ in range(self.unsigned(2 if byte == 0xDC else 4))]
        if byte in (0xDE, 0xDF):
            return self.mapping(self.unsigned(2 if byte == 0xDE else 4))
        if byte in (0xCC, 0xCD, 0xCE, 0xCF):
            return self.unsigned({0xCC: 1, 0xCD: 2, 0xCE: 4, 0xCF: 8}[byte])
        if byte in (0xD0, 0xD1, 0xD2, 0xD3):
            size = {0xD0: 1, 0xD1: 2, 0xD2: 4, 0xD3: 8}[byte]
            return int.from_bytes(self.take(size), "big", signed=True)
        if byte in (0xCA, 0xCB):
            return struct.unpack(">f" if byte == 0xCA else ">d", self.take(4 if byte == 0xCA else 8))[0]
        raise ValueError(f"unsupported MessagePack type 0x{byte:02x}")

    def mapping(self, count):
        result = {}
        for _ in range(count):
            key = self.value()
            result[key] = self.value()
        return result


def read_cbpack(data):
    """{word: frequency as a share of all tokens} from cBpack bytes (not gzipped)."""
    reader = MessagePack(data)
    pack = reader.value()
    if reader.offset != len(data) or not isinstance(pack, list) or not pack:
        raise ValueError("not a cBpack")
    header = pack[0]
    if not isinstance(header, dict) or header.get("format") != "cB" or header.get("version") != 1:
        raise ValueError(f"unsupported cBpack header {header!r}")
    result = {}
    for index, bucket in enumerate(pack[1:]):
        frequency = 10 ** (-index / 100)
        for word in bucket:
            # A word is listed once; keep the first (highest) bucket if a file ever repeats one.
            result.setdefault(word, frequency)
    return result


def wordfreq_table(path):
    """``read_cbpack`` of a gzipped cBpack file such as ``large_en.msgpack.gz``."""
    with gzip.open(path, "rb") as source:
        return read_cbpack(source.read())


def wordfreq_frequencies(entries, wordfreq, sample_size, usage_count, skip=frozenset()):
    """Give each lowercase word that has no ``frequency`` yet, and that ``skip`` does not name, the
    count wordfreq predicts in a sample of ``sample_size`` tokens (the OANC list's total), on its
    most used entry by ``usage_count`` (the first one on a tie). One entry per word carries it, as in
    ``word_frequencies``. Returns the number of entries that gained a frequency."""
    have = {entry["canonicalForm"]["text"]["value"] for entry in entries if entry.get("frequency") is not None}
    best = {}
    for index, entry in enumerate(entries):
        headword = entry["canonicalForm"]["text"]["value"]
        if headword != headword.lower() or headword in have or headword in skip or headword not in wordfreq:
            continue
        count = usage_count(entry)
        if headword not in best or count > best[headword][0]:
            best[headword] = (count, index)
    for headword, (_, index) in best.items():
        entries[index]["frequency"] = round(wordfreq[headword] * sample_size, DECIMALS)
    return len(best)
