#!/usr/bin/env python3
"""Plan the Japanese Academy ruby migration from an original Migaku course ZIP."""

import argparse
import bisect
import collections
from dataclasses import dataclass
import hashlib
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import tempfile
import unicodedata
import uuid
import zipfile

ROOT = Path(__file__).resolve().parents[1]
COURSE_ID = "20463397959936"
COURSE_NAMES = ("Japanese Academy", "Japanese Academy - Level 1")
MARKUP = re.compile(r'(?:"syntax"|\bsyntax)\s*:\s*("(?:[^"\\]|\\.)*")')
BRACKET = re.compile(r"\[([^\[\]\n]*)\]")
JAPANESE = r"\u3000-\u30ff\u3400-\u9fff\uff00-\uffef"
LEGACY_SPACE = re.compile(fr"(?<=[{JAPANESE}]) +| +(?=[{JAPANESE}])")
CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\u200b\u200c\u200d\ufeff]")
INLINE = re.compile(r"（[ぁ-ゖァ-ヺー・ \u3000]*）")
VOID = {"br", "img", "input", "meta", "link", "hr", "area", "wbr", "source"}
WORD = "Word reading"
SENTENCE = "Sentence with readings"
COURSE_SENTENCE = "Course sentence"
EXTRA = "Extra information"


@dataclass(frozen=True, order=True)
class Reading:
    start: int
    base_end: int
    end: int
    reading: str


@dataclass(frozen=True)
class Projection:
    text: str
    readings: tuple[Reading, ...]

    def normalized(self, pattern=None):
        removed = [i for match in pattern.finditer(self.text)
                   for i in range(match.start(), match.end())] if pattern else []
        text = pattern.sub("", self.text) if pattern else self.text
        leading = len(text) - len(text.lstrip())

        def position(offset):
            return offset - bisect.bisect_left(removed, offset) - leading

        readings = tuple(Reading(position(r.start), position(r.base_end), position(r.end), r.reading)
                         for r in self.readings)
        return Projection(text.strip(), readings)


def clean(text):
    return CONTROL.sub("", text).replace("\r\n", "\n").replace("\r", "\n")


class PlainHTML(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.parts = []

    def handle_starttag(self, tag, attrs):
        if tag in ("br", "hr"):
            self.parts.append("\n")
        elif tag == "img":
            self.parts.append(dict(attrs).get("alt", ""))

    def handle_endtag(self, tag):
        if tag in ("p", "li", "div") and self.parts and not self.parts[-1].endswith("\n"):
            self.parts.append("\n")

    def handle_data(self, text):
        self.parts.append(text)


def syntax_projection(value, forced_only=False):
    parser = PlainHTML()
    parser.feed(value)
    parser.close()
    value = clean("".join(parser.parts))
    text = ""
    readings = []
    offset = 0
    for match in BRACKET.finditer(value):
        preceding = value[offset:match.start()]
        text += preceding
        offset = match.end()
        raw = match[1].split(",", 1)[0]
        reading = raw.strip(" !")
        if not reading or (forced_only and not raw.lstrip().startswith("!")):
            continue
        # Migaku separates base tokens with whitespace or adjacent bracket
        # expressions. Opening punctuation delimits a token too.
        base = re.split(r"[\s「『（【〈《「、。！？:：,，;；/／]+", preceding)[-1]
        if not base or not any(ch.isalnum() for ch in base):
            continue
        end = len(text)
        text += f"（{reading}）"
        readings.append(Reading(end - len(base), end, len(text), reading))
    return Projection(text + value[offset:], tuple(readings)).normalized(LEGACY_SPACE)


def markup_projections(value):
    matches = list(MARKUP.finditer(value))
    literal_portions = []
    end = 0
    for match in matches:
        literal_portions.append(value[end:match.start()])
        end = match.end()
    literal_portions.append(value[end:])
    literals = "".join(literal_portions)
    result = []
    for match in matches:
        projection = syntax_projection(json.loads(match[1]))
        if projection.text and projection.text not in literals:
            result.append(projection)
    return result


class CardHTML(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.stack = []
        self.tokens = collections.defaultdict(list)

    def handle_starttag(self, tag, attrs):
        if tag not in VOID:
            self.stack.append((tag, set(dict(attrs).get("class", "").split())))

    def handle_endtag(self, tag):
        for index in range(len(self.stack) - 1, -1, -1):
            if self.stack[index][0] == tag:
                del self.stack[index:]
                return

    def handle_data(self, text):
        classes = set().union(*(classes for _, classes in self.stack))
        key = WORD if "CardWord" in classes else SENTENCE if "CardSentence" in classes else None
        if key is None:
            return
        if "migaku-surface" in classes:
            self.tokens[key].append(("base", clean(text), False))
        elif self.stack and self.stack[-1][0] == "rt":
            self.tokens[key].append(("reading", clean(text), "-mgk-force-show-reading" in classes))

    def project(self, key, *, forced_only=False):
        pieces = []
        readings = []
        length = 0
        base_start = None
        for kind, value, forced in self.tokens[key]:
            if kind == "base":
                base_start = length
                pieces.append(value)
                length += len(value)
            elif not forced_only or forced:
                # The legacy importer emitted one full-width pair for each rt
                # text node, including nodes containing only a zero-width space.
                suffix = f"（{value}）"
                reading = value.strip()
                if base_start is not None or not reading:
                    readings.append(Reading(base_start if base_start is not None else length,
                                            length, length + len(suffix), reading))
                pieces.append(suffix)
                length += len(suffix)
                base_start = None
        return Projection("".join(pieces), tuple(readings)).normalized()


def candidates(entry):
    if entry["kind"] == "lesson":
        return {"Lesson reading": markup_projections(entry["sourceMarkup"])}
    fields = entry["fields"]
    parser = CardHTML()
    parser.feed(entry["html"])
    parser.close()

    def labeled(name, fallback):
        profile = parser.project(name)
        if not profile.text:
            profile = syntax_projection(fallback)
        prefix = name + "\n"
        readings = tuple(Reading(r.start + len(prefix), r.base_end + len(prefix), r.end + len(prefix),
                                 r.reading) for r in profile.readings)
        return Projection(prefix + profile.text, readings)

    return {
        WORD: [labeled(WORD, fields["targetWord"])],
        SENTENCE: [labeled(SENTENCE, fields["sentence"])],
        COURSE_SENTENCE: list(dict.fromkeys([parser.project(SENTENCE, forced_only=True),
                                            syntax_projection(fields["sentence"], forced_only=True)])),
        EXTRA: markup_projections(fields.get("extraInfo") or ""),
    }


def content_slots(fields, labels):
    for field in fields:
        if "rows" in field["value"]:
            for row in field["value"]["rows"]["_0"]:
                yield from content_slots(row["values"], labels)
        else:
            label = labels.get(field["fieldID"].upper(), "")
            role = "Lesson reading" if re.fullmatch(r"Reading \d+", label) else label
            if "rich" in field["value"] or "text" in field["value"]:
                yield role, label, field


def spans_for(value):
    if "rich" in value:
        return value["rich"]["_0"]
    if "text" in value:
        plain = value["text"]
        return [{"text": plain["_0"], **({"language": plain["lang"]} if plain.get("lang") else {})}]
    return []


def source_surface(spans):
    parts, insertions = [], []
    offset = 0
    for span in spans:
        parts.append(span["text"])
        offset += len(span["text"])
        if "ruby" in span:
            # Keep counting previously migrated occurrences when comparing
            # archive multiplicity, so a fresh dry run has the same decisions.
            suffix = f"（{span['ruby']['reading']}）"
            parts.append(suffix)
            insertions.append((offset, offset + len(suffix)))
            offset += len(suffix)
    return "".join(parts), insertions


def map_source_readings(readings, insertions):
    def position(offset):
        return offset - sum(end - start for start, end in insertions if end <= offset)

    return [
        Reading(position(r.start), position(r.base_end), position(r.end), r.reading)
        for r in readings
        if not any(r.start < end and start < r.end for start, end in insertions)
    ]


def locations(text, part):
    start = 0
    while (pos := text.find(part, start)) != -1:
        yield pos
        start = pos + len(part)


def match_readings(surfaces, projections, markup=None):
    by_text = collections.defaultdict(collections.Counter)
    for projection in projections:
        if projection.text:
            by_text[projection.text][projection.readings] += 1
    result = collections.defaultdict(set)
    for text, variants in by_text.items():
        if len(variants) != 1:
            continue
        readings, count = next(iter(variants.items()))
        if not readings:
            continue
        matches = [(i, pos) for i, surface in enumerate(surfaces) for pos in locations(surface, text)]
        if len(matches) > count:
            continue
        for i, pos in matches:
            result[i].update(Reading(pos + r.start, pos + r.base_end, pos + r.end, r.reading)
                             for r in readings)

    if markup is not None:
        # Standalone lesson terms also occur inside longer examples. An exact
        # one-to-one count across the entry resolves these repetitions, even
        # when a legacy table flattened the surrounding syntax differently.
        explicit = collections.defaultdict(collections.Counter)
        for projection in projections:
            for r in projection.readings:
                explicit[projection.text[r.start:r.end]][(r.base_end - r.start, r.reading)] += 1
        for text, variants in explicit.items():
            if not text or len(variants) != 1 or text in markup:
                continue
            (base_length, reading), count = next(iter(variants.items()))
            matches = [(i, pos) for i, surface in enumerate(surfaces) for pos in locations(surface, text)]
            if len(matches) != count:
                continue
            for i, pos in matches:
                result[i].add(Reading(pos, pos + base_length, pos + len(text), reading))
    return result


def valid_reading(reading, base):
    return (len(reading.encode()) <= 1024 and bool(reading.strip()) and bool(base.strip())
            and all(not unicodedata.category(ch).startswith("C") and ch not in "\u2028\u2029"
                    for ch in reading + base))


def migrate_spans(spans, readings):
    offsets = [0]
    for span in spans:
        offsets.append(offsets[-1] + len(span["text"]))
    text = "".join(span["text"] for span in spans)

    def slice_spans(start, end):
        for i in range(max(0, bisect.bisect_right(offsets, start) - 1), len(spans)):
            if offsets[i] >= end:
                break
            left, right = max(start, offsets[i]), min(end, offsets[i + 1])
            if left < right:
                yield {**spans[i], "text": text[left:right]}

    usable = []
    for r in sorted(readings):
        if not 0 <= r.start <= r.base_end < r.end <= len(text):
            continue
        if any(other != r and r.start < other.end and other.start < r.end for other in readings):
            continue
        base_spans = list(slice_spans(r.start, r.base_end))
        involved = list(slice_spans(r.start, r.end))
        if any("ruby" in part for part in involved):
            continue
        if r.reading:
            if not base_spans or not valid_reading(r.reading, text[r.start:r.base_end]):
                continue
            attributes = [dict((key, value) for key, value in part.items() if key != "text") for part in base_spans]
            if any(value != attributes[0] for value in attributes[1:]):
                continue
            replacement = {"text": text[r.start:r.base_end], **attributes[0], "ruby": {"reading": r.reading}}
        else:
            replacement = None
        usable.append((r, replacement))

    result = []
    cursor = 0
    for r, base in usable:
        start = r.start if base else r.base_end
        result.extend(slice_spans(cursor, start))
        if base:
            result.append(base)
        cursor = r.end
    if usable:
        result.extend(slice_spans(cursor, len(text)))
    return (result if usable else spans), usable


def migrate_fields(fields, labels, entry):
    by_role = collections.defaultdict(list)
    for role, name, field in content_slots(fields, labels):
        if role in (WORD, SENTENCE, COURSE_SENTENCE, EXTRA, "Lesson reading"):
            by_role[role].append((name, field))
    counts, unmatched, examples = collections.Counter(), [], []
    for role, projections in candidates(entry).items():
        slots = by_role[role]
        source_spans = [spans_for(field["value"]) for _, field in slots]
        texts = ["".join(span["text"] for span in spans) for spans in source_spans]
        surfaces = [source_surface(spans) for spans in source_spans]
        markup = entry.get("sourceMarkup") if role == "Lesson reading" else (
            entry["fields"].get("extraInfo") if role == EXTRA else None
        )
        matched = match_readings([surface for surface, _ in surfaces], projections, markup)
        for i, (name, field) in enumerate(slots):
            result, applied = migrate_spans(source_spans[i], map_source_readings(matched[i], surfaces[i][1]))
            if applied:
                field["value"] = {"rich": {"_0": result}}
                counts["annotations"] += sum(bool(r.reading) for r, _ in applied)
                counts["emptyArtifacts"] += sum(not r.reading for r, _ in applied)
            for r, base in applied:
                if base and len(examples) < 3:
                    examples.append({"field": name, "before": texts[i][r.start:r.end],
                                     "base": base["text"], "reading": base["ruby"]["reading"]})
            for pair in INLINE.finditer(texts[i]):
                if not any(r.base_end == pair.start() and r.end == pair.end() for r, _ in applied):
                    unmatched.append({"field": name, "offset": pair.start(),
                                      "text": texts[i][max(0, pair.start() - 18):pair.end() + 14]})
    return counts, unmatched, examples


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.hexdigest()


def connect_readonly(path):
    return sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)


def read_source(archive):
    with zipfile.ZipFile(archive) as zipped:
        if zipped.getinfo("course.json").file_size > 64 * 1024 * 1024:
            raise ValueError("The course manifest exceeds 64 MiB.")
        with zipped.open("course.json") as file:
            course = json.load(file)
    entries = {entry["id"]: entry for entry in course["entries"]}
    kinds = collections.Counter(entry["kind"] for entry in entries.values())
    if (course["courseId"] != COURSE_ID or course["complete"] is not True
            or len(entries) != len(course["entries"]) or kinds != {"lesson": 399, "card": 1984}):
        raise ValueError("The archive is not the complete Japanese Academy Level 1 course.")
    return entries


def make_plan(args):
    archive_hash = digest(args.archive)
    entries = read_source(args.archive)
    connection = connect_readonly(args.database)
    connection.execute("BEGIN")
    ids = connection.execute("SELECT id FROM decks WHERE parent_id IS NULL AND name IN (?, ?)", COURSE_NAMES).fetchall()
    if args.deck:
        ids = [row for row in ids if row[0].upper() == str(args.deck).upper()]
    if len(ids) != 1:
        raise ValueError("Select exactly one Japanese Academy course root with --deck.")
    deck = ids[0][0]
    library, = connection.execute("SELECT value FROM app_metadata WHERE key = 'library_id'").fetchone()
    rows = connection.execute("""
        WITH RECURSIVE scope(id) AS (
            VALUES (?) UNION SELECT decks.id FROM decks JOIN scope ON decks.parent_id = scope.id
        )
        SELECT i.id, i.tags, i.fields, t.id, t.name, r.revision
        FROM scope JOIN items i ON i.deck_id = scope.id
        JOIN item_types t ON t.id = i.item_type_id
        LEFT JOIN resource_revisions r ON r.resource_type = 'item' AND r.resource_id = i.id
        ORDER BY i.id
        """, (deck,)).fetchall()
    labels = {}
    for type_id in set(row[3] for row in rows):
        definition, = connection.execute("SELECT definition FROM item_types WHERE id = ?", (type_id,)).fetchone()
        obj = json.loads(definition)
        columns = [col for group in obj.get("listDefinitions", []) for col in group["columns"]]
        labels[type_id] = {field["id"].upper(): field["name"] for field in obj["fields"] + columns}
    matched, changes, examples, unmatched = set(), [], [], []
    totals, categories = collections.Counter(), collections.Counter()
    for item, raw_tags, raw_fields, type_id, type_name, revision in rows:
        source = [tag[7:] for tag in json.loads(raw_tags) if tag.startswith("migaku:")]
        if not source:
            continue
        if len(source) != 1 or source[0] not in entries or source[0] in matched:
            raise ValueError(f"Unexpected or duplicate course identifier on {item}.")
        source_id, = source
        matched.add(source_id)
        entry = entries[source_id]
        valid_type = ("Japanese Academy Lesson",) if entry["kind"] == "lesson" else (
            "Japanese Academy Vocabulary", "Vocabulary Set with Examples")
        if type_name not in valid_type or revision is None:
            raise ValueError(f"Unsupported item type or missing revision on {item}.")
        before, after = json.loads(raw_fields), json.loads(raw_fields)
        counts, skipped, sample = migrate_fields(after, labels[type_id], entry)
        totals.update(counts)
        if skipped:
            unmatched.extend({"sourceID": source_id, "itemID": item, **pair} for pair in skipped)
        if before != after:
            categories[entry["kind"]] += 1
            changes.append({"id": item, "sourceID": source_id, "revision": revision, "before": before, "after": after})
            if len(examples) < 18:
                examples.extend({"sourceID": source_id, **pair} for pair in sample)
    if matched != set(entries):
        raise ValueError(f"The course is missing {len(set(entries) - matched)} archive items in this library.")
    connection.close()
    summary = {"archiveSHA256": archive_hash, "lessons": 399, "vocabularyItems": 1984,
               "changedLessons": categories["lesson"], "changedVocabularyItems": categories["card"],
               "annotations": totals["annotations"], "emptyArtifacts": totals["emptyArtifacts"],
               "unconfirmedPairs": len(unmatched), "examples": examples}
    return {"version": 1, "libraryID": library, "deckID": deck, "summary": summary,
            "unconfirmed": unmatched, "changes": changes}


def backup(source, target):
    if not target.parent.is_dir():
        target.parent.mkdir(parents=True, mode=0o700)
    with target.open("xb"):
        target.chmod(0o600)
    try:
        with connect_readonly(source) as original, sqlite3.connect(target) as copy:
            original.backup(copy)
            if copy.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                raise ValueError("The SQLite backup failed verification.")
    except BaseException:
        target.unlink()
        raise


def write_plan(path, plan):
    if not path.parent.is_dir():
        path.parent.mkdir(parents=True, mode=0o700)
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as file:
        try:
            json.dump(plan, file, ensure_ascii=False, separators=(",", ":"))
            file.close()
            os.replace(file.name, path)
        finally:
            Path(file.name).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--dry-run", action="store_true")
    mode.add_argument("--apply", action="store_true")
    parser.add_argument("--database", type=Path, required=True)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--plan", type=Path, required=True)
    parser.add_argument("--deck", type=uuid.UUID)
    parser.add_argument("--backup", type=Path, help="Verified SQLite snapshot to create before apply")
    args = parser.parse_args()
    try:
        if args.dry_run:
            report = make_plan(args)
            write_plan(args.plan, report)
            print(json.dumps(report["summary"], ensure_ascii=False, indent=2))
        else:
            report = json.loads(args.plan.read_text())
            if report["summary"]["archiveSHA256"] != digest(args.archive):
                raise ValueError("The archive changed after the dry run.")
            if args.deck and str(args.deck).upper() != report["deckID"].upper():
                raise ValueError("The reviewed plan belongs to a different deck.")
            if not args.backup:
                raise ValueError("--apply requires a new --backup path.")
            backup(args.database, args.backup)
            subprocess.run(["swift", "run", "neoanki-academy-ruby", "--apply",
                            str(args.plan.resolve()), str(args.database.resolve())], cwd=ROOT, check=True)
    except (ValueError, KeyError, OSError, sqlite3.Error, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
