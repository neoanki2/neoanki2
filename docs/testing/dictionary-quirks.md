---
title: Dictionary quirks in Reading Mode
description: What real English, Japanese, and Ukrainian dictionary data does to Reading Mode, with counts, examples, and the regression test for each quirk.
audience: developer
parent: Developer Guide
permalink: /testing/dictionary-quirks/
---

# Dictionary quirks in Reading Mode

This catalogue records how real dictionary data behaves when a reader works through a
book in the Chrome companion. It covers the companion's own code paths:

- Reading Mode's known-word underlines and coverage;
- meanings in the word panel;
- the meaning a mined sentence starts with. (Entries below that mention the Card Creator
  predate its retirement from the companion; the app's lookup behaves the same.)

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

- the Chrome companion's former JavaScript reader and unit tests, referred to below as *JS*
  by their original names. They are now Swift tests in `Tests/NeoAnkiReadingTests`
  (`Analysis/ReaderCorpusTests.swift`, `Analysis/ReaderQuirkTests.swift`, and
  `Lookup/LookupBehaviourTests.swift`), since the analysis and lookup moved into the app;
- `Tests/NeoAnkiAPITests/ReaderScenarioTests.swift`, referred to below as *Swift*.

## Counts per language

"Self only" means the pack resolves the word only to its own spelling. Exact entries are
counted after the fixes below. Japanese counts words as Reading Mode underlines them since
the conjugation fix: segmenter pieces joined into dictionary words, particles left out.

| | English (OEWN) | Japanese (JMdict) | Ukrainian (Kaikki) |
|---|---|---|---|
| Distinct words / occurrences | 1,834 / 7,782 | 2,399 / 4,498, from 2,028 / 8,759 segmenter pieces | 2,097 / 4,298 |
| No dictionary form | 434 (2,741 occurrences), from 436 (2,743) | 100 (166), down from 178 (484) | 431 (496), down from 456 (526) |
| Self only | 1,281 | 1,065 | 340, from 324 |
| One other dictionary form | 53, from 47 | 790 | 1,029, from 539 |
| Several dictionary forms (Japanese: ranked, the first decides) | 66, from 70 | 444 (1,188 occurrences) | 297 (875), down from 778 (1,804) |
| Forms cut at the eight-form cap | 0 | 38 | 0, down from 34 |
| No exact entry | 434, from 436 | 100 have neither an entry nor a dictionary form; conjugations show their dictionary form's entry | 431, down from 456 (1,015 before the stress fix) |
| Several exact entries | 685, from 684 | 649 (segmenter pieces, before the fix) | 458, down from 890 |

The English figures are for the fixture pack rebuilt with the current Open English WordNet
adapter (usage counts, letter labels, archaic spellings) and the current resolver (item 11).
The Ukrainian figures are for the fixture pack rebuilt with the current Kaikki builder and the
current resolver; the earlier figures are for the pack and resolver before the Ukrainian fix (item 5).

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
   not 私は. The segmenter also fuses kana across words (にわか|っ|た, 見|く|び|っ|たん|だ,
   あまりの), so each hiragana piece may split at any character and rejoin as the dictionary
   reads it: に | わかった, 見くびった | んだ, あまり | の. The joining prefers words that keep the
   segmenter's word pieces whole (な | もの | に, not 南無 | のに) and treats particles side by
   side as particles (のに | と, not 二兎). A particle's kana yields to a longer word written
   with a kanji (に | つき出した); no particle follows が or を (霧 | が | かかっている); after a
   word, a particle and the copula stay apart (から | だ, not 体). The copula keeps its
   conjugations (である, でした, そう | だろう), and auxiliaries alone (てく, れた) are not
   words, so 珍重して | くれた joins.

   The corpus now reads as 4,498 words. 166 of them (100 distinct) have no dictionary form:
   names (勘太郎), old spellings in Takekurabe (來, 當, 思ひ, といふ), archaic okurigana
   (詫まって, 吠って), and one っ in the sound word どうっと.

   Coverage reflects real vocabulary. A learner who knows the 300 most frequent dictionary
   forms knows 44% of Botchan's first five paragraphs (435 words). Counted over pieces, the
   figure was 60%, because endings such as た, て, and し counted as known words.

   *JS: Japanese segmenter, kana pieces, corpus, reader, and learner tests; unit tests for
   joining. Swift: `JapaneseDeinflectionTests`, `readerScenarioResolvesJapaneseConjugations`
   (with and without frequencies). Integration: Japanese Reading Mode.*

   **Fixed (second audit):** homophones and expressions. JMdict lists expressions,
   interjections, and prenominal uses written like conjugations (来た "here it comes", 困った,
   飛んで "zero"); they no longer stop the verb, which comes first: 来た → 来る, then 来た.
   Japanese forms are ranked best first (`JapaneseDeinflection.ranked`): ordinary words before
   archaic, rare, affix, or auxiliary entries; a word's own spelling before a variant; then a
   score from JMdict's "usually written in kana" marks, Tatoeba examples, attested inflections,
   senses, and, in packs built with them, JMdict priority tags (capped at one first-tier tag).
   A Japanese word is known when its first form is known and no form is marked not known, and
   a judgment saves that first form as the lemma.

   On the installed full JMdict pack (built before priority tags), a learner who knows 為る,
   居る, 有る, 成る, 此の, 其の, 事, 無い, and 来る now sees every corpus occurrence of する,
   した, いる, いた, ある, あった, なる, なって, この, その, こと, ない, and きた as known;
   before, 有る covered 12 of 115 such occurrences. A 130-word learner knows 26.7% of the
   corpus, up from 14.4%. The same answers hold for a pack built with priority tags, and the
   corpus fixture, which has them, gives 208 of 208.

   *Measured on the auditor's sample:* 160 units drawn with the seeded LCG (seed 12345) over
   the corpus occurrences, with forms from the installed full pack. About one unit is wrong in
   modern text (木片 split as 松の木 | 片; 認め kept as the noun before そうして); the rest are
   right or archaic Takekurabe spellings (樣, 校舍, classical -き and -し), which stay open.

   **Fixed (third audit):** measured on a full JMdict pack rebuilt with the current builder
   (`--capability frequency`, JMdict priority tags in the frequency column):
   - Common kana homophones come first: だれ → 誰 (not the dipping sauce), とうとう → 到頭,
     つれて → 連れる, いと → 意図. Packs built without priority tags still work, but rank these
     by JMdict's other notes and often pick the rarer word; rebuild them.
   - A kanji verb or adjective is its own headword before entries whose Tatoeba examples tag it
     as an inflection: 触れる → 触れる, not 振れる. Kanji nouns that are also verb stems keep the
     verb first (持ち → 持つ).
   - Entries that are only archaic or rare no longer stop a conjugation: 出ずに → 出る, then the
     classical 出ず. Affix and auxiliary entries (ません, ずして) still do.
   - A verb in がる that JMdict lists is that verb: こわがる → 怖がる, not 怖い.
   - Reading Mode asks for the text on screen first, in a small first batch, and redraws only
     the blocks whose words joined, those on screen first. On a 150,057-character page (1,389
     paragraphs) with the rebuilt pack, the screen's words joined 1.3 to 1.9 seconds after start
     (9.2 seconds before), with 28 to 30 requests, one full redraw and four block redraws; the
     page settled in 15 to 21 seconds (22 before), and the result matched the corpus model
     exactly. Spans inside one segmenter piece (まって in まっていた) now redraw their blocks
     too; before, some blocks kept stale pieces until the next full redraw.

   On the rebuilt pack, the learner who knows 為る … 来る still knows 208 of 208 target
   occurrences, and the 130-word learner knows 26.7% of the corpus. The auditor's seed-777
   sample (220 units) has 5 wrong units in modern text (2.3%): つづけ → 続く (続ける),
   擲 | きつけて, ついたり → 吐く (付く), はいた → 歯痛 (履く), and きちん → 木賃 (きちんと).
   The seed-12345 sample (160 units) has 2 or 3 (木片, 認め, and 内察 split). These stay open.

   **Fixed (fourth audit):** measured on a full JMdict pack rebuilt with `--bccwj`, whose
   frequency column holds counts from the NINJAL BCCWJ short-unit word frequency list
   (CC BY-NC-ND 3.0; see `Tools/VocabularySources/README.md`):
   - Kana homophones of verbs follow how often written Japanese uses them. All 8 corpus
     occurrences of つく, ついた, ついたり, ついて, つかない, and つかなく → 付く (44,047 uses),
     not 吐く (1,471), which JMdict marks usually kana when read つく; 藁草履をはいた → 履く
     (3,145, over 排他, 350); ねられそう → 寝る (10,679), not 練る (893). A verb the counts
     show far more common than every word written so (over four times, at least 100 uses)
     is no longer dropped for that word (`JapaneseDeinflection.dominates`).
   - The counts are joined by part of speech, so a kana adverb filed under its kana
     (然う as そう) is not credited to unrelated words read so, and a kana verb that BCCWJ
     does not tell apart (its つく is any of several verbs) is not credited to 点く. Entries the
     list does not match take the median count of matched entries with the same JMdict
     priority score, so the kana entry いい stays ahead of 謂.
   - Packs whose frequencies are JMdict priority scores (at most 80) rank as before, with the
     score capped at one first-tier tag: 行った → 行く, いった → 行く, あった → 有る.
   - かい | で → 嗅いで and ぬい | で → 脱いで: で and だ also end the te- and ta-forms of verbs
     in ぐ, ぬ, ぶ, and む. のみ | 込み → 飲み込む: a particle's kana begin a compound verb that the
     dictionary writes with a kanji and that kana (飲み + 込み).
   - The regressions hold: 行った/いった → 行く, あった → 有る, いた → 居る, した → 為る, 208 of 208
     target occurrences, and the 130-word learner knows 27.3% of the corpus (26.7% before).
     In the auditor's seed-4242 sample (220 units), three top forms changed, all for the better
     or neutral: ねられそう → 寝る (was 練る), かいで → 嗅ぐ and のみ込み → 飲み込む (were split),
     and ああ → ああ before 嗚呼. No unit became wrong.
   - A page opened scrolled down segments and asks about the text on screen first: the first
     Forms batch holds only on-screen words, then their longer spans, then the rest of the page,
     and a pass that segmented the screen asks before segmenting further. On the 150,057-character
     page scrolled to 60% (five on-screen paragraphs, 2,247 characters, about 9,900 words and
     spans), with load averages of 26 to 40 on 12 cores, the screen joined in 5.4 to 9.7 seconds,
     against 13.9 to 23.2 seconds for the third audit's code under the same load. At the top of
     the page under the same load it took 4.1 to 7.4 seconds (9.4 before). The time follows
     the number of words and spans on screen; the pack answers about 0.25 ms each.
   - After a failed request, the worker stops its other request loops for that batch.
   - The known-word form cache folder is named for `KnownWordFormCache.resolverVersion`, so a
     resolver change starts a fresh cache and removes the older folders.

   **Fixed (fifth audit):** the counts now follow the spelling and reading that BCCWJ counted,
   measured on a full JMdict pack rebuilt with the README command:
   - Each reading and written variant of a JMdict entry carries its own `frequency` trait,
     the count of the BCCWJ rows for that spelling. A kana lookup ranks an entry by the count
     of the reading it matched, so 涙 no longer takes the count of its reading なみだ when the
     text says なんだ (何だ comes first), and ５０ is not ranked by いそ (磯 first). Packs
     without the traits rank by the entry frequency, as before.
   - BCCWJ files some words under another lemma: its 返る row (24,094 uses) also counts 帰る,
     which has no row. An entry that BCCWJ does not list under any spelling, and that JMdict
     scores higher than the most frequent same-reading, same-family rival that BCCWJ does
     count, takes that rival's count, so the other ranking features decide between them:
     かえる, かえった, かえれ, and かえろう → 帰る.
   - Rows filed as suffixes and prefixes (接尾辞, 接頭辞) count only for JMdict senses that are
     only affixes or counters: 性 as a noun has 3,660 uses, not the suffix -性's 40,000, so
     せい → 所為 (8,380).
   - A kana lookup that matches only the reading of a noun JMdict never writes in kana ranks
     with 1/32 of its count: おや → おや before 親, しない → しない before 市内, めいめい → 銘々,
     ひび → 皹 (chapped skin) before 日々.
   - 動かされて → 動かす: a verb whose passive the word is comes before the short causative
     passive of another verb (動く).
   - The 208 target occurrences resolve, the 130-word learner knows 27.1% of the corpus, and
     the regressions hold: なんだ → 何だ, なあ → なあ, もん → もん, いそ → 磯, よそ → 余所,
     ともしている and ともした → 灯す, 向う → 向こう, the つく family → 付く, はいた → 履く,
     ねられそう → 寝る, 行った/いった → 行く, あった → 有る, いた → 居る, した → 為る. With a
     pack whose frequencies are JMdict priority scores, every top form matches the fourth
     audit's. In the auditor's samples, seed 777 changed one unit (のみ込み → 飲み込む, better)
     and seed 4242 three (つかなく → 付く and あぶなく → 危ない, better; the fragment てい,
     neutral). No unit is worse than at the third audit (31877769).
   - Reading Mode sends every on-screen word and span as one Forms request instead of six
     serial batches of 2,000. On the 150,057-character page scrolled to 60% (9,878 keys), with
     load averages of 33 to 45 on 12 cores, the screen joined in 3.7 to 7.0 seconds against
     10.1 to 12.2 for the fourth audit's code; at the top of the page (8,002 keys), 3.2 to 5.8
     seconds against 7.7. Under that load it is not within a second or two, so the user guide
     keeps "several seconds on a busy computer".

   Every top form that changed across the corpus since the third audit (43 words, 54
   occurrences), with the word in context:

   | Word | Before | Now | Context | Verdict |
   |---|---|---|---|---|
   | つく, ついた (2), ついたり (2), ついて, つかない, つかなく | 吐く | 付く | 柄のついたブラシ, 結末がつかない | Better |
   | まわり (2) | 回り | 周り | 門のまわりを見まわした | Better |
   | あり (2) | 蟻 | 在り | 勉強ものあり | Better |
   | ああ (2) | 嗚呼 | ああ | ああ困ったなあ | Better |
   | かた (2) | 型 | 方 | ませかた, 「すれば」のかたをつける | Better |
   | ひび (2) | 罅 | 皹 | ひびがきれる, 耳にひびを切らす | Better (chapped skin) |
   | はいた | 歯痛 | 履く | 藁草履をはいた | Better |
   | ねられそう | 練る | 寝る | 一晩楽にねられそうな所 | Better |
   | はいろう | 拝廊 | 入る | 「はいろうじゃないか | Better |
   | よろこんで | 喜んで | 喜ぶ | ひどくよろこんで言いました | Better (dictionary form) |
   | つづいて | 続いて | 続く | 災がつづいて起った | Better (dictionary form) |
   | まがり | 間借り | 曲がり | 角をまがりて | Better |
   | ふだん | 不断 | 普段 | ふだんなら | Better |
   | さす | 注す | 差す | 楼の上からさす火の光 | Better |
   | がた | 型 | がた | 六尺がた低い | Better ("about") |
   | なんぞ | 何ぞ | なんぞ | 横っ腹なんぞに | Better (particle) |
   | あぶなく | 危なく | 危ない | あぶなく耳にひびを切らす | Better (dictionary form) |
   | さら | 皿 | 更 | さらでも (然らでも) | Better (closer) |
   | 倒 | 逆しま | 逆さま | 向うへ倒してやった | Neutral (both wrong: a split of 倒す) |
   | なり (2) | なり | 也 | 入れたなり; 素振なり | Mixed: worse for the particle ("as soon as"), better for the classical copula |
   | はて | 果て | はて | 身のはて | Worse (see below) |
   | 集って | 集る | 集う | たくさん集って来た | Neutral (both wrong: 集まる) |
   | 化した | 化す | 化する | 胡魔化した | Neutral (a split of 誤魔化す) |
   | こった | 凝った | 凝る | おんなじこった (ことだ) | Neutral (both wrong) |
   | たち | 立ち | 質 | 人たち | Neutral (both wrong: the suffix 達) |
   | はれて (2) | 晴れて | 晴れる | あらはれて, 言はれて | Neutral (fragments of 現る, 言ふ) |
   | さん (2) | 酸 | 三 | やさん, おとつさん | Neutral (both wrong: the suffix さん) |
   | りき (2) | 利器 | 力 | 聞かざりき, なかりき | Neutral (classical endings) |
   | えて | 得手 | 得る | 覺えて | Neutral (a fragment of 覚える) |
   | えた | 穢多 | 得る | はえた | Neutral (a fragment of 生える) |
   | かく | 掻く | 書く | 入谷ぢかく | Neutral (近く in old kana) |
   | つぎ | 継ぎ | 次 | かつぎ給ふ | Neutral (a fragment of 担ぐ) |
   | じき | 直 | 時期 | なしかねまじき | Neutral (classical まじき) |
   | さかい | 界 | さかい | 見さかい | Neutral (a fragment of 見境) |
   | いぶ | 威武 | 慰撫 | いぶせく | Neutral (classical いぶせし) |
   | てい | 鼎 | 艇 | にていが栗 | Neutral (fragment) |
   | すま | 隅 | 須万 | すませど | Neutral (a fragment of 済ます) |
   | たんだ | 短打 | 単打 | くれたんだ | Neutral (fragment) |

   The worse changes: in 身のはて, はて is 果て, but BCCWJ counts the kana はて as the
   interjection ("well now"), and the rule that puts おや before 親 puts the interjection
   first. Text that writes 果て in kana is rare; おや, しない, and めいめい are common. The
   particle なり after a verb is counted with the copula 也 in BCCWJ, so one of the two なり
   occurrences got worse and the other better.

   **Fixed (sixth audit):** measured on a full JMdict pack rebuilt with the README command:
   - The screen joins progressively. Reading Mode asks about the on-screen words and spans in
     batches of about 1,000 keys, from the top of the screen down, sent together; each answer
     is shown as it arrives, so paragraphs join one after another. Segmenting the rest of the
     page runs in passes of about 40 ms. On the 150,057-character page, in three runs at each
     position interleaved with a3b5de7d (the fifth audit's single request) at load averages of
     63 to 90 on 12 cores, the screen joined in 1.7 to 2.6 seconds, with its first update after
     99 to 152 ms, 10 update steps, at most 0.47 seconds between updates, and no main-thread
     task over 79 ms. The single request took 1.6 to 3.6 seconds, with 2 update steps, up to
     3.1 seconds without one, and tasks of 355 to 556 ms. Three of the 12 runs, of both
     versions, ended with the browser page closed under memory pressure.
   - The short causative passive ranks instead of being dropped: 動かされて → 動かす, then 動く
     (2.4 times as common); 飲まされた → 飲む, 言わされた → 言う, 笑わされた → 笑う, 聞かされた → 聞く,
     知らされた → 知る, 驚かされた → 驚く, 待たされた → 待つ, each followed by the verb in す. The
     base verb comes first when it is used over eight times as often.
   - Kana nouns: とき → 時 in all 4 corpus occurrences (it was 解く at 31877769 too). 解く lists
     とき only as its bare stem, which never replaces a word's own entries. きのう → 昨日: a noun
     that takes する (機能) is a Sino-Japanese compound and counts a 32nd again in kana.
     たいして → 大して: a commoner verb's conjugation (対して) replaces only nouns read so, or
     JMdict's own entries for a conjugation of that verb (続いて, 危なく). みつ → 三つ: numerals
     are left out of the noun rule, and a verb's count, which covers all its forms, counts a
     quarter against nouns (満つ, mostly 満たない). おや, しない, めいめい, and ひび hold.
   - Builder: a katakana reading (キる of 切る) is the same BCCWJ row as its hiragana one and
     counts once (切る 23,697, not 47,394), and the merged-lemma rule borrows only from an entry
     that conjugates alike (替える takes 変える's 15,971, not 返る's 24,114).
   - Against a3b5de7d, 14 corpus occurrences changed their first form: とき → 時 (4, better),
     まだよし → よし, not 止す (better), and the fragments いと, ほうが, いふ, がし, and おんなじこった
     (neutral: wrong before and after). The regressions hold, 208 of 208 target occurrences
     resolve, and the 130-word learner knows 27.1% of the corpus. In the seed-777, seed-4242,
     and seed-2026 samples no unit is worse than at 31877769.
   - Open: the noun rules are estimates, not counts of kana spellings, which BCCWJ's lemma
     list lacks. Sino-Japanese nouns that do not take する (市内, 騎士) count like native ones,
     and a classical verb whose count is mostly another form can still outrank a noun.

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
5. **Fixed:** Ukrainian words did not reach their dictionary form. Before the fix, the corpus
   had 863 words (1,968 occurrences) with one dictionary form, 778 (1,804) with several, and 34
   cut at the eight-form cap. Four causes, four fixes:
   - Wiktionary pronoun tables listed the whole paradigm under every pronoun: мене → мене, Мен,
     ви, вона, вони, воно, він, його, and the cap cut я. The Kaikki builder now keeps only the
     rows of the headword's own person, number, and gender (`normalize_kaikki.py`).
   - Wiktionary stores many inflected forms as entries of their own whose senses only name the
     lemma: лісі, руками, м'яса ("genitive of м'ясо"). The builder merges them into the lemma's
     entry as forms, and alternative spellings as variants: Wiktionary has вже as an
     alternative form of уже, so both resolve to уже. Derivational links stay entries:
     diminutives, participles, comparatives, female equivalents, aspect pairs. So do the forms of
     a pronoun or determiner that is only archaic: ся, сих, and сю name сей ("this", archaic and
     poetic), but ся
     is above all the reflexive particle that older texts write apart (13 of its 14 corpus
     uses). These words keep their own entry beside сей and stay ambiguous (ся → ся, сей), so
     knowing сей no longer makes ся known. For a learner who knows сей, that removes 13 false
     knowns and loses 8 right ones (сих 3, сього 3, сю 1, and the one ся that is сей). In the
     full Ukrainian dump only сей has such forms: its 14 keys are the only ones that change.
     Forms of other archaic words have no other reading and still merge (вустами → вуста,
     агнця → агнець, прахом → прах).
   - The resolver now keeps only the pack's entries in the requested language (a Russian entry
     with a Ukrainian translation is not a Ukrainian form), and only forms in the word's
     alphabet. A capitalized form (Мен, the state of Maine) gives way to a lowercase one, except
     in German and Luxembourgish; headword matches come before the eight-form cap.
   - Older spellings resolve through their modern spelling when nothing resolves as written
     (item 8).

   Now: 1,369 words (2,927 occurrences) have one dictionary form, 297 (875) several, 431 (496)
   none, and none is cut at the cap. лісі → ліс, руками → рука, м'яса → м'ясо, мене and мені → я;
   лиса stays ambiguous (лис, лисий). A learner who knows the 300 most frequent dictionary forms
   knows 63.2% of the corpus occurrences, up from 48.9%; one who knows 1,000 knows 84.2%, up from
   66.8% (the same learner, measured with the earlier and the current forms). A VESUM
   (morfologik-ukrainian-search) form table would fill only 5 of the 431 words left without a
   form: their lemmas are missing from Kaikki altogether (вовчиця, русалка, грізно), so the fixture
   does not use it. The known-word form cache starts afresh (`resolverVersion` 5).
   *JS: Ukrainian forms, meanings, and quirk catalogue tests. Swift:
   `dictionaryFormsKeepTheWordsLanguageAlphabetAndCase`,
   `olderUkrainianSpellingsFallBackToModernOnes`, `readerScenarioLooksUpWordsAsWritten`. Python:
   `test_normalize_kaikki.py`.*

   **Open:** a capitalized form gives way to a lowercase one even when the lowercase word
   matches only through its inflected forms. In a rebuilt full Kaikki pack this hides 114
   proper-noun headwords: київ → кий (Київ), яків → як, рим → рима, адам → ад, куба → куб. Before
   the fix these words were ambiguous. Reading Mode asks with match keys, which are lowercase, so
   the resolver cannot tell a name in mid-sentence from a word at the start of one. Keeping a
   capitalized headword when the lowercase forms match only as inflections changes 4 corpus words
   (6 occurrences), all for the worse: того → Того (the country) and той, лісова, мале, старе;
   it gains none. So the rule stays. *Measured with the auditor's simulation over the rebuilt
   fixture.*
6. **Open:** Function words resolve to rare homographs:
   - *it* → IT (the acronym only), and *i* → I, the element iodine. **Fixed** for meanings in
     English (item 11): the panel shows a function-word note, and neither the panel nor One-Click
     offers IT or iodine automatically. The dictionary forms stay: *it* still resolves to IT;
   - ない includes 地震;
   - в → в and у: в has an entry of its own (the preposition), so knowing у is not enough. The
     letter В no longer comes back (item 5).

   A reader who opens these words sees odd meanings. Because the forms disagree, the words
   rarely become known through their dictionary forms. *JS: quirk catalogue test.*
7. **Fixed:** Kaikki also lists many inflected forms as entries of their own: лісі,
   руками, and м'яса (lemma м'ясо). They kept these words unassessed even when the reader knew
   the lemma, because the snapshot requires every candidate form to be known. Rebuilt packs merge
   them into the lemma (item 5); packs built earlier still behave as before. *JS: Ukrainian forms
   test.*
8. **Open:** Archaic spellings have no entry:
   - Japanese: historical kana (といふ).

   **Fixed** for English (item 11): rebuilt Open English WordNet packs list 8,663 archaic,
   obsolete, and dated Wiktionary spellings as variants of their modern word. In the corpus,
   *develope* → develop and *skurry* → scurry; *to-morrow* and *to-night* reach tomorrow and
   tonight. An earlier version of this catalogue listed *shew* and *to-day* here. Both were
   wrong: OEWN has *shew* (a verb, with the form *shewn*), which the fixture leaves out only
   because no corpus text uses it, and *to-day* does not occur in the corpus.

   This is expected for modern dictionaries. **Fixed** for Ukrainian: a word that resolves to
   nothing as written, and an exact lookup that finds nothing, try its modern spelling
   (`VocabularyMatchKey.modernSpellings`). The rules: ї for і after a consonant (1903: осїннї →
   осінній, піснї → пісня); ъ and ь before я, ю, є, ї for the apostrophe (1876: кровъю → кров,
   сімьї → сім'я); ґ for г, with льо for ло (1920s: соціольоґії → соціологія, ґенетичної); and the
   Galician spellings: no apostrophe after a labial or р (памятках → пам'ятка, імя → ім'я), -ннє
   (питаннє → питання), -єть (спираєть → спиратися), and и for і in the suffixes of loanwords
   (-ика, -ичн-, -икац-, -ифік-, -иці-, -изац-) of eight letters or more, except after д, т, з, с,
   ц, ч, ш, ж, р, where modern spelling keeps и (публикацією → публікація, економики → економіка,
   етноґрафичних → етнографічний). 26 corpus words now resolve this way. Elsewhere и stays: modern
   words a pack lacks would otherwise read as other words (провалив is not провал, переломив is
   not перелом, квиточкам is not квіточка, мині is not міна). Against VESUM forms missing from a
   full rebuilt Kaikki pack, the rule first fired 1,264 times and was right 118 times; restricted,
   it fires 12 times, mostly on spelling variants (алергика, спецтехника). The apostrophe rules
   fire 73 times there, mostly on variants a pack lists without the apostrophe (бурян → бур'ян,
   соломяний), and leave мільярд, ательє, and бюро alone. Three of the 85 are wrong: шуликами →
   шуліка, and пірю → пір'я and звірю → звір'я, where звірю is a form of звірити. **Open:** a
   final -рю after a vowel is as often an older spelling of -р'ю (подвірю → подвір'ю) as a
   first-person verb, and the spelling alone does not tell them apart. `NeoAnkiCore/Tests/Fixtures/ukrainian-modern-spellings.json`
   holds the shared test vectors for the resolver and the fixture builder. Spellings these rules do not cover stay without a form:
   сьміятись, житя, голосїннї. *JS: English, Ukrainian, and Japanese tests; Swift:
   `olderUkrainianSpellingsFallBackToModernOnes`, `modernSpellingsAgreeWithTheSharedVectors`,
   `modernWordsThePackLacksDoNotFallBackToOtherWords`; Python:
   `Scripts/tests/test_reading_fixture_modern_spellings.py`.*
9. **Fixed:** Intl.Segmenter splits hyphenated words (door-nail, to-morrow, Rabbit-Hole), so
   their parts were judged separately. Reading Mode now asks the pack about each run of two to
   four parts joined by single hyphens (not "--" or dashes), in English also spaced, closed, and
   with the base of the last part: door-nail, door nail, doornail. When one of those spellings
   has a dictionary form, the run is one word with that form; otherwise its parts stay apart.
   Of the corpus's 45 English compounds (53 occurrences), 28 (35) join: door-nail → doornail,
   to-morrow → tomorrow, rabbit-hole → rabbit hole, pine-apples → pineapple, book-shelves →
   bookshelf. The 17 left are mostly poetic coinages (whisk-tailed, rat-faced, cat-faced) and
   phrases (three-and-twenty, cherry-tart). The panel and One-Click look up the same spellings.
   Other languages try the hyphenated spelling only. *JS: English compound test, quirk catalogue.*
10. **Fixed:** Wiktionary romanizations carried no language, so Latin words on a Ukrainian
    page matched: *ja* found я, and *i* found І. Rebuilt packs tag romanizations `und-Latn`. The
    resolver, the word panel, and the Card Creator also leave out entries in another alphabet than
    the word, so packs built earlier no longer offer я for *ja* either; the general search still
    does. *JS: Ukrainian forms and meanings tests.*

11. **Fixed:** English homographs, capitals, and function words. Measured on the fixture
    pack rebuilt with the current adapter, over the corpus's 5,039 occurrences that have an exact
    entry:
    - Open English WordNet lists a word's entries noun, then adjective, adverb, verb, and the
      first one was the meaning shown: come → semen, see → a bishop's seat, have → a wealthy
      person, do → a party. The adapter now gives each lowercase entry its count in the OANC
      written word list for its part of speech, with Princeton WordNet 3.1 SemCor counts to break
      ties (traits `neoanki.usageCount` and `neoanki.senseTagCount`, not `frequency`), and entries
      rank by them (`rankedEntries`). The first entry changed for 1,488 occurrences; for 1,177 of
      them the new first entry is the word's own entry with the highest OANC count: have, so,
      very, see, do, come → the verb or adverb. That count includes 45 occurrences of no → the
      adverb, which is not the commonest use: OEWN has no determiner entry (item 12). Packs
      without the counts rank by the number of senses.
    - Inflections: a form of a lemma used at least five times more than the word's own entries
      ranks with the exact spelling, so the lemma comes first: am and are → be (147,913 uses; the
      nouns am and are have no count), said → say, fell → fall (not the animal skin), felt →
      feel, found → find, saw → see, spoke → speak, thought → think, and tried, made, heard, men.
      wound (wind 133, wound 54), ground (881), and lay (342; lie 554) keep their own entries.
      Measured on the full OEWN 2025 pack over the corpus: the panel's first meaning changed for
      60 words (204 occurrences) and One-Click's for 59 (202). The second audit found these
      worse: born → bear ("have"), flatter → flat, crying → the noun cry, best in "like you the
      best" → good, grown in grown-up → grow, and DRINK ME in capitals, whose ME lost the
      function-word note; a note on likes was fixed (below). One-Click asks for 20 exact entries, not 5: exact search sorts
      alphabetically before it truncates, which cut be from am's entries.
    - Case: a capitalized word at the start of a sentence ranks lowercase entries first (Do → the
      verb, not DO; He → he, not helium; In → in, not indium). All caps and capitals inside a
      sentence keep their own spelling first. An opening quote after punctuation starts quoted
      speech ('No,' said Lizzie, 'No, no'); a quoted word inside a sentence (in “May”) does not.
      A lowercase word whose only entries are capitalized has no entry of its own: windows →
      window, and it gets no automatic meaning. A sentence-initial word whose entries are all
      spelled as written keeps them when no base form has an entry: Mr, Mrs, Christmas,
      English, January (9 corpus occurrences had no meaning after the first fix); Windows still
      reads as window. A capitalized word's base keeps its capitals: Americans → American,
      Sundays → Sunday, Englishmen → Englishman, Christmases → Christmas.
      Case errors in One-Click's meaning: 261 occurrences before (182 lowercase words shown a
      capitalized entry, 79 sentence-initial words shown a capitalized entry although a
      lowercase one exists), 0 after.
    - Letter senses ("the 1st letter of the Roman alphabet") are labelled `letter` by the
      adapter, rank after other entries, and are hidden when another meaning exists.
    - 143 function words (`Tools/VocabularySources/data/english/function-words.json`, from the
      OANC list): those whose closed-class uses carry at least half of their count while OEWN's
      parts of speech carry less than a fifth. The panel shows a note ("Function word
      (pronoun)."); below 5% coverage (128 words: a, i, it, he, at, in, on, by, but, will, can,
      may) neither the panel nor One-Click offers a meaning automatically: 1,059 occurrences. 219
      occurrences (like, up, there, as) get their meaning with a note that it covers only some
      uses, and 2,061 with no entry (the, and, of) get the note instead of "No definition found".
      Subordinating conjunctions, which the OANC tags as prepositions, are named conjunctions (if,
      because, although; while, since, as: "preposition or conjunction"). A pack that lists the
      word as a function word itself (a Wiktionary pronoun entry) keeps its meaning.
    - Function words follow case: lowercase, capitalized at the start of a sentence, or one
      letter (I, A). In capitals they are acronyms (IT: information technology; US); capitalized
      inside a sentence they are names when the dictionary has an entry spelled so (May: the
      month) and function words otherwise (My, Oh). For cannot and contractions the check also
      applies to the base form that supplied the meanings: cannot is looked up as can, the modal
      verb, so the noun "can" ("airtight sealed metal container") is not offered. Regular
      inflections are other words: cans, wills, outs, and ins keep their meanings, and likes,
      nears, and ups get no note. The note for a word whose meaning is withheld says the
      dictionary's entries for the spelling cover little of its use: for it they are other
      words (IT), for any, all, and alas rare uses of the same word.
    - The English rules read died → die (not "dy", dysprosium), women → woman, and cannot → can.
      After re-, co-, or pre- the closed spelling is tried only before a vowel: co-operate,
      co-ordinate, pre-eminent, and re-establish join as cooperate, coordinate, preeminent, and
      reestablish, while re-cover and re-sign, with no entry hyphenated or spaced, stay two
      words rather than becoming recover and resign.
    - The resolver change of item 5 also gives lowercase display forms and lemmas: be, book, and
      father no longer resolve to Be, Book, and Father.

    Words without a dictionary form: 434 (2,741 occurrences), from 436 (2,743); develope and
    skurry gained one. Most of the rest are function words (2,057 occurrences, now with the
    note), regular inflections the English rules reach, and names.
    *JS: English homograph, rules, and compound tests; unit tests for ranking and the
    function-word map. Python: `test_normalize_learning_dictionaries.py`.*

12. **Open:** OEWN has no entry for some common uses, and the OANC count of the part of speech
    it does list puts that entry first: no → the adverb ("referring to the degree"; the
    determiner is missing), one → the number (the adjective has no OANC count), use and lock →
    the verb where the corpus uses the noun, blind → the noun "people who have severe visual
    impairments" (31 uses; the adjective 24), born → bear ("have"), flatter → flat. Usage is
    counted per part of speech, not per context; no cheap general signal for these was found.
    *Measured on the full OEWN pack; no test, since the behavior is not wanted.*

13. **Open:** improvements the third English audit left for later, each measured on the full
    OEWN pack:
    - OANC counts come from general text, so literary uses lose: face, buds, and one rank the
      part of speech that is commonest overall, not the one the story uses.
    - re-act joins as react: before a vowel the closed spelling is tried after re-, co-, and pre-.
    - hes ranks helium (He) first: the base he has only the element and the Hebrew letter.
    - Possessive pronouns yours, hers, ours, and theirs get no entry and no function-word note
      (mine shows the excavation).
    - Romans, Catholics, and Christians reach their capitalized lemma, whose first OEWN sense
      is often not the everyday one.
    - can't, won't, and couldn't get no meaning: OEWN has no entry for the contraction, and the
      English rules do not read it as can, will, or could.
    *Not covered by tests; listed so they are not mistaken for fixed.*

## English

| Quirk | Example from the corpus | Behavior | Test |
|---|---|---|---|
| Homographs | *bank* (noun, verb), *said* (adjective, form of say) | Several entries; *said* has dictionary forms said and say. Knowing say is enough unless say is marked not known. | JS inflections; quirk catalogue |
| Rare part of speech first | *come* (noun "semen", verb), *see*, *have*, *do* | Entries rank by OANC usage counts: the verb first (**Fixed**). | JS homographs; unit ranking |
| Sentence-initial capitals | *He*, *Do*, *In*, *No* at the start of a sentence | Read as the lowercase word, not helium, DO, indium, nobelium (**Fixed**). | JS homographs; unit ranking |
| Letters as entries | *a*, *he* (the Hebrew letter), *i* | Letter senses rank last and are hidden when another meaning exists (**Fixed**). | JS homographs; unit ranking |
| Self-only forms | *days*, *taking* | OEWN has its own entries for them, so the pack gives no base. The English rules reach day and take. | JS quirk catalogue |
| Missing regular inflections | *animals*, *looked*, *pictures* | No entry and no forms. Known through the English rules; meanings come from the base (**Fixed**). | JS inflections; meanings |
| Irregular forms | was → be, went → go, men → man, better → better/good/well | Resolved by OEWN forms. An exact lookup of *was* returns the be entry. | JS inflections; Swift lookups |
| *its* | *its* | Was treated as a plural of *it* (IT). Now a word of its own (**Fixed**: `englishLexical`). | JS inflections |
| Common inflections | *am*, *are* → be; *said*, *fell*, *felt*, *found*, *saw*, *spoke*, *thought* | The lemma comes first when it is used at least five times more than the word's own entries (**Fixed**); *wound*, *ground*, and *lay* keep theirs. | JS homographs; unit ranking |
| Capitals and acronyms | *it* → IT; *windows* → Windows; *Mr* | The exact lowercase spelling ranks first (**Fixed**). A lowercase word with only capitalized entries has no entry of its own: windows shows window's meaning, it gets no automatic meaning and is saved without a lemma (**Fixed**). *it* still resolves to IT. *us* has no entry: OEWN has no lemma US. | JS meanings; homographs; quirk catalogue |
| Proper nouns | *Netherfield*, *Alice* | No entry. Readers ignore them; ignoring removes them from coverage. | JS page marking |
| Hyphenated and compound words | *door-nail*, *to-morrow*, *whisk-tailed* | Joined into one word when the pack knows a spelling of it: doornail, tomorrow (**Fixed**); whisk-tailed stays two words. | JS compounds; quirk catalogue |
| Contractions and possessives | *don't*, *Scrooge’s*, *o'clock* | Stay one token. o'clock has an entry; the others resolve through the English rules for straight and curly apostrophes. | JS inflections; quirk catalogue |
| Curly and straight quotes | 71 straight and 36 curly apostrophes | Both fold in the English rules. | JS quirk catalogue |
| Numerals | 1859, XVII | Arabic numerals are not words. Roman numerals count as words and have no entry (**Open**). | JS meanings; quirk catalogue |
| Archaic and British spelling | *colour*, *favourable*, *shew* (in OEWN); *develope*, *skurry* (archaic) | British spellings are OEWN entries. Archaic Wiktionary spellings are variants of their modern word in rebuilt packs: develope → develop (**Fixed**). | JS rules; meanings; quirk catalogue |
| Irregular rules | *died*, *women*, *cannot* | die, woman, can (**Fixed**: died no longer becomes "dy"). | JS rules |
| Function words | *the*, *and*, *of*, *to*, *she*; *a*, *it*, *will*, *cannot* | The panel shows a function-word note; below 5% OEWN coverage there is no automatic meaning, also through a base form (cannot → can) (**Fixed**). Capitals keep their meaning: IT, US, and May inside a sentence (**Fixed**). They stay unassessed until marked, typically with Mark the rest. | JS meanings; homographs |
| Long definitions | *father* (430 characters in the audit) | One-Click joins the first sense's definitions; the panel shows each one. | Audit only |

## Japanese

| Quirk | Example | Behavior | Test |
|---|---|---|---|
| Segmenter splits versus JMdict | 下人 → 下 \| 人 (22 times); 科学者 → 科学 \| 者 | Joined into the JMdict word (**Fixed**). Spans that end with a particle or join words across one stay apart: これ \| は, 何 \| か, 立派 \| な, 事 \| が \| ある. で \| ある joins as the copula である. | JS segmenter; unit tests |
| Conjugations | 云った, 抜かした, 飛び降りて, 思わなかった | One word with its dictionary form: knowing 飛び降りる covers 飛び降りて, and judgments save the lemma (**Fixed**). | JS reader; Swift conjugations |
| Kana conjugations of homophones | なって → 成る, 鳴る, 綯う, 生る; いた → 居る, 射る, 鋳る | Ranked best first; the first form decides and is saved as the lemma (**Fixed**). | JS reader and learner; Swift conjugations |
| Kana homophones of common words | だれ → 誰, not 垂れ ("sauce"); とうとう → 到頭, not 滔々 | Ranked by BCCWJ corpus counts in packs built with `--bccwj`, by capped JMdict priority tags in packs built with them (**Fixed**); packs without frequencies rank by JMdict's other notes and should be rebuilt. | JS reader; Swift conjugations |
| Archaic entries written like conjugations | 出ず (classical 出る), 混ず | The modern verb comes first: 出ずに → 出る (**Fixed**). | JS reader; Swift conjugations and labels |
| Expressions written like conjugations | 来た ("here it comes"), 困った, 飛んで ("zero") | The verb comes first, the expression after it (**Fixed**). | JS reader; Swift conjugations |
| Fused kana pieces | にわか\|っ\|た, 見\|く\|び\|っ\|たん\|だ, あまりの, ん\|だが | Split at any character and rejoined as the dictionary reads them (**Fixed**). | JS kana pieces |
| Okurigana pieces | 飛び降りて → 飛 \| び \| 降り \| て; 威張って → 威 \| 張 \| って | Joined into the conjugated word (**Fixed**). Archaic okurigana (詫まって, 吠って) has no verb to join. | JS segmenter |
| Particles | の, が, を | Not counted as vocabulary, and never part of a joined word (**Fixed**). Before, they resolved to unrelated kanji homographs (の → 乃, 幅, 箆, 野). | JS segmenter; unit tests |
| Ambiguous kana | ある → 有る, then 或る | Known when 有る is known and 或る is not marked not known; 有る is saved as the lemma (**Fixed**). | JS reader; Swift conjugations |
| Endings matching readings | ました → 真下 | An exact lookup of the ending alone finds an unrelated reading; on a page it joins its verb (食べました). | JS quirk catalogue |
| Kana versus kanji | あたま and 頭; ぴかぴか → ピカピカ | あたま has its own kana entry; hiragana ぴかぴか finds the katakana headword. 頭 has ten entries. | JS meanings; quirk catalogue |
| Long vowels and small kana | ラーメン, ちょっと | Kept whole by the segmenter. | JS quirk catalogue |
| Old kana | といふ in Takekurabe; ゐ and ゑ (none in the corpus) | No entry; ゐる segments whole. | JS meanings; quirk catalogue |
| Ruby leftovers | 《》, ｜, ［＃…］ in Aozora sources | Removed by the corpus extractor; none remain. | JS quirk catalogue |
| 々 and ヶ | 時々, 少々, 所々 (13 times); ヶ月 | 々 stays with its kanji; 々 alone has the entry "kanji repetition mark". | JS segmenter; quirk catalogue |
| Full-width digits | none in the corpus; １２３ | Not counted as words. | JS quirk catalogue |
| Unknown fragments | Before: っ (84 times), れ (63), 云 (23), 思 (21), ありま (16). Now: 166 occurrences, mostly names and old spellings in Takekurabe (勘太郎, 思ひ, 夫れ) | Counted but never assessable through the dictionary (**Open** for old spellings). | JS corpus |

## Ukrainian

| Quirk | Example | Behavior | Test |
|---|---|---|---|
| Stress marks | кни́жка in text; лісу, which Wiktionary stores as the stressed form лі́су of ліс | Match keys drop U+0301. Exact lookups now find stressed forms (**Fixed**). | Swift exact search; JS Ukrainian |
| Apostrophes ' ’ ʼ | м'яса, м’яса, мʼяса (the corpus uses only the straight form, 14 times) | One match key for all three; lookups agree (**Fixed** for exact search). | JS Ukrainian; Swift lookups |
| ґ and г | ґрунт, соціольоґії | Different letters; a 1920s ґ spelling with no entry is read with г (**Fixed**: соціольоґії → соціологія). | JS Ukrainian; quirk catalogue |
| і, ї, й | осїннї (1903 kulishivka for осінні); сімьї (1876) | Read in the modern spelling when the old one has no entry (**Fixed**: осїннї → осінній, сімьї → сім'я). | JS Ukrainian (осїннї) |
| Case forms with one lemma | лісу → ліс, псами → пес, гордим → гордий, думи → дума, умру → умерти | Known when the lemma is known. | JS Ukrainian; Swift marking |
| Case forms with several lemmas | лиса → лис, лисий | Unassessed until every candidate is known. лісі → ліс and руками → рука now have one (**Fixed**: form-of entries merge into their lemma). | JS Ukrainian |
| Pronoun paradigms | мене, мені → я; його → його, йога, воно, він | Each pronoun keeps its own paradigm (**Fixed**). | JS Ukrainian; quirk catalogue |
| Letters as entries | в → в and у | The capital letter В no longer comes back; в's own entry keeps it unassessed when only у is known (**Open**). | JS quirk catalogue |
| Russian letters | кровъю (ъ, Shevchenko 1876) | Read with the apostrophe: кровъю → кров (**Fixed**); this is 19th-century Ukrainian, not a dictionary leak. | JS quirk catalogue |
| Uk versus en definitions | Kaikki defines in English; the installed SUM-11 pack defines in Ukrainian | The panel follows the meaning language; only English Kaikki glosses are in the fixture. | JS quirk catalogue |
| Form-of glosses | "genitive of м'ясо (mʺjáso)" | Now ranked after real glosses and hidden when one exists (**Fixed**). | JS Ukrainian meanings |
| Romanization leaks | *ja* → я, *i* → І | Latin words no longer match Cyrillic forms or entries (**Fixed**). | JS Ukrainian forms and meanings |
| Names beside words | мене → Мен (Maine) | A capitalized form gives way to a lowercase one as dictionary form, except in German and Luxembourgish (**Fixed**). The word panel still lists Maine after я. | JS Ukrainian; Swift ranking |
| Names behind inflected forms | київ → кий, яків → як, рим → рима | The lowercase word matched through its inflections wins over the name (**Open**; 114 headwords in a full pack, item 5). | Audit only |
| Archaic forms that are other words | ся → ся, сей | Forms of a pronoun or determiner that is only archaic keep their own entry: ся is mostly the detached reflexive particle (**Fixed**). | JS Ukrainian; Python |
| Russian entries in a Ukrainian pack | та → 22 Russian nouns, що → что (Russian–Ukrainian aligned pack) | Only entries in the page language count (**Fixed**). | Swift ranking |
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
  20 entries. Its Russian entries no longer count as Ukrainian dictionary forms.
- **Frequency-only placement pack:** 1,083 corpus entries have no senses.

## Markup and duplicates

- **Markup:** the corpus extractors remove Gutenberg front matter, Aozora ruby and notes, and
  Wikisource navigation, page numbers, and footnotes. Dictionary definitions in the fixture
  are plain text.
- **Duplicate senses:** JMdict gives 頭 ten entries that each define "head". The panel lists
  them all, and One-Click uses the best-ranked one.
