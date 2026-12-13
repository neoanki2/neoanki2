# Offline Ukrainian vocabulary sources

This catalog is the Ukrainian acceptance-test dataset for NeoAnki's generic,
offline vocabulary pipeline. It is not application data and is not shipped in
the repository. The downloader performs network access only as an explicit
developer/deck-author preparation step; vocabulary lookup can use the resulting
files without a network connection.

Run:

```sh
Tools/VocabularySources/download-ukrainian.sh
```

The default destination is `.local/vocab-sources/ukrainian/`, which is ignored
by Git. Use `--destination PATH` to select a different location. Normal runs use
the tracked [`ukrainian-sources.lock.json`](ukrainian-sources.lock.json), verify
every existing or newly downloaded byte against its locked size and SHA-256,
and check out Git sources at exact detached commits. They never silently follow
a moving branch or `latest` URL.

The script validates every compressed archive, verifies the Wiktionary dump
against Wikimedia's locked SHA-1 manifest, reports Git LFS pointers, checks
available disk space and source-size caps, and writes a local `inventory.tsv`
with exact logical byte counts, Git commits, SHA-256 content digests, and source
URLs. An interrupted `.part` download can resume; a completed mismatch stops
with an error instead of being silently blessed.

## English and Japanese packs with English meanings

Use Open English WordNet for English definitions, usage examples, attested
forms, and IPA. Use the JMdict example edition for Japanese spellings,
readings, English glosses, and Japanese examples linked to a dictionary sense.
The Japanese Tatoeba exports supply sentence-owner attribution and CC0
information. Examples retain their source links and use their exact surface
form when it occurs once.

Each JMdict entry's frequency is its count in the NINJAL BCCWJ short-unit word
frequency list (`--bccwj`; 100 million words of written Japanese): the count of
each kanji spelling with the readings JMdict pairs with it, in the entry's parts
of speech (付く read つく: 44,047; 吐く read つく: 1,471; 履く with its variant 穿く: 3,145).
Affix uses do not count for a word that is more than an affix: 性 has 3,660 uses
as a noun, and the 75,759 of the suffix 〜性 are left out. Each reading and
variant form also carries its own count as a `frequency` trait, credited only to
that reading: 涙's 6,050 uses are all read なみだ, so its reading なんだ has none,
and BCCWJ files 向う under 向こう, so the variant itself has none. A katakana
reading (キる of 切る) is the same BCCWJ row as its hiragana one and counts once.

BCCWJ lists some words usually written in kana under the kana (然う as そう,
副詞), so those entries and entries without kanji count their kana as lemmas;
kana verbs and adjectives are left out of that, because BCCWJ's kana つく is any
of several verbs. A kana group of a kanji entry (きょう of 今日) counts its
readings with the entry's kanji. BCCWJ also files some words under another
lemma: its 返る (24,094) counts 帰る, which it does not list under any reading.
An entry BCCWJ lacks so, which JMdict ranks above the most frequent matched
entry with the same reading, part of speech, and conjugation (帰る's priority
score 24 over 返る's 19; 替える, an ichidan verb, takes 変える's count, not 返る's),
takes that entry's count, and the ranking's other evidence decides
between them. Any other entry the list does not match (the kana entry いい, which
BCCWJ files under 良い) takes the median count of the matched entries with the
same JMdict priority score: 8 for each of `news1`, `ichi1`, `spec1`, `gai1`, 4
for each second-tier tag, and `49 - NN` for the newspaper band `nfNN`. Without
`--bccwj`, the priority score itself is the frequency.

Reading Mode adds the logarithm of the spelling's count to put common words
before rare homophones (ついた → 付く, ねられそう → 寝る, かえる → 帰る), and the
pack's frequency bands rank Japanese words from most to least frequent. BCCWJ counts
a word however it is written, so for a kana spelling a noun that JMdict does not
mark usually written in kana counts a 32nd of its count (おや is the
interjection, not 親), and a noun that takes する, a Sino-Japanese compound, a
32nd again (きのう is 昨日, not 機能). Numerals are often written in kana and are
left out of that (みつ: 三つ). A verb's or adjective's count covers all its
forms, so for one spelling it counts a quarter (みつ is not 満つ, which BCCWJ
mostly counts as 満たない). Packs whose
frequencies are priority scores (at most 80) still work: the score is capped at
one first-tier tag, as before. Packs without frequencies rank homophones only by
JMdict's other notes and often pick a rare one (だれ as the dipping sauce rather
than 誰), so rebuild them with the commands below.

**BCCWJ license.** The frequency list is © National Institute for Japanese
Language and Linguistics (NINJAL), "Balanced Corpus of Contemporary Written
Japanese (BCCWJ) short-unit word frequency list, version 1.0",
<https://doi.org/10.15084/00003218>, distributed under CC BY-NC-ND 3.0 and free
for research and educational use. A pack built with `--bccwj` carries
NC-licensed derived data: record that in its license, as the command below does,
and do not use such a pack commercially.

| Local input | Source | SHA-256 of the verified snapshot |
| --- | --- | --- |
| `english/english-wordnet-2025.xml.gz` | [Open English WordNet 2025](https://en-word.net/static/english-wordnet-2025.xml.gz) | `9ca6d1dcb75f822fdd66617f7d9da48142ace38dd544d6ad5e2feca1674ad3fe` |
| `japanese/JMdict_e_examp.gz` | [JMdict example edition](https://www.edrdg.org/pub/Nihongo/JMdict_e_examp.gz), November 27, 2026 | `bbb29cd085e090f93aeafdcfa5a9d7a35dd0b2d9bdd47151da861cf3860f9672` |
| `japanese/jpn_sentences_detailed.tsv.bz2` | [Tatoeba sentence details](https://downloads.tatoeba.org/exports/per_language/jpn/jpn_sentences_detailed.tsv.bz2) | `7725f5e04795db081c20d615a66a79780e77df1577c088074bfe72a477dab543` |
| `japanese/jpn_sentences_CC0.tsv.bz2` | [Tatoeba CC0 sentences](https://downloads.tatoeba.org/exports/per_language/jpn/jpn_sentences_CC0.tsv.bz2) | `39e6768de61f901a0904d9e74e554772d4e12286121ec3e2c6bd5307ce543465` |
| `japanese/BCCWJ_frequencylist_suw_ver1_0.zip` | [BCCWJ short-unit word frequency list 1.0](https://repository.ninjal.ac.jp/record/3234/files/BCCWJ_frequencylist_suw_ver1_0.zip), NINJAL, CC BY-NC-ND 3.0; the TSV inside is `abdc1e9b1a4618cd4662f4d1469e62cab082167afb526267da4c7919d8d69801` | `4e082faa51bedb77b69003358b55278c6736fd32124fc38a93b1b125c64834ba` |

The English adapter also reads the committed English usage data in
`data/english/` (made by `Scripts/generate-english-usage-data.py`; sources,
checksums, and licenses are in its `manifest.json` and `NOTICE.txt`):

- Each lowercase entry's canonical form gets the traits `neoanki.usageCount`
  and `neoanki.senseTagCount`. The first is the lemma's count in that part of
  speech in the OANC written word list by Lingevo; the second is its Princeton
  WordNet 3.1 SemCor tag count, which breaks ties. Reading Mode ranks
  homographs by them (*come*: the verb, 4,067 uses, before the noun, 36). They
  are traits, not `frequency`, so they don't change the pack's frequency bands.
- Senses that name a letter of an alphabet are labelled `letter`.
- 8,663 archaic, obsolete, or dated spellings from English Wiktionary (via
  Kaikki.org) become `variant` forms of their Open English WordNet word, each
  with its Wiktionary provenance: *develope* → *develop*, *to-morrow* →
  *tomorrow*. This data is share-alike (CC BY-SA 4.0), so a pack built with it
  names that license, as the command below does.

Pass `--no-english-data` to build an Open English WordNet pack without them.

Place the inputs under `.local/vocab-sources/` and normalize them locally.

```sh
python3 Tools/VocabularySources/normalize_learning_dictionaries.py wordnet \
  --input .local/vocab-sources/english/english-wordnet-2025.xml.gz \
  --output .local/vocab-packs/english-wordnet.jsonl
python3 Tools/VocabularySources/normalize_learning_dictionaries.py jmdict \
  --input .local/vocab-sources/japanese/JMdict_e_examp.gz \
  --tatoeba-details .local/vocab-sources/japanese/jpn_sentences_detailed.tsv.bz2 \
  --tatoeba-cc0 .local/vocab-sources/japanese/jpn_sentences_CC0.tsv.bz2 \
  --bccwj .local/vocab-sources/japanese/BCCWJ_frequencylist_suw_ver1_0.zip \
  --output .local/vocab-packs/japanese-jmdict.jsonl

swift run neoanki-vocab compile --input .local/vocab-packs/english-wordnet.jsonl \
  --output .local/vocab-packs/English-WordNet-2025.neovocab \
  --id oewn.en.2025 --title 'English → English — Open English WordNet 2025' \
  --language en --capability lexicon --capability corpus --capability morphology --capability pronunciation \
  --source-id open-english-wordnet --source-name 'Open English WordNet, OANC, SemCor and Wiktionary' \
  --attribution 'Open English WordNet Community, derived from Princeton WordNet; usage counts from the OANC word list by Lingevo and Princeton WordNet 3.1 SemCor; archaic spellings from Wiktionary contributors via Kaikki.org' \
  --license 'Open English WordNet CC BY 4.0; usage counts from the OANC written word list by Lingevo (unrestricted use) and Princeton WordNet 3.1 SemCor counts (WordNet 3.1 license); archaic spellings from English Wiktionary via Kaikki.org, CC BY-SA 4.0 and GFDL' \
  --source-url https://en-word.net/downloads
swift run neoanki-vocab compile --input .local/vocab-packs/japanese-jmdict.jsonl \
  --output .local/vocab-packs/Japanese-English-JMdict.neovocab \
  --id edrdg.jmdict.ja-en --title 'Japanese → English — JMdict with examples' \
  --language ja --capability lexicon --capability corpus --capability morphology --capability frequency \
  --source-id edrdg-jmdict --source-name 'JMdict, Tatoeba and BCCWJ' \
  --attribution 'Electronic Dictionary Research and Development Group (EDRDG), with Tatoeba contributors; word frequencies from the BCCWJ frequency list, National Institute for Japanese Language and Linguistics (NINJAL)' \
  --license 'JMdict CC BY-SA 4.0; Tatoeba per-sentence terms; BCCWJ frequency list CC BY-NC-ND 3.0, free for research and educational use' \
  --source-url https://www.edrdg.org/wiki/index.php/JMdict-EDICT_Dictionary_Project
```

Use **English** for the meaning language with either pack. In Chrome, choose
the study language when starting Reading Mode. Its pack setting can select
the matching pack, and Reading Mode can also find definitions in other
installed packs for the chosen study language.

## Build an offline pack from the local Kaikki artifact

The repository now includes a language-neutral Kaikki normalizer and the
`neoanki-vocab` Swift CLI. Neither command below downloads anything:

```sh
mkdir -p .local/vocab-packs

python3 Tools/VocabularySources/normalize_kaikki.py \
  --input .local/vocab-sources/ukrainian/archives/kaikki.org-dictionary-Ukrainian.jsonl.gz \
  --output .local/vocab-packs/kaikki-uk.jsonl \
  --language uk \
  --definition-language en \
  --tatoeba .local/vocab-sources/ukrainian/archives/tatoeba-ukr-sentences.tsv.bz2 \
  --tatoeba-language ukr \
  --tatoeba-max-examples 3 \
  --strip-combining-codepoint U+0301

swift run neoanki-vocab compile \
  --input .local/vocab-packs/kaikki-uk.jsonl \
  --output .local/vocab-packs/Kaikki-Ukrainian.neovocab \
  --id kaikki.wiktionary.uk \
  --title "Kaikki / English Wiktionary — Ukrainian" \
  --language uk \
  --capability lexicon \
  --capability pronunciation \
  --capability morphology \
  --capability corpus \
  --source-id kaikki-wiktionary \
  --source-name "Kaikki.org extraction of Wiktionary" \
  --license "CC BY-SA and GFDL; verify upstream terms"

swift run neoanki-vocab validate \
  --pack .local/vocab-packs/Kaikki-Ukrainian.neovocab
```

The normalizer reads the input twice. Wiktionary stores many inflected and
alternative spellings as entries of their own whose senses only point at
another word ("locative singular of ліс", "alternative form of уже"). These
entries become forms of the entry they point to: kind `inflected` for form-of
links, `variant` for alt-of links, with the sense's tags as features and the
source page as provenance. Links are followed up to two levels (усі → увесь →
весь). Derivational links stay entries of their own: diminutives, endearing
and augmentative forms, participles, adverbial and passive forms, verbal
nouns, comparatives and superlatives, abbreviations, initialisms, acronyms,
clippings, ellipses, contractions, morphemes, and the female or male,
aspect-pair, possessive, and relational equivalents. An entry whose target is
missing is kept. Forms of a pronoun or determiner that is only archaic or
obsolete (сей) also keep their entry while their lemma gains them: ся names сей
but is mostly the detached reflexive particle, so it stays ambiguous. Forms of
other archaic words (вустами of вуста) merge as usual. `--keep-form-of-entries`
turns the merge off.

Personal-pronoun tables list every person's paradigm under each pronoun; only
the rows of the headword's own person, number, gender, and register are kept
(мене under я, not under ви). Romanizations keep kind `romanization` and get
language `und-Latn`, so Latin words do not match them as Ukrainian.

`ukrainian_morphology.py` extracts a form → lemma and part-of-speech table from
the `ua.net.nlp:morfologik-ukrainian-search` jar on Maven Central (VESUM, from
the dict_uk project). The jar is Apache 2.0, but the VESUM data is CC BY-NC-SA
4.0: the table is for local, non-commercial measurement only, must be written
outside the repository, and records its source and licenses beside it. No
committed fixture uses it: on the reading corpus it would give a dictionary
form to only 5 of the 431 words the Kaikki pack leaves without one, because
their lemmas are missing from Kaikki.

## Build the supplemental Ukrainian source stack

The locked StarDict bundle can also produce two compact local packs: exact
Ukrainian SUM-11 definitions/stressed headwords and Russian headwords indexed by
their exact Ukrainian translation spans. The same build creates an
automation-owned read-only cache for the full stress/heteronym dictionaries and
UberText frequency data:

```sh
Tools/VocabularySources/build-ukrainian-offline-packs.sh
```

The StarDict adapter keeps definition paragraphs and separates inflection
endings from meanings. It preserves numbered senses individually. Entry
provenance stores the exact StarDict byte offset and length. The pack manifest
stores the locked source URL, terms, and database digest. Russian lookup results
are candidates. When multiple headwords are plausible, the caller must let the
learner choose.

The stress/frequency cache is not a NeoAnki library database and must never be
placed inside NeoAnki's managed pack directory. It is a reproducible local index
of the locked source snapshot.

### Build the СУМ-11 pack with literary examples

Run the local build with the locked StarDict archive and UniMorph data in place.

```sh
Tools/VocabularySources/build-ukrainian-offline-packs.sh --sum11-examples
```

Import `.local/vocab-packs/SUM11-Ukrainian-Examples.neovocab` in NeoAnki2.
For Chrome Reading Mode, select **СУМ-11 — Ukrainian with examples (v5)** in the
companion's settings. The pack retains sense-linked quotations, source
citations as printed in the dictionary, and exact Cloze targets that can be
resolved through the Ukrainian forms index. Keep the source data and the pack
for personal local use.

### Add Ukrainian inflections to a definition pack

Use the locked UniMorph `ukr.xz` file to add VESUM forms to a local SUM‑11
pack. The adapter joins attested forms to existing headwords and preserves
the original meanings, examples, and pronunciation data. For example,
the resulting pack can look up `пагорків` under `пагорок` offline. The optional
supplement adds sourced headwords missing from SUM‑11, such as `млость`, and
the same adapter adds their attested inflections.

```sh
python3 Tools/VocabularySources/enrich_ukrainian_inflections.py \
  --base-pack .local/vocab-packs/SUM11-Ukrainian.neovocab \
  --forms .local/vocab-sources/ukrainian/github/unimorph-ukr/ukr.xz \
  --supplement Tools/VocabularySources/ukrainian-supplement.jsonl \
  --output .local/vocab-packs/sum11-with-vesum.jsonl
```

Compile the resulting JSONL with `neoanki-vocab compile` using a distinct pack
ID, language `uk`, and the `lexicon`, `pronunciation`, and `morphology`
capabilities. Each added form retains its UniMorph record reference. Include
the VESUM attribution and CC BY-NC-SA 4.0 terms alongside the SUM‑11 source
terms in the pack metadata. Keep this combined pack for personal local use.

Kaikki's Ukrainian extract comes from English Wiktionary, so its glosses are
English. The normalizer preserves this as definition language `en`; it does not
pretend they are Ukrainian definitions. Tatoeba enrichment is token-based rather
than sense-disambiguated, so generated examples must remain author-reviewed. It
keeps exact cloze spans and per-sentence Tatoeba provenance. See
[`docs/OFFLINE_VOCABULARY.md`](../../docs/OFFLINE_VOCABULARY.md) for the format
and adapter behavior.

Updating upstream data is a separate, explicit two-phase operation:

```sh
Tools/VocabularySources/download-ukrainian.sh \
  --refresh-lock \
  --destination .local/vocab-sources/ukrainian-refresh-YYYY-MM-DD
```

Refresh mode requires an empty directory, leaves the current snapshot and
tracked lock untouched, and writes `ukrainian-sources.lock.candidate.json` next
to the candidate data. Review data, format, provenance, license, and size
changes before intentionally replacing the tracked lock. Some upstreams do not
publish immutable historical URLs, so the lock guarantees fail-closed
verification; it cannot guarantee that a moving upstream will retain old bytes
for a future first-time download.

These artifacts are not themselves `.neovocab` packs. A source adapter must
normalize selected records to `LexicalEntry` JSONL, preserve per-record
provenance, and then invoke `VocabularyPackCompiler`. Raw wikitext, StarDict,
DSL, VESUM, and corpus files cannot be selected directly in NeoAnki.

## Downloaded inventory

Retrieval date: **2026-07-31**. Locked logical payload: **955,684,791 bytes**.
The present snapshot occupies approximately **1.0 GiB**; `.git` metadata and
filesystem allocation make installed size environment-dependent.

### Archives and individual files

| Local artifact | Exact source URL | Bytes | SHA-256 |
|---|---|---:|---|
| `ukwiktionary-latest-pages-articles.xml.bz2` | `https://dumps.wikimedia.org/ukwiktionary/20260701/ukwiktionary-20260701-pages-articles.xml.bz2` | 16,524,566 | `9dacc408065a68ee7c013f891120b3149a122c7b0dd49d03e731e5121d655afa` |
| `ukwiktionary-latest-sha1sums.txt` | `https://dumps.wikimedia.org/ukwiktionary/20260701/ukwiktionary-20260701-sha1sums.txt` | 3,680 | `67006a1799e1f4781896c82fb96ba7530c73fe284519ab2bbff0e5975f20b268` |
| `kaikki.org-dictionary-Ukrainian.jsonl.gz` | `https://kaikki.org/dictionary/Ukrainian/kaikki.org-dictionary-Ukrainian.jsonl.gz` | 28,005,792 | `bfd9f0fa6e33eed01d260027ff3df08635f65ac59202f24ce7ee8c8e1c524c1f` |
| `tatoeba-ukr-sentences.tsv.bz2` | `https://downloads.tatoeba.org/exports/per_language/ukr/ukr_sentences.tsv.bz2` | 1,993,125 | `c9c469b4bef33475526c76e9693a846fb83a498d48d8eb31005a5f924ae90e53` |
| `tatoeba-ukr-sentences-CC0.tsv.bz2` | `https://downloads.tatoeba.org/exports/per_language/ukr/ukr_sentences_CC0.tsv.bz2` | 7,887 | `194ae135aafe303a2350909455b909d8e31341170e9d2b7f9a6956f0a1d4e267` |
| `leipzig-ukr-news-2020-1M.tar.gz` | `https://downloads.wortschatz-leipzig.de/corpora/ukr_news_2020_1M.tar.gz` | 197,202,391 | `d384692acbd7fe72409d53b92f1dd00feb48447c0a61158b560e6613079e6b5a` |
| `ubertext-2-frequency.csv.xz` | `https://lang.org.ua/static/downloads/ubertext2.0/dicts/ubertext_freq.csv.xz` | 89,035,796 | `407f0c0babbea71f6910dc31fee67bd2dfc9644d4278322acd834322d73536c3` |
| `Stardict.Ukr.zip` | `https://github.com/bakustarver/ukr-dictionaries-list-opensource/releases/download/0.1/Stardict.Ukr.zip` | 56,417,949 | `3e2fb0b5a8da41efcaaf2cf60c8e13f02b1150b3232acd29dff7cecdedba15f3` |
| `ABBYY.Lingvo.DSL.Ukr.zip` | `https://github.com/bakustarver/ukr-dictionaries-list-opensource/releases/download/0.1/ABBYY.Lingvo.DSL.Ukr.zip` | 93,437,034 | `0c63dad301370853e4ade8710935cfd0074da744b7b9f55cbf2013b2a06902bb` |
| `ukrainian_mfa.dict` | `https://github.com/MontrealCorpusTools/mfa-models/releases/download/dictionary-ukrainian_mfa-v3.0.0/ukrainian_mfa.dict` | 3,267,130 | `1e50679f37d3ed96c1e574fa6fce4c68cba00a9d91541306c32185a1f523e272` |
| `ukrainian_mfa-g2p-v3.0.0.zip` | `https://github.com/MontrealCorpusTools/mfa-models/releases/download/g2p-ukrainian_mfa-v3.0.0/ukrainian_mfa.zip` | 6,556,256 | `f5371a905e4eae3bab1593994efbe8ec30a9e9dd530d38a6a0dc52c0318502c1` |
| `frequencywords-uk-50k.txt` | `https://api.github.com/repos/hermitdave/FrequencyWords/contents/content/2018/uk/uk_50k.txt?ref=525f9b560de45753a5ea01069454e72e9aa541c6` | 887,259 | `881686fe66a168b79f6a9ee2f6cbbf944cfb12bfb7040913ef535cb29bd86ec9` |
| `frequencywords-uk-full.txt` | `https://api.github.com/repos/hermitdave/FrequencyWords/contents/content/2018/uk/uk_full.txt?ref=525f9b560de45753a5ea01069454e72e9aa541c6` | 5,560,013 | `bfa15b3512a41771ac8ecf47f5ef8314badb76f867fb9a6afbb409265b41709f` |
| `freedict-database.json` | `https://freedict.org/freedict-database.json` | 568,521 | `08078a2c28bb06dac716ca4b0e785621ed8bfde7c0a4aac15236c3279e2ca060` |

### Git datasets

Each worktree is detached at its locked commit. The content digest is SHA-256
over sorted, relative-path file checksums, excluding `.git`. `Bytes` below are
exact logical worktree bytes, not allocated disk blocks and not Git history.

| Repository | Commit | Bytes | Content SHA-256 |
|---|---|---:|---|
| `https://github.com/brown-uk/corpus.git` | `0665e895834c6a20acb1b48e58ba07e149c31f32` | 76,330,480 | `5840e11d8996af6107a644ca85f5444f70532aef3e95e54b687a8b102e9b57d9` |
| `https://github.com/lang-uk/ipa-uk.git` | `e7fc944faca090ca985d5ca09a24c59154d9dea1` | 2,013,266 | `13df5f6d1639cadc01f85cb7c1ad4ca2f8749624cfce298274e598b51413f1e4` |
| `https://github.com/lang-uk/wordnet.git` | `22faf275aeebfcb07b760350f22e1ba90d930728` | 22,396,769 | `7917cd91fd003db3868aa3e7e09a00ac13e351939c52a9cf97132aac80a82976` |
| `https://github.com/UniversalDependencies/UD_Ukrainian-IU.git` | `21f641ba6109044ce9aafd4b2cbfa20a4ac6e479` | 17,524,942 | `82d42ad0f73084bce48cb2c13cc5c8ead929061db158741801ef8bab137a013a` |
| `https://github.com/UniversalDependencies/UD_Ukrainian-ParlaMint.git` | `7d3fcb7e207e3d36fec4d5f27070a23db2b9a996` | 10,456,570 | `3902f154e8aa71cb1a670742af24c371aa7393b1b84e503baf66b17f054fe88e` |
| `https://github.com/lang-uk/ukrainian-heteronyms-dictionary.git` | `88f6a917a989b140332b8a573443de1918499acd` | 2,267,526 | `220d3417224feafc76082aa33ccade38d4b1a0cc9a08fdc890baa1f3f333b0ca` |
| `https://github.com/lang-uk/ukrainian-tts-preprocessing.git` | `f090a78a2a03fe94840013baafd6073a25dffa47` | 12,907,787 | `eff0cb7a4821688fc61daeebbab64435fbf4f5f6bfd0670fe2b541059fdbb7c4` |
| `https://github.com/lang-uk/ukrainian-word-stress.git` | `541d33edf89042913006c50968f91fd48a2b71db` | 12,644,613 | `97110007c4528de5b0378906dfaf8f3b5e8ed5dc58d3dcbec5f1d88b2080e71e` |
| `https://github.com/lang-uk/ukrainian-word-stress-dictionary.git` | `92544220a49018dc560d13c82cb8088f511f720b` | 72,013,594 | `2093f88cae04dd8d23006eeae76923c060c700ef934368070803a30f3b7fa040` |
| `https://github.com/hdaSprachtechnologie/ukrajinet.git` | `a0d5437bb2d9438093756f85f3c1439be12c3692` | 175,925,301 | `95cd8e52c9f1c9697fca63e3b5beb1f40a789f1b67bab93ed0abc26b4cfff91e` |
| `https://github.com/unimorph/ukr.git` | `d7d0284e926b7d4947c52aaafd1d7f8a40a2dec0` | 25,242,369 | `fc658910b3c949af675b357dc21d7bb32c73040c77bec6009867042d5edfd103` |
| `https://github.com/brown-uk/dict_uk.git` (VESUM) | `5bb6e49693c55b7634e430fae14720aebe5a33d3` | 26,494,175 | `0d24cefa114dab3ba70954a1cafd4095d92d2f460528193b5baabc248c9d63b6` |

## Capabilities, formats, and provenance

All lexical languages are Ukrainian (`uk`/`ukr`) unless a second language is
listed. Licenses are recorded for provenance, not used here as a download
filter. A future distributable pack must perform its own license review.

| Source | Capability and format | License/provenance notes |
|---|---|---|
| Ukrainian Wiktionary dump | Ukrainian-language definitions, forms, etymology, pronunciation templates and examples; MediaWiki XML + wikitext | Wikimedia/Wiktionary content terms, primarily CC BY-SA; individual contributions and embedded material can have additional attribution requirements. |
| Kaikki Ukrainian extract | Ukrainian entries extracted from **English** Wiktionary: English glosses, forms, IPA, pronunciation metadata and occasional examples; JSONL | Derived from Wiktionary by Wiktextract; Wiktionary CC BY-SA/GFDL provenance. This is complementary, not a Ukrainian-definition replacement. |
| StarDict/DSL bundle | SUM-11 Ukrainian definitions; English–Ukrainian Balla; Ukrainian Wiktionary; Hrinchenko; phraseological, foreign-word and terminology dictionaries; StarDict and ABBYY DSL | Mixed and incompletely declared licenses. Treat each contained dictionary as a separate provenance unit. Personal-use availability does not imply redistribution rights. |
| Stress dictionary | 2,931,548 lines of stressed wordforms using combining acute `U+0301`; UTF-8 text | Derived from ULIF “Dictionaries of Ukraine”; repository has no declared license. |
| Heteronyms dictionary | 37,354 headword-to-stress-variant records; TSV | Derived from ULIF by Oleksii Syvokon; repository has no declared license. |
| `ukrainian-word-stress` | Offline trie and context-aware stress code; Python/marisa-trie data | Code MIT; lexical-data provenance traces to the stress dictionary above. Dictionary mode is offline. Default contextual mode can download about 500 MB of Stanza models and must not be invoked by an offline adapter without a preinstalled local model. |
| `ipa-uk` | Deterministic Ukrainian stressed-text to IPA conversion; Python | MIT; algorithm ported from Ukrainian Wiktionary's pronunciation module. |
| Ukrainian TTS preprocessing | Stress model integration, phonemizer, and 1,026 manually annotated benchmark sentences; Python/CSV/model metadata | Apache-2.0 repository. The locked worktree intentionally contains a 133-byte Git LFS pointer for the 39,433,575-byte `voa_stressed_cleaned_data.csv`; that training file is **not downloaded**. The default processor calls Hugging Face without a local model path, so it is quarantined from offline runtime use. |
| MFA dictionary and G2P | Word-to-phone pronunciations and an offline grapheme-to-phoneme FST; MFA dictionary/ZIP | CC BY 4.0. Intended for alignment, but useful as a generic pronunciation representation. |
| VESUM (`dict_uk`) | Lemmas, paradigms, POS, grammatical features and generated forms; source lists/rules | Dictionary data CC BY-NC-SA 4.0; generator code GPL-3.0-or-later. |
| UniMorph Ukrainian | VESUM conversion plus a Wiktionary-derived paradigm file; TSV/XZ | VESUM conversion CC BY-NC-SA 4.0; Wiktionary file CC BY-SA 3.0. |
| Tatoeba Ukrainian | 188,659 example sentences; TSV/BZip2 | Main export CC BY 2.0 FR. The separately published `_CC0` file is only 393 rows, so it is a high-confidence licensing subset rather than broad coverage. User/date attribution columns differ between files. |
| UD Ukrainian IU | About 7,060 manually annotated sentences/122K tokens with lemmas, POS and morphology; CoNLL-U | CC BY-NC-SA 4.0. |
| UD Ukrainian ParlaMint | Ukrainian parliamentary examples with manually checked lemmas/morphosyntax; CoNLL-U | CC BY-SA 4.0; source transcripts include parliamentary provenance. |
| Brown Ukrainian corpus | Balanced, curated Ukrainian text fragments usable for example extraction; plain text | CC BY-NC-SA 4.0. Per-text source metadata remains relevant. |
| Leipzig Ukrainian News 2020 1M | One million shuffled news sentences, source map, word frequencies and co-occurrence tables; TSV-like text in TAR/GZip | Leipzig download terms state downloadable text corpora are CC BY; source sentences originated in news material and retain source metadata. |
| UberText 2 frequency dictionary | Lemma/POS counts, document counts and normalized frequency; CSV/XZ | Statistical derivative of the mixed-source UberText 2 corpus. The project describes fair-use/scientific-analysis conditions for some source text; review before redistribution. |
| FrequencyWords Ukrainian | Surface-word frequencies from OpenSubtitles 2018; plain `word count` text | Content CC BY-SA 4.0; generator code MIT. |
| Ukrajinet | Ukrainian WordNet definitions, lemmas, synsets and relations; WN-LMF XML | XML declares CC BY-SA 4.0; built from Ukrainian physics dictionaries plus an automatic Open English WordNet translation. |
| `lang-uk/wordnet` | Ukrainian WordNet research artifacts and extracted relation candidates; CSV/JSON/notebooks | No repository-wide license declared. Experimental rather than production-authoritative. |
| FreeDict catalog | Machine-readable catalog of all current FreeDict releases; JSON | No Ukrainian (`ukr`) source or target dictionary was present on 2026-07-31. The catalog is retained so this negative result is auditable and recheckable. |

## Practical adapter order for Ukrainian card building

1. Use SUM-11 from the StarDict bundle or Ukrainian Wiktionary for
   Ukrainian-language definitions and examples.
2. Resolve lemma and the sentence's actual inflected form with VESUM. UniMorph
   is a simpler interchange alternative.
3. Add a pronunciation representation from the stress dictionary; retain all
   variants for entries found in the heteronym table. Add IPA with `ipa-uk` or
   MFA phones as optional additional representations.
4. Prefer definition-attached examples; otherwise search Tatoeba, then the
   manually annotated UD corpora. Leipzig and Brown provide broader fallbacks.
5. Rank candidates with UberText lemma frequency; use FrequencyWords when only
   surface-form counts are needed.
6. Keep source identity and attribution on every normalized entry, sense,
   pronunciation and example. Do not flatten provenance when combining packs.

## Verification performed

- All BZip2, GZip, XZ, ZIP and TAR archives passed their native integrity tests.
- Archive integrity is not extraction authorization. Future adapters must reject
  absolute and parent paths, links, excessive entry counts, and excessive
  expanded sizes. The current ZIP/TAR members were separately scanned: no
  traversal paths or links were found, and expansion ratios were below 6.3x.
- The Wiktionary archive's SHA-1 matched Wikimedia's dated dump entry
  (`010480761e7c2e54d494d7b583e489f322a929c6`).
- Kaikki's first record parsed as JSON and contained word, form, sense and sound
  structures.
- Tatoeba full and CC0 exports yielded valid Ukrainian TSV records.
- Leipzig contained sentences, sources, words, inverse indexes and
  co-occurrence tables.
- UberText's CSV header and lemma/POS/count rows were inspected.
- The stress dictionary contained 2,931,548 records and returned the expected
  `застосува́…` forms; the heteronym table contained 37,354 records.
- VESUM contained the lemma `застосувати`; UniMorph produced tabular paradigms.
- Both UD corpora yielded sentence text and token-level CoNLL-U annotation.
- Ukrajinet opened as WN-LMF XML and declared its language and license.
- MFA dictionary rows and G2P model members were inspected.
- All repositories matched exact detached commits and content hashes. The one
  expected Git LFS pointer is locked and reported; any additional pointer fails
  verification.

## Large or unavailable sources not downloaded

| Source | Status and reason |
|---|---|
| Mozilla Common Voice Ukrainian 23 | Optional, about 2.55 GB. CC0 sentence audio is useful for listening cards but is not a word-pronunciation dictionary, requires accepting dataset conditions, and prohibits rehosting. Download manually from Mozilla Data Collective when needed. |
| Voice of America Ukrainian ASR corpus | Optional, about 15.1 GB/398 hours. Broadcast audio is valuable for speech research but disproportionate for word-card generation. |
| Full UberText 2 layers | Optional, from roughly 87 MB to 3.5 GB per layer. The compact 89 MB lemma-frequency dictionary was downloaded; use the source page to select a sentence/token layer only if Leipzig/UD/Brown are insufficient. |
| GRAC | Not downloaded. It is an excellent online corpus, but no supported bulk dataset download suitable for an offline adapter was found. |
| Lingua Libre/Wikimedia Commons Ukrainian pronunciation audio | Not downloaded. More than 16K individual Commons pronunciation files exist, but no verified Ukrainian bulk package was found; crawling individual files was intentionally avoided. |
| FreeDict Ukrainian dictionary | Not found in the current FreeDict API catalog. |
