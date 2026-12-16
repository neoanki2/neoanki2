#!/usr/bin/env python3
"""Build a NeoAnki ‹Target›–English dictionary from a language's lock file; no network access.

    python3 Tools/VocabularySources/build_language_pack.py \
      --lock Tools/VocabularySources/spanish-sources.lock.json [--sources DIR] [--packs DIR] \
      [--scratch-path .build/agent-vocab-langs] [--normalize-only]

The lock names the pinned inputs by role (`kaikki`, `tatoeba-details`, `tatoeba-cc0`,
`tatoeba-links`, `tatoeba-english`, `wordfreq`, `ud`, `parallel`, `pronunciation`), holds the pack's metadata under `pack`, and
may adapt form-of merging under `formOfMerges` (`inflectionalTags`, `mergeIntoDerivational`,
`writtenSpellings`) and set
`capitalizedWords` for a language that capitalizes common words (German nouns) and `udContractions`
to count UD's multiword tokens (Italian sulla = su + la) as uses of contraction entries; see
kaikki_language_pack.build_entries.
Every input is verified against its size and SHA-256 first (download_language_sources.py
--verify-only). The build writes `PACKS/NAME.jsonl`, `NAME.metadata.json` and `NAME.stats.json`,
compiles `PACKS/NAME.neovocab` with `neoanki-vocab compile --metadata`, and validates it. `NAME` is
the pack's `fileName`. It refuses to overwrite earlier outputs.
"""

from __future__ import annotations

import argparse
import collections
import json
import pathlib
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import download_language_sources  # noqa: E402
import kaikki_language_pack  # noqa: E402

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]


def metadata(lock: dict) -> dict:
    """The `neoanki-vocab compile --metadata` document for the lock's pack."""
    pack = lock["pack"]
    return {
        "format": "neoanki-vocabulary-pack-metadata", "formatVersion": 1, "packFormatVersion": 2,
        "id": pack["id"], "title": pack["title"], "summary": pack["summary"],
        "languages": [lock["language"]], "targetLanguage": lock["language"], "hostLanguage": "en",
        "capabilities": sorted(pack["capabilities"]),
        "provenance": {key: pack[key] for key in ("sourceID", "sourceName", "attribution", "license", "sourceURL")},
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--lock", required=True, type=pathlib.Path)
    parser.add_argument("--sources", type=pathlib.Path, default=REPO_ROOT / ".local" / "vocab-sources")
    parser.add_argument("--packs", type=pathlib.Path, default=REPO_ROOT / ".local" / "vocab-packs")
    parser.add_argument("--scratch-path", type=pathlib.Path, default=REPO_ROOT / ".build")
    parser.add_argument("--normalize-only", action="store_true", help="Write the JSONL and metadata; do not compile")
    args = parser.parse_args(argv)
    lock = json.loads(args.lock.read_text(encoding="utf-8"))
    download_language_sources.run(args.lock, args.sources, verify_only=True, pin=False, minimum_free=0)
    roles: dict[str, list[pathlib.Path]] = collections.defaultdict(list)
    for entry in lock["files"]:
        roles[entry["role"]].append(args.sources / entry["path"])
    one = lambda role: roles[role][0] if roles.get(role) else None
    name = lock["pack"]["fileName"]
    args.packs.mkdir(parents=True, exist_ok=True)
    jsonl, meta, stats_path = (args.packs / f"{name}{suffix}" for suffix in (".jsonl", ".metadata.json", ".stats.json"))
    output = args.packs / f"{name}.neovocab"
    for path in (jsonl, meta, output):
        if path.exists():
            sys.exit(f"Move the previous output aside first: {path}")
    stats: collections.Counter = collections.Counter()
    entries = kaikki_language_pack.build_entries(
        one("kaikki"), language=lock["language"], tatoeba_language=lock.get("tatoebaLanguage"),
        tatoeba_details=one("tatoeba-details"), tatoeba_cc0=one("tatoeba-cc0"), tatoeba_links=one("tatoeba-links"),
        tatoeba_english=one("tatoeba-english"), wordfreq=one("wordfreq"), ud=roles.get("ud", []),
        parallel=[{**entry, "path": args.sources / entry["path"]} for entry in lock["files"] if entry["role"] == "parallel"],
        pronunciation=[{**entry, "path": args.sources / entry["path"]} for entry in lock["files"]
                       if entry["role"] == "pronunciation"],
        inflectional_tags=lock.get("formOfMerges", {}).get("inflectionalTags", []),
        merge_into_derivational=lock.get("formOfMerges", {}).get("mergeIntoDerivational", False),
        written_spellings=lock.get("formOfMerges", {}).get("writtenSpellings", False),
        capitalized_words=lock.get("capitalizedWords", False), ud_contractions=lock.get("udContractions", False),
        stats=stats)
    with jsonl.open("x", encoding="utf-8", newline="\n") as out:
        for entry in entries:
            out.write(json.dumps(entry, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n")
    meta.write_text(json.dumps(metadata(lock), ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    stats_path.write_text(json.dumps(dict(stats), ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(json.dumps(dict(stats), ensure_ascii=False, indent=1), file=sys.stderr)
    if args.normalize_only:
        return 0
    vocab = ["swift", "run", "-c", "release", "--package-path", str(REPO_ROOT), "--scratch-path", str(args.scratch_path),
             "neoanki-vocab"]
    subprocess.run(vocab + ["compile", "--input", str(jsonl), "--metadata", str(meta), "--output", str(output)], check=True)
    subprocess.run(vocab + ["validate", "--pack", str(output)], check=True)
    print(f"Pack ready: {output}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
