#!/usr/bin/env bash
# Builds the NeoAnki English Dictionary and the NeoAnki Japanese–English Dictionary from local,
# pinned inputs under .local/vocab-sources (see README.md); performs no network access.
#
# Usage: Tools/VocabularySources/build-english-japanese-packs.sh [english|japanese]...

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TOOLS="$REPO_ROOT/Tools/VocabularySources"
SOURCES="${VOCAB_SOURCES:-$REPO_ROOT/.local/vocab-sources}"
PACKS="${VOCAB_PACKS:-$REPO_ROOT/.local/vocab-packs}"
SCRATCH="${SWIFT_SCRATCH_PATH:-$REPO_ROOT/.build}"

# Each input with the SHA-256 of the verified snapshot.
PINS=(
  "english/english-wordnet-2025.xml.gz 9ca6d1dcb75f822fdd66617f7d9da48142ace38dd544d6ad5e2feca1674ad3fe"
  "english/kaikki.org-dictionary-English.jsonl.gz 4d03b6cba283744756c57ff661c2c6cbfe34fcf8ff513a966576cf7d97e91a99"
  "english/oanc_wordfreq_written.csv 855339c4623c94dd106e9f967e7b018f450019f97e0d8bf3eae27fc39f83e6e7"
  "english/eng_sentences_detailed.tsv.bz2 e6e5569bfd078aed816ad7670333e4241b59373014a39783a347d232e7b4d7f3"
  "english/eng_sentences_CC0.tsv.bz2 5f618742ccf2485934b2f56573d6b4f61bc7a6ccc6e87e0c12ddb6a47f554cfa"
  "english/cmudict.dict 81917843c7f44ce2b094ac63873c2c7a4cf802040792c455ba3ca406891c3d22"
  "english/britfone/britfone.main.3.0.1.csv 59f197e98520856d1cc88e380beb54e4314d8712efc4d588b6778819c502d920"
  "english/semcor/semcor.zip 126fa2e829ab63edd5b3fd9de45ef1d60d6880e01e25abc55b5ac7918a824655"
  "english/glosstag/WordNet-3.0-glosstag.tar.bz2 c7b8318ac873ecbea14b225f33465210ec20ce19d9c6f7fc82bbbbe1e6b3080a"
  "english/leipzig/eng_wikipedia_2016_1M.tar.gz 42cc4e689b93a320151fa4378572db9d6c5a5eee6e13c966fdefe77954d6596d"
  "english/wordfreq/large_en.msgpack.gz dffae8066b78dce0a6667cf5f58e567054f902674667090a7ac8a8a44628b05c"
  "japanese/JMdict_e_examp.gz bbb29cd085e090f93aeafdcfa5a9d7a35dd0b2d9bdd47151da861cf3860f9672"
  "japanese/jpn_sentences_detailed.tsv.bz2 7725f5e04795db081c20d615a66a79780e77df1577c088074bfe72a477dab543"
  "japanese/jpn_sentences_CC0.tsv.bz2 39e6768de61f901a0904d9e74e554772d4e12286121ec3e2c6bd5307ce543465"
  "japanese/BCCWJ_frequencylist_suw_ver1_0.zip 4e082faa51bedb77b69003358b55278c6736fd32124fc38a93b1b125c64834ba"
  "japanese/kanjium-accents.txt 8bd0dd127dab32ceec94cb03ab1ba6b68858ea73421dfa1731af2f373deb4f20"
  "japanese/jpn_indices.tar.bz2 3ac694cdad7ace5d837856335493d55a0fcc0d090d8392dbd0a5d1eae4077cf3"
  "japanese/jpn-eng_links.tsv.bz2 0a378ced15449eddfa73c37a38206b195336eb8b7d6f4cc059ca2182053e13a5"
  "japanese/BCCWJ_frequencylist_luw_ver1_0.zip 0a23e56283187ed4f65d70b89919e05652470474855e1d35566d4039ecb7973a"
  "japanese/unidic-cwj-3.1.1.zip 6f547a3e715639a3e0178a22df94223a147d95aceb112a590f2d684c644ad310"
  "japanese/kaikki.org-dictionary-Japanese.jsonl.gz 1e0b1e48498e5af6665bad258c5b713b824ff6cc8f6b7d8d9e33c2ad89838158"
  "japanese/kftt-data-1.0.tar.gz fcfcaa670d6d59aa691b0e909c0d7c393852dd2fb1d6310fda9b3282dc6d1638"
)

verify() {
  local prefix="$1" pin path digest
  for pin in "${PINS[@]}"; do
    path="${pin%% *}"
    digest="${pin##* }"
    [[ "$path" == "$prefix"/* ]] || continue
    [[ -f "$SOURCES/$path" ]] || { echo "Missing input: $SOURCES/$path" >&2; exit 1; }
    [[ "$(shasum -a 256 "$SOURCES/$path" | awk '{print $1}')" == "$digest" ]] || {
      echo "Checksum mismatch: $SOURCES/$path" >&2
      exit 1
    }
  done
}

vocab() { swift run --package-path "$REPO_ROOT" --scratch-path "$SCRATCH" neoanki-vocab "$@"; }

english() {
  verify english
  local staging output="$PACKS/NeoAnki-English.neovocab"
  [[ ! -e "$output" ]] || { echo "Move the previous output aside first: $output" >&2; exit 1; }
  staging="$(mktemp -d "$PACKS/.english.XXXXXX")"
  STAGING_DIRS+=("$staging")
  python3 "$TOOLS/normalize_wiktionary_english.py" \
    --wordnet "$SOURCES/english/english-wordnet-2025.xml.gz" \
    --wiktionary "$SOURCES/english/kaikki.org-dictionary-English.jsonl.gz" \
    --oanc "$SOURCES/english/oanc_wordfreq_written.csv" \
    --tatoeba-details "$SOURCES/english/eng_sentences_detailed.tsv.bz2" \
    --tatoeba-cc0 "$SOURCES/english/eng_sentences_CC0.tsv.bz2" \
    --cmudict "$SOURCES/english/cmudict.dict" \
    --britfone "$SOURCES/english/britfone/britfone.main.3.0.1.csv" \
    --semcor "$SOURCES/english/semcor/semcor.zip" \
    --gloss-corpus "$SOURCES/english/glosstag/WordNet-3.0-glosstag.tar.bz2" \
    --leipzig "$SOURCES/english/leipzig/eng_wikipedia_2016_1M.tar.gz" \
    --wordfreq "$SOURCES/english/wordfreq/large_en.msgpack.gz" \
    --output "$staging/english.jsonl"
  vocab compile --input "$staging/english.jsonl" --output "$staging/pack.neovocab" \
    --id neoanki.dictionary.en-en --title 'NeoAnki English Dictionary' \
    --summary 'English meanings, examples and quotations from Open English WordNet 2025 and English Wiktionary; sense-tagged SemCor sentences and WordNet Gloss Corpus uses; Tatoeba and Wikipedia sentences for single-sense words; IPA by accent and enPR; CMUdict US and Britfone UK pronunciations; inflections; OANC and wordfreq word frequencies.' \
    --language en --target-language en --host-language en \
    --capability lexicon --capability corpus --capability morphology --capability pronunciation --capability frequency \
    --source-id neoanki-english \
    --source-name 'Open English WordNet, English Wiktionary (Kaikki.org), SemCor, Princeton WordNet Gloss Corpus, Tatoeba, Wikipedia (Leipzig Corpora Collection), CMUdict, Britfone, OANC and wordfreq' \
    --attribution 'Open English WordNet Community, derived from Princeton WordNet; Wiktionary contributors via Kaikki.org (wiktextract); SemCor 3.0, Princeton University, WordNet 3.0 mapping by Rada Mihalcea; Princeton WordNet Gloss Corpus; Tatoeba contributors; Wikipedia contributors, sentences from the Leipzig Corpora Collection (eng_wikipedia_2016_1M); Carnegie Mellon University Pronouncing Dictionary; Britfone by Jose Llarena; usage counts from the OANC word list by Lingevo and Princeton WordNet 3.1 SemCor; wordfreq by Robyn Speer, with SUBTLEX-US and SUBTLEX-UK by Marc Brysbaert et al., OpenSubtitles 2018, Google Books Ngrams, Wikipedia, the Leeds Internet Corpus, ParaCrawl, Reddit and Twitter' \
    --license 'Open English WordNet CC BY 4.0; English Wiktionary CC BY-SA 4.0 and GFDL; SemCor 3.0, Princeton WordNet Gloss Corpus and WordNet 3.1 SemCor counts (WordNet license); Tatoeba CC BY 2.0 FR (CC0 where marked); Wikipedia sentences CC BY-SA (Leipzig Corpora Collection); CMUdict BSD-style license; Britfone MIT; OANC word list by Lingevo (unrestricted use); wordfreq data CC BY-SA 4.0 (SUBTLEX is freely available data)' \
    --source-url https://en-word.net/downloads
  vocab validate --pack "$staging/pack.neovocab"
  mv "$staging/pack.neovocab" "$output"
  echo "English pack ready: $output"
}

japanese() {
  verify japanese
  verify english
  local staging output="$PACKS/NeoAnki-Japanese-English.neovocab"
  [[ ! -e "$output" ]] || { echo "Move the previous output aside first: $output" >&2; exit 1; }
  staging="$(mktemp -d "$PACKS/.japanese.XXXXXX")"
  STAGING_DIRS+=("$staging")
  python3 "$TOOLS/normalize_learning_dictionaries.py" jmdict \
    --input "$SOURCES/japanese/JMdict_e_examp.gz" \
    --tatoeba-details "$SOURCES/japanese/jpn_sentences_detailed.tsv.bz2" \
    --tatoeba-cc0 "$SOURCES/japanese/jpn_sentences_CC0.tsv.bz2" \
    --bccwj "$SOURCES/japanese/BCCWJ_frequencylist_suw_ver1_0.zip" \
    --accents "$SOURCES/japanese/kanjium-accents.txt" \
    --tanaka-indices "$SOURCES/japanese/jpn_indices.tar.bz2" \
    --tatoeba-english "$SOURCES/english/eng_sentences_detailed.tsv.bz2" \
    --tatoeba-links "$SOURCES/japanese/jpn-eng_links.tsv.bz2" --exact-links \
    --bccwj-long-units "$SOURCES/japanese/BCCWJ_frequencylist_luw_ver1_0.zip" \
    --unidic "$SOURCES/japanese/unidic-cwj-3.1.1.zip" \
    --wiktionary "$SOURCES/japanese/kaikki.org-dictionary-Japanese.jsonl.gz" \
    --kftt "$SOURCES/japanese/kftt-data-1.0.tar.gz" \
    --output "$staging/japanese.jsonl"
  vocab compile --input "$staging/japanese.jsonl" --output "$staging/pack.neovocab" \
    --id neoanki.dictionary.ja-en --title 'NeoAnki Japanese–English Dictionary' \
    --summary 'JMdict English meanings and parts of speech; kana readings and Tokyo pitch accent (Kanjium, UniDic); sense-linked Tatoeba, English Wiktionary and KFTT examples with English translations; BCCWJ short- and long-unit word frequencies.' \
    --language ja --target-language ja --host-language en \
    --capability lexicon --capability corpus --capability morphology --capability pronunciation --capability frequency \
    --source-id neoanki-japanese \
    --source-name 'JMdict, Kanjium, UniDic, Tatoeba (Tanaka Corpus), English Wiktionary (Kaikki.org), KFTT and BCCWJ' \
    --attribution 'Electronic Dictionary Research and Development Group (EDRDG); pitch accents from Kanjium (mifunetoshiro) and UniDic (NINJAL); Tatoeba contributors and the Tanaka Corpus index; Wiktionary contributors via Kaikki.org (wiktextract); KFTT (Graham Neubig) from the NICT Japanese-English Bilingual Corpus of Wikipedia'"'"'s Kyoto Articles; word frequencies from the BCCWJ short- and long-unit frequency lists, National Institute for Japanese Language and Linguistics (NINJAL)' \
    --license 'JMdict CC BY-SA 4.0; Kanjium CC BY-SA 4.0; UniDic BSD 3-Clause (or LGPL/GPL); Tatoeba CC BY 2.0 FR (CC0 where marked); English Wiktionary CC BY-SA 4.0 and GFDL; KFTT CC BY-SA 3.0; BCCWJ frequency lists CC BY-NC-ND 3.0, free for research and educational use (non-commercial)' \
    --source-url https://www.edrdg.org/wiki/index.php/JMdict-EDICT_Dictionary_Project
  vocab validate --pack "$staging/pack.neovocab"
  mv "$staging/pack.neovocab" "$output"
  echo "Japanese pack ready: $output"
}

STAGING_DIRS=()
cleanup() { [[ ${#STAGING_DIRS[@]} -eq 0 ]] || rm -rf "${STAGING_DIRS[@]}"; }
trap cleanup EXIT

mkdir -p "$PACKS"
targets=("$@")
[[ ${#targets[@]} -gt 0 ]] || targets=(english japanese)
for target in "${targets[@]}"; do
  case "$target" in
    english) english ;;
    japanese) japanese ;;
    *) echo "Usage: $0 [english|japanese]..." >&2; exit 2 ;;
  esac
done
