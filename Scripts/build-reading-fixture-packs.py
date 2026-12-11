#!/usr/bin/env python3
"""Build the reader scenario tests' vocabulary packs from real open dictionaries.

Each pack holds the real entries of one open dictionary whose headword or listed forms
occur in the committed reading corpus (Extensions/Chrome/tests/corpus), so the tests see
what a reader would get from the full dictionary for those words, at a fraction of its size:

- English: Open English WordNet 2025 (CC BY 4.0), with usage counts (OANC, SemCor) and archaic
  spellings (Wiktionary, CC BY-SA 4.0) from Tools/VocabularySources/data/english.
- Japanese: JMdict example edition (EDRDG, CC BY-SA 4.0) with Tatoeba sentence attribution.
- Ukrainian: Kaikki.org's extraction of English Wiktionary (CC BY-SA 4.0 and GFDL).

The entries are normalized by the same adapters as full packs
(Tools/VocabularySources/normalize_learning_dictionaries.py and normalize_kaikki.py).
Outputs: Extensions/Chrome/tests/corpus/packs/<file>.jsonl, manifest.json, corpus-words.json
(each corpus word key with its count, for the Swift scenario tests), japanese-spans.json (the
runs of Japanese segmenter pieces Reading Mode asks dictionary forms for, which may be one word),
and compound-spellings.json (the spellings Reading Mode asks for hyphenated compounds: door-nail,
door nail, doornail).

Network access happens only here, when a source is not already present. Downloads go to
.build/reading-corpus-cache/sources/; existing copies under .local/vocab-sources/ are reused.
Rerunning with the same inputs writes the same bytes. Tests never download anything.

Usage: python3 Scripts/build-reading-fixture-packs.py
Then refresh the recorded dictionary forms:
  NEOANKI_RECORD_READING_FORMS=1 swift test --filter ReaderScenario
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import pathlib
import re
import subprocess
import sys
import unicodedata
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUTPUT = ROOT / "Extensions/Chrome/tests/corpus/packs"
CACHE = ROOT / ".build/reading-corpus-cache/sources"
LOCAL = ROOT / ".local/vocab-sources"
USER_AGENT = "NeoAnki2-corpus-fetch"
# Examples kept per sense. Real senses can list many; one keeps the fixture small and still
# exercise example choice and attribution.
EXAMPLES_PER_SENSE = 1
# Senses kept per entry, in dictionary order. Common words list dozens (make: 49 in OEWN).
SENSES_PER_ENTRY = 6

SOURCES = {
    "oewn": dict(url="https://en-word.net/static/english-wordnet-2025.xml.gz", local="english/english-wordnet-2025.xml.gz",
                 sha256="9ca6d1dcb75f822fdd66617f7d9da48142ace38dd544d6ad5e2feca1674ad3fe"),
    "jmdict": dict(url="https://www.edrdg.org/pub/Nihongo/JMdict_e_examp.gz", local="japanese/JMdict_e_examp.gz"),
    "tatoeba-details": dict(url="https://downloads.tatoeba.org/exports/per_language/jpn/jpn_sentences_detailed.tsv.bz2",
                            local="japanese/jpn_sentences_detailed.tsv.bz2"),
    "tatoeba-cc0": dict(url="https://downloads.tatoeba.org/exports/per_language/jpn/jpn_sentences_CC0.tsv.bz2",
                        local="japanese/jpn_sentences_CC0.tsv.bz2"),
    "bccwj": dict(url="https://repository.ninjal.ac.jp/record/3234/files/BCCWJ_frequencylist_suw_ver1_0.zip",
                  local="japanese/BCCWJ_frequencylist_suw_ver1_0.zip",
                  sha256="4e082faa51bedb77b69003358b55278c6736fd32124fc38a93b1b125c64834ba"),
    "kaikki-uk": dict(url="https://kaikki.org/dictionary/Ukrainian/kaikki.org-dictionary-Ukrainian.jsonl.gz",
                      local="ukrainian/archives/kaikki.org-dictionary-Ukrainian.jsonl.gz"),
}

PACKS = [
    dict(id="fixture.oewn.en", file="oewn-en", title="English → English — Open English WordNet 2025 (corpus extract)",
         languages=["en"], capabilities=["lexicon", "pronunciation", "morphology", "corpus"],
         # WORDNET_PACK_LICENSE in normalize_learning_dictionaries.py: the adapter adds usage counts
         # (traits) and archaic Wiktionary spellings (variant forms) from Tools/VocabularySources/data/english.
         provenance=dict(sourceID="open-english-wordnet", sourceName="Open English WordNet",
                         attribution="Open English WordNet Community, derived from Princeton WordNet; usage counts "
                                     "from Lingevo's OANC word list and Princeton WordNet 3.1 SemCor; archaic spellings "
                                     "from Wiktionary contributors via Kaikki.org",
                         license="Open English WordNet CC BY 4.0; usage counts from the OANC written word list by "
                                 "Lingevo (unrestricted use) and Princeton WordNet 3.1 SemCor counts (WordNet 3.1 "
                                 "license); archaic spellings from English Wiktionary via Kaikki.org, CC BY-SA 4.0 and GFDL",
                         sourceURL="https://en-word.net/downloads"),
         exampleProvenance=dict(sourceID="open-english-wordnet", sourceName="Open English WordNet",
                                attribution="Open English WordNet Community, derived from Princeton WordNet",
                                license="CC BY 4.0", sourceURL="https://en-word.net/id/{recordID}"),
         # Archaic spellings, written as their record ID (see encode()).
         formProvenance=dict(sourceID="kaikki-wiktionary", sourceName="Kaikki.org extraction of English Wiktionary",
                             attribution="Wiktionary contributors, extracted by Kaikki.org (Tatu Ylonen, wiktextract)",
                             license="CC BY-SA 4.0 and GFDL", sourceURL="https://en.wiktionary.org/wiki/{recordID}"),
         sources=["oewn"]),
    dict(id="fixture.jmdict.ja-en", file="jmdict-ja", title="Japanese → English — JMdict with examples (corpus extract)",
         languages=["ja"], capabilities=["lexicon", "corpus", "morphology"],
         provenance=dict(sourceID="edrdg-jmdict", sourceName="JMdict and Tatoeba",
                         attribution="Electronic Dictionary Research and Development Group (EDRDG), with Tatoeba contributors",
                         license="JMdict CC BY-SA 4.0; Tatoeba sentences CC BY 2.0 FR or CC0 per sentence",
                         sourceURL="https://www.edrdg.org/wiki/index.php/JMdict-EDICT_Dictionary_Project"),
         exampleProvenance=dict(sourceID="tatoeba", sourceName="Tatoeba via JMdict",
                                license="CC BY 2.0 FR (Tatoeba default)",
                                sourceURL="https://tatoeba.org/en/sentences/show/{recordID}"),
         frequency=dict(source="BCCWJ short-unit word frequency list 1.0 (BCCWJ_frequencylist_suw_ver1_0), "
                               "National Institute for Japanese Language and Linguistics (NINJAL), "
                               "https://doi.org/10.15084/00003218; JMdict priority tags (ke_pri, re_pri) of the same "
                               "JMdict file for entries the list lacks",
                        license="The fr values of jmdict-ja.jsonl are derived from the BCCWJ frequency list, "
                                "CC BY-NC-ND 3.0 (NINJAL repository record 3234; free for research and educational use, "
                                "not for commercial use); the priority fallback is CC BY-SA 4.0 (EDRDG)",
                        scoring=("corpus_frequency() and jmdict_entries() in Tools/VocabularySources/normalize_learning_dictionari"
                                 "es.py: the BCCWJ count, in the entry's parts of speech (affix uses left out unless the entry is "
                                 "only an affix), of each kanji spelling with the readings JMdict pairs with it, credited to that "
                                 "spelling and reading (the q of each form); a kana group of a kanji entry counts its readings wit"
                                 "h the entry's kanji; an entry usually written in kana or without kanji counts its kana as lemmas"
                                 ", leaving out kana verbs and adjectives for kanji entries; an entry BCCWJ lists under no reading"
                                 ", ranked by JMdict above the most frequent matched entry with its reading and part of speech, ta"
                                 "kes that entry's count (帰る, filed under 返る); any other unmatched entry takes the median count of"
                                 " the matched entries with its jmdict_priority() score (8 per news1/ichi1/spec1/gai1 tag, 4 per s"
                                 "econd-tier tag, 49 - NN for nfNN)")),
         sources=["jmdict", "tatoeba-details", "tatoeba-cc0", "bccwj"]),
    dict(id="fixture.kaikki.uk", file="kaikki-uk", title="Kaikki / English Wiktionary — Ukrainian (corpus extract)",
         languages=["uk"], capabilities=["lexicon", "pronunciation", "morphology", "corpus"],
         provenance=dict(sourceID="kaikki-wiktionary", sourceName="Kaikki.org extraction of Wiktionary",
                         attribution="Wiktextract/Kaikki.org extraction of collaboratively authored Wiktionary content",
                         license="CC BY-SA 4.0 and GFDL", sourceURL="https://kaikki.org/dictionary/Ukrainian/"),
         exampleProvenance=dict(sourceID="kaikki-wiktionary", sourceName="Kaikki.org extraction of Wiktionary",
                                attribution="Wiktextract/Kaikki.org extraction of collaboratively authored Wiktionary content",
                                license="CC BY-SA 4.0 and GFDL", sourceURL="https://en.wiktionary.org/wiki"),
         sources=["kaikki-uk"]),
]


def load(name: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / "Tools/VocabularySources" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def source(name: str) -> pathlib.Path:
    info = SOURCES[name]
    for path in (LOCAL / info["local"], CACHE / pathlib.Path(info["local"]).name):
        if path.is_file():
            return path
    CACHE.mkdir(parents=True, exist_ok=True)
    target = CACHE / pathlib.Path(info["local"]).name
    print(f"Downloading {info['url']}", file=sys.stderr)
    request = urllib.request.Request(info["url"], headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=300) as response, open(f"{target}.part", "wb") as output:
        while chunk := response.read(1 << 20):
            output.write(chunk)
    pathlib.Path(f"{target}.part").rename(target)
    return target


def digest(path: pathlib.Path) -> str:
    value = hashlib.sha256()
    with path.open("rb") as file:
        while chunk := file.read(1 << 20):
            value.update(chunk)
    return value.hexdigest()


def match_key(text: str, language: str) -> str:
    """VocabularyTerm.matchKey: NFC, lowercase, single spaces; uk/ru/be drop stress; uk/be fold apostrophes."""
    value = " ".join(unicodedata.normalize("NFC", text).lower().split()).replace("\u03c2", "\u03c3")
    if language in {"uk", "ru", "be"}:
        value = unicodedata.normalize("NFC", re.sub("[\u0300\u0301]", "", unicodedata.normalize("NFD", value)))
    if language in {"uk", "be"}:
        value = value.replace("\u2019", "'").replace("\u02bc", "'")
    return value


UKRAINIAN_CONSONANTS = set("бвгґджзйклмнпрстфхцчшщ")
UKRAINIAN_IOTATED = set("яюєї")
APOSTROPHE_CONSONANTS = set("бпвмфр")
# VocabularyMatchKey.loanwordSuffix: loanword suffixes whose и older spellings wrote for і.
LOANWORD_SUFFIX = re.compile("и(к(а|и|у|ою|ам|ами|ах|і)$|чн|кац|фік|ці[яює]|зац)")


def modern_spellings(key: str) -> list[str]:
    """VocabularyMatchKey.modernSpellings: modern spellings of an older Ukrainian match key, so the
    fixture holds the entries a word such as осїннї (осінні) or кровъю (кров'ю) resolves to."""
    modern = []
    for index, letter in enumerate(key):
        previous = key[index - 1] if index else ""
        following = key[index + 1] if index + 1 < len(key) else ""
        if letter == "ї" and previous in UKRAINIAN_CONSONANTS:
            letter = "і"
        elif letter == "ъ" or (letter == "ь" and previous in APOSTROPHE_CONSONANTS and following in UKRAINIAN_IOTATED):
            letter = "'"
        elif letter == "ґ":
            letter = "г"
        modern.append(letter)
    base = "".join(modern)
    result = [base]
    if "ґ" in key:
        result.append(base.replace("льо", "ло"))
    apostrophes = ""
    for index, letter in enumerate(base):
        apostrophes += letter
        if (letter in APOSTROPHE_CONSONANTS and index + 1 < len(base) and base[index + 1] in UKRAINIAN_IOTATED
                and (base[index + 1] != "ю" if index == 0
                     else base[index - 1] not in UKRAINIAN_CONSONANTS or base[index - 1] == "р")):
            apostrophes += "'"
    result.append(apostrophes)
    for ending, modern_ending in (("ннє", "ння"), ("єть", "ється")):
        if base.endswith(ending):
            result.append(base[: -len(ending)] + modern_ending)
    result += [base[:index] + "і" + base[index + 1:] for index, letter in enumerate(base)
               if letter == "и" and len(base) >= 8 and index > 0 and base[index - 1] not in "дтзсцчшжр"
               and LOANWORD_SUFFIX.match(base, index)]
    return [value for value in dict.fromkeys(result) if value != key]


def spellings(entry: dict) -> list[str]:
    return [entry["canonicalForm"]["text"]["value"], *(form["text"]["value"] for form in entry.get("forms", []))]


def form_source(provenance: dict, pack: dict):
    """A form's own provenance as written in a fixture line: its record ID when it is the pack's
    `formProvenance` for that record (English archaic spellings), otherwise the whole object."""
    shared = pack.get("formProvenance")
    record = provenance.get("recordID")
    if shared and record and provenance == {**shared, "recordID": record,
                                             "sourceURL": shared["sourceURL"].replace("{recordID}", record)}:
        return record
    return provenance


def encode(entry: dict, pack: dict) -> dict:
    """A compact line for one real entry; tests expand it back to a LexicalEntry.

    The fixture keeps what lookups, dictionary forms, meanings, and card attribution use:
    spellings with their kind and language, part of speech, IPA, definitions, labels, and
    examples with their exact target and source record. Provenance that repeats the pack's
    source is written once in the manifest. Each entry keeps its first SENSES_PER_ENTRY senses
    (dictionary order), EXAMPLES_PER_SENSE examples in each, and lists a spelling once per kind.
    Format, by key: id; w/k/g canonical text, kind, traits (English: part of speech and usage counts); f forms (a
    string is an inflected form in the pack language, otherwise {t, k, l, p its own source: the record ID of the
    pack's formProvenance, or a provenance object; English archaic spellings from Wiktionary; q a JMdict reading's own BCCWJ count}); ipa [[value, label]]; s senses
    {d definitions, dl their language, l labels, x examples {t, e target, o its scalar offset, r record, a attribution,
    lic license}}; r/u the entry's source record and URL; fr the entry's frequency (JMdict: its BCCWJ corpus count, CC BY-NC-ND 3.0, or its priority score).
    """
    language = pack["languages"][0]
    canonical = entry["canonicalForm"]
    line = {"id": entry["id"], "w": canonical["text"]["value"]}
    if canonical.get("kind") not in (None, "lemma"):
        line["k"] = canonical["kind"]
    if canonical.get("grammaticalFeatures"):
        line["g"] = [[trait["name"], trait["value"]] for trait in canonical["grammaticalFeatures"]]
    forms, seen = [], set()
    for form in entry.get("forms", []):
        text, kind, form_language = form["text"]["value"], form.get("kind"), form["text"].get("language")
        if (text, kind) in seen:
            continue
        seen.add((text, kind))
        # A form has provenance of its own when it differs from the entry's.
        own = form.get("provenance") if form.get("provenance") not in (None, entry.get("provenance")) else None
        if kind == "inflected" and form_language == language and not own:
            forms.append(text)
        else:
            # A JMdict reading's own BCCWJ count (CC BY-NC-ND 3.0), as q.
            count = next((trait["value"] for trait in form.get("grammaticalFeatures", []) if trait["name"] == "frequency"), None)
            forms.append({"t": text, "k": kind, "l": form_language, **({"p": form_source(own, pack)} if own else {}),
                          **({"q": float(count)} if count is not None else {})})
    if forms:
        line["f"] = forms
    ipa = [[representation["text"]["_0"]["value"], pronunciation.get("label")]
           for pronunciation in entry.get("pronunciations", []) if pronunciation.get("scheme") == "ipa"
           for representation in pronunciation.get("representations", []) if "text" in representation]
    if ipa:
        line["ipa"] = ipa[:4]
    defaults = pack["exampleProvenance"]
    senses = []
    for sense in entry.get("senses", [])[:SENSES_PER_ENTRY]:
        definitions = sense.get("definitions", [])
        value = {"d": [definition["text"]["value"] for definition in definitions]}
        languages = {definition["text"].get("language") for definition in definitions}
        if languages and languages != {"en"}:
            value["dl"] = sorted(languages, key=str)[0]
        if sense.get("labels"):
            value["l"] = sense["labels"]
        examples = []
        for example in sense.get("examples", [])[:EXAMPLES_PER_SENSE]:
            item = {"t": example["text"]["value"]}
            if example.get("target"):
                item["e"] = example["target"]["exactText"]
                if example["target"].get("scalarRange"):
                    item["o"] = example["target"]["scalarRange"]["location"]
            provenance = example.get("provenance") or {}
            if provenance.get("recordID"):
                item["r"] = provenance["recordID"]
            for key, short in (("attribution", "a"), ("license", "lic")):
                if provenance.get(key) and provenance[key] != defaults.get(key):
                    item[short] = provenance[key]
            url = defaults["sourceURL"].replace("{recordID}", provenance.get("recordID", ""))
            if provenance.get("sourceURL") and provenance["sourceURL"] != url:
                item["u"] = provenance["sourceURL"]
            examples.append(item)
        if examples:
            value["x"] = examples
        senses.append(value)
    line["s"] = senses
    provenance = entry.get("provenance") or {}
    if provenance.get("recordID"):
        line["r"] = provenance["recordID"]
    if provenance.get("sourceURL") and provenance["sourceURL"] != pack["provenance"]["sourceURL"]:
        line["u"] = provenance["sourceURL"]
    if entry.get("frequency") is not None:
        line["fr"] = entry["frequency"]
    return line


# JMdict parts of speech whose words conjugate. Their entries are kept when a corpus key starts
# with the stem, so dictionary forms can undo conjugations (食べました → 食べる) as with full JMdict.
CONJUGATING = ("Godan verb", "Ichidan verb", "Kuru verb", "suru verb", "adjective (keiyoushi)", "auxiliary adjective",
               "copula")


def conjugation_stems(spelling: str) -> set[str]:
    """Every beginning a conjugation of `spelling` shares: 食べる → 食べ, する → し, さ, せ, くる → き, こ."""
    stems = {spelling[:-1]}
    if spelling.endswith("する"):
        stems |= {spelling[:-2] + kana for kana in "しさせす"}
    if spelling.endswith("くる"):
        stems |= {spelling[:-2] + kana for kana in "きこく"}
    if spelling.endswith("い"):
        stems.add(spelling[:-2] + "よ" if spelling.endswith("いい") else spelling[:-1])
    return {stem for stem in stems if stem}


def conjugates(entry: dict) -> bool:
    return any(label.startswith(CONJUGATING) for sense in entry.get("senses", []) for label in sense.get("labels", []))


def entries(pack: dict, paths: dict[str, pathlib.Path]):
    if pack["file"] == "oewn-en":
        module = load("normalize_learning_dictionaries")
        yield from module.wordnet_entries(paths["oewn"], module.english_data())
    elif pack["file"] == "jmdict-ja":
        module = load("normalize_learning_dictionaries")
        owners, open_ids = module.tatoeba_metadata(paths["tatoeba-details"], paths["tatoeba-cc0"])
        yield from module.jmdict_entries(paths["jmdict"], owners, open_ids,
                                         frequencies=module.bccwj_frequencies(paths["bccwj"]))
    else:
        # Two reads of the dump: inflected and alternative forms stored as entries of their own
        # (лісі "locative of ліс") become forms of their lemma's entry, as in full packs.
        yield from load("normalize_kaikki").normalized_records_from_path(
            paths["kaikki-uk"], stripped_codepoints=frozenset({0x301}), language="uk", definition_language="en",
            source_id="kaikki-wiktionary", source_name="Kaikki.org extraction of Wiktionary",
            attribution="Wiktextract/Kaikki.org extraction of collaboratively authored Wiktionary content",
            license_name="CC BY-SA 4.0 and GFDL", wiktionary_base_url="https://en.wiktionary.org/wiki")


def english_inputs(pack: dict) -> list[dict]:
    """The committed English usage data the OEWN adapter reads, by repository path and digest."""
    if pack["file"] != "oewn-en":
        return []
    folder = ROOT / "Tools/VocabularySources/data/english"
    return [{"url": f"Tools/VocabularySources/data/english/{name}", "sha256": digest(folder / name)}
            for name in ("usage-counts.json.gz", "archaic-variants.json.gz")]


def main() -> int:
    keys = json.loads(subprocess.run(["node", "tests/corpus.mjs", "--keys"], cwd=ROOT / "Extensions/Chrome",
                                     check=True, capture_output=True, text=True).stdout)
    OUTPUT.mkdir(parents=True, exist_ok=True)
    words = subprocess.run(["node", "tests/corpus.mjs", "--words"], cwd=ROOT / "Extensions/Chrome",
                           check=True, capture_output=True, text=True).stdout
    target = OUTPUT / "corpus-words.json"
    if not target.exists() or target.read_text(encoding="utf-8") != words:
        target.write_text(words, encoding="utf-8")
    spans = subprocess.run(["node", "tests/corpus.mjs", "--spans"], cwd=ROOT / "Extensions/Chrome",
                           check=True, capture_output=True, text=True).stdout
    target = OUTPUT / "japanese-spans.json"
    if not target.exists() or target.read_text(encoding="utf-8") != spans:
        target.write_text(spans, encoding="utf-8")
    compounds = subprocess.run(["node", "tests/corpus.mjs", "--compounds"], cwd=ROOT / "Extensions/Chrome",
                               check=True, capture_output=True, text=True).stdout
    target = OUTPUT / "compound-spellings.json"
    if not target.exists() or target.read_text(encoding="utf-8") != compounds:
        target.write_text(compounds, encoding="utf-8")
    manifest = []
    for pack in PACKS:
        language = pack["languages"][0]
        wanted = set(keys[language])
        if language == "uk":
            wanted |= {spelling for key in keys[language] for spelling in modern_spellings(key)}
        prefixes = {key[:end] for key in wanted for end in range(1, len(key) + 1)} if language == "ja" else set()

        def selected(entry: dict) -> bool:
            keys_of_entry = [match_key(spelling, language) for spelling in spellings(entry)]
            if any(key in wanted for key in keys_of_entry):
                return True
            return bool(prefixes) and conjugates(entry) and any(
                stem in prefixes for key in keys_of_entry for stem in conjugation_stems(key))

        paths = {name: source(name) for name in pack["sources"]}
        kept = [encode(entry, pack) for entry in entries(pack, paths) if selected(entry)]
        kept.sort(key=lambda entry: entry["id"])
        body = "".join(json.dumps(entry, ensure_ascii=False, separators=(",", ":"), sort_keys=True) + "\n" for entry in kept)
        target = OUTPUT / f"{pack['file']}.jsonl"
        if not target.exists() or target.read_text(encoding="utf-8") != body:
            target.write_text(body, encoding="utf-8")
        manifest.append({
            "id": pack["id"], "file": target.name, "title": pack["title"], "languages": pack["languages"],
            "capabilities": pack["capabilities"], "provenance": pack["provenance"],
            "exampleProvenance": pack["exampleProvenance"],
            **({"formProvenance": pack["formProvenance"]} if "formProvenance" in pack else {}),
            **({"frequency": pack["frequency"]} if "frequency" in pack else {}), "entries": len(kept),
            "bytes": len(body.encode()),
            "inputs": [{"url": SOURCES[name]["url"], "sha256": digest(paths[name])} for name in pack["sources"]]
                      + english_inputs(pack),
            "selection": "Entries whose headword or listed forms match a corpus word or a run of up to three "
                         "(Japanese: four) adjacent corpus words; Ukrainian also adds the modern spellings of corpus "
                         "words in older orthographies (modern_spellings()); Japanese also adds the spans Reading Mode asks about "
                         "(up to twelve pieces of twelve characters) and the verbs and adjectives whose conjugation stem "
                         "begins one; English also adds regular-inflection bases. "
                         f"Encoded compactly (see encode()): first {SENSES_PER_ENTRY} senses, {EXAMPLES_PER_SENSE} examples "
                         "per sense, each spelling once per kind, shared provenance in exampleProvenance.",
        })
        print(f"{pack['id']}: {len(kept)} entries, {len(body.encode())} bytes", file=sys.stderr)
    content = json.dumps({"packs": manifest}, ensure_ascii=False, indent=2) + "\n"
    target = OUTPUT / "manifest.json"
    if not target.exists() or target.read_text(encoding="utf-8") != content:
        target.write_text(content, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
