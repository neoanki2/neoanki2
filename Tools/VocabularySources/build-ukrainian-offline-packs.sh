#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SOURCE_ROOT="$REPO_ROOT/.local/vocab-sources/ukrainian"
PACK_ROOT="$REPO_ROOT/.local/vocab-packs"
ARCHIVE="$SOURCE_ROOT/archives/Stardict.Ukr.zip"
STRESS="$SOURCE_ROOT/github/ukrainian-word-stress-dictionary/stress.txt"
HETERONYMS="$SOURCE_ROOT/github/ukrainian-heteronyms-dictionary/heteronyms.tsv"
FREQUENCY="$SOURCE_ROOT/archives/ubertext-2-frequency.csv.xz"
NORMALIZER="$REPO_ROOT/Tools/VocabularySources/normalize_stardict_ukrainian.py"
UK_COMPLETE_SUMMARY="Ukrainian meanings from СУМ-11, Ukrainian Wiktionary and the dictionaries of foreign words, phraseology and ancient mythology; every ВЕСУМ form with its grammar and stress (dictionary stress, or a labelled grammar rule where Ukrainian fixes it); stress variants, IPA and MFA phones; literary, Wiktionary and corpus examples (Tatoeba, UD, BRUK, Leipzig, Wikiquote, Wikisource, UberText 2 fiction and Wikipedia) with exact cloze targets; UberText 2 frequencies."
UK_COMPLETE_SOURCES="СУМ-11, Вікісловник, Словник іншомовних слів, Фразеологічний словник, Словник античної міфології, ВЕСУМ (dict_uk) and its lists via UniMorph, ULIF stress and heteronym dictionaries, ipa-uk, MFA, Kaikki.org, Tatoeba, UD Ukrainian-IU and ParlaMint, BRUK, Leipzig Corpora (news 2020 and 2024, newscrawl 2018, web 2012 and 2015, mixed 2012), Вікіцитати, Вікіджерела, UberText 2 (fiction and Wikipedia sentences, frequencies)"
UK_COMPLETE_ATTRIBUTION="СУМ-11 (Інститут мовознавства НАН України) and the foreign-word, phraseological and mythology dictionaries from the StarDict Ukrainian bundle; Ukrainian Wiktionary contributors; ВЕСУМ/dict_uk by A. Rysin and contributors, via UniMorph; stress and heteronym data derived from ULIF «Словники України» (lang-uk); ipa-uk (lang-uk); Montreal Forced Aligner Ukrainian dictionary; English Wiktionary contributors via Kaikki.org (Ukrainian text, forms, tags and IPA only); Tatoeba contributors; Universal Dependencies UD Ukrainian-IU and ParlaMint; BRUK (brown-uk); Leipzig Corpora Collection (Universität Leipzig); Ukrainian Wikiquote and Wikisource contributors; Ukrainian Wikipedia contributors and the fiction libraries collected in UberText 2.0 (D. Chaplynskyi, lang-uk)"
UK_COMPLETE_LICENSE="Personal local use only. Mixed terms: СУМ-11 and StarDict dictionaries undeclared; Wiktionary, Wikiquote, Wikisource and Wikipedia CC BY-SA 4.0; ВЕСУМ CC BY-NC-SA 4.0 (non-commercial); UD Ukrainian-IU and BRUK CC BY-NC-SA 4.0 (non-commercial); UD ParlaMint CC BY-SA 4.0; Tatoeba CC BY 2.0 FR; Leipzig CC BY 4.0; MFA CC BY 4.0; ipa-uk MIT; stress dictionaries undeclared; UberText 2 frequencies and fiction sentences under its research/fair-use terms (fiction is third-party copyrighted text)"
CACHE_BUILDER="$REPO_ROOT/Tools/VocabularySources/build_ukrainian_source_cache.py"

for command_name in jq python3 shasum swift; do
  command -v "$command_name" >/dev/null || {
    echo "Required command not found: $command_name" >&2
    exit 1
  }
done

source_files=("$ARCHIVE" "$STRESS" "$HETERONYMS" "$FREQUENCY")
# Leipzig corpora in the order the dictionary reads them for examples.
LEIPZIG_ARCHIVES=(
  "$SOURCE_ROOT/archives/leipzig-ukr-news-2020-1M.tar.gz"
  "$SOURCE_ROOT/archives/leipzig-ukr-news-2024-1M.tar.gz"
  "$SOURCE_ROOT/archives/leipzig-ukr-newscrawl-2018-1M.tar.gz"
  "$SOURCE_ROOT/archives/leipzig-ukr-ua-web-2015-1M.tar.gz"
  "$SOURCE_ROOT/archives/leipzig-ukr-web-2012-1M.tar.gz"
  "$SOURCE_ROOT/archives/leipzig-ukr-mixed-2012-1M.tar.gz"
)
if [[ "${1:-}" == "--complete" && $# -eq 1 ]]; then
  COMPLETE_SOURCES=(
    "$SOURCE_ROOT/github/unimorph-ukr/ukr.xz"
    "$SOURCE_ROOT/archives/ukwiktionary-latest-pages-articles.xml.bz2"
    "$SOURCE_ROOT/archives/ukrainian_mfa.dict"
    "$SOURCE_ROOT/archives/kaikki.org-dictionary-Ukrainian.jsonl.gz"
    "$SOURCE_ROOT/archives/tatoeba-ukr-sentences.tsv.bz2"
    "${LEIPZIG_ARCHIVES[@]}"
    "$SOURCE_ROOT/archives/ukwikiquote-pages-articles.xml.bz2"
    "$SOURCE_ROOT/archives/ukwikisource-pages-articles.xml.bz2"
    "$SOURCE_ROOT/archives/ubertext-2-fiction-sentenced.txt.bz2"
    "$SOURCE_ROOT/archives/ubertext-2-wikipedia-sentenced.txt.bz2"
  )
  source_files+=("${COMPLETE_SOURCES[@]}")
elif [[ "${1:-}" == "--sum11-examples" && $# -eq 1 ]]; then
  FORMS="$SOURCE_ROOT/github/unimorph-ukr/ukr.xz"
  if [[ ! -f "$FORMS" ]]; then
    FORMS="$SOURCE_ROOT/morphology/unimorph-ukr.xz"
  fi
  source_files=("$ARCHIVE" "$FORMS")
elif [[ $# -ne 0 ]]; then
  echo "Usage: $0 [--sum11-examples | --complete]" >&2
  exit 2
fi

for source_file in "${source_files[@]}"; do
  [[ -f "$source_file" ]] || {
    echo "Locked Ukrainian source is missing: $source_file" >&2
    exit 1
  }
done

LOCK="$REPO_ROOT/Tools/VocabularySources/ukrainian-sources.lock.json"
verify_locked_source() {
  local path="$1" relative expected actual
  relative="${path#"$SOURCE_ROOT/"}"
  expected="$(jq -r --arg path "$relative" '.files[] | select(.path == $path) | .sha256' "$LOCK")"
  [[ -n "$expected" ]] || return 0
  actual="$(shasum -a 256 "$path" | awk '{print $1}')"
  [[ "$expected" == "$actual" ]] || {
    echo "Locked source checksum mismatch: $path" >&2
    exit 1
  }
}
verify_locked_source "$ARCHIVE"
if [[ "${1:-}" == "--complete" ]]; then
  # Every locked archive the complete dictionary reads is verified before use.
  for source_file in "${source_files[@]}"; do
    [[ "$source_file" == "$ARCHIVE" ]] || verify_locked_source "$source_file"
  done
fi

mkdir -p "$PACK_ROOT"

if [[ "${1:-}" == "--complete" ]]; then
  output="$PACK_ROOT/NeoAnki-Ukrainian-Dictionary.neovocab"
  if [[ -e "$output" ]]; then
    echo "Move the previous output aside before rebuilding: $output" >&2
    exit 1
  fi
  for directory in vesum-dict_uk/data/dict ipa-uk ud-ukrainian-iu ud-ukrainian-parlamint brown-uk-corpus/data/disambig; do
    [[ -d "$SOURCE_ROOT/github/$directory" ]] || {
      echo "Locked Ukrainian source is missing: $SOURCE_ROOT/github/$directory" >&2
      exit 1
    }
  done
  staging="$(mktemp -d "$PACK_ROOT/.uk-complete.XXXXXX")"
  trap 'rm -rf "$staging"' EXIT
  python3 "$REPO_ROOT/Tools/VocabularySources/build_ukrainian_dictionary.py" \
    --stardict "$ARCHIVE" \
    --unimorph "$SOURCE_ROOT/github/unimorph-ukr/ukr.xz" \
    --supplement "$REPO_ROOT/Tools/VocabularySources/ukrainian-supplement.jsonl" \
    --wiktionary "$SOURCE_ROOT/archives/ukwiktionary-latest-pages-articles.xml.bz2" \
    --vesum "$SOURCE_ROOT/github/vesum-dict_uk/data/dict" \
    --stress "$STRESS" --heteronyms "$HETERONYMS" \
    --ipa-uk "$SOURCE_ROOT/github/ipa-uk" \
    --mfa "$SOURCE_ROOT/archives/ukrainian_mfa.dict" \
    --ubertext "$FREQUENCY" \
    --kaikki "$SOURCE_ROOT/archives/kaikki.org-dictionary-Ukrainian.jsonl.gz" \
    --tatoeba "$SOURCE_ROOT/archives/tatoeba-ukr-sentences.tsv.bz2" \
    --ud-iu "$SOURCE_ROOT/github/ud-ukrainian-iu" \
    --ud-parlamint "$SOURCE_ROOT/github/ud-ukrainian-parlamint" \
    --brown "$SOURCE_ROOT/github/brown-uk-corpus" \
    "${LEIPZIG_ARCHIVES[@]/#/--leipzig=}" \
    --wikiquote "$SOURCE_ROOT/archives/ukwikiquote-pages-articles.xml.bz2" \
    --wikisource "$SOURCE_ROOT/archives/ukwikisource-pages-articles.xml.bz2" \
    --ubertext-fiction "$SOURCE_ROOT/archives/ubertext-2-fiction-sentenced.txt.bz2" \
    --ubertext-wikipedia "$SOURCE_ROOT/archives/ubertext-2-wikipedia-sentenced.txt.bz2" \
    --stats "$staging/stats.json" \
    --output "$staging/dictionary.jsonl"
  # NEOANKI_VOCAB_CLI selects a prebuilt neoanki-vocab executable instead of `swift run`.
  if [[ -n "${NEOANKI_VOCAB_CLI:-}" ]]; then
    vocab_cli=("$NEOANKI_VOCAB_CLI")
  else
    vocab_cli=(swift run --package-path "$REPO_ROOT" neoanki-vocab)
  fi
  "${vocab_cli[@]}" compile \
    --input "$staging/dictionary.jsonl" --output "$staging/dictionary.neovocab" \
    --id neoanki.dictionary.uk-uk --title "NeoAnki Ukrainian Dictionary" \
    --summary "$UK_COMPLETE_SUMMARY" \
    --language uk --target-language uk --host-language uk \
    --capability lexicon --capability pronunciation --capability morphology \
    --capability corpus --capability frequency \
    --source-id neoanki-ukrainian-dictionary --source-name "$UK_COMPLETE_SOURCES" \
    --attribution "$UK_COMPLETE_ATTRIBUTION" --license "$UK_COMPLETE_LICENSE"
  "${vocab_cli[@]}" validate --pack "$staging/dictionary.neovocab"
  mv "$staging/dictionary.neovocab" "$output"
  cp "$staging/stats.json" "$PACK_ROOT/NeoAnki-Ukrainian-Dictionary.stats.json"
  echo "Ukrainian dictionary ready: $output"
  exit 0
fi

if [[ "${1:-}" == "--sum11-examples" ]]; then
  output="$PACK_ROOT/SUM11-Ukrainian-Examples.neovocab"
  if [[ -e "$output" ]]; then
    echo "Move the previous output aside before rebuilding: $output" >&2
    exit 1
  fi
  staging="$(mktemp -d "$PACK_ROOT/.sum11-examples.XXXXXX")"
  trap 'rm -rf "$staging"' EXIT
  python3 "$NORMALIZER" --input "$ARCHIVE" --output "$staging/base.jsonl" --dictionary sum11
  swift run --package-path "$REPO_ROOT" neoanki-vocab compile \
    --input "$staging/base.jsonl" --output "$staging/base.neovocab" \
    --id stardict.sum11.uk.staging --title "SUM-11" --language uk --host-language uk --capability lexicon \
    --format-version 1
  python3 "$REPO_ROOT/Tools/VocabularySources/enrich_ukrainian_inflections.py" \
    --base-pack "$staging/base.neovocab" --forms "$FORMS" \
    --supplement "$REPO_ROOT/Tools/VocabularySources/ukrainian-supplement.jsonl" --output "$staging/examples.jsonl"
  swift run --package-path "$REPO_ROOT" neoanki-vocab compile \
    --input "$staging/examples.jsonl" --output "$staging/examples.neovocab" \
    --id stardict.sum11.uk.v5 --title "СУМ-11 — Ukrainian with examples (v5)" \
    --language uk --host-language uk --capability lexicon --capability pronunciation --capability morphology --capability corpus \
    --source-id stardict-sum11 --source-name "СУМ-11 from StarDict and ВЕСУМ forms via UniMorph" \
    --license "Mixed СУМ-11 terms and ВЕСУМ CC BY-NC-SA 4.0; personal local use only" \
    --source-url "https://github.com/bakustarver/ukr-dictionaries-list-opensource/releases/download/0.1/Stardict.Ukr.zip"
  swift run --package-path "$REPO_ROOT" neoanki-vocab validate --pack "$staging/examples.neovocab"
  mv "$staging/examples.neovocab" "$output"
  echo "Ukrainian examples pack ready: $output"
  exit 0
fi

SUM_JSONL="$PACK_ROOT/sum11-uk.jsonl"
RUUK_JSONL="$PACK_ROOT/ruuk-aligned.jsonl"
SUM_PACK="$PACK_ROOT/SUM11-Ukrainian.neovocab"
RUUK_PACK="$PACK_ROOT/Russian-Ukrainian-Aligned.neovocab"
SUM_PACK_STAGING="$PACK_ROOT/SUM11-Ukrainian.part.neovocab"
RUUK_PACK_STAGING="$PACK_ROOT/Russian-Ukrainian-Aligned.part.neovocab"
CACHE="$PACK_ROOT/ukrainian-source-cache.sqlite"
MARKER="$PACK_ROOT/ukrainian-offline-stack.sha256"

source_fingerprint="$(
  {
    shasum -a 256 "$ARCHIVE" "$STRESS" "$HETERONYMS" "$FREQUENCY"
    shasum -a 256 "$NORMALIZER" "$CACHE_BUILDER"
  } | shasum -a 256 | awk '{print $1}'
)"

if [[ -f "$MARKER" && "$(<"$MARKER")" == "$source_fingerprint" \
      && -d "$SUM_PACK" && -d "$RUUK_PACK" && -f "$CACHE" ]]; then
  swift run --package-path "$REPO_ROOT" neoanki-vocab validate --pack "$SUM_PACK"
  swift run --package-path "$REPO_ROOT" neoanki-vocab validate --pack "$RUUK_PACK"
  echo "Offline Ukrainian source stack is already current: $PACK_ROOT"
  exit 0
fi

[[ ! -e "$SUM_PACK" && ! -e "$RUUK_PACK" ]] || {
  echo "Existing output packs do not match the current source fingerprint; refusing to overwrite." >&2
  exit 1
}

python3 "$NORMALIZER" --input "$ARCHIVE" --output "$SUM_JSONL" --dictionary sum11
[[ ! -e "$SUM_PACK_STAGING" && ! -e "$RUUK_PACK_STAGING" ]] || {
  echo "Stale partial pack directory exists; inspect it before rebuilding." >&2
  exit 1
}
swift run --package-path "$REPO_ROOT" neoanki-vocab compile \
  --input "$SUM_JSONL" \
  --output "$SUM_PACK_STAGING" \
  --id stardict.sum11.uk.v4 \
  --title "SUM-11 — Ukrainian definitions (v4)" \
  --summary "Locked local SUM-11 short definitions and stressed headwords" \
  --language uk \
  --host-language uk \
  --capability lexicon \
  --capability pronunciation \
  --source-id stardict-sum11 \
  --source-name "SUM-11 from locked StarDict Ukrainian bundle" \
  --license "Mixed upstream dictionary terms; personal local use only" \
  --source-url "${SOURCE_URL:-https://github.com/bakustarver/ukr-dictionaries-list-opensource/releases/download/0.1/Stardict.Ukr.zip}"
mv "$SUM_PACK_STAGING" "$SUM_PACK"
unlink "$SUM_JSONL"

python3 "$NORMALIZER" --input "$ARCHIVE" --output "$RUUK_JSONL" --dictionary ruuk

swift run --package-path "$REPO_ROOT" neoanki-vocab compile \
  --input "$RUUK_JSONL" \
  --output "$RUUK_PACK_STAGING" \
  --id stardict.ruuk.aligned \
  --title "Russian–Ukrainian aligned lookup" \
  --summary "Russian headwords indexed by exact Ukrainian translation spans" \
  --language ru \
  --language uk \
  --target-language ru \
  --host-language uk \
  --capability lexicon \
  --source-id stardict-ruuk-big \
  --source-name "Large Russian–Ukrainian dictionary from locked StarDict bundle" \
  --license "Mixed upstream dictionary terms; personal local use only" \
  --source-url "${SOURCE_URL:-https://github.com/bakustarver/ukr-dictionaries-list-opensource/releases/download/0.1/Stardict.Ukr.zip}"
mv "$RUUK_PACK_STAGING" "$RUUK_PACK"
unlink "$RUUK_JSONL"

swift run --package-path "$REPO_ROOT" neoanki-vocab validate --pack "$SUM_PACK"
swift run --package-path "$REPO_ROOT" neoanki-vocab validate --pack "$RUUK_PACK"

python3 "$CACHE_BUILDER" \
  --stress "$STRESS" \
  --heteronyms "$HETERONYMS" \
  --frequency "$FREQUENCY" \
  --output "$CACHE"

printf '%s\n' "$source_fingerprint" > "$MARKER"

echo "Offline Ukrainian source stack is ready: $PACK_ROOT"
