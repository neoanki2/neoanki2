// Pure helpers for Reading Mode's page script: which blocks to send to NeoAnki2 next, and what a
// word shows before the app has saved a change to it. Language analysis (segmentation, dictionary
// forms, Known Words states, coverage, "mark the rest") runs in the app: POST /v1/reading/analysis;
// the word panel's status comes with its lookup (POST /v1/reading/lookups, `status`).
// A classic script: content scripts cannot import modules, so it publishes one global.
globalThis.NeoAnkiReadingModel = (() => {
  // The panel names a state it shows before the app reports it again (after a judgment).
  const labels = { known: 'Known', learning: 'Learning', unfamiliar: 'Not known', unassessed: 'Unassessed', ignored: 'Ignored' };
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

  // The meaning shown for a word (the app's lookup `options`): the one chosen, else the first
  // unless the meanings are offered only by choice (`automatic: false`).
  function chosenGloss(options, choice) {
    const meanings = options?.meanings || [];
    return choice !== undefined ? meanings[choice] : options?.automatic === false ? undefined : meanings[0];
  }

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
  // Mine sentence waits for a meaning when there are several to choose from.
  function panelView({ options, choice, status, state: shownState, pending = false, undo }) {
    const meanings = options?.meanings || [];
    const automatic = options?.automatic !== false;
    const gloss = chosenGloss(options, choice);
    const note = options?.note;
    const state = shownState || status?.state || 'unassessed';
    const known = state === 'known';
    const unresolved = automatic && meanings.length > 1 && choice === undefined;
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
      mine: !pending && Boolean(options) && !unresolved,
      hint: unresolved,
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

  // The Cloze preview: the Cloze card's sentence (the second example, else the sentence) with the
  // word's form in it blanked, matched without case.
  function clozePreview({ sentence, second, readingExample, expression }) {
    const text = second?.sentence || sentence;
    const target = second?.form || readingExample?.form || expression;
    const index = text.toLowerCase().indexOf(target.toLowerCase());
    return index < 0 ? 'Use an example containing the selected word or phrase.'
      : `Cloze preview: ${text.slice(0, index)}[…]${text.slice(index + target.length)}`;
  }

  // The deck a new card set starts in: the one last picked for this language while it still exists.
  const defaultDeck = (decks, lastDeck) => (decks || []).some(value => value.id === lastDeck) ? lastDeck : '';

  // The draft the worker turns into a card set (core.js `vocabularySetBody`). The page is the
  // source only while its own sentence is mined, then with the subtitle `phrase` it is on; a
  // dictionary example in the sentence's place is saved under its own form, with the word as its
  // dictionary form. `spelling`: the set is saved under the word's own spelling.
  function mineDraft({ picked, term, sentence, meaning, meaningLanguage, deckID, pageSentence, readingExample, second }) {
    const saved = { ...term };
    if (readingExample) {
      saved.lemma ??= picked.expression;
      saved.expression = readingExample.form;
    }
    const fromPage = Boolean(pageSentence && sentence === pageSentence);
    const draft = { term: saved, meaning, meaningLanguage, sentence, occurrence: sentence === picked.sentence ? picked.occurrence : 0,
      deckID, productionSentence: second?.sentence, productionForm: second?.form,
      usePageSource: fromPage, quote: { prefix: picked.prefix || '', suffix: picked.suffix || '' },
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

  // The stretch of the video a mined phrase records (seconds): from its playback start to its
  // playback end, at most `limit` seconds and within the video's `duration`, with the frame taken
  // halfway through its text.
  function captureWindow(phrase, duration, limit = 28) {
    const begin = Math.max(0, phrase.playbackStart);
    const end = Math.min(phrase.playbackEnd, begin + limit, Number.isFinite(duration) ? duration : Infinity);
    return { begin, end, middle: Math.min(end, Math.max(begin, (phrase.start + phrase.end) / 2)) };
  }

  // Why a mined phrase is saved without some of its media, or undefined with both.
  function captureProblem(screenshot, audio) {
    if (screenshot && audio) return undefined;
    return screenshot || audio ? `Saved without ${screenshot ? 'audio' : 'a screenshot'}: this video doesn't allow it.`
      : 'Saved without screenshot and audio: this video doesn\'t allow capture.';
  }

  return { anticipate, badgeText, captureProblem, captureWindow, chosenExample, chosenGloss, clozePreview, coverage, defaultDeck,
    drawable, judgmentChange, judgmentMessage, label, mineChoices, mineDraft, nextBatch, opensOnClick, overlay, panelView,
    phraseAt, playbackHold, replyOrder, requests, restBatch, restEntries, restRequest, restResult, restSummary, restToggle,
    secondExample, shown, stateAfter, toggleRest, underline, videoIdOf, youtubeHost };
})();
