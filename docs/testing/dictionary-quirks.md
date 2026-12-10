---
title: Dictionary quirks in Reading Mode
description: What real English, Japanese, and Ukrainian dictionary data does to Reading Mode and the Card Creator, with counts, examples, and the regression test for each quirk.
audience: developer
parent: Developer Guide
permalink: /testing/dictionary-quirks/
---

# Dictionary quirks in Reading Mode

This catalogue records how real dictionary data behaves when a reader works through a
book in the Chrome companion. It covers the companion's own code paths:

- Reading Mode's known-word underlines and coverage;
- meanings in the word panel;
- the Card Creator's One-Click meaning.

Each entry gives real examples and names the test that pins the behavior. Entries
marked **Fixed** changed with this catalogue; entries marked **Open** are current behavior,
pinned so that a future fix shows up as a deliberate test change.

## How the audit was made

The audit ran every distinct word of the committed reading corpus through the companion's
endpoints, `dictionary-forms` and the exact `entries` lookup:

- **Corpus:** `Extensions/Chrome/tests/corpus/`, public-domain texts of about 43–46 KB per
  language. They cover prose with dialogue, science, poetry, and archaic spelling. Sources
  are listed in `manifest.json`.
- **Fixture packs:** real extracts of three dictionaries, built by
  `Scripts/build-reading-fixture-packs.py`:
  - Open English WordNet 2025 (CC BY 4.0);
  - JMdict with Tatoeba examples (CC BY-SA 4.0);
  - Kaikki's extraction of English Wiktionary for Ukrainian (CC BY-SA 4.0 and GFDL).
- **Installed packs:** a disposable APFS clone of a full installed pack set, deleted
  afterwards. For these three dictionaries, the answers about corpus words matched the
  fixture packs. Results for packs that exist only in the installed set are listed at the
  end. No library or Known Words data was read.

To rerun the audit:

```bash
NEOANKI_READING_AUDIT=.build/reading-corpus/audit.json swift test --filter readerScenarioDictionaryAudit
```

Set `NEOANKI_READING_AUDIT_PACKS` to audit a *copy* of another pack directory. The
service may write caches beside the packs it serves.

The regression tests are in two files:

- `Extensions/Chrome/tests/reader.test.js`, referred to below as *JS*;
- `Tests/NeoAnkiAPITests/ReaderScenarioTests.swift`, referred to below as *Swift*.

## Counts per language

"Self only" means the pack resolves the word only to its own spelling. Exact entries are
counted after the fixes below. Japanese counts words as Reading Mode underlines them since
the conjugation fix: segmenter pieces joined into dictionary words, particles left out.

| | English (OEWN) | Japanese (JMdict) | Ukrainian (Kaikki) |
|---|---|---|---|
| Distinct words / occurrences | 1,834 / 7,782 | 2,372 / 4,547, from 2,028 / 8,759 segmenter pieces | 2,097 / 4,298 |
| No dictionary form | 436 (2,743 occurrences) | 84 (111), down from 178 (484) | 456 (526) |
| Self only | 1,281 | 1,065 | 324 |
| One other dictionary form | 47 | 790 | 539 |
| Several dictionary forms (ambiguous) | 70 | 433 (1,336 occurrences) | 778 |
| Forms cut at the eight-form cap | 0 | 50 | 34 |
| No exact entry | 436 | 84 have neither an entry nor a dictionary form; conjugations show their dictionary form's entry | 456, down from 1,015 before the fix |
| Several exact entries | 684 | 649 (segmenter pieces, before the fix) | 890 |

English needs one more number. 322 of its words have no entry of their own, but their
regular base has one: *animals*, *looked*, *girls*, *pictures*. Reading Mode's English rules
already treated these words as known. Their meanings were missing until the fix below.

## Top issues, by how much a reader notices them

1. **Fixed:** Japanese conjugations split into pieces that have no entry. Intl.Segmenter
   cuts 云った into 云 | っ | た and 食べました into 食 | べ | ま | した. Before the fix, the corpus
   read as 8,759 pieces. 484 of them (178 distinct) could never be assessed; っ alone was 84
   of them. 2,539 more were particles that resolved to unrelated homographs.

   Reading Mode now asks the pack about runs of adjacent pieces (`japaneseSpans`). It joins
   them into the words the pack resolves (`japaneseWords`): 云った → 云う, 抜かした → 抜かす,
   している → 為る, 下人. The pack maps a conjugation to its dictionary form with NeoAnki2's own
   conjugation rules (`JapaneseDeinflection`). A candidate counts only when a JMdict entry
   with that spelling has the matching part of speech.

   Particles mark word boundaries and are not counted as vocabulary: the result is 私 | 行く,
   not 私は. The corpus now reads as 4,547 words. 111 of them (84 distinct) have no
   dictionary form, and っ occurs once (見くびったんだ). The rest are names (勘太郎), old
   spellings in Takekurabe (來, 當, 思ひ, といふ), and archaic okurigana (詫まって, 吠って).

   Coverage now reflects real vocabulary. Take a learner who knows the 300 most frequent
   dictionary forms: they know 49% of the corpus words and 40% of Botchan's first five
   paragraphs. Counted over pieces, the second figure was 60%, because endings such as た, て,
   and し counted as known words. With the top 1,000 forms, the share of the corpus is 75%.
   The installed full JMdict pack gives the same segmentation; 2 of 3,586 span answers
   differ, because the fixture keeps six senses per entry.

   *JS: Japanese segmenter, corpus, reader, and meanings tests; unit tests for joining.
   Swift: `JapaneseDeinflectionTests`, `readerScenarioResolvesJapaneseConjugations`.
   Integration: Japanese Reading Mode.*
2. **Fixed:** Ukrainian words had no meaning when the dictionary stores the headword with
   stress marks. 559 corpus words were affected: лісу → ліс, кни́жка, and м'яса in all three
   apostrophe spellings. Exact search now also tries the stressed and apostrophe spellings
   (`VocabularyPack.search`). *Swift: `exactSearchFindsStressedAndApostropheSpellingsOfTextWords`,
   `readerScenarioLooksUpWordsAsWritten`; JS: Ukrainian apostrophe test.*
3. **Fixed:** English regular forms showed no meaning: *animals*, *looked*, and 320 others.
   The word panel and the Card Creator now fall back to the English base. Other packs for the
   language are also tried before giving up (`lookupSpellings`, `readingDictionary`).
   *JS: English meanings test.*
4. **Fixed:** Wiktionary form-of notes such as "genitive of м'ясо (mʺjáso)" were offered
   as meanings ahead of real glosses. 763 form-of senses are in the fixture. Entries are now
   ranked: exact spelling first, form-of-only entries last. Form-of senses are hidden when a
   real gloss exists (`rankedEntries`, `readingDefinitions`). *JS: Ukrainian meanings test.*
5. **Open:** Wiktionary pronoun tables list the whole paradigm under every pronoun. For
   example, мене → мене, Мен, ви, вона, вони, воно, він, його. The eight-form cap then cuts я
   from мене's forms, so knowing я never makes мене known. Мен is also a proper noun that leaks
   in by case folding. *JS: Ukrainian forms test.*
6. **Open:** Function words resolve to rare homographs:
   - *it* → IT (the acronym only);
   - *i* → I, the element iodine, which ranks first by case;
   - ない includes 地震;
   - в → the letter В and у.

   A reader who opens these words sees odd meanings. Because the forms disagree, the words
   rarely become known through their dictionary forms. *JS: quirk catalogue test.*
7. **Open:** Kaikki also lists many inflected forms as entries of their own: лісі,
   руками, and м'яса (lemma м'ясо). These words stay unassessed even when the reader knows the
   lemma, because the snapshot requires every candidate form to be known. *JS: Ukrainian forms
   test.*
8. **Open:** Archaic spellings have no entry:
   - English: *shew*, *to-day*;
   - Ukrainian: ґ spellings from the 1920s (соціольоґії), ї for і from 1903 (осїннї), and ъ from
     1876 (кровъю);
   - Japanese: historical kana (といふ).

   This is expected for modern dictionaries. *JS: English, Ukrainian, and Japanese tests.*
9. **Open:** Intl.Segmenter splits English hyphenated words (door-nail, to-day,
   Rabbit-Hole), so their parts are judged separately. *JS: quirk catalogue test.*
10. **Open:** Wiktionary romanizations carry no language, so Latin words on a Ukrainian
    page can match: *ja* finds я, and *i* finds І. *JS: Ukrainian meanings test.*

## English

| Quirk | Example from the corpus | Behavior | Test |
|---|---|---|---|
| Homographs | *bank* (noun, verb), *said* (adjective, form of say) | Several entries; *said* has dictionary forms said and say. Knowing say is enough unless say is marked not known. | JS inflections; quirk catalogue |
| Self-only forms | *days*, *taking* | OEWN has its own entries for them, so the pack gives no base. The English rules reach day and take. | JS quirk catalogue |
| Missing regular inflections | *animals*, *looked*, *pictures* | No entry and no forms. Known through the English rules; meanings come from the base (**Fixed**). | JS inflections; meanings |
| Irregular forms | was → be, went → go, men → man, better → better/good/well | Resolved by OEWN forms. An exact lookup of *was* returns the be entry. | JS inflections; Swift lookups |
| *its* | *its* | Was treated as a plural of *it* (IT). Now a word of its own (**Fixed**: `englishLexical`). | JS inflections |
| Capitals and acronyms | *am* → AM and be; *it* → IT; *Mr* | The exact lowercase spelling now ranks first (**Fixed**). Acronym-only matches remain (**Open**). | JS meanings; quirk catalogue |
| Proper nouns | *Netherfield*, *Alice* | No entry. Readers ignore them; ignoring removes them from coverage. | JS page marking |
| Hyphenated and compound words | *door-nail*, *to-day* | Split into parts by the segmenter (**Open**). | JS quirk catalogue |
| Contractions and possessives | *don't*, *Scrooge’s*, *o'clock* | Stay one token. o'clock has an entry; the others resolve through the English rules for straight and curly apostrophes. | JS inflections; quirk catalogue |
| Curly and straight quotes | 71 straight and 36 curly apostrophes | Both fold in the English rules. | JS quirk catalogue |
| Numerals | 1859, XVII | Arabic numerals are not words. Roman numerals count as words and have no entry (**Open**). | JS meanings; quirk catalogue |
| Archaic and British spelling | *colour*, *favourable* (present); *shew*, *to-day* (absent) | | JS meanings; quirk catalogue |
| Function words | *the*, *and*, *of*, *to*, *she* | OEWN has no entry (436 words, 2,743 occurrences). They stay unassessed until marked, typically with Mark the rest. | JS meanings |
| Long definitions | *father* (430 characters in the audit) | One-Click joins the first sense's definitions; the panel shows each one. | Audit only |

## Japanese

| Quirk | Example | Behavior | Test |
|---|---|---|---|
| Segmenter splits versus JMdict | 下人 → 下 \| 人 (22 times); 科学者 → 科学 \| 者 | Joined into the JMdict word (**Fixed**). Spans that end with a particle or join words across one stay apart: これ \| は, 何 \| か, 立派 \| な, 事 \| が \| ある. で \| ある is read as the particle and ある (44 times). | JS segmenter; unit tests |
| Conjugations | 云った, 抜かした, 飛び降りて, 思わなかった | One word with its dictionary form: knowing 飛び降りる covers 飛び降りて, and judgments save the lemma (**Fixed**). | JS reader; Swift conjugations |
| Kana conjugations of homophones | なって → 成る, 鳴る, 綯う, 生る; いた → 居る, 射る, 鋳る | Every verb the kana fits is listed; the word is known only when all are, and no lemma is saved (**Open**). | JS reader |
| Okurigana pieces | 飛び降りて → 飛 \| び \| 降り \| て; 威張って → 威 \| 張 \| って | Joined into the conjugated word (**Fixed**). Archaic okurigana (詫まって, 吠って) has no verb to join. | JS segmenter |
| Particles | の, が, を | Not counted as vocabulary, and never part of a joined word (**Fixed**). Before, they resolved to unrelated kanji homographs (の → 乃, 幅, 箆, 野). | JS segmenter; unit tests |
| Ambiguous kana | ある → 或る and 有る | The word is known only when both are known. No lemma is saved with the judgment. | JS reader; Swift marking |
| Endings matching readings | ました → 真下 | An exact lookup of the ending alone finds an unrelated reading; on a page it joins its verb (食べました). | JS quirk catalogue |
| Kana versus kanji | あたま and 頭; ぴかぴか → ピカピカ | あたま has its own kana entry; hiragana ぴかぴか finds the katakana headword. 頭 has ten entries. | JS meanings; quirk catalogue |
| Long vowels and small kana | ラーメン, ちょっと | Kept whole by the segmenter. | JS quirk catalogue |
| Old kana | といふ in Takekurabe; ゐ and ゑ (none in the corpus) | No entry; ゐる segments whole. | JS meanings; quirk catalogue |
| Ruby leftovers | 《》, ｜, ［＃…］ in Aozora sources | Removed by the corpus extractor; none remain. | JS quirk catalogue |
| 々 and ヶ | 時々, 少々, 所々 (13 times); ヶ月 | 々 stays with its kanji; 々 alone has the entry "kanji repetition mark". | JS segmenter; quirk catalogue |
| Full-width digits | none in the corpus; １２３ | Not counted as words. | JS quirk catalogue |
| Unknown fragments | Before: っ (84 times), れ (63), 云 (23), 思 (21), ありま (16). Now: 111 occurrences, mostly names and old spellings (勘太郎 9, れ and 思 4 each in Takekurabe's 思ひ and 夫れ) | Counted but never assessable through the dictionary (**Open** for old spellings). | JS corpus |

## Ukrainian

| Quirk | Example | Behavior | Test |
|---|---|---|---|
| Stress marks | кни́жка in text; лісу, which Wiktionary stores as the stressed form лі́су of ліс | Match keys drop U+0301. Exact lookups now find stressed forms (**Fixed**). | Swift exact search; JS Ukrainian |
| Apostrophes ' ’ ʼ | м'яса, м’яса, мʼяса (the corpus uses only the straight form, 14 times) | One match key for all three; lookups agree (**Fixed** for exact search). | JS Ukrainian; Swift lookups |
| ґ and г | ґрунт, соціольоґії | Different letters; 1920s ґ spellings have no entry. | JS Ukrainian; quirk catalogue |
| і, ї, й | осїннї (1903 kulishivka for осінні); сімьї (1876) | No entry for the archaic spelling. | JS Ukrainian (осїннї) |
| Case forms with one lemma | лісу → ліс, псами → пес, гордим → гордий, думи → дума, умру → умерти | Known when the lemma is known. | JS Ukrainian; Swift marking |
| Case forms with several lemmas | лиса → лиса, лис, лисий; лісі → лісі, ліс; руками → руками, рука | Unassessed until every candidate is known (**Open**: Wiktionary lists many inflected forms as entries). | JS Ukrainian |
| Pronoun paradigms | мене, я, його | The whole paradigm comes back; the eight-form cap applies (**Open**). | JS Ukrainian; quirk catalogue |
| Letters as entries | в → В and у | The letter entry keeps в unassessed even when у is known (**Open**). | JS quirk catalogue |
| Russian letters | кровъю (ъ, Shevchenko 1876) | No entry; this is 19th-century Ukrainian, not a dictionary leak. | JS quirk catalogue |
| Uk versus en definitions | Kaikki defines in English; the installed SUM-11 pack defines in Ukrainian | The panel follows the meaning language; only English Kaikki glosses are in the fixture. | JS quirk catalogue |
| Form-of glosses | "genitive of м'ясо (mʺjáso)" | Now ranked after real glosses and hidden when one exists (**Fixed**). | JS Ukrainian meanings |
| Romanization leaks | *ja* → я, *i* → І | Latin words match romanized forms (**Open**). | JS Ukrainian meanings |
| Latin titles | Intermezzo, Contra spem spero | No entry. | JS quirk catalogue |

## Installed-only packs

These packs were seen only in the disposable clone of an installed pack set. They are not
committed, so no regression test covers them.

- **SUM-11 with VESUM forms (uk):**
  - з'їдливо had forms but no exact entry because of its apostrophe. The search fix covers
    this case.
  - тих → тихнути is a wrong lemma.
  - мов → мов and мова is ambiguous.
  - Some definitions are grammar fragments ("Яр.", "ді́ти, е́й).").
  - The pack has no pronoun forms (мене, його).
- **Russian–Ukrainian aligned dictionary:** 1,037 corpus entries have no senses, and та has
  20 entries.
- **Frequency-only placement pack:** 1,083 corpus entries have no senses.

## Markup and duplicates

- **Markup:** the corpus extractors remove Gutenberg front matter, Aozora ruby and notes, and
  Wikisource navigation, page numbers, and footnotes. Dictionary definitions in the fixture
  are plain text.
- **Duplicate senses:** JMdict gives 頭 ten entries that each define "head". The panel lists
  them all, and One-Click uses the best-ranked one.
