// The public-domain reading corpus and its fixture vocabulary packs, for the reader scenario
// tests. Texts come from Scripts/fetch-reading-corpus.py; packs (real dictionary entries
// restricted to the corpus) are committed test inputs built outside this repository, from the
// corpus keys of the app's Reading analysis (Tests/NeoAnkiReadingTests/Analysis/ReadingCorpusKeysTests.swift).
import { readFileSync } from 'node:fs';

const here = new URL('./corpus/', import.meta.url);

export const manifest = JSON.parse(readFileSync(new URL('manifest.json', here), 'utf8'));
export const text = entry => readFileSync(new URL(entry.file, here), 'utf8');
export const texts = language => manifest.texts.filter(entry => entry.language === language);
// Paragraphs as Reading Mode sees them: one block of text per paragraph.
export const paragraphs = entry => text(entry).split(/\n\n+/u).map(value => value.trim()).filter(Boolean);

// Fixture packs: the LexicalEntry JSON lines and descriptors the Swift scenario tests compile.
export const packManifest = () => JSON.parse(readFileSync(new URL('packs/manifest.json', here), 'utf8'));
export function packEntries(id) {
  return readFileSync(new URL(`packs/${id}.jsonl`, here), 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line));
}
