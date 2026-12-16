#!/usr/bin/env python3
"""Download and verify the pinned sources of one language pack from its lock file.

    python3 Tools/VocabularySources/download_language_sources.py \
      --lock Tools/VocabularySources/spanish-sources.lock.json [--sources DIR] [--verify-only] [--pin]

A lock lists files by `path`, relative to the sources directory (`.local/vocab-sources` by default,
which Git ignores), so packs can share an input: the Spanish lock names the English Tatoeba
sentences the English pack already pins. Each file has a `url`, its exact `bytes` and `sha256`,
and a `validation` (`gzip`, `bzip2` or `text`) that is checked after download.

A normal run downloads only missing files, resumes an interrupted `.part`, and stops on any size
or SHA-256 mismatch instead of accepting new bytes. Kaikki and Tatoeba republish their exports at
the same URLs, so a mismatch usually means upstream moved on. `--pin` is the explicit refresh
step for a new or changed lock: it fills in `bytes` and `sha256` of entries that lack them (and
only those) from what it downloads, and rewrites the lock. Review the result before committing it.

Network access happens only here, never in the build.
"""

from __future__ import annotations

import argparse
import bz2
import gzip
import hashlib
import json
import os
import pathlib
import shutil
import sys
import urllib.request

REPO_ROOT = pathlib.Path(__file__).resolve().parents[2]
USER_AGENT = "NeoAnki2-vocabulary-sources/1 (offline pack builder)"
CHUNK = 1 << 20


def sha256(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(CHUNK), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate(path: pathlib.Path, kind: str) -> None:
    """Read a compressed file to its end, so a truncated or corrupt archive fails here."""
    opener = {"gzip": gzip.open, "bzip2": bz2.open}.get(kind)
    if opener is None:
        if kind != "text":
            raise ValueError(f"unknown validation {kind!r}")
        with path.open("r", encoding="utf-8") as source:
            for _ in iter(lambda: source.read(CHUNK), ""):
                pass
        return
    with opener(path, "rb") as source:
        for _ in iter(lambda: source.read(CHUNK), b""):
            pass


def download(url: str, destination: pathlib.Path, expected_bytes: int | None) -> None:
    """Download `url` to `destination` through a resumable `.part` file."""
    part = destination.with_name(destination.name + ".part")
    offset = part.stat().st_size if part.exists() else 0
    if expected_bytes is not None and offset > expected_bytes:
        part.unlink()
        offset = 0
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    if offset:
        request.add_header("Range", f"bytes={offset}-")
    with urllib.request.urlopen(request, timeout=120) as response:
        if offset and response.status != 206:
            offset = 0  # the server ignored the range: start over
        with part.open("ab" if offset else "wb") as output:
            shutil.copyfileobj(response, output, CHUNK)
    part.replace(destination)


def free_bytes(path: pathlib.Path) -> int:
    probe = path
    while not probe.exists():
        probe = probe.parent
    return shutil.disk_usage(probe).free


def run(lock_path: pathlib.Path, sources: pathlib.Path, *, verify_only: bool, pin: bool, minimum_free: int) -> int:
    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    files = lock["files"]
    missing_pins = [entry["path"] for entry in files if "sha256" not in entry or "bytes" not in entry]
    if missing_pins and not pin:
        sys.exit(f"{lock_path} has unpinned files (run with --pin to record them): {', '.join(missing_pins)}")
    needed = sum(entry.get("bytes", 0) for entry in files if not (sources / entry["path"]).is_file())
    if not verify_only and free_bytes(sources) - needed < minimum_free:
        sys.exit(f"Not enough free disk: {needed:,} bytes to download and {minimum_free:,} bytes to keep free.")
    changed = False
    for entry in files:
        path = sources / entry["path"]
        if not path.is_file():
            if verify_only:
                sys.exit(f"Missing: {path}")
            path.parent.mkdir(parents=True, exist_ok=True)
            print(f"Downloading {entry['url']}", file=sys.stderr)
            download(entry["url"], path, entry.get("bytes"))
        size, digest = path.stat().st_size, sha256(path)
        if "sha256" not in entry or "bytes" not in entry:
            entry["bytes"], entry["sha256"] = size, digest
            changed = True
        elif size != entry["bytes"] or digest != entry["sha256"]:
            sys.exit(f"Mismatch: {path} is {size:,} bytes with SHA-256 {digest}; the lock pins "
                     f"{entry['bytes']:,} bytes and {entry['sha256']}. Move it aside to download again.")
        validate(path, entry.get("validation", "text"))
        print(f"OK {entry['path']} {size:,} {digest}", file=sys.stderr)
    if changed:
        temporary = lock_path.with_name(lock_path.name + ".tmp")
        temporary.write_text(json.dumps(lock, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        os.replace(temporary, lock_path)
        print(f"Pinned new files in {lock_path}; review the change.", file=sys.stderr)
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--lock", required=True, type=pathlib.Path)
    parser.add_argument("--sources", type=pathlib.Path, default=REPO_ROOT / ".local" / "vocab-sources")
    parser.add_argument("--verify-only", action="store_true", help="Verify present files; download nothing")
    parser.add_argument("--pin", action="store_true", help="Record bytes and SHA-256 of files the lock does not pin yet")
    parser.add_argument("--minimum-free-gb", type=float, default=15.0, help="Free disk to keep (default 15 GB)")
    args = parser.parse_args(argv)
    return run(args.lock, args.sources, verify_only=args.verify_only, pin=args.pin,
               minimum_free=int(args.minimum_free_gb * 1e9))


if __name__ == "__main__":
    raise SystemExit(main())
