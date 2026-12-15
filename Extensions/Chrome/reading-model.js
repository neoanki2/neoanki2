// Pure helpers for Reading Mode's page script: which blocks to send to NeoAnki2 next, and what a
// word shows before the app has saved a change to it. Language analysis (segmentation, dictionary
// forms, Known Words states, coverage, "mark the rest") runs in the app: POST /v1/reading/analysis;
// the word panel's status comes with its lookup (POST /v1/reading/lookups, `status`).
// A classic script: content scripts cannot import modules, so it publishes one global.
globalThis.NeoAnkiReadingModel = (() => {
  // The panel names a state it shows before the app reports it again (after a judgment).
  // `pending`: no state reported yet (the lookup is on its way).
  const labels = { known: 'Known', learning: 'Learning', unfamiliar: 'Not known', unassessed: 'Unassessed', ignored: 'Ignored',
    pending: 'Checking…' };
  const label = state => labels[state] || labels.unassessed;
  // One analysis request takes at most this many blocks and UTF-16 code units of text
  // (APIReadingLimits in NeoAnkiAPI).
  const requestLimits = { blocks: 10000, characters: 1000000 };

  // Reading Mode's underlines differ only by color: `cards` for a word with cards, reviewed or not;
  // `new` for any other word still to learn, unassessed or marked not known. Known and ignored
  // words are not underlined (null). An app from before `cards` was reported gives learning words
  // cards.
  function underline(unit) {
    if (unit.state === 'known' || unit.state === 'ignored') return null;
    return (unit.cards ?? unit.state === 'learning') ? 'cards' : 'new';
  }

  // The state and cards a word shows as soon as you change it, before NeoAnki2 has saved the change,
  // from what it shows now (`shown`, `{ state, cards }`). `change` is one of:
  // - `{ judgment: 'known' | 'ignored' }`;
  // - `{ judgment: 'unfamiliar', learning, cards }`: Remove from Known; `learning` when the
  //   spelling has reviewed cards, `cards` whether it has cards (undefined when not known yet);
  // - `{ mined: true, spelling }`: a card set saved for the word, `spelling` when it is saved under
  //   this spelling. An underlined word then has cards; one you know, or ignore, stays as it is;
  // - `{ restore: { state, cards } }`: back to an earlier status (Undo).
  // The app's next analysis decides; this only shows what it will most likely say.
  function anticipate(shown, change) {
    if (change.restore) return { state: change.restore.state, cards: change.restore.cards };
    if (change.mined) {
      if (!underline(shown)) return { state: shown.state, cards: shown.cards };
      return { state: change.spelling && shown.state === 'unassessed' ? 'unfamiliar' : shown.state, cards: true };
    }
    if (change.judgment === 'unfamiliar') {
      return { state: change.learning ? 'learning' : 'unfamiliar', cards: Boolean(change.learning) || (change.cards ?? shown.cards) };
    }
    return { state: change.judgment, cards: shown.cards };
  }

  // What a word shows: the state and cards the app `reported` for it, unless a change made on the
  // page (`expected`, from `anticipate`) is newer than that report. `sent` is the epoch the report
  // was asked at; `expected.until` the first epoch whose analysis includes the change (Infinity
  // while it is being saved).
  function shown(reported, expected, sent) {
    const source = expected && sent < expected.until ? expected : reported;
    return { state: source.state, cards: source.cards };
  }

  // Changes shown before NeoAnki2 has saved them, by match key, so every occurrence of the word
  // shows its new underline at once. `add(key, now, change)` records `change` (see `anticipate`)
  // to a word that shows `now` and returns its entry `{ key, state, cards, until, prior, previous }`:
  // it applies to reports asked at an epoch before `until`, Infinity while it is saved; `prior` is
  // what the word showed before, for Undo; `previous` the entry it replaced. `settle(entry, epoch)`:
  // saved, so analyses asked from `epoch` on report it. `revert(entry)`: not saved, so the newest
  // earlier change that didn't fail applies again; true when what the word shows changed.
  function overlay() {
    const entries = new Map();
    return {
      get: key => entries.get(key),
      // What a word the app `reported` at epoch `sent` shows.
      shown: (key, reported, sent) => shown(reported, entries.get(key), sent),
      add(key, now, change) {
        const entry = { key, ...anticipate(now, change), until: Infinity, prior: now, previous: entries.get(key) };
        entries.set(key, entry);
        return entry;
      },
      settle(entry, epoch) {
        if (entry) entry.until = epoch;
      },
      revert(entry) {
        if (!entry) return false;
        entry.failed = true;
        if (entries.get(entry.key) !== entry) return false;
        let previous = entry.previous;
        while (previous?.failed) previous = previous.previous;
        if (previous) entries.set(entry.key, previous); else entries.delete(entry.key);
        return true;
      },
      clear: () => entries.clear(),
    };
  }

  // Whether an analysis reply may draw a block: not when it was asked before a judgment
  // (`sent` < `current` epoch) and the block already shows words, nor over a newer reply
  // (`rendered`, the epoch the block's words come from; -1 before any).
  function drawable({ sent, rendered, current }) {
    return sent >= rendered && (sent === current || rendered < 0);
  }

  // Analysis requests in the order they were sent: `next()` numbers one; `newest(number)` says
  // whether its reply is the newest so far, so an older reply never sets the Known Words version.
  function replyOrder() {
    let sent = 0, newestSeen = 0;
    return {
      next: () => ++sent,
      newest(number) {
        if (number <= newestSeen) return false;
        newestSeen = number;
        return true;
      },
    };
  }

  // `items` from the nearest to the viewport to the farthest, by `distance(item)`: 0 on screen,
  // otherwise pixels above or below it. Ties keep page order.
  function nearestFirst(items, distance) {
    return items.map((item, index) => [distance(item), index, item])
      .sort((left, right) => left[0] - right[0] || left[1] - right[1]).map(([, , item]) => item);
  }

  // The next blocks to analyze, from `items` `{ block, length, distance, top, priority }` in page
  // order (`length`: UTF-16 code units; `distance`: 0 on screen; `priority`: affected by a
  // judgment). Priority blocks go first, then the screen from its top down, in batches of about
  // `screen` code units, so each answer fills in a few paragraphs; then the rest of the page,
  // nearest first, in batches of about `page`. A batch takes at least one block. Returns
  // `{ items, screen }`; `screen` is whether the batch is priority or on-screen work.
  function nextBatch(items, { screen = 1500, page = 30000, blocks = 2000 } = {}) {
    const ordered = items.map((item, index) => [item, index]);
    const urgent = ordered.filter(([item]) => item.priority || item.distance === 0)
      .sort(([left, a], [right, b]) => Number(Boolean(right.priority)) - Number(Boolean(left.priority))
        || (left.distance === 0 && right.distance === 0 ? left.top - right.top : left.distance - right.distance) || a - b)
      .map(([item]) => item);
    const take = (list, budget) => {
      const batch = [];
      let size = 0;
      for (const item of list) {
        if (batch.length && (size + item.length > budget || batch.length >= blocks)) break;
        batch.push(item);
        size += item.length;
      }
      return batch;
    };
    if (urgent.length) return { items: take(urgent, screen), screen: true };
    return { items: take(nearestFirst(items, item => item.distance), page), screen: false };
  }

  // Splits `blocks` `{ id, text }` into requests within the API's limits, in order.
  function requests(blocks, limits = requestLimits) {
    const result = [];
    let current = [], size = 0;
    for (const block of blocks) {
      if (current.length && (current.length >= limits.blocks || size + block.text.length > limits.characters)) {
        result.push(current);
        current = [];
        size = 0;
      }
      current.push(block);
      size += block.text.length;
    }
    if (current.length) result.push(current);
    return result;
  }

  // Video mining's subtitle line: the index of the phrase to show at `time` (seconds) among
  // `phrases` sorted by start, as NeoAnki2 planned them. A phrase shows from its text start to its
  // text end; playback windows overlap the phrase before (human captions get 1.4 s of lead), so
  // a phrase appears at its playback start only once the one before has been said. After its
  // text ends a phrase stays for `linger` seconds; -1 when none is being said.
  function phraseAt(phrases, time, linger = 1.5) {
    let low = 0, high = phrases.length - 1, found = -1;
    while (low <= high) {
      const middle = (low + high) >> 1;
      if (phrases[middle].start <= time) { found = middle; low = middle + 1; } else high = middle - 1;
    }
    if (found >= 0 && time < phrases[found].end) return found;
    const next = phrases[found + 1];
    if (next && next.playbackStart <= time) return found + 1;
    return found >= 0 && time < phrases[found].end + linger ? found : -1;
  }

  // Video mining analyzes the subtitle line ahead of playback (POST /v1/reading/analysis, one block
  // per phrase). The phrases to ask for at `index` among `phrases`: the current one and those
  // starting within `seconds` of it, up to `characters` UTF-16 code units (at least one), each id
  // once, leaving out those `cached` (a predicate or a Set of ids) or on their way. Between phrases
  // (`index` -1) it starts at the next phrase after `time`, when known.
  function upcomingPhrases(phrases, index, { seconds = 30, characters = 600, cached, time } = {}) {
    const list = phrases || [];
    const from = index >= 0 ? index : time === undefined ? -1 : list.findIndex(phrase => phrase.end > time);
    if (from < 0 || from >= list.length) return [];
    const skip = typeof cached === 'function' ? cached : phrase => Boolean(cached?.has?.(phrase.id));
    const until = list[from].start + seconds, seen = new Set(), result = [];
    let size = 0;
    for (let next = from; next < list.length && list[next].start < until; next++) {
      const phrase = list[next];
      if (seen.has(phrase.id)) continue;
      seen.add(phrase.id);
      if (skip(phrase)) continue;
      if (result.length && size + phrase.text.length > characters) break;
      result.push(phrase);
      size += phrase.text.length;
    }
    return result;
  }

  // The lookahead queue once the line moved to phrase `index`: planned again from there, so a seek or
  // a jump drops what was queued for the phrases it left; between phrases without a time, it stands.
  const replan = (queued, phrases, index, options = {}) =>
    index < 0 && options.time === undefined ? queued : upcomingPhrases(phrases, index, options);

  // A phrase's cached analysis: the video, its caption track, the phrase and its text, and the
  // language and pack the app segments it with.
  const lookaheadKey = ({ videoId, track, phrase, language, packId }) =>
    [videoId ?? '', (typeof track === 'object' ? track?.index : track) ?? '', phrase.id, phrase.text, language ?? '', packId ?? ''].join('|');

  const samePacks = (left, right) => !left || !right || (left.length === right.length && left.every((id, index) => id === right[index]));

  // Whether a cached phrase analysis (`entry` `{ units, version, packIds, epoch }`) draws the line as
  // it appears, by the rules replies follow (`drawable`): 'draw'; 'requeue' when asked before a
  // judgment (`epoch`): the new line has no words yet, so it draws and is analyzed again; 'miss'
  // when Known Words (`version`) or the packs changed since, or there is none.
  function cachedUsable({ entry, epoch, version, packIds }) {
    if (!entry || (version != null && entry.version !== version) || !samePacks(entry.packIds, packIds)) return 'miss';
    return entry.epoch === epoch ? 'draw' : 'requeue';
  }

  // The cached phrase analyses, at most `limit`, the least recently used going first. `observe` the
  // newest reply's Known Words version and packs: a change empties the cache (true).
  function lookaheadCache(limit = 300) {
    const entries = new Map();
    let seen = null;
    return {
      get(key) {
        const entry = entries.get(key);
        if (entry) { entries.delete(key); entries.set(key, entry); }
        return entry;
      },
      has: key => entries.has(key),
      set(key, entry) {
        entries.delete(key);
        entries.set(key, entry);
        while (entries.size > limit) entries.delete(entries.keys().next().value);
      },
      observe({ version, packIds }) {
        const next = JSON.stringify([version ?? null, packIds ?? null]);
        const changed = seen !== null && next !== seen;
        seen = next;
        if (changed) entries.clear();
        return changed;
      },
      clear: () => entries.clear(),
      get size() { return entries.size; },
    };
  }

  // Page coverage from the words on the page (`occurrences`, `{ key, state }`): known occurrences
  // of countable units, without ignored ones, and distinct unassessed match keys. The app counts
  // each request alike; the page adds its batches up.
  function coverage(occurrences) {
    let counted = 0, known = 0;
    const fresh = new Set();
    for (const { key, state } of occurrences) {
      if (state === 'ignored') continue;
      counted++;
      if (state === 'known') known++;
      if (state === 'unassessed') fresh.add(key);
    }
    return { percent: counted ? Math.floor(known * 100 / counted) : null, newWords: fresh.size };
  }

  // The badge's text: the language, then the page's coverage once there is any.
  function badgeText(name, { percent, newWords }, offline = false) {
    const parts = [`Reading · ${name}`];
    if (percent !== null) parts.push(`${percent}% known`, `${newWords.toLocaleString()} new`);
    if (offline) parts.push('NeoAnki2 is not running — showing words already read');
    return parts.join(' · ');
  }

  // A plain click opens an underlined word; known and ignored words open only with Option/Alt, so
  // an ordinary click on them still selects text.
  const opensOnClick = (state, altKey = false) => altKey || !['known', 'ignored'].includes(state);

  // Two ranges over the same characters of the same text nodes.
  const sameText = (a, b) => Boolean(a && b && a.startContainer === b.startContainer && a.startOffset === b.startOffset
    && a.endContainer === b.endContainer && a.endOffset === b.endOffset);

  // Hovering a word on the subtitle line pauses the video, as a deliberate dwell: after `dwell` ms on
  // a word a click would open (`opensOnClick`) the video holds without opening the panel; leaving
  // it starts `grace` ms before it plays again. The pointer in the panel keeps the hold, and a click
  // that opens the word gives it to the panel (`open`; `close` once that panel closes); Escape
  // releases it and lets the word go until the pointer leaves it. A paused video owes no hold.
  // `move(word | null, now)`, `tick(now)`, and the others return 'hold', 'release', or null; `due`
  // the ms until the next `tick` can change anything. A word drawn again (an analysis reply or a
  // lookahead redrawing the line) is a new object for the same word: the same key over the same
  // text keeps its dwell, hold, and Escape.
  function hoverHold({ dwell = 350, grace = 300 } = {}) {
    let target = null, since = 0, held = false, left = null, inside = false, kept = false, ignored = null;
    const same = (a, b) => a === b || Boolean(a && b && a.key !== undefined && a.key === b.key && sameText(a.range, b.range));
    const tick = (now, { paused = false } = {}) => {
      if (kept || inside) return null;
      if (!held && target && !paused && now - since >= dwell) { held = true; left = null; return 'hold'; }
      if (held && left !== null && now - left >= grace) { held = false; left = null; return 'release'; }
      return null;
    };
    const forget = () => { ignored = target ?? ignored; target = null; held = kept = inside = false; left = null; };
    return {
      get held() { return held; },
      move(word, now, { altKey = false, paused = false } = {}) {
        if (!same(word, ignored)) ignored = null;
        const next = word && !same(word, ignored) && opensOnClick(word.state, altKey) ? word : null;
        if (same(next, target)) target = next;
        else { target = next; since = now; }
        if (held) left = target ? null : left ?? now;
        return tick(now, { paused });
      },
      tick,
      due(now) {
        if (kept || inside) return undefined;
        if (!held) return target && since + dwell > now ? since + dwell - now : undefined;
        return left === null ? undefined : Math.max(0, left + grace - now);
      },
      enterPanel() { inside = true; left = null; return null; },
      leavePanel(now) { inside = false; if (held && !target) left = now; return null; },
      open() { kept = true; left = null; return null; },
      escape() {
        const owed = held && !kept;
        forget();
        return owed ? 'release' : null;
      },
      close() { if (kept) forget(); },
    };
  }

  // The meaning shown for a word (the app's lookup `options`): the one chosen, else the first
  // unless the meanings are offered only by choice (`automatic: false`).
  function chosenGloss(options, choice) {
    const meanings = options?.meanings || [];
    return choice !== undefined ? meanings[choice] : options?.automatic === false ? undefined : meanings[0];
  }

  // The meaning chosen when a word opens: the first ranked one when there are several the app offers
  // automatically; none when one shows by itself or they are offered only by choice.
  const defaultChoice = options => options?.automatic !== false && (options?.meanings?.length ?? 0) >= 2 ? 0 : undefined;

  // The state a judgment gives the word: removed from Known, a word with reviewed cards is learning.
  const stateAfter = (status, judgment) => judgment === 'unfamiliar' && status?.hasReviewedCards ? 'learning' : judgment;

  // The change a judgment makes to the word's underline (`anticipate`).
  const judgmentChange = (status, judgment) =>
    ({ judgment, learning: stateAfter(status, judgment) === 'learning', cards: status?.hasCards });

  const judgedMessages = {
    known: expression => `${expression} marked as known.`,
    unfamiliar: expression => `${expression} removed from Known.`,
    ignored: expression => `${expression} will be ignored.`,
    reviewHistory: expression => `${expression} now follows your reviews.`,
  };
  const failedMessages = {
    known: expression => `${expression} wasn't marked as known.`,
    unfamiliar: expression => `${expression} wasn't removed from Known.`,
  };
  // The message in the corner once a judgment is saved, or (`failed`) when it isn't.
  const judgmentMessage = (judgment, expression, failed = false) => (failed ? failedMessages : judgedMessages)[judgment](expression);

  // What the word panel shows for `picked` (its lookup `options`, `choice`, the app's `status`,
  // the `state` the page shows, and `pending`): the meaning chooser only for several automatic
  // meanings (or any offered only by choice), the definition, the status line, and the buttons.
  // Mine sentence waits for the lookup; several meanings start on the first (`defaultChoice`). Until
  // the lookup returns the word is checking, not unassessed.
  function panelView({ options, choice, status, state: shownState, pending = false, undo }) {
    const meanings = options?.meanings || [];
    const automatic = options?.automatic !== false;
    const gloss = chosenGloss(options, choice);
    const note = options?.note;
    const state = shownState || status?.state || (options ? 'unassessed' : 'pending');
    const known = state === 'known';
    return {
      chooser: meanings.length >= (automatic ? 2 : 1),
      definition: options ? gloss?.meaning || note || 'No definition found. You can enter one when you mine the sentence.' : null,
      definitionLanguage: gloss?.meaning ? gloss.language || '' : '',
      note: gloss?.meaning && note ? note : '',
      status: status?.state === state ? [status.label, status.detail].filter(Boolean).join(' — ') : label(state),
      cloze: Boolean(status?.clozeMature),
      known, mark: known ? 'Remove from Known' : 'I know this',
      ignore: state !== 'ignored',
      changes: Boolean(undo) || Boolean(status?.explicit),
      mine: !pending && Boolean(options),
    };
  }

  // Mine sentence's examples for a word (`picked`, with the app's sentence context) and its
  // meaning (`gloss`): the dictionary examples it may use, the page's sentence when the app says it
  // can be mined, and, when it can't, the first example in its place (`readingExample`).
  // `sentence` is the composer's first text.
  function mineChoices(picked, gloss) {
    const examples = (gloss?.examples || []).filter(example => example.minable !== false);
    const pageSentence = picked.minable !== false ? picked.sentence : '';
    const readingExample = pageSentence ? null : examples[0] ?? null;
    return { examples, pageSentence, readingExample, sentence: pageSentence || readingExample?.sentence || picked.sentence || '' };
  }

  // The dictionary example picked in the composer's menu (`value`, '' for none). Beside the page's
  // own sentence it is the second example, for the Cloze card.
  const chosenExample = (examples, value) => value ? examples[Number(value)] ?? null : null;
  const secondExample = ({ examples, pageSentence }, value) => pageSentence ? chosenExample(examples, value) : null;

  // Where `target` occurs in `text` as a whole word, matched without case: both ends on word
  // boundaries, as the app counts a selection's occurrence (ReadingContext.swift).
  function wordMatches(text, target, language) {
    const haystack = String(text || '').toLowerCase(), sought = String(target || '').toLowerCase();
    if (!sought) return [];
    const starts = new Set(Array.from(new Intl.Segmenter(language || undefined, { granularity: 'word' }).segment(haystack), part => part.index));
    const found = [];
    for (let at = haystack.indexOf(sought); at >= 0; at = haystack.indexOf(sought, at + sought.length)) {
      if (starts.has(at) && (at + sought.length === haystack.length || starts.has(at + sought.length))) found.push(at);
    }
    return found;
  }

  // The Cloze preview: the Cloze card's sentence (the second example, else the sentence) with the
  // word's form in it blanked: the `occurrence` the card saves in the sentence, the first in an
  // example. A form the word segmenter cuts differently still matches as text.
  function clozePreview({ sentence, second, readingExample, expression, occurrence = 0, language }) {
    const text = second?.sentence || sentence;
    const target = second?.form || readingExample?.form || expression;
    const matches = wordMatches(text, target, language);
    const index = matches[second?.sentence ? 0 : occurrence] ?? matches[0] ?? text.toLowerCase().indexOf(target.toLowerCase());
    return index < 0 ? 'Use an example containing the selected word or phrase.'
      : `Cloze preview: ${text.slice(0, index)}[…]${text.slice(index + target.length)}`;
  }

  // A sentence read the same ignoring case, spaces, and punctuation: a minor edit keeps it the page's.
  const bare = value => String(value || '').toLowerCase().replace(/[\p{P}\s]+/gu, '');
  const sameSentence = (sentence, original) => Boolean(bare(original)) && bare(sentence) === bare(original);

  // The occurrence of the word a `sentence` saves: the app's in the page's own sentence, the same
  // word (by its place among the letters) after a minor edit, else the first.
  function sentenceOccurrence(picked, sentence, language) {
    if (sentence === picked.sentence) return picked.occurrence ?? 0;
    if (!sameSentence(sentence, picked.sentence)) return 0;
    const at = wordMatches(picked.sentence, picked.expression, language)[picked.occurrence ?? 0];
    if (at === undefined) return 0;
    const place = bare(picked.sentence.slice(0, at)).length;
    return Math.max(0, wordMatches(sentence, picked.expression, language).findIndex(index => bare(sentence.slice(0, index)).length === place));
  }

  // The deck a new card set starts in: the one last picked for this language while it still exists.
  const defaultDeck = (decks, lastDeck) => (decks || []).some(value => value.id === lastDeck) ? lastDeck : '';

  // The draft the worker turns into a card set (core.js `vocabularySetBody`). The page is the
  // source only while its own sentence is mined (`sameSentence`: case, spacing, and punctuation
  // edits keep it), then with the subtitle `phrase` it is on, and the transcript sentence the
  // word is in when the app found one (`phrase.sentence`, `lineSentence`); a
  // dictionary example in the sentence's place is saved under its own form, with the word as its
  // dictionary form. `spelling`: the set is saved under the word's own spelling.
  function mineDraft({ picked, term, sentence, meaning, meaningLanguage, deckID, pageSentence, readingExample, second }) {
    const saved = { ...term };
    if (readingExample) {
      saved.lemma ??= picked.expression;
      saved.expression = readingExample.form;
    }
    const fromPage = Boolean(pageSentence && sameSentence(sentence, pageSentence));
    const draft = { term: saved, meaning, meaningLanguage, sentence, occurrence: sentenceOccurrence(picked, sentence),
      deckID, productionSentence: second?.sentence, productionForm: second?.form,
      usePageSource: fromPage, quote: { prefix: picked.prefix || '', exact: pageSentence || '', suffix: picked.suffix || '' },
      ...(picked.phrase && fromPage ? { video: picked.phrase } : {}),
      dictionarySources: [...new Set([readingExample?.source, second?.source].filter(Boolean))] };
    return { draft, spelling: !readingExample };
  }

  // Mark the rest as known. `restOfPage` asks the app for the page's other unassessed words,
  // leaving out the ones opened here (the newest 10,000).
  const restRequest = touched => ({ touched: [...touched].slice(-10000) });
  // The batch's words from the app's answers (`lists`, one `restOfPage` a request), each once, in
  // order, known unless the app says otherwise.
  function restEntries(lists) {
    const chosen = new Map();
    for (const list of lists) for (const entry of list || []) if (!chosen.has(entry.key)) chosen.set(entry.key, entry);
    return [...chosen.values()].map(({ key, expression, lemma, judgment }) =>
      ({ key, term: { expression, ...(lemma ? { lemma } : {}) }, judgment: judgment || 'known' }));
  }
  // Ignore and Keep in the list: an entry switches between known and ignored.
  const toggleRest = entry => { entry.judgment = entry.judgment === 'known' ? 'ignored' : 'known'; return entry; };
  const restToggle = entry => entry.judgment === 'ignored'
    ? { text: '↶', action: 'Keep', ignored: true } : { text: '×', action: 'Ignore', ignored: false };
  function restSummary(entries, { pending = false, submitted = false } = {}) {
    const count = entries.length;
    const ignored = entries.filter(entry => entry.judgment === 'ignored').length;
    return {
      status: ignored ? `Mark as known: ${(count - ignored).toLocaleString()}. Ignore: ${ignored.toLocaleString()}.`
        : `Mark ${count.toLocaleString()} ${count === 1 ? 'word' : 'words'} on this page as known?`,
      action: pending ? 'Saving…' : submitted ? 'Retry save' : ignored ? 'Apply changes' : 'Mark as known',
    };
  }
  // The one batch Mark the rest saves, known and ignored words together, so one Undo restores both.
  const restBatch = entries => entries.map(({ term, judgment }) => ({ term, judgment }));
  function restResult(entries, recorded) {
    const changed = `${recorded.toLocaleString()} ${recorded === 1 ? 'word' : 'words'}`;
    return entries.some(entry => entry.judgment === 'ignored') ? `Updated ${changed}.` : `Marked ${changed} as known.`;
  }

  // Video mining. The YouTube video a page (`location`) shows: a watch page's `v`, or a Short's id.
  const youtubeHost = hostname => ['youtube.com', 'www.youtube.com', 'm.youtube.com'].includes(hostname);
  function videoIdOf({ hostname, pathname, search }) {
    if (!youtubeHost(hostname)) return null;
    if (pathname === '/watch') return new URLSearchParams(search).get('v');
    const shorts = pathname.match(/^\/shorts\/([\w-]+)/);
    return shorts ? shorts[1] : null;
  }

  // The word panel pauses the video while it is open and resumes it when it closes, only when it was
  // playing. `hold(paused)` is true when the caller should pause; `release()` when it should play;
  // `clear()` (moving between phrases) lets playback go on without a hold.
  function playbackHold() {
    let held = false, resume = false;
    return {
      get held() { return held; },
      hold(paused) {
        if (held) return false;
        held = true;
        resume = !paused;
        return true;
      },
      release() {
        if (!held) return false;
        const play = resume;
        held = resume = false;
        return play;
      },
      clear() { held = resume = false; },
    };
  }

  // The app keeps recordings of at most 30 s; the capture keeps under that.
  const maxRecording = 28;

  // The transcript sentence (POST /v1/reading/transcripts `sentences`) a selection on the subtitle
  // line is in: `block` is the selection in the line's text (`{ text, start, end }`, UTF-16), the
  // line shows `phrase`, and the phrase's `textStart` places it in the transcript's `text`. Null
  // when the app sent no sentences (before they existed), the line isn't the phrase, or the
  // selection crosses sentences: the phrase stands in for the sentence, as before.
  // A selection without the spaces around it: a drag or a double-click can take the space beside a
  // word, which lies between two sentences.
  function trimmedSelection(block) {
    let { start, end } = block;
    if (!Number.isInteger(start) || !Number.isInteger(end)) return block;
    while (start < end && /\s/u.test(block.text[start] || '')) start++;
    while (end > start && /\s/u.test(block.text[end - 1] || '')) end--;
    return { ...block, start, end };
  }

  function lineSentence(transcript, phrase, block) {
    const { text, sentences } = transcript || {};
    if (block) block = trimmedSelection(block);
    if (typeof text !== 'string' || !Array.isArray(sentences) || !sentences.length || !phrase || !block) return null;
    const { textStart, textEnd } = phrase;
    if (!Number.isInteger(textStart) || !Number.isInteger(textEnd) || block.text !== phrase.text
      || text.slice(textStart, textEnd) !== phrase.text) return null;
    const start = textStart + block.start, end = textStart + block.end;
    if (!Number.isInteger(start) || !Number.isInteger(end) || start > end || end > textEnd) return null;
    // Sentences are in text order: the last one starting at or before the selection.
    let low = 0, high = sentences.length - 1, found = -1;
    while (low <= high) {
      const middle = (low + high) >> 1;
      if (sentences[middle].textStart <= start) { found = middle; low = middle + 1; } else high = middle - 1;
    }
    const sentence = sentences[found];
    if (!sentence || end > sentence.textEnd || text.slice(sentence.textStart, sentence.textEnd) !== sentence.text) return null;
    const { id, textStart: from, textEnd: to, start: begins, end: ends, playbackStart, playbackEnd, coarse } = sentence;
    return { id, textStart: from, textEnd: to, text: sentence.text, start: begins, end: ends, playbackStart, playbackEnd,
      coarse: Boolean(coarse) };
  }

  // The lookup's block for a selection on the line (`block`) when `phrase` carries its sentence:
  // the sentence alone, with the selection's offsets in it, so the app's sentence, occurrence,
  // and sentence start (POST /v1/reading/lookups `context`) are the sentence's. Null otherwise.
  // Only the sentence is sent: the app segments the block again, and the transcript's cuts at a
  // speaker change or an unpunctuated phrase would not survive a block with its neighbors.
  function sentenceBlock(phrase, block) {
    const sentence = phrase?.sentence;
    if (!sentence || !block) return null;
    const offset = phrase.textStart - sentence.textStart;
    const { start, end } = trimmedSelection(block);
    return { text: sentence.text, start: start + offset, end: end + offset };
  }

  // What a mined phrase records: its sentence when the app found one that fits a recording, else
  // the phrase on screen, which has the word in it.
  const clipFits = (span, limit) => span.playbackEnd - Math.max(0, span.playbackStart) <= limit;
  const clipOf = (phrase, limit = maxRecording) => phrase.sentence && clipFits(phrase.sentence, limit) ? phrase.sentence : phrase;

  // The stretch of the video a mined phrase records (seconds): from the playback start to the
  // playback end of its sentence (`clipOf`), at most `limit` seconds and within the video's
  // `duration`, with the frame taken halfway through its text.
  function captureWindow(phrase, duration, limit = maxRecording) {
    const span = clipOf(phrase, limit);
    const begin = Math.max(0, span.playbackStart);
    const end = Math.min(span.playbackEnd, begin + limit, Number.isFinite(duration) ? duration : Infinity);
    return { begin, end, middle: Math.min(end, Math.max(begin, (span.start + span.end) / 2)) };
  }

  // What the composer says about the clip and moment of a mined phrase, or ''.
  function mediaNote(phrase, limit = maxRecording) {
    if (!phrase?.sentence) return '';
    if (clipOf(phrase, limit) !== phrase.sentence) return 'The sentence is too long to record whole: the clip covers the subtitle line on screen.';
    return phrase.sentence.coarse ? 'The clip covers the whole caption around this sentence.' : '';
  }

  // Why a mined phrase is saved without some of its media, or undefined with both.
  function captureProblem(screenshot, audio) {
    if (screenshot && audio) return undefined;
    return screenshot || audio ? `Saved without ${screenshot ? 'audio' : 'a screenshot'}: this video doesn't allow it.`
      : 'Saved without screenshot and audio: this video doesn\'t allow capture.';
  }

  return { anticipate, badgeText, cachedUsable, captureProblem, captureWindow, chosenExample, chosenGloss, clozePreview, coverage,
    defaultChoice, defaultDeck, drawable, hoverHold, judgmentChange, judgmentMessage, label, lineSentence, lookaheadCache, lookaheadKey,
    maxRecording, mediaNote, mineChoices, mineDraft, nextBatch, opensOnClick, overlay, panelView, phraseAt, playbackHold, replan, replyOrder, requests,
    restBatch, restEntries, restRequest, restResult, restSummary, restToggle, sameSentence, secondExample, sentenceBlock,
    sentenceOccurrence, shown,
    stateAfter, toggleRest, underline, upcomingPhrases, videoIdOf, wordMatches, youtubeHost };
})();
