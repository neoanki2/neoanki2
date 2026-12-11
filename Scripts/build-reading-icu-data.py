#!/usr/bin/env python3
"""Cut the ICU data NeoAnkiReading bundles out of an official ICU data package.

Reading Mode needs ICU's word and sentence break rules, the dictionaries that
dictionary-based word breaking uses (cjdict for Chinese and Japanese, and those for Thai,
Lao, Khmer, and Burmese), and the NFKC data the Chinese/Japanese engine normalizes with;
nothing else (Sources/CNeoAnkiICU/README.md). This copies those items,
unchanged, from `icudt<version>l.dat` (icu4c-<version>-data-bin-l.zip, from
https://github.com/unicode-org/icu/releases) into a smaller common-data package of the
same format, which Sources/CNeoAnkiICU embeds.

  python3 Scripts/build-reading-icu-data.py icudt78l.dat Sources/CNeoAnkiICU/data/neoanki-icu.dat
  python3 Scripts/build-reading-icu-data.py icudt78l.dat --list   # what the package holds
"""
import fnmatch
import struct
import sys

# brkitr/*.res are the per-locale break iterator resources (root and locale tailorings);
# the rule files and dictionaries are listed explicitly.
KEEP = [
    "brkitr/*.res",
    "brkitr/word.brk", "brkitr/word_POSIX.brk", "brkitr/sent.brk", "brkitr/sent_el.brk", "brkitr/char.brk",
    # Dictionary-based word breaking: Chinese and Japanese; Thai, Lao, Khmer, and Burmese.
    "brkitr/cjdict.dict", "brkitr/thaidict.dict", "brkitr/laodict.dict", "brkitr/khmerdict.dict", "brkitr/burmesedict.dict",
    "nfkc.nrm",
]


def read(path):
    data = open(path, "rb").read()
    header_size, magic1, magic2 = struct.unpack_from("<HBB", data, 0)
    if (magic1, magic2) != (0xDA, 0x27) or data[4 + 8:4 + 12] != b"CmnD" or data[4 + 4] != 0:
        sys.exit(f"{path} is not a little-endian ICU common data package")
    toc = header_size
    (count,) = struct.unpack_from("<I", data, toc)
    entries = [struct.unpack_from("<II", data, toc + 4 + 8 * i) for i in range(count)]
    items = []
    for index, (name_offset, data_offset) in enumerate(entries):
        end_name = data.index(b"\0", toc + name_offset)
        name = data[toc + name_offset:end_name].decode("ascii")
        end = toc + entries[index + 1][1] if index + 1 < count else len(data)
        items.append((name, data[toc + data_offset:end]))
    return data[:header_size], items


def write(header, items, path):
    names = [name.encode("ascii") + b"\0" for name, _ in items]
    toc_size = 4 + 8 * len(items)
    strings = b"".join(names)
    offset = toc_size + len(strings)
    offset += -offset % 16
    entries, body, name_offset = [], b"", toc_size
    for (name, item), encoded in zip(items, names):
        entries.append((name_offset, offset + len(body)))
        name_offset += len(encoded)
        body += item + b"\0" * (-len(item) % 16)
    toc = struct.pack("<I", len(items)) + b"".join(struct.pack("<II", *entry) for entry in entries)
    padding = b"\0" * (-(toc_size + len(strings)) % 16)
    with open(path, "wb") as output:
        output.write(header + toc + strings + padding + body)


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    header, items = read(sys.argv[1])
    if sys.argv[2] == "--list":
        for name, item in items:
            print(f"{len(item):>10}  {name}")
        return
    prefix = items[0][0].split("/")[0] + "/"
    kept = [(name, item) for name, item in items
            if any(fnmatch.fnmatchcase(name[len(prefix):], pattern) for pattern in KEEP)]
    missing = [pattern for pattern in KEEP if not any(fnmatch.fnmatchcase(name[len(prefix):], pattern) for name, _ in kept)]
    if missing:
        sys.exit(f"missing from {sys.argv[1]}: {missing}")
    write(header, sorted(kept), sys.argv[2])
    print(f"{len(kept)} items, {sum(len(item) for _, item in kept)} bytes")


if __name__ == "__main__":
    main()
