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
  --language en --host-language en --capability lexicon --capability corpus --capability morphology --capability pronunciation \
  --source-id open-english-wordnet --source-name 'Open English WordNet, OANC, SemCor and Wiktionary' \
  --attribution 'Open English WordNet Community, derived from Princeton WordNet; usage counts from the OANC word list by Lingevo and Princeton WordNet 3.1 SemCor; archaic spellings from Wiktionary contributors via Kaikki.org' \
  --license 'Open English WordNet CC BY 4.0; usage counts from the OANC written word list by Lingevo (unrestricted use) and Princeton WordNet 3.1 SemCor counts (WordNet 3.1 license); archaic spellings from English Wiktionary via Kaikki.org, CC BY-SA 4.0 and GFDL' \
  --source-url https://en-word.net/downloads
swift run neoanki-vocab compile --input .local/vocab-packs/japanese-jmdict.jsonl \
  --output .local/vocab-packs/Japanese-English-JMdict.neovocab \
  --id edrdg.jmdict.ja-en --title 'Japanese → English — JMdict with examples' \
  --language ja --host-language en --capability lexicon --capability corpus --capability morphology --capability frequency \
  --source-id edrdg-jmdict --source-name 'JMdict, Tatoeba and BCCWJ' \
  --attribution 'Electronic Dictionary Research and Development Group (EDRDG), with Tatoeba contributors; word frequencies from the BCCWJ frequency list, National Institute for Japanese Language and Linguistics (NINJAL)' \
  --license 'JMdict CC BY-SA 4.0; Tatoeba per-sentence terms; BCCWJ frequency list CC BY-NC-ND 3.0, free for research and educational use' \
  --source-url https://www.edrdg.org/wiki/index.php/JMdict-EDICT_Dictionary_Project
```

Use **English** for the meaning language with either pack. In Chrome, choose
the study language when starting Reading Mode. Its pack setting can select
the matching pack, and Reading Mode can also find definitions in other
installed packs for the chosen study language.

## NeoAnki English and Japanese–English dictionaries

The two packs above are the base of fuller ones that hold as much as the pinned
open sources offer:

- **NeoAnki English Dictionary** (`neoanki.dictionary.en-en`) merges English
  Wiktionary into Open English WordNet (`normalize_wiktionary_english.py`). A
  Wiktionary entry with the same word and part of speech adds IPA labelled by
  accent (UK (RP), US (General American), ...), enPR respellings, inflected and
  alternative forms with their grammatical tags, and every sense that does not
  repeat a WordNet definition, with its own examples and dated quotations; a
  repeated sense lends its examples to the WordNet sense instead. Words and parts
  of speech WordNet lacks become entries of their own: the pronoun *it*, the
  determiner *the*, the interjection *come*, proper nouns, phrases, affixes.
  Their OANC count for the matching tag is their usage-count trait, so Reading
  Mode ranks them as before, and a function word's own entry now gives its
  meaning. Form-of and alt-of entries (*came*: simple past of *come*;
  *develope*: archaic spelling of *develop*) become inflected and variant forms
  of the word they name, so a lookup gives that word's meanings. Proper nouns that only say what kind of name they are ("A
  surname.", "A town in Essex, England.") are left out to keep the pack within
  the 4 GB limit; Wiktionary records carry only their source and record IDs, and
  the manifest names every source's attribution and license. Kaikki's relation
  notes listed as examples ("Near-synonyms: lockkeeper, locktender") are dropped.

  A Wiktionary sense also repeats an OEWN sense when it paraphrases it
  (`english_senses.py`): one of its gloss parts is a synonym from that sense's
  synset with no other sense in OEWN (*portent*: "...; an omen." is OEWN's "a sign
  of something about to happen", whose synset holds *omen*; "a marvel; prodigy"
  stays a sense of its own, because *prodigy* is also a gifted child), or, for a
  word OEWN gives one sense, the whole gloss names that sense's hypernym (*mom*:
  "Mother."). A gloss that names two OEWN senses so is not merged. Within a part of
  speech, Wiktionary's obsolete, archaic, dated and rare senses follow its other
  senses (*may*: "To be able" before "To be strong"). Each sense lists examples
  with a cloze target first, then modern ones before early modern quotations
  (long s, "VV" for W, *liue* and *vnto* spellings, or a reference dated before
  1700); quoted text is never changed.

  A lowercase Wiktionary-only entry of an open part of speech takes SemCor's count
  of words tagged with that lemma and part of speech as its
  `neoanki.senseTagCount`, the evidence OEWN entries' counts come from, including
  tags of WordNet 1.6 senses that WordNet 3.0 dropped: SemCor tags *wherefore* as an
  adverb twice and never as a noun, so Reading Mode shows the adverb ("Why, for
  what reason") before the OEWN noun of "the whys and wherefores".

  More examples come only where their sense is known (`english_examples.py`):

  - **SemCor 3.0** sentences give each Open English WordNet sense the Brown Corpus
    words Princeton tagged with it by hand, up to three per sense and six in all
    (*poet*, *bombing*, phrasal verbs such as *take off* and *add up* when written
    together). OEWN sense IDs are escaped WordNet sense keys
    (`oewn-poet__1.18.00..` is `poet%1:18:00::`), so SemCor's WordNet 3.0 keys
    map directly; a key OEWN no longer has is skipped. A tag whose surface is not
    written like its lemma (as many words, capitals only for a capitalized entry)
    is skipped too: SemCor tags the blood groups "ABO" with *Abo*.
  - The **Princeton WordNet Gloss Corpus** tags words in WordNet 3.0 definitions
    by hand. A sense with no other example gets up to two definitions that use it,
    attributed to the defined word: *lagoon* — "an island consisting of a circular
    coral reef surrounding a lagoon" (definition of *atoll*). The corpus's usage
    examples carry only automatic tags of the synset's own words, which OEWN already
    shows, and are not used.
  - **Tatoeba** and **Wikipedia** sentences (the Leipzig Corpora Collection's
    `eng_wikipedia_2016_1M`) carry no sense, so up to three go only to an entry with
    one sense whose spelling no other sense in the pack shares, counting every
    entry's canonical and inflected and variant forms (the noun *felt* gets none:
    *felt* is also a form of *feel*). The spelling must occur once, as the entry
    writes it, and not inside a longer phrase the pack lists (*Blue Lagoon*).
    Plain text cannot tell a word's other uses apart, so these are left out:
    capitalized words and abbreviations (Wikipedia's *Arava* is an aircraft, the
    pack's a drug), a capitalized first word, spellings with digits ("on April 14"
    is a date, not the holiday), lowercase phrases ("Some fish fly.", "Does this
    insect bite?") and verb phrases (*run across* the street). Capitalized phrases
    (*Republican Party*) are matched. Wikipedia sentences have at most 30 words and
    no markup leftovers, and link their article.

  An entry without IPA takes the IPA of its spelling's other entries and of
  Wiktionary's form-of records of that spelling when they all agree (*few*;
  *bombing* from the verb form), else a CMUdict pronunciation converted to IPA with
  stress marks (`/ˌsɛɹənˈdɪpɪti/`), and a spelling OEWN and Wiktionary do not
  pronounce also takes Britfone's UK pronunciation, its stress marks moved from
  the vowel to the syllable's onset (`/ˈɔːɡəˌnaɪzd/`). Both follow the same rule:
  every variant for a spelling's only entry, else only a single variant, because
  the variants of a heteronym (*record*) belong to different parts of speech. No
  pronunciation is generated from spelling: a grapheme-to-phoneme guess is not
  reliable for English. Phrases and phrasal verbs keep only the IPA Wiktionary
  gives them, because joining their words' IPA would guess both the stress and the
  form of words such as *live* and *close*.

  Each lowercase word has one `frequency` on its most used entry: its total OANC
  written count over every tag or, for a word the OANC list lacks (*theatre*,
  *smartphone*, *lagoon*), the count wordfreq's estimate predicts in a sample of
  OANC's size (3.89 million tokens), so both share one scale and the frequency
  bands list them together. A spelling that is an inflected form of another
  lowercase entry (*putting*) gets none from wordfreq, which counts surface
  spellings and would credit it with the other word's uses. wordfreq lowercases
  everything, so a lowercase word OANC lacks also counts its capitalized uses.
  The usage-count traits Reading Mode ranks homographs by are unchanged.
- **NeoAnki Japanese–English Dictionary** (`neoanki.dictionary.ja-en`) is the
  JMdict pack with BCCWJ frequencies plus each reading as a `kana`
  pronunciation and its Tokyo pitch accent from Kanjium as a `pitch-accent`
  pronunciation, marked after the accented mora (箸 はꜜし [1], 橋 はしꜜ [2],
  森 もり [0]) and attached to the written forms JMdict pairs with that
  reading. Tatoeba's Tanaka Corpus index adds sense-linked examples: a word
  links only when the index names its JMdict entry, or its spelling (and reading)
  belongs to one entry, and only to the sense the index numbers or the entry's
  only sense, at most five per sense. Every Japanese example carries the
  English sentence it is paired with as a translation.

  The Japanese sources module (`normalize_japanese_sources.py`) adds, each
  measured before use (the build script passes every option):

  - **More sense links** (`--tanaka-indices`). A hiragana index word without a
    reading names the one kana-only JMdict entry spelled so (に the particle, not
    二): the index writes words with kanji under their kanji, and on JMdict's own
    examples this agrees with JMdict 239 of 239 times (katakana disagreed and is
    left out). A sense is taken from the spelling when JMdict allows it only one
    (stagk/stagr). English-gloss evidence (`gloss_evidence`: a sense's gloss,
    with regular endings, in the English translation) names the index's sense
    for 91% of its numbered words when it names exactly one, so it is used only
    with other evidence: an unnumbered word of several senses takes the first
    sense when the English names it and no other. About 22% of unnumbered words
    are in a later sense, and the English names the first for 92% of words in it
    but 8% of words in later ones, so about 97.6% of these are right; the other
    unnumbered words stay unlinked. A numbered link whose English names exactly
    one other sense is dropped (such conflicts are right about half the time),
    and so is a numbered sense JMdict does not allow for the spelling. An entry
    never shows the same sentence twice, so JMdict's own placement wins.
  - **All English translations** (`--tatoeba-links`): each example carries every
    English sentence Tatoeba links to it (at most 32), the index's pair first.
  - **Exact-spelling links** (`--exact-links`, `ExactLinker`) in the about 95,000
    Tatoeba sentences the index does not cover, for spellings of one JMdict
    entry: a whole word by its script (two or more kanji not inside a longer
    kanji run or a conjugated stem, 支払 in 支払った; three or more katakana not
    next to kanji, Latin letters or digits; a verb or adjective in its dictionary
    form before a particle), once, with no longer JMdict spelling around it, not
    after a digit. On the indexed sentences all-kanji words agree with the index
    98.2% of the time (98.7% with gloss evidence), and the disagreements are
    mostly correct words the index omits or puts in a phrase (約束を破る). Only
    common all-kanji words of one sense (a JMdict priority tag, not before さん)
    link without gloss evidence; the others need it. A spelling of several
    senses takes the first only when the English names it alone: those links
    agree with the index's sense number 98.6% of the time (19,828 of 20,109).
  - **English Wiktionary examples** (`--wiktionary`, Kaikki.org): a usage
    example with an English translation links when its word's spelling and ruby
    reading belong to one JMdict entry and the example shows the word (its bold
    span or the word once). It takes the spelling's only sense when the
    Wiktionary word has one sense or its definition names that sense, else the
    one sense its definition names, unless its English names another.
    Romanized, untranslated and pre-1900 quotations are left out.
  - **KFTT examples** (`--kftt`): whole sentences of at most 60 characters from
    the Kyoto Free Translation Task's Wikipedia pairs, linked like exact
    links but always with gloss evidence, which leaves out names.
  - Examples sort short, whole, translated Tatoeba sentences first, then
    Wiktionary's, then KFTT's (`example_order`).
  - **Long-unit frequencies** (`--bccwj-long-units`): an entry the short-unit
    list does not count (お客さん, which it splits into お, 客 and さん; 黒歴史)
    takes its count in the BCCWJ long-unit list of the same corpus, by the same
    rules, before the priority-score fallbacks.
  - **UniDic pitch accents** (`--unidic`): for a spelling and reading Kanjium
    lacks, UniDic's accent type (`aType`) of its dictionary form, in the
    entry's part-of-speech families (UniDic and BCCWJ share NINJAL's scheme),
    without proper nouns; a reading of written forms takes their accents only
    (UniDic's kana はし is both 箸 and 橋). On the 72,254 pairs both list, they
    share an accent 99.2% of the time.
  - **Readings in another group**: a reading that JMdict pairs with a written
    form but that sense restrictions put in another entry group (鳶 read とび)
    is that written form's `kana` pronunciation too.
  - **Part of speech**: each entry's canonical form has the `partOfSpeech`
    trait of its first sense as JMdict lists it (noun, verb, adjective,
    na-adjective, adverb, phrase, ...); the sense labels keep every JMdict tag.

  What stays uncovered is beyond these sources. Tatoeba has about 250,000
  Japanese sentences, Wiktionary 21,000 translated Japanese examples, and KFTT
  is about Kyoto's history, so most of JMdict's rarer words occur in none of
  them. Without a morphological analyzer, conjugated forms in unindexed
  sentences and single-kanji words are not linked, and an entry of several
  senses gets an example only when the index numbers it or the English names
  its sense. Frequent BCCWJ short units that are only parts of compounds (具体
  of 具体的, 積極 of 積極的, 府 of 政府) and auxiliaries (れる, せる) have no
  example of their own word. Compounds neither Kanjium nor UniDic lists have no
  pitch accent (inventing one from its parts would often be wrong), and words
  rarer than once in BCCWJ's 100 million words have no frequency. wordfreq's
  Japanese list was evaluated: it would count only 3,811 more entries, by a
  different tokenization (々 and ○ as 11,000 and 19,000 uses), so it is not
  used. JESC (film subtitles, unclear rights) and JParaCrawl (non-commercial,
  noisy web text) were not used.

Sources evaluated and not used for the English pack: OMSTI and eXtended WordNet
tag senses automatically (by word alignment or a parser), which would put some
examples under the wrong sense; UNISYN's license does not allow redistribution;
the Moby Pronunciator and ipa-dict add no reliable IPA beyond CMUdict and
Britfone (ipa-dict's US list is CMUdict); SUBTLEX-US and Google Books counts are
already part of wordfreq. Separated phrasal verbs ("took it off") are not used as
examples: a pack example has one contiguous target, so the parts of a separated
phrase cannot both be marked.

What stays without an example is mostly beyond any open sense-linked source:
Wiktionary-only words with one sense and a unique spelling that wordfreq does
not list (rarer than once in 100 million words, so a 25-million-word corpus has
none), lowercase phrases, names and abbreviations that plain text cannot tell
apart, and polysemous words that SemCor does not tag (the British *theatre*, a
Wiktionary entry of its own, while SemCor tags American *theater*).

Pronunciation audio is not included. Wiktionary's recordings are individual
Wikimedia Commons files, and downloading hundreds of thousands of them was
intentionally avoided.

| Local input | Source | SHA-256 of the verified snapshot |
| --- | --- | --- |
| `english/kaikki.org-dictionary-English.jsonl.gz` | [Kaikki.org English Wiktionary extract](https://kaikki.org/dictionary/English/kaikki.org-dictionary-English.jsonl.gz), October 30, 2026 (534,186,395 bytes), CC BY-SA 4.0 and GFDL | `4d03b6cba283744756c57ff661c2c6cbfe34fcf8ff513a966576cf7d97e91a99` |
| `english/oanc_wordfreq_written.csv` | [Lingevo OANC written word list](https://lingevo.com/resources/oanc/oanc_wordfreq_written.csv), as pinned in `data/english/manifest.json` | `855339c4623c94dd106e9f967e7b018f450019f97e0d8bf3eae27fc39f83e6e7` |
| `english/eng_sentences_detailed.tsv.bz2` | [Tatoeba English sentence details](https://downloads.tatoeba.org/exports/per_language/eng/eng_sentences_detailed.tsv.bz2) (35,046,045 bytes), CC BY 2.0 FR | `e6e5569bfd078aed816ad7670333e4241b59373014a39783a347d232e7b4d7f3` |
| `english/eng_sentences_CC0.tsv.bz2` | [Tatoeba English CC0 sentences](https://downloads.tatoeba.org/exports/per_language/eng/eng_sentences_CC0.tsv.bz2) (1,288,887 bytes) | `5f618742ccf2485934b2f56573d6b4f61bc7a6ccc6e87e0c12ddb6a47f554cfa` |
| `english/cmudict.dict` | [CMU Pronouncing Dictionary](https://raw.githubusercontent.com/cmusphinx/cmudict/74790861f652b15e4ac49015a90074ad62a27690/cmudict.dict) at commit `74790861` (3,618,488 bytes), BSD-style license | `81917843c7f44ce2b094ac63873c2c7a4cf802040792c455ba3ca406891c3d22` |
| `english/britfone/britfone.main.3.0.1.csv` | [Britfone 3.0.1](https://raw.githubusercontent.com/JoseLlarena/Britfone/1062be14adc96c358f2087ac5449d72130c7a6f4/britfone.main.3.0.1.csv) at commit `1062be14` (433,285 bytes), MIT license (stated in its README) | `59f197e98520856d1cc88e380beb54e4314d8712efc4d588b6778819c502d920` |
| `english/semcor/semcor.zip` | [SemCor 3.0, NLTK data](https://raw.githubusercontent.com/nltk/nltk_data/gh-pages/packages/corpora/semcor.zip) (4,397,021 bytes; the SHA-256 NLTK's index lists), WordNet license | `126fa2e829ab63edd5b3fd9de45ef1d60d6880e01e25abc55b5ac7918a824655` |
| `english/glosstag/WordNet-3.0-glosstag.tar.bz2` | [Princeton WordNet Gloss Corpus](https://wordnetcode.princeton.edu/glosstag-files/WordNet-3.0-glosstag.tar.bz2) (57,291,600 bytes), WordNet license | `c7b8318ac873ecbea14b225f33465210ec20ce19d9c6f7fc82bbbbe1e6b3080a` |
| `english/leipzig/eng_wikipedia_2016_1M.tar.gz` | [Leipzig Corpora Collection, English Wikipedia 2016, 1M sentences](https://downloads.wortschatz-leipzig.de/corpora/eng_wikipedia_2016_1M.tar.gz) (267,337,192 bytes); Wikipedia text CC BY-SA, collection CC BY per its download page (behind a browser check; the archive has no license file) | `42cc4e689b93a320151fa4378572db9d6c5a5eee6e13c966fdefe77954d6596d` |
| `english/wordfreq/large_en.msgpack.gz` | [wordfreq `large_en`](https://raw.githubusercontent.com/rspeer/wordfreq/912caf64b657478d1dff1138efdc078947d54bb1/wordfreq/data/large_en.msgpack.gz) at commit `912caf64` (1,494,836 bytes), CC BY-SA 4.0; credits SUBTLEX (Marc Brysbaert et al.), OpenSubtitles, Google Books Ngrams | `dffae8066b78dce0a6667cf5f58e567054f902674667090a7ac8a8a44628b05c` |
| `japanese/kanjium-accents.txt` | [Kanjium `accents.txt`](https://raw.githubusercontent.com/mifunetoshiro/kanjium/9ebca4589565c696e7c39e089e2e928ad65f678c/data/source_files/raw/accents.txt) at commit `9ebca458` (3,226,405 bytes), CC BY-SA 4.0 | `8bd0dd127dab32ceec94cb03ab1ba6b68858ea73421dfa1731af2f373deb4f20` |
| `japanese/jpn_indices.tar.bz2` | [Tatoeba Japanese indices (Tanaka Corpus B-lines)](https://downloads.tatoeba.org/exports/jpn_indices.tar.bz2) (3,006,844 bytes), CC BY 2.0 FR | `3ac694cdad7ace5d837856335493d55a0fcc0d090d8392dbd0a5d1eae4077cf3` |
| `japanese/jpn-eng_links.tsv.bz2` | [Tatoeba Japanese–English links](https://downloads.tatoeba.org/exports/per_language/jpn/jpn-eng_links.tsv.bz2), December 12, 2026 (1,456,855 bytes), CC BY 2.0 FR | `0a378ced15449eddfa73c37a38206b195336eb8b7d6f4cc059ca2182053e13a5` |
| `japanese/BCCWJ_frequencylist_luw_ver1_0.zip` | [BCCWJ long-unit word frequency list 1.0](https://repository.ninjal.ac.jp/record/3228/files/BCCWJ_frequencylist_luw_ver1_0.zip), NINJAL (57,027,696 bytes), CC BY-NC-ND 3.0 like the short-unit list; the TSV inside is `8e00b668c5ef71586c275cfa3e49cf6cb0bc1de3ede6f2182cc709e8725ddf8d` | `0a23e56283187ed4f65d70b89919e05652470474855e1d35566d4039ecb7973a` |
| `japanese/unidic-cwj-3.1.1.zip` | [UniDic for contemporary written Japanese 3.1.1](https://clrd.ninjal.ac.jp/unidic_archive/cwj/3.1.1/unidic-cwj-3.1.1.zip), NINJAL (551,323,689 bytes), BSD 3-Clause, LGPL or GPL; its `lex_3_1.csv` is `887bc6dc865d7b839193d03bda50c50f1a36926cb84b567c39ac758da0b8d87d` | `6f547a3e715639a3e0178a22df94223a147d95aceb112a590f2d684c644ad310` |
| `japanese/kaikki.org-dictionary-Japanese.jsonl.gz` | [Kaikki.org English Wiktionary Japanese extract](https://kaikki.org/dictionary/Japanese/kaikki.org-dictionary-Japanese.jsonl.gz), October 30, 2026 (48,618,944 bytes), CC BY-SA 4.0 and GFDL | `1e0b1e48498e5af6665bad258c5b713b824ff6cc8f6b7d8d9e33c2ad89838158` |
| `japanese/kftt-data-1.0.tar.gz` | [Kyoto Free Translation Task 1.0](https://www.phontron.com/kftt/download/kftt-data-1.0.tar.gz) (99,246,893 bytes), CC BY-SA 3.0 (its README), from the NICT Japanese-English Bilingual Corpus of Wikipedia's Kyoto Articles | `fcfcaa670d6d59aa691b0e909c0d7c393852dd2fb1d6310fda9b3282dc6d1638` |

Kaikki and Tatoeba republish their exports, so these URLs are not immutable;
the build verifies every input against the table and stops on a mismatch.
With the inputs above and in the previous section in place, build and validate
both packs (or name one):

```sh
Tools/VocabularySources/build-english-japanese-packs.sh [english|japanese]
```

The English pack combines CC BY-SA Wiktionary content and the Japanese pack
CC BY-SA Kanjium, Wiktionary and KFTT data and NC-licensed BCCWJ counts (short
and long units); keep both for personal use.

## NeoAnki ‹Target›–English dictionaries from Wiktionary, Tatoeba and wordfreq

Packs for learners of a language with English meanings (`neoanki.dictionary.<target>-en`,
**NeoAnki ‹Target›–English Dictionary**) share one language-neutral pipeline; the Spanish pack
(`neoanki.dictionary.es-en`) is its first user. A language is a lock file,
`<language>-sources.lock.json`, which pins every input by role with its URL, exact size and
SHA-256, and holds the pack's metadata (`pack`: ID, title, summary, provenance, attribution and
license) and the language's options (`language`, `tatoebaLanguage`, `formOfMerges`, and the options
below).

```sh
python3 Tools/VocabularySources/download_language_sources.py \
  --lock Tools/VocabularySources/spanish-sources.lock.json
python3 Tools/VocabularySources/build_language_pack.py \
  --lock Tools/VocabularySources/spanish-sources.lock.json --scratch-path .build/agent-vocab-langs
```

The downloader is the only step that uses the network. It writes under `.local/vocab-sources/`
(lock paths are relative to it, so the Spanish lock reuses the English pack's Tatoeba sentences),
resumes partial downloads, keeps 15 GB of disk free, checks every archive to its end, and stops on
any size or SHA-256 mismatch. Kaikki and Tatoeba republish at fixed URLs, so a new language starts
with a lock that has URLs only: `--pin` downloads them and records their sizes and digests, which
are reviewed and committed with the lock. The build verifies every input again, writes
`.local/vocab-packs/NAME.jsonl`, `NAME.metadata.json` (the `compile --metadata` document) and
`NAME.stats.json`, compiles `NAME.neovocab` in release mode and validates it.
`pack_stats.py .local/vocab-packs/NAME.jsonl WORDFREQ` measures coverage before compiling.

`kaikki_language_pack.py` builds the entries (each step is documented there and tested in
`tests/test_kaikki_language_pack.py`):

- **Entries** from the Kaikki extract through `normalize_kaikki.py`: English glosses, IPA labelled
  by accent, inflected and variant forms (form-of entries merge into their lemma), Wiktionary usage
  examples with their English translation and quotations with their reference. Each spelling is
  one form whose `analysis` traits name its Kaikki tag sets, as in the Ukrainian pack. Examples
  without an English translation are dropped, and one without Wiktionary's bold span takes the one
  occurrence of the entry's spelling or form as its cloze target. Form-of senses and obsolete,
  archaic, dated and rare senses follow the others; nouns whose senses name one gender get a
  `gender` trait. Spanish sets `formOfMerges` so that past participles and their gender and number
  forms (*juzgada* → *juzgado* → *juzgar*) merge into the verb, whose conjugation already lists them,
  and the forms of a kept derivational entry join it (*muchísima* → the superlative *muchísimo*).
- **Frequency**: wordfreq counts spellings, so an entry's count sums its spelling and forms. A
  spelling several entries share is split by how often UD Spanish-AnCora (manual lemmas) tags it
  with each entry's lemma and part of speech, counting first the entry spelled like the word (UD
  lemmatizes *ella* as *él*, but Wiktionary's *ella* is the entry a lookup shows): *era* is *ser* in
  326 of AnCora's 340 uses and the noun *era* in 13. Each lowercase spelling's total, in uses per million words, is the
  `frequency` of its most used entry, so the frequency bands list a word once. Lookups order the
  entries of one spelling by ID, so IDs number them by use (`kaikki:es:01-…` first: *como* the
  conjunction before the adverb).
- **Tatoeba examples**: a sentence with an English translation (all of them, at most 32) links to
  an entry through a spelling that occurs once in it. Its sense is the one sense whose English gloss
  the translation names, counting only gloss parts whose content words no other sense of the
  candidates uses (*cerrar* "to close, to shut" and "to close off": *close* names neither). Measured
  on Wiktionary's own translated examples of Spanish entries with several senses, this names the
  example's sense 95.7% of the time when it names one (2,218 of 2,317; any gloss word: 89.6%).
  Without such evidence, an entry with one sense takes the sentence and an entry with several keeps
  it in a definition-less `corpus-example` sense after its meanings, as the Ukrainian pack does. A
  spelling several entries share links only with evidence for an entry with at least 10% of UD's
  uses ("Merece la pena **ser** considerado", "It's worth considering", names the noun *ser*'s
  "value, worth", but AnCora's *ser* is the verb 99% of the time), or to the entry with at least
  90% of them. Prepositions, conjunctions, pronouns,
  determiners and articles never choose a sense by their English ("by", "for"). Sentences of 4 to
  12 words come first, at most 5 per sense.
- **Europarl** sentence pairs reach words Tatoeba never uses (*agrupación*, *gobernación*), like
  the Japanese pack's KFTT: by the same rules, but only for entries with fewer than 3 examples, at
  most 3 each, after the Tatoeba and Wiktionary examples.

| Local input | Source | SHA-256 of the verified snapshot |
| --- | --- | --- |
| `spanish/kaikki.org-dictionary-Spanish.jsonl.gz` | [Kaikki.org English Wiktionary Spanish extract](https://kaikki.org/dictionary/Spanish/kaikki.org-dictionary-Spanish.jsonl.gz), October 30, 2026 (102,536,460 bytes), CC BY-SA 4.0 and GFDL | `b25cd18584e510c516e4c9afac42a87e5acfd6bc1a13ea96a94057899521a427` |
| `spanish/spa_sentences_detailed.tsv.bz2` | [Tatoeba Spanish sentence details](https://downloads.tatoeba.org/exports/per_language/spa/spa_sentences_detailed.tsv.bz2), December 12, 2026 (9,554,403 bytes), CC BY 2.0 FR | `9fa3a755d0b5db3d88a215df4f12e3099fa6df954341226b24da788fe0fb9688` |
| `spanish/spa_sentences_CC0.tsv.bz2` | [Tatoeba Spanish CC0 sentences](https://downloads.tatoeba.org/exports/per_language/spa/spa_sentences_CC0.tsv.bz2) (2,266 bytes) | `e8cecab4e084fa4d9843f66c1dab90c5747057e0bc63a758c406235297b636c7` |
| `spanish/spa-eng_links.tsv.bz2` | [Tatoeba Spanish–English links](https://downloads.tatoeba.org/exports/per_language/spa/spa-eng_links.tsv.bz2) (1,763,337 bytes), CC BY 2.0 FR | `d4b571a6e991078b8ebac289832264ab8742ce13eef151e783d794927e50bf62` |
| `english/eng_sentences_detailed.tsv.bz2` | The English pack's Tatoeba English sentences (same export) | `e6e5569bfd078aed816ad7670333e4241b59373014a39783a347d232e7b4d7f3` |
| `spanish/wordfreq/large_es.msgpack.gz` | [wordfreq `large_es`](https://raw.githubusercontent.com/rspeer/wordfreq/912caf64b657478d1dff1138efdc078947d54bb1/wordfreq/data/large_es.msgpack.gz) at commit `912caf64` (1,652,691 bytes), CC BY-SA 4.0 | `14f326b4f68d517f9b8b99c1e26ef56a508d2dc8d0ee7a9e6e8732ddab1aa65e` |
| `spanish/ud/es_ancora-ud-{train,dev,test}.conllu` | [UD Spanish-AnCora](https://github.com/UniversalDependencies/UD_Spanish-AnCora/tree/3ea1f747220979d91787a6d04b85734a42bf22a4) at commit `3ea1f747` (53,373,044 bytes), CC BY 4.0 | train `acb96e0b3d28d8ae0288e0fb0a2d5243bd352c86bcecc0773deef5f40e612f83` (dev and test in the lock) |
| `spanish/europarl/es-en.tgz` | [Europarl v7 Spanish–English](https://www.statmt.org/europarl/v7/es-en.tgz) (195,067,649 bytes); "not aware of any copyright restrictions" (statmt.org), European Parliament reuse with the source acknowledged | `a545b5be4dc7593aab4db7b07dc9be2a381c31aca5a9a77cf18ff77c4370c473` |

The December 16, 2026 build has 128,527 entries (116,292 headwords, 1,165,774 forms) in a 111 MB
database. It builds in about 10 minutes, about 8 of them normalization, which peaks at 4.5 GB of
memory. Next to the Japanese–English pack:

| Measure | Spanish–English | Japanese–English |
| --- | ---: | ---: |
| Senses per entry | 1.30 | 1.16 |
| Entries with examples | 25.3% | 22.0% |
| Examples per entry with examples | 3.49 | 3.32 |
| Examples with a translation | 100% | 99.9% |
| Examples with a cloze target | 99.7% | 99.8% |
| Entries with pronunciation | 69.6% (IPA) | 100% (kana) |
| Entries with inflected forms | 80.1% | 3.8% |
| Entries with a frequency | 46.1% | 62.6% |
| Top 1K / 5K / 10K / 50K entries with examples | 98.6 / 97.4 / 93.1 / 49.2% | 99.4 / 96.6 / 92.3 / 62.7% |
| Top 1K / 5K / 10K / 50K entries with pronunciation | 99.8 / 99.2 / 98.3 / 83.5% | 100% |

Its 113,623 examples are 77,214 from Tatoeba, 26,790 from Europarl and 9,619 from Wiktionary, and
66,246 of its 72,740 nouns carry a gender. What it still lacks:

- Rarer words have fewer examples than in the Japanese pack (49% of the top 50,000 against 63%), and
  some frequent words have none (*unos*, *peor*, *acerca*, *amiga*), mostly spellings several
  entries share where no sentence meets the evidence or 90% rules above.
- Only Wiktionary's IPA is used, so 16.5% of the top 50,000 have no pronunciation; a Spanish
  spelling-to-IPA converter would fill this.
- UD cannot split homographs with the same part of speech (*policía* the force and the officer),
  so those senses get Tatoeba sentences only when the English names them.
- Wiktionary lists the rare *sida*, *sidos* as participle forms of *ser*.

To add a language, copy a lock, change `language`, `tatoebaLanguage`, the URLs and `pack`, drop
`bytes` and `sha256`, run the downloader with `--pin`, and build. Kaikki, Tatoeba, wordfreq, UD and
Europarl use the same formats for every language, and the pipeline has no language-specific
branches. A lock adapts it with options, each off by default (the Spanish lock sets only the first two):

- `formOfMerges.inflectionalTags` and `formOfMerges.mergeIntoDerivational`: participles merge into
  the verb, as above (every lock below sets both).
- `formOfMerges.writtenSpellings`: accents are spelling, while Wiktionary's conjugation tables mark
  stress (Italian *pàrlo*, *facévo*). A form-of entry then adds its headword as written (*parlo*) to the
  lemma, which only counts as listing it when spelled exactly alike. Without it, *parlo* and *faccio*
  would find nothing.
- `capitalizedWords`: the language capitalizes common words (German nouns). Capitalized entries get
  frequencies and sentences, and a word links to the entries spelled as it is written (*das Essen*:
  the noun; *wir essen*: the verb; a sentence's first word: either). All-capital spellings (the acronym
  *AM*) take no share of a lowercase word's frequency.
- `udContractions`: UD's multiword tokens (Italian *sulla* = *su* + *la*, French *du*, German *am*,
  Portuguese *pelo*) count as uses of the contraction entry, which then comes first, rather than of
  the noun spelled alike (*sulla*, a plant; *pelo*, hair).
- Files with the role `pronunciation`: wiktextract extracts of another Wiktionary edition. An entry
  without IPA takes the IPA that edition gives its spelling and part of speech (both when they
  differ, at most 3), or that all of the spelling's records agree on, labelled by accent ("IPA,
  Brazil"), with that edition's provenance. Sounds of another form (the German Wiktionary also
  transcribes the plural, tagged `plural`) and X-SAMPA are left out.

Some steps apply to every language without an option. Conjugation-table cells that are no spelling
are not forms: Kaikki's compound tenses (`multiword-construction`: "avoir + past participle" and the
bare *ayant* it leaves), auxiliaries (`auxiliary`: German *haben* in 10,161 verbs, Italian *avére*),
"+" placeholders and cells read as IPA (*pɥis*). Nouns that take several genders get them all
("masculine or neuter"). wordfreq's words are folded like the index, so *groß* counts for *gross*.
None of these occurs in the Spanish inputs: rebuilding Spanish with this code gives the published
database byte for byte.

The four packs below were built on December 16, 2026 with
`python3 Tools/VocabularySources/build_language_pack.py --lock Tools/VocabularySources/LANGUAGE-sources.lock.json --scratch-path .build/agent-vocab-langs`
(`LANGUAGE` is `french`, `german`, `italian` or `portuguese`), after the downloader with the same lock.
Each normalizes in 5 to 8 minutes at a peak of 3 to 5 GB of memory. Next to the Spanish and
Japanese packs:

| Measure | French | German | Italian | Portuguese | Spanish | Japanese |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Entries | 102,844 | 155,975 | 168,554 | 85,162 | 128,527 | 220,668 |
| Senses per entry | 1.31 | 1.75 | 1.28 | 1.41 | 1.3 | 1.16 |
| Entries with examples | 32.9% | 29.3% | 22.8% | 31.4% | 25.3% | 22.0% |
| Examples per entry with examples | 3.73 | 3.62 | 3.35 | 3.61 | 3.49 | 3.32 |
| Examples with a translation | 100.0% | 100.0% | 100.0% | 100.0% | 100.0% | 99.9% |
| Examples with a cloze target | 99.3% | 98.8% | 99.7% | 99.6% | 99.7% | 99.8% |
| Entries with pronunciation | 76.5% | 83.1% | 45.4% | 70.7% | 69.6% | 100.0% |
| Entries with inflected forms | 74.8% | 58.1% | 58.5% | 74.2% | 80.1% | 3.8% |
| Entries with a frequency | 43.6% | 49.1% | 40.3% | 45.1% | 46.1% | 62.6% |
| Nouns with a gender | 95.1% | 92.9% | 96.5% | 93.2% | 91.1% | — |
| Top 1K / 5K / 10K / 50K entries with examples | 99.4 / 98.3 / 95.4 / 53.7% | 96.8 / 95.6 / 93.8 / 71.5% | 97.7 / 95.2 / 90.6 / 57.0% | 98.3 / 96.5 / 92.1 / 54.9% | 98.6 / 97.4 / 93.1 / 49.2% | 99.4 / 96.6 / 92.3 / 62.7% |
| Top 1K / 5K / 10K / 50K entries with pronunciation | 100.0 / 98.9 / 96.7 / 83.1% | 99.6 / 99.3 / 98.8 / 95.0% | 98.4 / 98.6 / 97.6 / 75.2% | 99.3 / 97.9 / 96.6 / 87.2% | 99.8 / 99.2 / 98.3 / 83.5% | 100.0 / 100.0 / 100.0 / 100.0% |
| Examples (Tatoeba / parallel / Wiktionary) | 93,046 / 19,558 / 13,714 | 109,081 / 35,417 / 21,088 | 79,737 / 39,439 / 9,201 | 68,535 / 19,326 / 8,614 | 77,214 / 26,790 / 9,619 | 110,777 / 44,498 / 5,827 |
| Database size | 66 MB | 132 MB | 118 MB | 72 MB | 111 MB | 80 MB |

All four share the English Tatoeba sentences (`english/eng_sentences_detailed.tsv.bz2`, SHA-256
`e6e5569bfd078aed816ad7670333e4241b59373014a39783a347d232e7b4d7f3`), wordfreq at commit `912caf64`,
Europarl v7, and the Kaikki English Wiktionary extracts of October 30, 2026 (from the October 1 dump).
Each lock also pins the Tatoeba CC0 list, the UD dev and test files and each treebank's license
statement. Europarl's terms are those given for Spanish above.

### French–English (`neoanki.dictionary.fr-en`)

| Local input | Source | SHA-256 |
| --- | --- | --- |
| `french/kaikki.org-dictionary-French.jsonl.gz` | [Kaikki.org French extract](https://kaikki.org/dictionary/French/) (59,206,544 bytes), CC BY-SA 4.0 and GFDL | `224fce45865bad43c4f43f11d0f6fc84e044ffda8407c549609639cfc7d38cc7` |
| `french/fra_sentences_detailed.tsv.bz2` | Tatoeba French sentences, December 12, 2026 (14,966,315 bytes), CC BY 2.0 FR | `09f5989e905c1851800c63f8a0d6471e8a8b55f126495d6923cc45864df0f7d0` |
| `french/fra-eng_links.tsv.bz2` | Tatoeba French–English links (2,694,981 bytes), CC BY 2.0 FR | `a011885238e3faee3f3148efd2f355092aa66b566e9bab28b14bba9805d09761` |
| `french/wordfreq/large_fr.msgpack.gz` | wordfreq `large_fr` (1,491,216 bytes), CC BY-SA 4.0 | `6f16cd80b9b66c5698ed002becea83ae30d0584c3205f1cf01714ad562c00c8b` |
| `french/ud/fr_gsd-ud-{train,dev,test}.conllu` | [UD French-GSD](https://github.com/UniversalDependencies/UD_French-GSD/tree/7110d4660ba088b630eb5928a6a1d35523898e05) at `7110d466`, CC BY-SA 4.0 | train `3071c358be75f8c8c05cc3e676555d2307c2ecca710e4d35174a3d3bcb14d8b2` |
| `french/europarl/fr-en.tgz` | [Europarl v7 French–English](https://www.statmt.org/europarl/v7/fr-en.tgz) (202,718,517 bytes) | `80f5d52113e23bfe51f890569ed69d2a1348127bca0894d07d1d23e0d0fac1e9` |

The lock sets `udContractions`. 51,863 of its 54,540 nouns carry a gender. What it lacks:

- Frequent spellings that several entries share get no sentence when neither gloss evidence nor
  UD's 90% rule picks one: *est* (east, and *être*'s form), *as* (ace), *des*, *date*, *moyenne*.
- Only English Wiktionary's IPA (83% of the top 50,000); the French Wiktionary extract on Kaikki
  could fill more with a `pronunciation` file.
- A few table cells that are IPA without IPA letters remain forms (*pø* under *pouvoir*).

### German–English (`neoanki.dictionary.de-en`)

| Local input | Source | SHA-256 |
| --- | --- | --- |
| `german/kaikki.org-dictionary-German.jsonl.gz` | [Kaikki.org German extract](https://kaikki.org/dictionary/German/) (99,294,210 bytes), CC BY-SA 4.0 and GFDL | `e16ea346863a1d0bc9e0533f83015b3847ec8b0a065ad2620b76a19bb005b520` |
| `german/kaikki.org-dictionary-Deutsch-dewiktionary.jsonl.gz` | [Kaikki.org German Wiktionary extract](https://kaikki.org/dewiktionary/Deutsch/), December 13, 2026 from the December 1 dump (315,780,261 bytes), CC BY-SA 4.0 and GFDL | `23ca691beaf5cf74dcef7578bdd98a6a377ec8b38bf5b5305073d481a8ad9c15` |
| `german/deu_sentences_detailed.tsv.bz2` | Tatoeba German sentences, December 12, 2026 (17,799,663 bytes), CC BY 2.0 FR | `cf02aef03ce5421c1cc5733788492f7879388d9725851605ed47013b91cc9c46` |
| `german/deu-eng_links.tsv.bz2` | Tatoeba German–English links (3,559,750 bytes), CC BY 2.0 FR | `01a52fbcd09ac06232e436231c774670db393bc6892bb4dc72691a2ed25aa81b` |
| `german/wordfreq/large_de.msgpack.gz` | wordfreq `large_de` (3,622,737 bytes), CC BY-SA 4.0 | `8ef04d3f4a28fb48d800d25fa80a96d90a5f80c8496c9a453f99f887c6ad3c12` |
| `german/ud/de_gsd-ud-{train,dev,test}.conllu` | [UD German-GSD](https://github.com/UniversalDependencies/UD_German-GSD/tree/f223fbc336bcbf445ccc3a9c05d5833023cb6148) at `f223fbc3`, CC BY-SA 4.0 | train `6cb1b600029292fb7bf60531a1d6d7824544791d732c0f7abae8102a2ac337bf` |
| `german/europarl/de-en.tgz` | [Europarl v7 German–English](https://www.statmt.org/europarl/v7/de-en.tgz) (197,785,698 bytes) | `001422cc6911fe7fa7fd37b321a2d40670ea0b562e2de3d17e229a90efa52f8a` |

The lock sets `capitalizedWords` and `udContractions`. English Wiktionary transcribes 61% of
German lemmas; the German Wiktionary, which transcribes nearly every word and inflected form, gave
IPA to 65,398 more entries, which lifted the top 10,000 from 83.5% to 98.8%. 55,878 of its 60,126 nouns
carry a gender. UD German-HDT is left out: its text is for academic use only. What it lacks:

- Comparatives, superlatives and pronoun forms that Wiktionary keeps as entries of their own
  (*besser*, *später*, *beste*, *nächsten*, *den*, *euch*) have only "form of" senses, which take no
  sentences (as Spanish *peor*); the lemma (*gut*) has them.
- Kaikki lists table rows with the article (*der gute*, *am besten*) among an adjective's forms.
- `pack_stats.py`'s wordfreq headword measure counts lowercase headwords only, so it leaves out
  nouns; the table's top-N rows use the pack's own frequencies, which include them.

### Italian–English (`neoanki.dictionary.it-en`)

| Local input | Source | SHA-256 |
| --- | --- | --- |
| `italian/kaikki.org-dictionary-Italian.jsonl.gz` | [Kaikki.org Italian extract](https://kaikki.org/dictionary/Italian/) (76,647,674 bytes), CC BY-SA 4.0 and GFDL | `edfb787898b80c6ed20db5601741c8d42ad6f59c1c618e396ab34c702a448b63` |
| `italian/kaikki.org-dictionary-Italiano-itwiktionary.jsonl.gz` | [Kaikki.org Italian Wiktionary extract](https://kaikki.org/itwiktionary/Italiano/), December 14, 2026 from the December 1 dump (43,203,212 bytes), CC BY-SA 4.0 and GFDL | `52ae3b46be62f0c21f0189c508020f8fb95b0bf4f9a6fd62a1626abf59f7c2b7` |
| `italian/ita_sentences_detailed.tsv.bz2` | Tatoeba Italian sentences, December 12, 2026 (15,066,362 bytes), CC BY 2.0 FR | `e6f9c13c371f93b06343b57ef53ac7932a80c174106180e5a17b00ff3284b1b2` |
| `italian/ita-eng_links.tsv.bz2` | Tatoeba Italian–English links (3,834,425 bytes), CC BY 2.0 FR | `6b10789cbeb7f0fd444bb42b3d067a2d3d4ea2b637166f93f9aac78f38bfa498` |
| `italian/wordfreq/large_it.msgpack.gz` | wordfreq `large_it` (1,576,222 bytes), CC BY-SA 4.0 | `0b5500e425a50e0f1fefb256d9125e74f586ac6b2f2a6e41bc96634bd5613cc7` |
| `italian/ud/it_parlamint-ud-{train,test}.conllu` | [UD Italian-ParlaMint](https://github.com/UniversalDependencies/UD_Italian-ParlaMint/tree/ab81cff515b19a70f5f01004118facca710081db) at `ab81cff5`, CC BY-SA 4.0 | train `2b83d41e5eacfab1511245e9032a12a412d273cbb153bcdef2cc5ac793d91aea` |
| `italian/ud/it_markit-ud-{train,dev,test}.conllu` | [UD Italian-MarkIT](https://github.com/UniversalDependencies/UD_Italian-MarkIT/tree/40d333004758b8e390dd5eb02e95e964c2f500c7) at `40d33300`, CC BY 4.0 | train `4f6fc3423acb00d49e1e167bd21b11ebbc23e22275fd6f5eeb4d75cfbbccc5c6` |
| `italian/ud/it_twittiro-ud-{train,dev,test}.conllu` | [UD Italian-TWITTIRO](https://github.com/UniversalDependencies/UD_Italian-TWITTIRO/tree/c40342afaf3648e9f3f0a3fc1e718364c4fdf243) at `c40342af`, CC BY-SA 4.0 | train `a470b66a73d2d489113de4f0591b1c61cf3848c6a94cedf33a8379d7e39a24f2` |
| `italian/europarl/it-en.tgz` | [Europarl v7 Italian–English](https://www.statmt.org/europarl/v7/it-en.tgz) (196,722,035 bytes) | `f35347fa25ca12fb5c43b4779fe8f8cbccbef678a998946de97f9f6219d1bcc8` |

The lock sets `writtenSpellings` and `udContractions`; the written spellings give *fare* 119
examples instead of a handful. The Italian Wiktionary gave IPA to 11,564 more entries. 65,077 of its
67,449 nouns carry a gender. What it lacks:

- The larger Italian treebanks (ISDT, VIT, PoSTWITA, ParTUT) are non-commercial, so UD's counts come
  from about 100,000 words. Many shared spellings have no counts, and their sentences go nowhere
  (*domani* the adverb and the noun, *tutti*, *altro*, *mamma*): 90.6% of the top 10,000 have examples,
  the lowest of these packs.
- IPA covers 45% of all entries and 75% of the top 50,000: both Wiktionaries transcribe common words
  only. A rule-based converter would need the stress and the open or closed *e* and *o*, which the
  spelling does not show, so none is used.
- *ho*, *ha*, *hai*, *hanno* stay entries of their own without examples, because Wiktionary's gloss
  links them to "avere and" (Kaikki keeps the gloss's "and (obsolete) havere" in the link).
- The stress-marked table forms (*pàrlo*) stay among the forms, beside the written ones.

### Portuguese–English (`neoanki.dictionary.pt-en`)

| Local input | Source | SHA-256 |
| --- | --- | --- |
| `portuguese/kaikki.org-dictionary-Portuguese.jsonl.gz` | [Kaikki.org Portuguese extract](https://kaikki.org/dictionary/Portuguese/) (60,132,567 bytes), CC BY-SA 4.0 and GFDL | `0db87ddd508032c4e986fe818826801c9b167b2ee4f8315763166f0fa4014480` |
| `portuguese/kaikki.org-dictionary-Portugues-ptwiktionary.jsonl.gz` | [Kaikki.org Portuguese Wiktionary extract](https://kaikki.org/ptwiktionary/Portugu%C3%AAs/), December 14, 2026 from the December 1 dump (33,551,861 bytes), CC BY-SA 4.0 and GFDL | `e4c99a53ab98752ee93238b87be800f79471fcd5e93d01f8fd17e1a2053bd662` |
| `portuguese/por_sentences_detailed.tsv.bz2` | Tatoeba Portuguese sentences, December 12, 2026 (9,379,511 bytes), CC BY 2.0 FR | `3bbf6a09324346041fe6644711de1f41f553b8c5c151b8dcaa448176d1739871` |
| `portuguese/por-eng_links.tsv.bz2` | Tatoeba Portuguese–English links (1,867,703 bytes), CC BY 2.0 FR | `fa8f1a403390e8772ab6003eda4dd3eacf799efde69c3f5dfc5445f1cb1cb739` |
| `portuguese/wordfreq/large_pt.msgpack.gz` | wordfreq `large_pt` (1,286,674 bytes), CC BY-SA 4.0 | `7d764586bca6262f554d5fa77ad8e6841ef42534776e70558065140853660ce2` |
| `portuguese/ud/pt_bosque-ud-{train,dev,test}.conllu` | [UD Portuguese-Bosque](https://github.com/UniversalDependencies/UD_Portuguese-Bosque/tree/036da549f7d74034c666c19c04e5150e305fe43d) at `036da549`, CC BY-SA 4.0 | train `b56d7124af821e2968302c38298904ec67af342304a33ae8a9dc4fa57df89648` |
| `portuguese/ud/pt_porttinari-ud-{train,dev,test}.conllu` | [UD Portuguese-Porttinari](https://github.com/UniversalDependencies/UD_Portuguese-Porttinari/tree/36e089fdf03ee8c2b4b6f643347b675b5d0f9d3f) at `36e089fd`, CC BY 4.0 | train `b685d552f23dd0155072b11b1282d6e52dc7f4b57f335cc3486be23ef68c4ead` |
| `portuguese/europarl/pt-en.tgz` | [Europarl v7 Portuguese–English](https://www.statmt.org/europarl/v7/pt-en.tgz) (197,738,765 bytes) | `683633dd14ef3cdc96b3d35c2447c3c275f4eddbb4c09ef515e3cfc3c3a90f5e` |

The lock sets `writtenSpellings` (*falámos* and *falamos* are both spellings) and `udContractions`.
English Wiktionary labels most IPA by Brazil and Portugal; the Portuguese Wiktionary added 281
entries. UD Portuguese-CINTIL is left out (CC BY-NC-ND). 39,486 of its 42,356 nouns carry a gender.
What it lacks:

- Shared spellings without UD evidence get no sentences (*todos*, *duas*, *polícia*, *capital*).
- Portugal and Brazil spellings (*projecto*, *projeto*) are separate entries when Wiktionary has
  both, and frequencies follow wordfreq's mostly Brazilian text.

After each pack was staged, its JSONL was deleted; the sources stay under
`.local/vocab-sources/LANGUAGE/` (296 MB for French, 629 MB for German, 327 MB for Italian and
315 MB for Portuguese) and the locks re-download them exactly.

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
  --host-language en \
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
ID, language `uk`, host language `uk`, and the `lexicon`, `pronunciation`, and
`morphology` capabilities. Each added form retains its UniMorph record reference. Include
the VESUM attribution and CC BY-NC-SA 4.0 terms alongside the SUM‑11 source
terms in the pack metadata. Keep this combined pack for personal local use.

### Build the NeoAnki Ukrainian Dictionary

The complete Ukrainian-only pack (`neoanki.dictionary.uk-uk`, **NeoAnki
Ukrainian Dictionary**) joins every Ukrainian-language source of the locked
snapshot. It never copies an English gloss. Download the snapshot first, then:

```sh
Tools/VocabularySources/download-ukrainian.sh
Tools/VocabularySources/build-ukrainian-offline-packs.sh --complete
```

The build reads about 3.5 GB of sources, needs about 7 GB of memory and
35 minutes, and writes
`.local/vocab-packs/NeoAnki-Ukrainian-Dictionary.neovocab` plus a
`NeoAnki-Ukrainian-Dictionary.stats.json` coverage report.
`build_ukrainian_dictionary.py` assembles the entries in this order:

- **Meanings.** СУМ-11 comes first. Its StarDict articles sometimes leave
  header grammar in the first meaning; the builder returns it to the
  `dictionaryHeader` trait: inflections (`роблю́, ро́биш; …; недок.`), the
  paired-aspect headword (`РОЗДЯГТИ́, …; док., перех.`), a plural (`ді́ти, е́й).`),
  a preposition's case preamble (`Сполучення з прийм. на виражають:`) and
  leading labels (`а, с.`, `розм.`). Case government (`із знах. в.`) stays with
  its meaning. The letter homograph of *і*, *з*, *й* moves after the word's
  meanings, and a leading `див. …` reference moves after the meanings that
  other sources give, so the first meaning shown is a definition. A Ukrainian
  Wiktionary sense that matches
  a СУМ-11 meaning lends it its examples and its synonyms, antonyms, hypernyms
  and hyponyms, kept as sense labels (`синоніми: гай, бір`). A Wiktionary sense
  that shares neither words nor stems with any СУМ-11 meaning becomes a sense
  labelled `Вікісловник`, and a page СУМ-11 lacks becomes its own entry
  (*протокол*, *банер*). Other Ukrainian definitions come from the dictionary
  of foreign words (Мельничук): its origin (`лат. actio – дія`) becomes a trait
  and its gender sign (`♂`, `♀`, `⚲`) a noun gender. A common noun that no
  dictionary defines takes the lead sentence of the Ukrainian Wikipedia article
  with its exact title (UberText 2 Wikipedia layer) as a sense labelled
  `Вікіпедія`, and the article's stressed title as a pronunciation. Leads about
  places, people, works and organizations, and leads with digits (a lost
  formula or unit template), are skipped.
  The phraseological dictionary adds idioms with attributed quotations, the
  dictionary of ancient mythology adds names, and the supplement adds sourced
  headwords. A ВЕСУМ lemma that no dictionary defines but that UberText counts
  at least 200 times becomes an entry with forms, stress, IPA and corpus
  examples.
- **Grammar.** The canonical form carries `partOfSpeech`, `gender`, `animacy`,
  `aspect` and `number` traits. Each comes from the first source that has a
  single reading of the word: the СУМ-11 header (`ч.`, `недок.`; the first
  aspect label is the headword's own, and only `док. і недок.` is biaspectual),
  a СУМ-11 meaning formula (`Присл. до …` → adverb, `Жін. до …` → feminine
  noun), ВЕСУМ lemma
  features in UniMorph's fourth column, Ukrainian Wiktionary templates, the
  ВЕСУМ lemma lists, and Kaikki tags. Every ВЕСУМ form is an `inflected` form.
  Each of its analyses is an `analysis` trait (`genitive plural`,
  `past feminine singular`), and its stressed spelling is a `stressed` trait.
  The stressed spelling comes from Kaikki's paradigm for that word, else the
  stress dictionary. Where neither has the form, four grammar rules derive it,
  each recorded in a `stressDerivation` trait: an analytic future joins the
  stress of `бу́ду` and the infinitive; a synthetic future (`чита́тиму`) keeps
  the infinitive's stress; a `-сь` form keeps the stress of its `-ся` twin; a
  full adjective keeps fixed stem or ending stress. Hiding each form of the
  stress dictionary in turn, the rules agree with it on 94,287 of 94,287
  synthetic futures, 114,945 of 114,983 `-сь` forms and 2,339,754 of 2,339,783
  adjective forms. Stress for hyphenated compounds and phrases from their
  parts was rejected: it conflicts with the dictionary in 4.2% and 4.4% of
  cases. The text of each form stays unstressed, so lookups match it. Wiktionary etymology, phraseologisms and related words become
  `etymology`, `phrase` and `relatedWord` traits.
- **Pronunciation.** Pronunciations attached to the headword come in this
  order: the stressed СУМ-11 headword, then other stressed spellings from
  Wiktionary, Kaikki, the stress dictionary and every heteronym variant
  (`за́мок`, `замо́к`). Next is IPA that ipa-uk generates from each stressed
  spelling, then IPA from Ukrainian and English Wiktionary when it differs.
  Last are MFA phone sequences (`mfa-phones`). Every pronunciation has a label
  naming its source.
- **Examples.** СУМ-11 literary quotations stay with their meanings.
  Phraseology quotations target the idiom from its first to its last bold
  word. A quotation without an exact form of the headword targets the aspect
  partner named by `Док. до …`/`Недок. до …`, else the one word sharing all but
  two letters of the lemma's stem (at least five) that is not a known form of
  another part of speech: on quotations that already have a target this picks
  another word in 11 of 251,865 cases. Ukrainian
  Wiktionary examples join the meaning they illustrate, with the highlighted
  word as the exact cloze target. Examples that repeat a СУМ-11 quotation are
  skipped. An entry with fewer than five examples takes unlinked Wiktionary and
  Kaikki examples (Ukrainian text only). It then takes corpus sentences, in
  order, from Tatoeba, UD Ukrainian-IU, UD Ukrainian-ParlaMint, BRUK, Leipzig
  news 2020, Wikiquote, Wikisource (modern orthography only), UberText 2
  fiction, the other Leipzig corpora and UberText 2 Wikipedia, until it has
  five. Sentences in pre-1920s, Russian or Zhelekhivka spelling are skipped. A sentence qualifies only when it
  contains the word exactly once. UD and BRUK sentences match by their
  annotated lemma. Tatoeba and Leipzig sentences match through a word form
  that belongs to only one entry. Corpus sentences go to the entry's only
  meaning. When an entry has several meanings, they go to a separate
  definition-less `corpus-example` sense, so a sentence never shows under the
  wrong meaning. Within a meaning, examples with a cloze target come first,
  then modern sentences (Tatoeba, then UD, BRUK, Leipzig and UberText
  fiction), then dictionary quotations, then Wikipedia and Wikisource text.
- **Frequency.** The entry `frequency` is the UberText 2 lemma count for its
  part of speech.

Some gaps cannot be closed from open data. UberText counts lemmas, not
phrases, so idioms have no frequency. A meaning of a several-meaning entry
gets no corpus sentence because no reliable word-sense disambiguation exists
for Ukrainian. СУМ-11 lists homograph meanings in its own order, and no open
source gives per-meaning frequencies to reorder them. Abbreviations (`с.`,
`див.`) take no corpus examples because their expansion is ambiguous.

The pack mixes non-commercial (ВЕСУМ, UD-IU and BRUK are CC BY-NC-SA 4.0),
share-alike and undeclared terms. Wikiquote, Wikisource and Wikipedia text is
CC BY-SA 4.0, the Leipzig corpora are CC BY 4.0, and UberText 2 fiction is
third-party copyrighted text distributed for research. Keep it for personal local use. The tracked
lock pins the Kaikki and Tatoeba exports of 14 December 2026: their URLs do not
keep older snapshots.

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

## Export a built pack as text

A compiled pack converts back to the JSONL and metadata that built it, so a
pack can be kept or shared as text and rebuilt without its source archives:

```sh
swift run neoanki-vocab export \
  --pack .local/vocab-packs/v3/NeoAnki-Ukrainian-Dictionary.neovocab \
  --output .local/vocab-packs/neoanki.dictionary.uk-uk.jsonl
swift run neoanki-vocab compile \
  --input .local/vocab-packs/neoanki.dictionary.uk-uk.jsonl \
  --metadata .local/vocab-packs/neoanki.dictionary.uk-uk.metadata.json \
  --output .local/vocab-packs/Rebuilt-Ukrainian.neovocab
```

`--metadata` defaults to `NAME.metadata.json` beside `NAME.jsonl`. It keeps the
pack's title, summary, languages, capabilities, and the full provenance,
attribution, and license text. The rebuilt format 2 database is byte-identical
to the exported one, which `compile` confirms with "Database matches the
exported pack." See
[Export a pack as text](../../docs/OFFLINE_VOCABULARY.md#export-a-pack-as-text).

## Downloaded inventory

Retrieval date: **2026-07-31**; Wikiquote, Wikisource, UberText 2 sentence
layers and the Leipzig corpora other than news 2020: **2026-12-14**. Locked
logical payload: **3,552,089,622 bytes**. The present snapshot occupies
approximately **3.4 GiB**; `.git` metadata and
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
| `leipzig-ukr-news-2024-1M.tar.gz` | `https://downloads.wortschatz-leipzig.de/corpora/ukr_news_2024_1M.tar.gz` | 216,049,271 | `b3a5436a0f44c891f8beb71c1d7a2b0c038dafe25d4705b35fe378cb698fbb0d` |
| `leipzig-ukr-newscrawl-2018-1M.tar.gz` | `https://downloads.wortschatz-leipzig.de/corpora/ukr_newscrawl_2018_1M.tar.gz` | 225,919,426 | `f7ac7122a35fc287cb0d8cb550ac68dccc59de8d91d81518a36a19d14cf723bd` |
| `leipzig-ukr-ua-web-2015-1M.tar.gz` | `https://downloads.wortschatz-leipzig.de/corpora/ukr-ua_web_2015_1M.tar.gz` | 238,815,760 | `8822890ca5098d93e9be7dd4ca4c29de86e33bd23d96a86236841caa3d7eba81` |
| `leipzig-ukr-web-2012-1M.tar.gz` | `https://downloads.wortschatz-leipzig.de/corpora/ukr_web_2012_1M.tar.gz` | 233,398,357 | `a2b25a56307103b9d18feb9a555f8f0dbcc26812c1bcf911ea3c56582c76da4b` |
| `leipzig-ukr-mixed-2012-1M.tar.gz` | `https://downloads.wortschatz-leipzig.de/corpora/ukr_mixed_2012_1M.tar.gz` | 237,514,500 | `6aa6632c6bc6e1b60bb4a515774789eb4da6cac20c4af65bf54ac7375f855a5d` |
| `ukwikiquote-pages-articles.xml.bz2` | `https://dumps.wikimedia.org/ukwikiquote/20261201/ukwikiquote-20261201-pages-articles.xml.bz2` | 20,384,918 | `5f53d9c91c9bb1f31ba67d97b3e37dc57beec88646ac36e2148befd5f81c67e9` |
| `ukwikiquote-sha1sums.txt` | `https://dumps.wikimedia.org/ukwikiquote/20261201/ukwikiquote-20261201-sha1sums.txt` | 3,366 | `8423cd42e1936371535b66a156244fd15c0e8fd7acc14d636a70cc0e887829b5` |
| `ukwikisource-pages-articles.xml.bz2` | `https://dumps.wikimedia.org/ukwikisource/20261201/ukwikisource-20261201-pages-articles.xml.bz2` | 157,990,155 | `fb4fed15d8f5ce99daab58e1bac3ace8d7162bea782f7e0cfd29ca647c608289` |
| `ukwikisource-sha1sums.txt` | `https://dumps.wikimedia.org/ukwikisource/20261201/ukwikisource-20261201-sha1sums.txt` | 3,406 | `c2c0202db78124663f0b4eecef1fb21bb64b8ea263f265329667d177fd3e023d` |
| `ubertext-2-fiction-sentenced.txt.bz2` | `https://lang.org.ua/static/downloads/ubertext2.0/fiction/sentenced/ubertext.fiction.filter_rus_gcld+short.text_only.txt.bz2` | 416,647,281 | `ccd8eb85a36b0ce9d027a9f7755aa8207c8e8ff40641dafd76dcccfd702a49b5` |
| `ubertext-2-wikipedia-sentenced.txt.bz2` | `https://lang.org.ua/static/downloads/ubertext2.0/wikipedia/sentenced/ubertext.wikipedia.filter_rus_gcld+short.text_only.txt.bz2` | 841,639,138 | `7e774e3bf510b08c9ab3fa49dd4f7b990ba1667492bca3b2121932f1a96d8f3b` |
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
| Leipzig Ukrainian news 2024, newscrawl 2018, web 2012 and 2015, mixed 2012 (1M each) | One million shuffled sentences per corpus with source maps; TSV-like text in TAR/GZip | Leipzig download terms: CC BY 4.0 for the collection; sentences keep their source metadata. |
| Ukrainian Wikiquote dump | Quotations (`{{Q|Цитата=…}}` and bulleted quotes) attributed to their page; MediaWiki XML | CC BY-SA 4.0; the dump's SHA-1 manifest is cross-checked. |
| Ukrainian Wikisource dump | Public-domain and freely licensed texts; only sentences in modern orthography are used, attributed to author and title; MediaWiki XML | Wikisource content terms (CC BY-SA 4.0; most texts public domain); SHA-1 manifest cross-checked. |
| UberText 2 fiction and Wikipedia `sentenced` layers | One sentence per line, documents separated by blank lines; BZip2 text | Wikipedia layer CC BY-SA 4.0. The fiction layer is third-party copyrighted literature that lang-uk distributes for research and fair use; personal local use only. |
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
- The Wikiquote and Wikisource archives' SHA-1s matched their dated Wikimedia
  manifests (`af6cf52c2222b702a27a28ba54356932d335cc5a` and
  `6798392f060b7216943a653d991856e2628b7aa7`); `download-ukrainian.sh` repeats the
  check for all three Wikimedia dumps, and `build-ukrainian-offline-packs.sh
  --complete` verifies the SHA-256 of every locked archive it reads.
- The five added Leipzig archives each contained a `*-sentences.txt` member,
  and both UberText 2 sentence layers decompressed to one sentence per line.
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
| Other UberText 2 layers | Optional, up to 3.5 GB per layer. The lemma-frequency dictionary and the fiction and Wikipedia sentence layers are locked; the news, social and court layers are not: news is already covered by six Leipzig corpora, and social and court text is a poor source of learner examples. |
| GRAC | Not downloaded. It is an excellent online corpus, but no supported bulk dataset download suitable for an offline adapter was found. |
| Lingua Libre/Wikimedia Commons Ukrainian pronunciation audio | Not downloaded. More than 16K individual Commons pronunciation files exist, but no verified Ukrainian bulk package was found; crawling individual files was intentionally avoided. |
| FreeDict Ukrainian dictionary | Not found in the current FreeDict API catalog. |
