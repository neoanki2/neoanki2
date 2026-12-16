"""Read-only statistics for NeoAnki vocabulary packs (format 1 or 2), per docs/OFFLINE_VOCABULARY.md.

Usage: pack_stats.py PACK [WORDFREQ]. PACK is a .neovocab directory, or a normalized NAME.jsonl with
its NAME.metadata.json beside it (before compiling). With a wordfreq ``large_XX.msgpack.gz`` of the
pack's language, it also reports coverage among the most frequent words by that fixed list, so packs
with and without their own frequencies compare alike. The ``saturation`` block sums up a pack's data
density: per-entry ratios, shares of entries with each kind of data, and coverage of its most
frequent headwords.
"""
import collections, json, re, sqlite3, sys, zlib
from pathlib import Path

# Particles of an English phrasal verb (take off, look forward to).
PARTICLES = frozenset("up down in out on off over away back about around along through by across after into for "
                      "with to apart ahead forward together".split())


def varint(b, i):
    n = shift = 0
    while True:
        byte = b[i]; i += 1
        n |= (byte & 0x7F) << shift
        if byte < 0x80:
            return n, i
        shift += 7


class Format2:
    def __init__(self, con):
        self.strings = [v for (v,) in con.execute("select value from strings order by id")]
        self.sources = [(json.loads(f), p) for f, p in con.execute("select fields, url_prefix from sources order by id")]
        (self.zdict,) = con.execute("select dictionary from codec").fetchone()

    def decode(self, payload):
        size, i = varint(payload, 0)
        tree = zlib.decompressobj(wbits=-15, zdict=self.zdict).decompress(payload[i:])
        assert len(tree) == size
        value, end = self.value(tree, 0)
        assert end == len(tree)
        return value

    def text(self, b, i):
        n, i = varint(b, i)
        return b[i:i + n].decode(), i + n

    def value(self, b, i):
        tag = b[i]; i += 1
        if tag == 0: return None, i
        if tag in (1, 2): return tag == 2, i
        if tag == 3:
            z, i = varint(b, i); return (z >> 1) ^ -(z & 1), i
        if tag == 4:
            t, i = self.text(b, i); return json.loads(t), i
        if tag == 5: return self.text(b, i)
        if tag == 6:
            k, i = varint(b, i); return self.strings[k], i
        if tag == 7:
            n, i = varint(b, i); out = []
            for _ in range(n):
                v, i = self.value(b, i); out.append(v)
            return out, i
        if tag == 8:
            n, i = varint(b, i); out = {}
            for _ in range(n):
                k, i = varint(b, i)
                if k == 0: key, i = self.text(b, i)
                else: key = self.strings[k - 1]
                out[key], i = self.value(b, i)
            return out, i
        if tag == 9:
            s, i = varint(b, i); fields, prefix = self.sources[s]; out = dict(fields)
            rid, i = self.value(b, i)
            if rid is not None: out["recordID"] = rid
            if prefix is not None:
                rest, i = self.text(b, i); out["sourceURL"] = prefix + rest
            return out, i
        raise ValueError(f"tag {tag}")


VOWELS = set("аеєиіїоуюяaeiouy")


def coverage_details(e, c, untargeted, stressed_heads):
    """Sense, stress and grammar coverage of one entry, added to the counters `c`."""
    traits = {t["name"]: t["value"] for t in e["canonicalForm"].get("grammaticalFeatures", [])}
    head = e["canonicalForm"]["text"]["value"]
    senses = e.get("senses", [])
    if any(s.get("definitions") for s in senses): c["entries with definition"] += 1
    for s in senses:
        if s.get("definitions"):
            c["defined senses"] += 1
            if s.get("examples"): c["defined senses with examples"] += 1
        for x in s.get("examples", []):
            if not x.get("target"): untargeted[(x.get("provenance") or {}).get("sourceID", "?")] += 1
    # Stress: a headword or form of one vowel needs no mark.
    if sum(ch in VOWELS for ch in head.lower()) > 1:
        c["entries needing stress"] += 1
        if any(p["scheme"] == "orthographic-respelling" for p in e.get("pronunciations", [])):
            c["entries with stressed headword"] += 1; stressed_heads.add(head.lower())
    for f in e.get("forms", []):
        if f.get("kind") != "inflected" or sum(ch in VOWELS for ch in f["text"]["value"].lower()) <= 1: continue
        names = {g["name"] for g in f.get("grammaticalFeatures", [])}
        c["inflected forms needing stress"] += 1
        if "stressed" in names:
            c["inflected forms with stress"] += 1
            if "stressDerivation" in names: c["inflected forms with derived stress"] += 1
    if traits.get("partOfSpeech") == "noun":
        c["nouns"] += 1
        if any(n in traits for n in ("gender", "grammaticalGender")): c["nouns with gender"] += 1
        elif traits.get("number") == "plural only": c["plural-only nouns"] += 1
    if traits.get("partOfSpeech") == "verb":
        c["verbs"] += 1
        if "aspect" in traits: c["verbs with aspect"] += 1


def count_trait(traits, name):
    try:
        return int(traits.get(name, 0))
    except ValueError:
        return 0


def default_has_examples(group, lemmas=()):
    """Whether the meaning a lookup shows first has an example with a cloze target, ranking entries
    as ReadingEntryRanking.ranked does for the word read in lowercase (or as the first entry writes
    it, when every entry is capitalized and no lemma lists it as a form: London): the entries spelled like it and, for a lowercase word, the
    lemmas listing it as an inflected form, which count as its spelling when used at least five
    times more than its own entries (made: make). The meaning is the first sense that is not a
    form of another word. Dictionary order is pack order."""
    lowercase = bool(lemmas) or any(head == head.lower() for head, *_ in group)
    word = group[0][0].lower() if lowercase else group[0][0]
    candidates = list(group) + (list(lemmas) if lowercase else [])
    own_usage = max([usage for head, _, _, usage, *_ in group if head.lower() == word] or [0])
    def rank(facts):
        head, form_of, letter, usage, tags, senses, _, order = facts
        if lowercase:
            dominates = usage > 0 and usage >= 5 * own_usage
            case = (0 if head == word or dominates else 1) if head == head.lower() else 2
        else:
            case = 0 if head == word else 2
        return (form_of, int(lowercase and case == 2), letter, case, -usage, -tags, -senses, order)
    return min(candidates, key=rank)[6]


def saturation(c, top):
    """The data density of a pack in one comparable block: per-entry ratios and shares (percent)."""
    entries = c["entries"] or 1
    share = lambda n: round(100 * n / entries, 1)
    examples = c["examples"] or 1
    return {
        "entries": c["entries"],
        "senses_per_entry": round(c["senses"] / entries, 2),
        "examples_per_entry": round(c["examples"] / entries, 2),
        "examples_per_entry_with_examples": round(c["examples"] / (c["entries with examples"] or 1), 2),
        "entries_with_examples_pct": share(c["entries with examples"]),
        "examples_with_translation_pct": round(100 * c["examples with translation"] / examples, 1),
        "examples_with_cloze_target_pct": round(100 * c["examples with cloze target"] / examples, 1),
        "entries_with_pronunciation_pct": share(c["entries with pronunciation"]),
        "entries_with_ipa_pct": share(c["entries with IPA"]),
        "entries_with_inflected_forms_pct": share(c["entries with inflected forms"]),
        "forms_per_entry": round(c["forms"] / entries, 2),
        "entries_with_frequency_pct": share(c["entries with frequency"]),
        "entries_with_part_of_speech_pct": share(c["entries"] - c["entries without part of speech"]),
        **{f"top{n}_examples_pct": round(100 * row["examples"] / (row["headwords"] or 1), 1) for n, row in top.items()},
        **{f"top{n}_pronunciation_pct": round(100 * row["pronunciation"] / (row["headwords"] or 1), 1)
           for n, row in top.items()},
    }


class JSONLSource:
    """A normalized NAME.jsonl with its NAME.metadata.json, read like a compiled pack."""

    def __init__(self, path):
        self.path = path

    def execute(self, query):
        if query == "select payload from entries":
            return ((line,) for line in self.path.open(encoding="utf-8"))
        return iter([(None,)])


def stats(pack, wordfreq=None):
    if pack.suffix == ".jsonl":
        manifest = json.loads(pack.with_suffix(".metadata.json").read_text())
        con, fmt, decode = JSONLSource(pack), "jsonl", json.loads
        return _stats(pack, manifest, con, fmt, decode, wordfreq)
    manifest = json.loads((pack / "manifest.json").read_text())
    con = sqlite3.connect(f"file:{pack / manifest['databaseFile']}?mode=ro", uri=True)
    fmt = manifest["formatVersion"]
    decode = Format2(con).decode if fmt == 2 else json.loads
    return _stats(pack, manifest, con, fmt, decode, wordfreq)


def _stats(pack, manifest, con, fmt, decode, wordfreq):
    c = collections.Counter()
    schemes, form_kinds, pos, labels_with_examples = collections.Counter(), collections.Counter(), collections.Counter(), collections.Counter()
    example_sources, definition_sources = collections.Counter(), collections.Counter()
    headwords, headwords_with_examples, headwords_with_pron, distinct_forms = set(), set(), set(), set()
    ranked = []  # (frequency, headword, has_examples)
    phrasal = collections.Counter()
    reach = {}  # lowercase spelling -> [examples, pronunciation, frequency] over entries it looks up
    own = {}  # lowercase headword of a lowercase entry -> the same flags over its own entries
    by_head = collections.defaultdict(list)  # lowercase headword -> (rank facts, default sense has examples)
    by_form = collections.defaultdict(list)  # inflected form of a lowercase entry -> that entry's facts
    head_flags = {}  # lowercase headword -> [pitch accent, part of speech] over its entries
    default = {}  # lowercase headword -> (frequency, -order, first sense has examples, ... translated ones)
    untargeted, stressed_heads = collections.Counter(), set()  # see coverage_details
    for (payload,) in con.execute("select payload from entries"):
        e = decode(payload)
        c["entries"] += 1
        head = e["canonicalForm"]["text"]["value"]
        key = head.lower()
        headwords.add(key)
        forms = e.get("forms", [])
        c["forms"] += len(forms)
        for f in forms:
            distinct_forms.add(f["text"]["value"].lower())
            form_kinds[f.get("kind") or "(none)"] += 1
            if f.get("grammaticalFeatures"): c["forms with grammar"] += 1
        traits = {t["name"]: t["value"] for t in e["canonicalForm"].get("grammaticalFeatures", [])}
        if "partOfSpeech" in traits: pos[traits["partOfSpeech"]] += 1
        else: c["entries without part of speech"] += 1
        if any(n in traits for n in ("gender", "grammaticalGender")): c["entries with gender"] += 1
        if "aspect" in traits: c["entries with aspect"] += 1
        prons = e.get("pronunciations", [])
        if prons:
            c["entries with pronunciation"] += 1; headwords_with_pron.add(key)
        if any(p["scheme"] == "ipa" for p in prons): c["entries with IPA"] += 1
        if any(f.get("kind") == "inflected" for f in forms): c["entries with inflected forms"] += 1
        c["pronunciation records"] += len(prons)
        for p in prons:
            schemes[p["scheme"]] += 1
            if any("audio" in r for r in p.get("representations", [])): c["audio pronunciations"] += 1
        if e.get("frequency") is not None: c["entries with frequency"] += 1
        pitch = any(p["scheme"] == "pitch-accent" for p in prons)
        if pitch: c["entries with pitch accent"] += 1
        flag = head_flags.setdefault(key, [False, False])
        flag[0], flag[1] = flag[0] or pitch, flag[1] or "partOfSpeech" in traits
        # The default meaning: the first sense of the headword's most frequent entry (the first one
        # stored when tied), which lookups show first.
        first = (e.get("senses") or [{}])[0].get("examples", [])
        candidate = (e.get("frequency") or -1.0, -c["entries"], bool(first), any(x.get("translations") for x in first),
                     any(x.get("target") for x in first))  # Reading shows only examples with a cloze target
        if key not in default or candidate[:2] > default[key][:2]:
            default[key] = candidate
        senses = e.get("senses", [])
        c["senses"] += len(senses)
        entry_examples = 0
        for s in senses:
            defs = s.get("definitions", [])
            c["definitions"] += len(defs)
            for d in defs:
                definition_sources[(d.get("provenance") or s.get("provenance") or e.get("provenance") or {}).get("sourceID", "?")] += 1
            if not defs: c["senses without definition"] += 1
            ex = s.get("examples", [])
            if ex: c["senses with examples"] += 1
            entry_examples += len(ex)
            for x in ex:
                c["examples"] += 1
                if x.get("target"): c["examples with cloze target"] += 1
                if x.get("translations"): c["examples with translation"] += 1
                example_sources[(x.get("provenance") or {}).get("sourceID", "?")] += 1
        if entry_examples:
            c["entries with examples"] += 1; headwords_with_examples.add(key)
        ranked.append((e.get("frequency") or -1.0, key, entry_examples > 0))
        coverage_details(e, c, untargeted, stressed_heads)
        targeted = sum(1 for s in senses if any(x.get("target") for x in s.get("examples", [])))
        c["senses with targeted examples"] += targeted
        words = head.split()
        if traits.get("partOfSpeech") == "verb" and len(words) >= 2 and any(w.lower() in PARTICLES for w in words[1:]):
            phrasal["entries"] += 1
            phrasal["with examples"] += entry_examples > 0
            phrasal["with pronunciation"] += bool(prons)
        labels = [s.get("labels") or [] for s in senses]
        first_shown = next((s for s, l in zip(senses, labels) if "form-of" not in l), None)
        facts = (head, int(bool(senses) and all("form-of" in l for l in labels)),
                 int(bool(senses) and all("letter" in l for l in labels) or traits.get("partOfSpeech") == "character"),
                 count_trait(traits, "neoanki.usageCount"), count_trait(traits, "neoanki.senseTagCount"), len(senses),
                 bool(first_shown and any(x.get("target") for x in first_shown.get("examples", []))), c["entries"])
        by_head[key].append(facts)
        if head == key:
            for spelling in {f["text"]["value"].lower() for f in forms if f.get("kind") == "inflected"} - {key}:
                by_form[spelling].append(facts)
        flags = (entry_examples > 0, bool(prons), e.get("frequency") is not None)
        for spelling in {key} | {f["text"]["value"].lower() for f in forms}:
            known = reach.setdefault(spelling, [False, False, False])
            for i, flag in enumerate(flags): known[i] = known[i] or flag
        if head == key:
            known = own.setdefault(key, [False, False, False])
            for i, flag in enumerate(flags): known[i] = known[i] or flag
    # Most frequent headwords (one row per headword, best frequency) and their example coverage.
    best = {}
    for freq, key, has in ranked:
        prev = best.get(key)
        best[key] = (max(freq, prev[0]) if prev else freq, (prev[1] if prev else False) or has)
    top = sorted((v[0], k, v[1]) for k, v in best.items() if v[0] > 0)[::-1]
    top_cov = {n: (sum(1 for _, k, _ in top[:n] if k in headwords_with_examples), min(n, len(top))) for n in (1000, 5000, 10000)}
    missing_top = [k for _, k, has in top[:5000] if k not in headwords_with_examples][:15]
    lookup_table = "lookup" if fmt == 2 else "entry_forms"
    lookup_rows = None if fmt == "jsonl" else con.execute(f"select count(*) from {lookup_table}").fetchone()[0]
    # The meaning a Reading Mode lookup shows first (default_has_examples), by English ranking traits.
    shown = {key: default_has_examples(group, by_form.get(key, ())) for key, group in by_head.items()}
    extra = {"phrasal_verbs": dict(phrasal),
             "default_meaning_has_examples": {"all": [sum(shown.values()), len(shown)]}}
    # Coverage of the most frequent headwords on every dimension (frequency is the pack's own).
    extra["top_frequency_coverage"] = {str(n): {
        "headwords": min(n, len(top)), "examples": sum(1 for _, k, _ in top[:n] if k in headwords_with_examples),
        "pronunciation": sum(1 for _, k, _ in top[:n] if k in headwords_with_pron),
        "pitch_accent": sum(1 for _, k, _ in top[:n] if head_flags[k][0]),
        "part_of_speech": sum(1 for _, k, _ in top[:n] if head_flags[k][1])} for n in (1000, 5000, 10000, 50000)}
    extra["headwords_with_pitch_accent"] = sum(1 for flag in head_flags.values() if flag[0])
    def default_coverage(keys):
        keys = list(keys)
        return {"headwords": len(keys), "examples": sum(1 for k in keys if default[k][2]),
                "translated_examples": sum(1 for k in keys if default[k][3]),
                "targeted_examples": sum(1 for k in keys if default[k][4])}
    extra["default_meaning_with_examples"] = {"all": default_coverage(default), **{
        str(n): default_coverage(k for _, k, _ in top[:n]) for n in (1000, 5000, 10000, 50000)}}
    extra["headwords_with_frequency"] = len(top)
    extra["headwords_with_stress"] = len(stressed_heads)
    extra["examples_without_target_sources"] = dict(untargeted.most_common(12))
    extra["all_example_sources"] = dict(example_sources.most_common())
    if wordfreq:
        # English words in ASCII, as before; other languages' words are any lowercase letters.
        word = r"[a-z][a-z'-]*" if manifest.get("targetLanguage") == "en" else r"[^\W\d_][^\W\d_'-]*"
        words = [w for w, _ in sorted(wordfreq.items(), key=lambda item: -item[1]) if re.fullmatch(word, w) and w == w.lower()]
        for name, table, pool in (("wordfreq_top_coverage", reach, words),
                                  ("wordfreq_top_headword_coverage", own, [w for w in words if w in own])):
            extra[name] = {}
            for n in (1000, 5000, 10000, 50000):
                found = [table[w] for w in pool[:n] if w in table]
                extra[name][str(n)] = {"words": min(n, len(pool)), "found": len(found),
                                       "examples": sum(f[0] for f in found), "pronunciation": sum(f[1] for f in found),
                                       "frequency": sum(f[2] for f in found)}
        ranked_heads = [w for w in words if w in shown]
        for n in (1000, 5000, 10000, 50000):
            extra["default_meaning_has_examples"][str(n)] = [sum(shown[w] for w in ranked_heads[:n]), min(n, len(ranked_heads))]
        extra["frequent_words_whose_default_meaning_lacks_examples"] = [w for w in ranked_heads[:10000] if not shown[w]][:40]
        extra["frequent_headwords_without_examples_by_wordfreq"] = [w for w in [w for w in words if w in own][:10000]
                                                                    if not own[w][0]][:30]
        extra["frequent_headwords_without_pronunciation_by_wordfreq"] = [w for w in [w for w in words if w in own][:10000]
                                                                         if not own[w][1]][:30]
    extra["saturation"] = saturation(c, extra["top_frequency_coverage"])
    return {
        "title": manifest["title"], "id": manifest["id"],
        "pair": f"{manifest.get('targetLanguage')} → {manifest.get('hostLanguage')}",
        "capabilities": sorted(manifest["capabilities"]), "format": fmt,
        "size_mb": round((pack.stat().st_size if pack.is_file() else sum(f.stat().st_size for f in pack.iterdir())) / 1e6, 1),
        "headwords": len(headwords), "distinct_forms": len(distinct_forms), "lookup_rows": lookup_rows,
        "headwords_with_examples": len(headwords_with_examples),
        "headwords_with_pronunciation": len(headwords_with_pron),
        "counts": dict(c), "pronunciation_schemes": dict(schemes.most_common()),
        "form_kinds": dict(form_kinds.most_common(8)), "parts_of_speech": dict(pos.most_common(10)),
        "example_sources": dict(example_sources.most_common(10)),
        "definition_sources": dict(definition_sources.most_common(8)),
        "top_frequency_example_coverage": top_cov, "frequent_headwords_without_examples": missing_top,
        **extra,
    }


if __name__ == "__main__":
    table = None
    if len(sys.argv) > 2:
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        from english_frequency import wordfreq_table
        table = wordfreq_table(sys.argv[2])
    print(json.dumps(stats(Path(sys.argv[1]), table), ensure_ascii=False))
