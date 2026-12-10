#!/usr/bin/env python3
"""Fetch the public-domain reading corpus used by the reader scenario tests.

Writes cleaned UTF-8 excerpts to Extensions/Chrome/tests/corpus/<lang>/<slug>.txt
and a manifest.json with each text's source, author, title, and license note.
Paragraphs are separated by one blank line; verse keeps its line breaks.

Network access happens only here, as an explicit developer step. Downloads are
cached under .build/reading-corpus-cache/, so reruns are offline and give the
same bytes. Tests never fetch anything. Requests send a generic User-Agent.

Usage: python3 Scripts/fetch-reading-corpus.py [--refresh]
"""

from __future__ import annotations

import argparse
import hashlib
import html
import html.parser
import io
import json
import pathlib
import re
import sys
import urllib.parse
import urllib.request
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORPUS = ROOT / "Extensions/Chrome/tests/corpus"
CACHE = ROOT / ".build/reading-corpus-cache"
USER_AGENT = "NeoAnki2-corpus-fetch"

GUTENBERG_NOTE = ("Public domain in the USA. Project Gutenberg header, footer, and trademark text removed; "
                  "only the work's own text is kept.")
AOZORA_NOTE = ("Public domain (author died more than 70 years ago); Aozora Bunko transcription. "
               "Ruby readings, ruby markers, and editor annotations removed.")
WIKISOURCE_NOTE = ("Public domain (author died more than 70 years ago); transcription from Ukrainian Wikisource. "
                   "Wiki markup, page numbers, and editorial footnotes removed.")

# Each text: where it comes from and which part of it to keep. `start` and `end` are
# exact lines (Gutenberg) or substrings; `limit` caps the excerpt in UTF-8 bytes, cut at
# a paragraph boundary. Varied styles: dialogue-heavy prose, non-fiction, verse, archaic.
TEXTS = [
    dict(language="en", slug="alice-chapter-1", kind="gutenberg", id=11,
         title="Alice's Adventures in Wonderland, Chapter I: Down the Rabbit-Hole", author="Lewis Carroll",
         year=1865, style="narrative prose with dialogue", start="CHAPTER I.", end="CHAPTER II.", limit=12000),
    dict(language="en", slug="pride-and-prejudice-chapters-1-2", kind="gutenberg", id=1342,
         title="Pride and Prejudice, Chapters I–II", author="Jane Austen", year=1813,
         style="dialogue, British spelling", start="Chapter I.]", end="CHAPTER III.", limit=10000),
    dict(language="en", slug="origin-of-species-chapter-1", kind="gutenberg", id=1228,
         title="On the Origin of Species, Chapter I: Variation under Domestication (opening)",
         author="Charles Darwin", year=1859, style="science, non-fiction", start="CHAPTER I.",
         end="CHAPTER II.", limit=10000),
    dict(language="en", slug="christmas-carol-stave-1", kind="gutenberg", id=46,
         title="A Christmas Carol, Stave I: Marley's Ghost (opening)", author="Charles Dickens", year=1843,
         style="narrative, archaic and colloquial", start="STAVE I:  MARLEY'S GHOST",
         end="STAVE II:  THE FIRST OF THE THREE SPIRITS", limit=10000),
    dict(language="en", slug="goblin-market", kind="gutenberg", id=16950, verse=True,
         title="Goblin Market (opening)", author="Christina Rossetti", year=1862, style="poetry, compounds",
         start="GOBLIN MARKET", end="THE PRINCE'S PROGRESS", limit=5000),
    dict(language="ja", slug="botchan-1", kind="aozora", card="000148/card752.html",
         zip="https://www.aozora.gr.jp/cards/000148/files/752_ruby_2438.zip",
         title="坊っちゃん 一", author="夏目漱石", year=1906, style="narrative prose with dialogue",
         end="二", limit=12000),
    dict(language="ja", slug="chumon-no-ooi-ryouriten", kind="aozora", card="000081/card43754.html",
         zip="https://www.aozora.gr.jp/cards/000081/files/43754_ruby_17594.zip",
         title="注文の多い料理店", author="宮沢賢治", year=1924, style="children's story, kana-heavy", limit=10000),
    dict(language="ja", slug="rashomon", kind="aozora", card="000879/card127.html",
         zip="https://www.aozora.gr.jp/cards/000879/files/127_ruby_150.zip",
         title="羅生門", author="芥川龍之介", year=1915, style="literary prose", limit=10000),
    dict(language="ja", slug="kagakusha-to-atama", kind="aozora", card="000042/card2359.html",
         zip="https://www.aozora.gr.jp/cards/000042/files/2359_ruby_4688.zip",
         title="科学者とあたま", author="寺田寅彦", year=1933, style="essay, science", limit=9000),
    dict(language="ja", slug="takekurabe", kind="aozora", card="000064/card389.html",
         zip="https://www.aozora.gr.jp/cards/000064/files/389_ruby_15296.zip",
         title="たけくらべ (冒頭)", author="樋口一葉", year=1895,
         style="classical style, historical kana and old kanji", end="二", limit=6000),
    dict(language="uk", slug="farbovanyi-lys", kind="wikisource", page="Твори (Франко, 1956–1962)/7/Фарбований Лис",
         title="Фарбований Лис", author="Іван Франко", year=1898, style="fable, narrative prose", limit=16000),
    dict(language="uk", slug="intermezzo", kind="wikisource", page="Твори (Коцюбинський, 1955)/2/Intermezzo",
         title="Intermezzo (початок)", author="Михайло Коцюбинський", year=1908, style="lyrical prose", limit=12000),
    dict(language="uk", slug="pochatky-hromadianstva", kind="wikisource",
         page="Початки громадянства/Загальне/Вступні замітки", title="Початки громадянства: Вступні замітки",
         author="Михайло Грушевський", year=1921, style="non-fiction, 1920s orthography with ґ", limit=9000),
    dict(language="uk", slug="lisova-pisnia", kind="wikisource", page="Лісова пісня",
         title="Лісова пісня (Пролог, початок)", author="Леся Українка", year=1911,
         style="verse drama with dialogue", limit=7000),
    dict(language="uk", slug="contra-spem-spero", kind="wikisource", page="Акорди (1903)/Contra spem spero",
         title="Contra spem spero", author="Леся Українка", year=1890, style="poetry", limit=4000),
    dict(language="uk", slug="zapovit", kind="wikisource", page="Кобзарь (1876)/Том 2/Заповіт",
         title="Заповіт (Кобзарь, 1876)", author="Тарас Шевченко", year=1845,
         style="poetry, 19th-century orthography", limit=3000),
]


def fetch(url: str, refresh: bool) -> bytes:
    CACHE.mkdir(parents=True, exist_ok=True)
    path = CACHE / hashlib.sha256(url.encode()).hexdigest()
    if path.exists() and not refresh:
        return path.read_bytes()
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=60) as response:
        data = response.read()
    path.write_bytes(data)
    return data


def excerpt(paragraphs: list[str], limit: int) -> str:
    kept, size = [], 0
    for paragraph in paragraphs:
        paragraph = paragraph.strip()
        # Separators such as "* * *" or "——————" carry no words.
        if not re.search(r"\w", paragraph) or re.fullmatch(r"[\W\d_]+", paragraph):
            continue
        cost = len(paragraph.encode()) + 2
        if kept and size + cost > limit:
            break
        kept.append(paragraph)
        size += cost
    return "\n\n".join(kept) + "\n"


def gutenberg(text: dict, refresh: bool) -> tuple[str, str]:
    url = f"https://www.gutenberg.org/cache/epub/{text['id']}/pg{text['id']}.txt"
    raw = fetch(url, refresh).decode("utf-8-sig").replace("\r\n", "\n")
    body = raw.split("*** START OF THE PROJECT GUTENBERG", 1)[1].split("\n", 1)[1]
    body = body.split("*** END OF THE PROJECT GUTENBERG", 1)[0]
    lines = body.split("\n")
    starts = [index for index, line in enumerate(lines) if line.strip() == text["start"]]
    # A chapter title also appears in the table of contents; take the body occurrence.
    start = starts[text.get("occurrence", len(starts)) - 1] + 1
    end = next(index for index in range(start, len(lines)) if lines[index].strip() == text["end"])
    chunk = "\n".join(lines[start:end])
    chunk = re.sub(r"\[Illustration[^\]]*\]", "", chunk, flags=re.S)
    chunk = re.sub(r"_([^_]+)_", r"\1", chunk)
    blocks = re.split(r"\n\s*\n", chunk)
    paragraphs = []
    for block in blocks:
        rows = [row.rstrip() for row in block.split("\n") if row.strip()]
        if not rows:
            continue
        if text.get("verse"):
            # Line numbers sit at the end of every tenth line.
            paragraphs.append("\n".join(re.sub(r"\s{3,}\d+$", "", row).strip() for row in rows))
        else:
            paragraphs.append(re.sub(r"\s+", " ", " ".join(row.strip() for row in rows)))
    return excerpt(paragraphs, text["limit"]), url


def aozora(text: dict, refresh: bool) -> tuple[str, str]:
    archive = zipfile.ZipFile(io.BytesIO(fetch(text["zip"], refresh)))
    name = next(name for name in archive.namelist() if name.endswith(".txt"))
    raw = archive.read(name).decode("cp932").replace("\r\n", "\n")
    # Header: title lines, then a notation legend between two dashed rules.
    parts = re.split(r"\n-{20,}\n", raw)
    body = parts[2] if len(parts) >= 3 else raw
    body = re.split(r"\n底本：", body, 1)[0]
    body = re.sub(r"《[^》]*》", "", body)       # ruby readings
    body = body.replace("｜", "")                 # ruby base markers
    body = re.sub(r"［＃[^］]*］", "", body)      # editor annotations
    lines = [line.strip().lstrip("　") for line in body.split("\n")]
    if "end" in text:
        # Chapters are numbered lines such as 「二」; stop before the next one.
        cut = next((index for index, line in enumerate(lines) if index > 0 and line == text["end"]), len(lines))
        lines = lines[:cut]
    lines = [line for line in lines if line]
    if lines and lines[0] == "一":
        lines = lines[1:]
    return excerpt(lines, text["limit"]), f"https://www.aozora.gr.jp/cards/{text['card']}"


class WikisourceText(html.parser.HTMLParser):
    """Visible text of a parsed Wikisource page, split into paragraphs at block elements."""

    skipped_classes = {"ws-noexport", "pagenum", "reference", "references", "mw-editsection", "noprint", "ws-pagenum",
                       "metadata", "ambox"}
    blocks = {"p", "div", "li", "dd", "dt", "h1", "h2", "h3", "h4", "table", "tr", "blockquote", "center"}
    void = {"br", "img", "hr", "meta", "link", "input", "wbr", "source", "area", "col", "embed", "param", "track"}

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.stack: list[bool] = []  # whether each open element hides its content
        self.parts: list[str] = []

    def hidden(self) -> bool:
        return any(self.stack)

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        classes = set((attributes.get("class") or "").split())
        style = (attributes.get("style") or "").replace(" ", "")
        hide = tag in {"style", "script", "sup"} or bool(classes & self.skipped_classes) \
            or attributes.get("id") in {"headertemplate", "ws-data"} or "display:none" in style \
            or "visibility:hidden" in style
        if tag == "br":
            if not self.hidden():
                self.parts.append("\n")
            return
        if tag in self.void:
            return
        if tag in self.blocks and not self.hidden():
            self.parts.append("\n\n")
        self.stack.append(hide)

    def handle_endtag(self, tag):
        if tag in self.void or not self.stack:
            return
        self.stack.pop()
        if tag in self.blocks and not self.hidden():
            self.parts.append("\n\n")

    def handle_data(self, data):
        if not self.hidden():
            self.parts.append(data)


def wikisource(text: dict, refresh: bool) -> tuple[str, str]:
    query = urllib.parse.urlencode({"action": "parse", "page": text["page"], "prop": "text", "formatversion": "2",
                                    "format": "json", "redirects": "1"})
    data = json.loads(fetch(f"https://uk.wikisource.org/w/api.php?{query}", refresh))
    parser = WikisourceText()
    parser.feed(data["parse"]["text"])
    joined = "".join(parser.parts).replace("\u00a0", " ").replace("\u200b", "")
    paragraphs = []
    for block in re.split(r"\n\s*\n", joined):
        rows = [re.sub(r"[ \t]+", " ", row).strip() for row in block.split("\n")]
        rows = [row for row in rows if row]
        if rows:
            paragraphs.append("\n".join(rows))
    url = "https://uk.wikisource.org/wiki/" + urllib.parse.quote(text["page"].replace(" ", "_"))
    return excerpt(paragraphs, text["limit"]), url


LICENSES = {"gutenberg": GUTENBERG_NOTE, "aozora": AOZORA_NOTE, "wikisource": WIKISOURCE_NOTE}
SITES = {"gutenberg": "Project Gutenberg", "aozora": "Aozora Bunko", "wikisource": "Ukrainian Wikisource"}


def main() -> int:
    arguments = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    arguments.add_argument("--refresh", action="store_true", help="download again instead of using the cache")
    options = arguments.parse_args()
    manifest = []
    for text in TEXTS:
        body, url = {"gutenberg": gutenberg, "aozora": aozora, "wikisource": wikisource}[text["kind"]](text, options.refresh)
        path = CORPUS / text["language"] / f"{text['slug']}.txt"
        path.parent.mkdir(parents=True, exist_ok=True)
        if not path.exists() or path.read_text(encoding="utf-8") != body:
            path.write_text(body, encoding="utf-8")
        manifest.append({
            "language": text["language"], "slug": text["slug"], "file": f"{text['language']}/{text['slug']}.txt",
            "title": text["title"], "author": text["author"], "year": text["year"], "style": text["style"],
            "site": SITES[text["kind"]], "sourceURL": url, "license": LICENSES[text["kind"]],
            "bytes": len(body.encode()), "sha256": hashlib.sha256(body.encode()).hexdigest(),
        })
        print(f"{text['language']} {text['slug']}: {len(body.encode())} bytes")
    content = json.dumps({"texts": manifest}, ensure_ascii=False, indent=2) + "\n"
    target = CORPUS / "manifest.json"
    if not target.exists() or target.read_text(encoding="utf-8") != content:
        target.write_text(content, encoding="utf-8")
    for language in ("en", "ja", "uk"):
        total = sum(entry["bytes"] for entry in manifest if entry["language"] == language)
        print(f"{language}: {total} bytes in total")
    return 0


if __name__ == "__main__":
    sys.exit(main())
