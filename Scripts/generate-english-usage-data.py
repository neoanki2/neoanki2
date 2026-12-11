#!/usr/bin/env python3
"""Generate English usage data for Open English WordNet packs and Reading Mode.

Outputs (Tools/VocabularySources/data/english/):

- usage-counts.json.gz: {"oanc": {lemma: {pos: count}}, "semcor": {lemma: {pos: count}}}
  for lowercase OEWN lemmas and the OEWN POS (n v a r) they have. OANC written counts are
  the usage signal; SemCor tag counts break ties.
- function-words.json: words whose closed-class use is >=50% of their OANC count while the
  POS OEWN covers carry <20% of it, with class label and oewnCoverage, plus credit text.
- archaic-variants.json.gz: archaic/obsolete/dated spellings from Kaikki's English
  Wiktionary extract (CC BY-SA 4.0) mapped to an OEWN spelling.
- letter-senses.json: OEWN sense ids whose definition matches
  /\\bletter of the [\\w ]*alphabet\\b/i.
- manifest.json and NOTICE.txt: sources, URLs, sha256, licenses, credit, output digests.

Selection rules live in Tools/VocabularySources/english_usage.py and english_variants.py
(unit tests: Tools/VocabularySources/tests/test_english_*.py).

Network access happens only here, when a source is missing. Downloads go to
.build/english-usage-data/sources/ with a generic User-Agent; an existing
.local/vocab-sources/english/english-wordnet-2025.xml.gz is reused. Every input is checked
against its pinned sha256. Kaikki republishes its extract in place, so a newer upstream file
fails the check: download it with --refresh-kaikki, review the change, and update the pin.
Rerunning with the same inputs writes the same bytes.

Usage: python3 Scripts/generate-english-usage-data.py [--refresh-kaikki]
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import pathlib
import sys
import tarfile
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Tools/VocabularySources"))

import english_usage  # noqa: E402
import english_variants  # noqa: E402

OUTPUT = ROOT / "Tools/VocabularySources/data/english"
CACHE = ROOT / ".build/english-usage-data/sources"
LOCAL = ROOT / ".local/vocab-sources"
USER_AGENT = "dictionary-data-fetch"

SOURCES = {
    "oanc": dict(
        url="https://lingevo.com/resources/oanc/oanc_wordfreq_written.csv",
        file="oanc_wordfreq_written.csv",
        sha256="855339c4623c94dd106e9f967e7b018f450019f97e0d8bf3eae27fc39f83e6e7",
        name="OANC written word frequency list (lemma + POS), derived by Lingevo",
        license="Unrestricted use and redistribution, including commercial use (OANC terms)",
        attribution="Word lists by Lingevo (https://lingevo.com/resources/), derived from the "
                    "Open American National Corpus (OANC, https://anc.org/data/oanc/)",
    ),
    "wordnet31": dict(
        url="https://wordnetcode.princeton.edu/wn3.1.dict.tar.gz",
        file="wn3.1.dict.tar.gz",
        sha256="3f7d8be8ef6ecc7167d39b10d66954ec734280b5bdcd57f7d9eafe429d11c22a",
        member="dict/cntlist.rev",
        memberSha256="a198580b8f705fa02797bba8b13e5cbe4a9f9f40cb1697e774c7fc6a5865b035",
        name="Princeton WordNet 3.1 cntlist.rev (SemCor sense tag counts)",
        license="WordNet 3.1 license (permissive; notice must be retained)",
        attribution="WordNet 3.1 Copyright 2011 by Princeton University. All rights reserved.",
    ),
    "oewn": dict(
        url="https://en-word.net/static/english-wordnet-2025.xml.gz",
        file="english-wordnet-2025.xml.gz",
        local="english/english-wordnet-2025.xml.gz",
        sha256="9ca6d1dcb75f822fdd66617f7d9da48142ace38dd544d6ad5e2feca1674ad3fe",
        name="Open English WordNet 2025",
        license="CC BY 4.0",
        attribution="Open English WordNet Community, derived from Princeton WordNet",
    ),
    "kaikki-en": dict(
        url="https://kaikki.org/dictionary/English/kaikki.org-dictionary-English.jsonl.gz",
        file="kaikki.org-dictionary-English.jsonl.gz",
        sha256="4d03b6cba283744756c57ff661c2c6cbfe34fcf8ff513a966576cf7d97e91a99",
        snapshot="Kaikki extraction published 2026-10-30 (Last-Modified Fri, 30 Oct 2026 23:09:26 GMT)",
        name="Kaikki.org extraction of English Wiktionary (English entries)",
        license="CC BY-SA 4.0 and GFDL",
        attribution="Wiktionary contributors, extracted by Kaikki.org (Tatu Ylonen, wiktextract)",
    ),
}

WORDNET_NOTICE = """\
WordNet Release 3.1

This software and database is being provided to you, the LICENSEE, by
Princeton University under the following license.  By obtaining, using
and/or copying this software and database, you agree that you have
read, understood, and will comply with these terms and conditions.:

Permission to use, copy, modify and distribute this software and
database and its documentation for any purpose and without fee or
royalty is hereby granted, provided that you agree to comply with
the following copyright notice and statements, including the disclaimer,
and that the same appear on ALL copies of the software, database and
documentation, including modifications that you make for internal
use or for distribution.

WordNet 3.1 Copyright 2011 by Princeton University.  All rights reserved.

THIS SOFTWARE AND DATABASE IS PROVIDED "AS IS" AND PRINCETON
UNIVERSITY MAKES NO REPRESENTATIONS OR WARRANTIES, EXPRESS OR
IMPLIED.  BY WAY OF EXAMPLE, BUT NOT LIMITATION, PRINCETON
UNIVERSITY MAKES NO REPRESENTATIONS OR WARRANTIES OF MERCHANT-
ABILITY OR FITNESS FOR ANY PARTICULAR PURPOSE OR THAT THE USE
OF THE LICENSED SOFTWARE, DATABASE OR DOCUMENTATION WILL NOT
INFRINGE ANY THIRD PARTY PATENTS, COPYRIGHTS, TRADEMARKS OR
OTHER RIGHTS.

The name of Princeton University or Princeton may not be used in
advertising or publicity pertaining to distribution of the software
and/or database.  Title to copyright in this software, database and
any associated documentation shall at all times remain with
Princeton University and LICENSEE agrees to preserve same.
"""

CREDIT = {
    "usage": "Word lists by Lingevo (lingevo.com/resources), derived from the Open American "
             "National Corpus (OANC); SemCor counts from Princeton WordNet 3.1 "
             "(WordNet 3.1 Copyright 2011 by Princeton University. All rights reserved.)",
    "oewn": "Open English WordNet 2025, Open English WordNet Community, derived from Princeton "
            "WordNet, CC BY 4.0 (https://en-word.net/)",
    "variants": "Wiktionary contributors via Kaikki.org (wiktextract), CC BY-SA 4.0 and GFDL; "
                "targets checked against Open English WordNet 2025 (CC BY 4.0)",
}


def digest(path: pathlib.Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as file:
        while chunk := file.read(1 << 20):
            value.update(chunk)
    return value.hexdigest()


def source(name: str, refresh: bool = False) -> pathlib.Path:
    info = SOURCES[name]
    candidates = [CACHE / info["file"]]
    if "local" in info:
        candidates.insert(0, LOCAL / info["local"])
    path = next((candidate for candidate in candidates if candidate.is_file()), None)
    if path is None or refresh:
        CACHE.mkdir(parents=True, exist_ok=True)
        path = CACHE / info["file"]
        print(f"Downloading {info['url']}", file=sys.stderr)
        request = urllib.request.Request(info["url"], headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(request, timeout=600) as response, open(f"{path}.part", "wb") as output:
            while chunk := response.read(1 << 20):
                output.write(chunk)
        pathlib.Path(f"{path}.part").rename(path)
    actual = digest(path)
    if actual != info["sha256"]:
        sys.exit(f"{path}: sha256 {actual} does not match the pinned {info['sha256']} for {info['url']}.\n"
                 "Review the new upstream file and update the pin in this script.")
    return path


def cntlist_lines(path: pathlib.Path) -> list[str]:
    info = SOURCES["wordnet31"]
    with tarfile.open(path, "r:gz") as archive:
        data = archive.extractfile(archive.getmember(info["member"])).read()
    if hashlib.sha256(data).hexdigest() != info["memberSha256"]:
        sys.exit(f"{info['member']} in {path} does not match its pinned sha256")
    return data.decode("utf-8").splitlines()


def encode(value) -> bytes:
    return (json.dumps(value, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")


def pretty(value) -> bytes:
    return (json.dumps(value, ensure_ascii=False, indent=1) + "\n").encode("utf-8")


def gzipped(data: bytes) -> bytes:
    buffer = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", fileobj=buffer, mtime=0, compresslevel=9) as output:
        output.write(data)
    return buffer.getvalue()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--refresh-kaikki", action="store_true", help="download the Kaikki extract again")
    args = parser.parse_args()

    paths = {name: source(name, refresh=args.refresh_kaikki and name == "kaikki-en") for name in SOURCES}
    with paths["oanc"].open(encoding="utf-8", newline="") as lines:
        oanc = english_usage.read_oanc(lines)
    semcor = english_usage.read_semcor(cntlist_lines(paths["wordnet31"]))
    print("Indexing Open English WordNet", file=sys.stderr)
    oewn = english_usage.OEWNIndex.from_xml(paths["oewn"])

    usage = english_usage.usage_counts(oanc, semcor, oewn)
    functions = english_usage.function_words(oanc, oewn)
    print("Reading the Kaikki English extract", file=sys.stderr)
    collector = english_variants.VariantCollector()
    with gzip.open(paths["kaikki-en"], "rt", encoding="utf-8") as lines:
        collector.add_lines(lines)
    variants = collector.select(oewn.spellings)

    outputs = {
        "usage-counts.json.gz": gzipped(encode(usage)),
        "function-words.json": pretty({
            "description": "English function words: closed-class POS carry >= 50% of the word's OANC "
                           "written count and the POS Open English WordNet has entries for carry < 20%. "
                           "oewnCoverage is that share; below 0.05 Reading Mode offers no automatic meaning.",
            "credit": CREDIT["usage"],
            "license": SOURCES["oanc"]["license"],
            "oewnCredit": CREDIT["oewn"],
            "thresholds": {
                "closedShareMin": english_usage.CLOSED_SHARE_MIN,
                "oewnCoverageMax": english_usage.OEWN_COVERAGE_MAX,
                "noMeaningCoverageMax": english_usage.NO_MEANING_COVERAGE_MAX,
            },
            "words": functions,
        }),
        "archaic-variants.json.gz": gzipped(encode({
            "description": "Archaic, obsolete and dated English spellings mapped to an Open English "
                           "WordNet spelling. Each value is [target, tags].",
            "license": SOURCES["kaikki-en"]["license"],
            "licenseNotice": "Share-alike: this file is CC BY-SA 4.0 data derived from Wiktionary.",
            "attribution": SOURCES["kaikki-en"]["attribution"],
            "sourceURL": "https://en.wiktionary.org/wiki/{variant}",
            "variants": {word: [row["target"], ",".join(row["tags"])] for word, row in variants.items()},
        })),
        "letter-senses.json": pretty({
            "description": "Open English WordNet 2025 sense ids whose definition matches "
                           r"/\bletter of the [\w ]*alphabet\b/i",
            "credit": CREDIT["oewn"],
            "senses": oewn.letter_senses,
        }),
        "NOTICE.txt": (
            "English usage data: sources and notices\n\n"
            f"Usage counts and function words: {CREDIT['usage']}.\n"
            f"OANC terms: {SOURCES['oanc']['license']}.\n\n"
            f"Coverage, targets and letter senses: {CREDIT['oewn']}.\n\n"
            f"archaic-variants.json.gz: {CREDIT['variants']}. This file is share-alike (CC BY-SA 4.0).\n\n"
            + WORDNET_NOTICE
        ).encode("utf-8"),
    }
    counts = {
        "usage-counts.json.gz": {"oancLemmas": len(usage["oanc"]),
                                 "oancPairs": sum(map(len, usage["oanc"].values())),
                                 "semcorLemmas": len(usage["semcor"]),
                                 "semcorPairs": sum(map(len, usage["semcor"].values()))},
        "function-words.json": {"words": len(functions)},
        "archaic-variants.json.gz": {"pairs": len(variants)},
        "letter-senses.json": {"senses": len(oewn.letter_senses)},
    }
    OUTPUT.mkdir(parents=True, exist_ok=True)
    for name, data in outputs.items():
        (OUTPUT / name).write_bytes(data)
    manifest = {
        "generator": "Scripts/generate-english-usage-data.py",
        "inputs": [
            {key: value for key, value in {"id": name, **info}.items() if key not in {"file", "local"}}
            for name, info in SOURCES.items()
        ],
        "outputs": [
            {"file": name, "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest(),
             **({"counts": counts[name]} if name in counts else {})}
            for name, data in outputs.items()
        ],
    }
    (OUTPUT / "manifest.json").write_bytes(pretty(manifest))
    for row in manifest["outputs"]:
        print(f"{row['file']}: {row['bytes']} bytes {row.get('counts', '')}", file=sys.stderr)


if __name__ == "__main__":
    main()
