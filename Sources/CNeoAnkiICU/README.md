# CNeoAnkiICU

ICU 78.3's common library, built into NeoAnki2 for Reading Mode's word and sentence
boundaries (`ReadingSegmenter` in NeoAnkiReading). Its boundaries are the ones Chrome's
`Intl.Segmenter` gives, Japanese dictionary breaking included: over the reading corpus every
segment matches Node's ICU 78.3 (docs/testing/reading-parity.md). Apple's public tokenizers
(`CFStringTokenizer`, `NLTokenizer`) match only 72% of Japanese segments, and the system's
libicucore has no public SDK headers.

- `icu/common/` is `icu/source/common` from `icu4c-78.3-sources.tgz`
  (https://github.com/unicode-org/icu/releases/tag/release-78.3, MD5
  a7b736b570ef0e180c96a31715a00c78), `.cpp` and `.h` files only, unmodified.
  `icu/LICENSE` is the release's license (Unicode-3.0, with the dictionary data licenses);
  ThirdPartyNotices/ICU.txt and docs/user/third-party-notices.md reproduce it.
- `data/neoanki-icu.dat` holds only the break iterator rules, the word break dictionaries
  (Chinese/Japanese, Thai, Lao, Khmer, Burmese), and NFKC data, copied unchanged from
  `icudt78l.dat` in `icu4c-78.3-data-bin-l.zip` (MD5 4e1e7e1b75efda8fdbc9f98ca407d262) by
  `python3 Scripts/build-reading-icu-data.py icudt78l.dat Sources/CNeoAnkiICU/data/neoanki-icu.dat`.
  `neoanki_icu_data.c` links it in as ICU's common data (`#embed`), so ICU never reads files.
- Package.swift (`icuSettings`) builds it statically with the library suffix `_neoanki`:
  C functions are `ubrk_open_78_neoanki`, C++ lives in `namespace icu_78_neoanki`, and the
  data symbol is `icudt_neoanki78_dat`, so nothing meets the system's ICU.
- `include/CNeoAnkiICU.h` is the only interface Swift sees.

To update ICU, replace `icu/common` and `icu/LICENSE` from the new release, regenerate the
data from its `icudt<version>l.dat`, update the version in `neoanki_icu_data.c`'s comment and
this file, and run `swift test --filter NeoAnkiReadingTests`. The parity goldens are frozen
(docs/testing/reading-parity.md): update them by hand for any segment the new version changes.
