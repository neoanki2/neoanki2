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
  "japanese/JMdict_e_examp.gz bbb29cd085e090f93aeafdcfa5a9d7a35dd0b2d9bdd47151da861cf3860f9672"
  "japanese/jpn_sentences_detailed.tsv.bz2 7725f5e04795db081c20d615a66a79780e77df1577c088074bfe72a477dab543"
  "japanese/jpn_sentences_CC0.tsv.bz2 39e6768de61f901a0904d9e74e554772d4e12286121ec3e2c6bd5307ce543465"
  "japanese/BCCWJ_frequencylist_suw_ver1_0.zip 4e082faa51bedb77b69003358b55278c6736fd32124fc38a93b1b125c64834ba"
  "japanese/kanjium-accents.txt 8bd0dd127dab32ceec94cb03ab1ba6b68858ea73421dfa1731af2f373deb4f20"
  "japanese/jpn_indices.tar.bz2 3ac694cdad7ace5d837856335493d55a0fcc0d090d8392dbd0a5d1eae4077cf3"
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
    --output "$staging/english.jsonl"
  vocab compile --input "$staging/english.jsonl" --output "$staging/pack.neovocab" \
    --id neoanki.dictionary.en-en --title 'NeoAnki English Dictionary' \
    --summary 'English meanings, examples and quotations from Open English WordNet 2025 and English Wiktionary; IPA by accent and enPR; inflections; Tatoeba sentences; CMUdict US pronunciations; OANC word frequencies.' \
    --language en --target-language en --host-language en \
    --capability lexicon --capability corpus --capability morphology --capability pronunciation --capability frequency \
    --source-id neoanki-english \
    --source-name 'Open English WordNet, English Wiktionary (Kaikki.org), Tatoeba, CMUdict, OANC and SemCor' \
    --attribution 'Open English WordNet Community, derived from Princeton WordNet; Wiktionary contributors via Kaikki.org (wiktextract); Tatoeba contributors; Carnegie Mellon University Pronouncing Dictionary; usage counts from the OANC word list by Lingevo and Princeton WordNet 3.1 SemCor' \
    --license 'Open English WordNet CC BY 4.0; English Wiktionary CC BY-SA 4.0 and GFDL; Tatoeba CC BY 2.0 FR (CC0 where marked); CMUdict BSD-style license; OANC word list by Lingevo (unrestricted use); Princeton WordNet 3.1 SemCor counts (WordNet 3.1 license)' \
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
    --output "$staging/japanese.jsonl"
  vocab compile --input "$staging/japanese.jsonl" --output "$staging/pack.neovocab" \
    --id neoanki.dictionary.ja-en --title 'NeoAnki Japanese–English Dictionary' \
    --summary 'JMdict English meanings, kana readings and Tokyo pitch accent (Kanjium), sense-linked Tatoeba examples with English translations, BCCWJ word frequencies.' \
    --language ja --target-language ja --host-language en \
    --capability lexicon --capability corpus --capability morphology --capability pronunciation --capability frequency \
    --source-id neoanki-japanese --source-name 'JMdict, Kanjium, Tatoeba (Tanaka Corpus) and BCCWJ' \
    --attribution 'Electronic Dictionary Research and Development Group (EDRDG); pitch accents from Kanjium (mifunetoshiro); Tatoeba contributors and the Tanaka Corpus index; word frequencies from the BCCWJ frequency list, National Institute for Japanese Language and Linguistics (NINJAL)' \
    --license 'JMdict CC BY-SA 4.0; Kanjium CC BY-SA 4.0; Tatoeba CC BY 2.0 FR (CC0 where marked); BCCWJ frequency list CC BY-NC-ND 3.0, free for research and educational use' \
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
