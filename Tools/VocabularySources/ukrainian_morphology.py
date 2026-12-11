#!/usr/bin/env python3
"""Extract a Ukrainian form -> lemma + part-of-speech table from a Morfologik dictionary.

Source: `ua.net.nlp:morfologik-ukrainian-search` on Maven Central (version 4.9.1, 2020):
https://repo1.maven.org/maven2/ua/net/nlp/morfologik-ukrainian-search/4.9.1/morfologik-ukrainian-search-4.9.1.jar
The jar holds `ua/net/nlp/ukrainian.dict`, a Morfologik CFSA2 automaton built from VESUM, the
dictionary of the dict_uk project (https://github.com/brown-uk/dict_uk). The jar and its POM are
published under the Apache License 2.0 (jar README: "Licensed under Apache License 2.0"); the
dict_uk/VESUM sources themselves are CC BY-NC-SA 4.0. Record both in any pack or fixture built
from this table, and mark it NC/SA: it is for local, non-commercial use and is not shipped.

The jar's own caveats: every word form is lowercase, proper-noun lemmas keep their capital,
and ґ is folded to г.

This program performs no network access. Download the jar yourself, then:

  python3 Tools/VocabularySources/ukrainian_morphology.py \\
    --input /tmp/morfologik-ukrainian-search-4.9.1.jar --output /tmp/uk-morphology.tsv.gz

Output: gzip TSV lines `form<TAB>lemma<TAB>pos<TAB>tag`, sorted and deduplicated, where `pos` is
the first tag segment (noun, verb, adj, ...) and `tag` the full VESUM tag. A sidecar
`<output>.source.json` records the input's SHA-256, source, and licenses. The output must be
outside the repository, which is public: the table is NC/SA-derived data.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import pathlib
import sys
import zipfile
from collections.abc import Iterator

REPOSITORY = pathlib.Path(__file__).resolve().parents[2]
DICTIONARY_MEMBER = "ua/net/nlp/ukrainian.dict"
INFO_MEMBER = "ua/net/nlp/ukrainian.info"
SOURCE = {
    "sourceID": "morfologik-ukrainian-search",
    "sourceName": "ua.net.nlp:morfologik-ukrainian-search (VESUM, dict_uk project)",
    "sourceURL": "https://repo1.maven.org/maven2/ua/net/nlp/morfologik-ukrainian-search/",
    "upstreamURL": "https://github.com/brown-uk/dict_uk",
    "attribution": "VESUM / dict_uk project contributors (brown-uk), packaged as morfologik-ukrainian-search",
    "license": "Apache-2.0 (Morfologik jar); upstream dict_uk/VESUM data CC BY-NC-SA 4.0",
    "use": "NC/SA: local, non-commercial use; not shipped with the app",
}

# Morfologik CFSA2 format (morfologik.fsa.CFSA2).
CFSA2_MAGIC = b"\\fsa"
CFSA2_VERSION = 0xC6
FLAG_NUMBERS = 1 << 8
ARC_TARGET_NEXT = 0x80
ARC_LAST = 0x40
ARC_FINAL = 0x20
ARC_LABEL_INDEX = 0x1F


class CFSA2:
    """A read-only Morfologik CFSA2 automaton (version 0xC6) without node numbers."""

    def __init__(self, data: bytes) -> None:
        if data[:4] != CFSA2_MAGIC or data[4] != CFSA2_VERSION:
            raise ValueError("not a Morfologik CFSA2 automaton")
        flags = (data[5] << 8) | data[6]
        if flags & FLAG_NUMBERS:
            raise ValueError("CFSA2 automata with node numbers are not supported")
        label_count = data[7]
        self.labels = data[8 : 8 + label_count]
        self.arcs = data[8 + label_count :]
        self.root = self.target(0)

    def label(self, arc: int) -> int:
        index = self.arcs[arc] & ARC_LABEL_INDEX
        return self.labels[index] if index else self.arcs[arc + 1]

    def next_arc(self, arc: int) -> int:
        flags = self.arcs[arc]
        arc += 1 if flags & ARC_LABEL_INDEX else 2
        if not flags & ARC_TARGET_NEXT:
            while self.arcs[arc] & 0x80:
                arc += 1
            arc += 1
        return arc

    def target(self, arc: int) -> int:
        flags = self.arcs[arc]
        if flags & ARC_TARGET_NEXT:
            while not self.arcs[arc] & ARC_LAST:
                arc = self.next_arc(arc)
            return self.next_arc(arc)
        offset = arc + (1 if flags & ARC_LABEL_INDEX else 2)
        value, shift = 0, 0
        while True:
            byte = self.arcs[offset]
            value |= (byte & 0x7F) << shift
            if not byte & 0x80:
                return value
            offset += 1
            shift += 7

    def node_arcs(self, node: int) -> Iterator[int]:
        arc = node
        while True:
            yield arc
            if self.arcs[arc] & ARC_LAST:
                return
            arc = self.next_arc(arc)

    def sequences(self) -> Iterator[bytes]:
        """Every accepted byte sequence."""
        stack = [(self.root, b"")]
        while stack:
            node, prefix = stack.pop()
            if node == 0:
                continue
            for arc in self.node_arcs(node):
                sequence = prefix + bytes([self.label(arc)])
                if self.arcs[arc] & ARC_FINAL:
                    yield sequence
                stack.append((self.target(arc), sequence))


def read_info(text: str) -> dict[str, str]:
    result = {}
    for line in text.splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            result[key.strip()] = value.strip()
    return result


def load(path: pathlib.Path) -> tuple[bytes, dict[str, str]]:
    """The automaton and its properties from a jar, or from a .dict next to its .info."""
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            return archive.read(DICTIONARY_MEMBER), read_info(archive.read(INFO_MEMBER).decode("utf-8"))
    return path.read_bytes(), read_info(path.with_suffix(".info").read_text(encoding="utf-8"))


def decode(sequence: bytes, separator: int) -> tuple[str, str, str] | None:
    """form, lemma, tag from `form+<suffix-encoded lemma>+tag` (Morfologik SUFFIX encoder)."""
    parts = sequence.split(bytes([separator]), 2)
    if len(parts) != 3 or not parts[0] or not parts[1]:
        return None
    form, encoded, tag = parts
    strip = (encoded[0] - ord("A")) & 0xFF
    if strip > len(form):
        return None
    lemma = (form[: len(form) - strip] if strip else form) + encoded[1:]
    try:
        return form.decode("utf-8"), lemma.decode("utf-8"), tag.decode("utf-8")
    except UnicodeDecodeError:
        return None


def entries(path: pathlib.Path) -> Iterator[tuple[str, str, str, str]]:
    data, info = load(path)
    if info.get("fsa.dict.encoder", "SUFFIX").upper() != "SUFFIX":
        raise ValueError(f"unsupported Morfologik encoder: {info.get('fsa.dict.encoder')}")
    if info.get("fsa.dict.encoding", "utf-8").lower() not in {"utf-8", "utf8"}:
        raise ValueError(f"unsupported Morfologik encoding: {info.get('fsa.dict.encoding')}")
    separator = info.get("fsa.dict.separator", "+").encode("utf-8")
    if len(separator) != 1:
        raise ValueError("the Morfologik separator must be one byte")
    for sequence in CFSA2(data).sequences():
        decoded = decode(sequence, separator[0])
        if decoded is not None:
            form, lemma, tag = decoded
            yield form, lemma, tag.split(":", 1)[0], tag


def digest(path: pathlib.Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as file:
        while chunk := file.read(1 << 20):
            value.update(chunk)
    return value.hexdigest()


def inside_repository(path: pathlib.Path) -> bool:
    try:
        path.resolve().relative_to(REPOSITORY)
        return True
    except ValueError:
        return False


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Extract a Ukrainian form-to-lemma table; performs no downloads.")
    parser.add_argument("--input", required=True, type=pathlib.Path, help="morfologik-ukrainian-search jar or .dict")
    parser.add_argument("--output", required=True, type=pathlib.Path, help="gzip TSV outside the repository")
    args = parser.parse_args(argv)
    if not args.input.is_file():
        parser.error(f"input is not a local regular file: {args.input}")
    if inside_repository(args.output):
        parser.error("the output is NC/SA-derived data; write it outside the public repository")
    if args.output.exists():
        parser.error(f"output already exists: {args.output}")
    rows = sorted(set(entries(args.input)))
    with gzip.open(args.output, "wt", encoding="utf-8", newline="\n") as output:
        for row in rows:
            output.write("\t".join(row) + "\n")
    sidecar = args.output.with_name(args.output.name + ".source.json")
    sidecar.write_text(
        json.dumps(
            {**SOURCE, "input": args.input.name, "sha256": digest(args.input), "rows": len(rows),
             "forms": len({row[0] for row in rows}), "lemmas": len({row[1] for row in rows})},
            ensure_ascii=False, indent=2, sort_keys=True,
        )
        + "\n",
        encoding="utf-8",
    )
    print(f"Wrote {len(rows)} form/lemma/tag rows to {args.output}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
