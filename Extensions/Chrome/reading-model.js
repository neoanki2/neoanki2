// Pure helpers for Reading Mode's page script: which blocks to send to NeoAnki2 next, and how
// the word panel names a status. Language analysis (segmentation, dictionary forms, Known Words
// states, coverage, "mark the rest") runs in the app: POST /v1/reading/analysis.
// A classic script: content scripts cannot import modules, so it publishes one global.
globalThis.NeoAnkiReadingModel = (() => {
  const labels = { known: 'Known', learning: 'Learning', unfamiliar: 'Not known', unassessed: 'Unassessed', ignored: 'Ignored' };
  const explicit = new Set(['known', 'unfamiliar', 'ignored']);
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

  // What the panel says about one spelling, from its `GET /v1/known-words?expression=` rows.
  // `pageState` is the state the app reported for the word on the page or in its lookup, which
  // accounts for its dictionary forms (spoke reads as known speak), so it decides the status; the
  // rows, which describe only the spelling, decide when it is missing and give the details.
  function describe(rows, pageState) {
    const general = rows.find(row => !row.term?.sense);
    const spelling = rows.find(row => row.expressionState)?.expressionState;
    const state = pageState || spelling || 'unassessed';
    let detail = '';
    if (state === 'known') {
      const marked = general?.judgment === 'known' ? general : rows.find(row => row.judgment === 'known');
      detail = !rows.length || (spelling && spelling !== 'known') ? 'Through its dictionary form'
        : marked ? (marked.origin === 'archivedReviews' ? 'Kept from deleted cards' : 'Marked by you')
          : rows.some(row => row.readingMature) ? 'From reviews' : '';
    }
    return {
      state, label: labels[state] || labels.unassessed, detail,
      clozeMature: rows.some(row => row.clozeMature), explicit: explicit.has(general?.judgment),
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

  return { anticipate, describe, drawable, nextBatch, overlay, phraseAt, replyOrder, requests, shown, underline };
})();
