(() => {
  if (globalThis.neoankiReadingInstalled) return;
  globalThis.neoankiReadingInstalled = true;

  // Reading Mode on the page: collects text blocks, sends them to NeoAnki2 for analysis
  // (POST /v1/reading/analysis, through the worker), and underlines the units it returns by
  // their UTF-16 offsets. Segmentation, dictionary forms, and Known Words states are the app's.
  // The worker injects its helpers first: the model (reading-model.js), page text
  // (reading-text.js), panel elements (reading-panel.js), video mining (video-page.js), Mark the
  // rest (reading-rest.js), and the composer (reading-composer.js).
  const model = globalThis.NeoAnkiReadingModel;
  const text = globalThis.NeoAnkiReadingText;
  const { button, node, css } = globalThis.NeoAnkiReadingPanel;
  // On a video page, Reading Mode reads the subtitle line video-page.js draws (video mining).
  const video = globalThis.NeoAnkiVideo;
  // Underline highlights (`model.underline`), named `neoanki-new` and `neoanki-cards` and styled in
  // reading.css. Known and ignored words appear as ordinary text.
  const underlines = ['new', 'cards'];
  // The screen is analyzed in small batches, several at once, so each answer shows as it arrives
  // and the screen fills in from the top; the rest of the page in larger batches, nearest first,
  // once nothing on screen is waiting. Japanese costs the app about 0.3 ms a character, so a page
  // batch stays near 2 s: a screen scrolled into view never waits behind a long request.
  const SCREEN_CHARACTERS = 600, PAGE_CHARACTERS = 6000, SCREEN_REQUESTS = 4, PAGE_REQUESTS = 2;
  // The height a word panel usually reaches once its meanings and details arrive (two meanings, a
  // definition, and the word's status), kept free for it when it opens above the word.
  const WORD_PANEL_HEIGHT = 300;
  // How long a judgment's message keeps its Undo.
  const UNDO_MILLISECONDS = 8000;
  // Video mining analyzes the subtitle phrases about to be said in a lane of its own, one request at
  // a time and never in the screen's slots, so each phrase can draw on the frame it appears
  // (`model.upcomingPhrases`, `model.cachedUsable`). The cache keeps a few hundred phrases.
  const LOOKAHEAD = { seconds: 30, characters: 600 }, LOOKAHEAD_ENTRIES = 300;
  // Resting the pointer on a word of the subtitle line pauses the video (`model.hoverHold`).
  const HOVER = { dwell: 350, grace: 300 };
  const send = async (action, data) => {
    const reply = await chrome.runtime.sendMessage({ type: `neoankiReading${action}`, ...data });
    if (reply?.error) throw Object.assign(new Error(reply.error), { status: reply.status });
    return reply?.value;
  };

  let mode, host, panel, live, toast, toastUndo, summary, restButton, observer, timer, retryTimer, scrollTimer, statusTimer, selection;
  // The corner's message lasts until the next one (an operation still under way, such as saving cards).
  let statusLasting = false;
  let root;
  // `offline`: the last analysis could not reach NeoAnki2. Analysis then pauses until
  // `retryAt`, doubling up to 5 minutes; underlines already shown stay.
  let offline = false, retryAt = 0, backoff = 0, screenRequests = 0, pageRequests = 0;
  // `session` changes on every stop, so replies for an earlier session are dropped. `epoch`
  // changes after every judgment: blocks analyzed before it are analyzed again. `version` is the
  // Known Words version of the latest answer; a new one means Known Words changed in the app.
  // Older replies never draw over newer states or set `version` (`model.drawable`, `order`).
  let session = 0, epoch = 0, version = null, order = model.replyOrder(), shown = false, restyled = false, nextId = 0;
  let highlights = {}, positions = new WeakMap(), groups = new WeakMap(), ids = new WeakMap();
  // Block element → `{ id, group, words, epoch }`: its collected text and the units the app
  // returned for it. `dirty` blocks changed and must be collected again; `queue` blocks wait for
  // analysis (value: whether a judgment affected them). `restyled` means an attribute changed,
  // which can hide blocks that are still connected.
  const blockData = new Map(), dirty = new Set(), queue = new Map();
  // Expressions opened on this page; "Mark the rest as known" leaves them out.
  const touched = new Set();
  // Changes shown before NeoAnki2 has saved them, by match key (`change`, `model.overlay`): every
  // occurrence of the word shows its new underline at once; the first analysis asked after the
  // save reports the app's own state.
  const expected = model.overlay();
  // What each word showed while it followed your reviews, by match key, as the panel last saw it
  // with no judgment of yours: Use review history goes back to it at once.
  const baselines = new Map();
  // Video mining's lookahead: phrase analyses by `model.lookaheadKey`, the phrases queued for the
  // next request and those on their way (`aheadWaiting`, keys), the phrase on the line, and the
  // newest reply's packs. Lookahead failures back off on their own (`aheadRetryAt`).
  let ahead = model.lookaheadCache(LOOKAHEAD_ENTRIES), aheadQueue = [], aheadBusy = false, aheadTimer, aheadRetryAt = 0,
    aheadBackoff = 0, aheadOffline = false, packIds = null, linePhrase = null;
  const aheadWaiting = new Set();
  // The hover over the subtitle line (`hoverRoot`) and the hold it took (`hoverToken`); `panelHold` is
  // the hold the open word panel owns. Tokens come from video-page.js `hold()`.
  let hover = model.hoverHold(HOVER), hoverToken = null, panelHold = null, hoverTimer, hoverFrame = 0, pointer = null, hoverRoot = null;

  const mainRoot = () => video?.root() || document.querySelector('main, [role="main"]') || document.querySelector('article') || document.body;
  // Single-page apps can replace <main>; the next pass then collects the new root.
  const rootMoved = () => Boolean(root) && (!root.isConnected || mainRoot() !== root);
  // A panel's reply still belongs to this page's Reading Mode.
  const current = picked => Boolean(mode) && picked?.session === session;
  function* occurrences() { for (const { words } of blockData.values()) yield* words; }

  function idOf(block) {
    if (!ids.has(block)) ids.set(block, `b${++nextId}`);
    return ids.get(block);
  }

  function clearWords(data) {
    for (const word of data.words) highlights[word.underline]?.delete(word.range);
    data.words = [];
  }

  function forget(block) {
    const data = blockData.get(block);
    if (data) clearWords(data);
    blockData.delete(block);
    queue.delete(block);
  }

  // Underlines the countable units the app returned for a block, each by its UTF-16 offsets.
  // `sent`: the epoch the analysis was asked at.
  function render(data, units, sent) {
    clearWords(data);
    const { group } = data;
    for (const part of group.parts) positions.set(part.node, []);
    let first = 0;
    for (const unit of units) {
      const { start, end } = unit;
      if (!unit.countable || !(Number.isInteger(start) && Number.isInteger(end) && start >= 0 && start < end && end <= group.text.length)) continue;
      const word = { key: unit.key, lemma: unit.judgmentLemma, reported: { state: unit.state, cards: unit.cards }, sent,
        underline: null, range: text.makeRange(group, start, end) };
      show(word);
      data.words.push(word);
      while (first < group.parts.length && group.parts[first].start + group.parts[first].node.length <= start) first++;
      for (let next = first; next < group.parts.length && group.parts[next].start < end; next++) {
        const part = group.parts[next];
        positions.get(part.node).push({ word, lower: Math.max(0, start - part.start), upper: Math.min(part.node.length, end - part.start) });
      }
    }
    // A pointer resting on the line before its words arrived finds its word now.
    hoverSoon();
  }

  // Shows `word` as the app reported it, or as a change on the page made it (`expected`).
  function show(word) {
    const { state, cards } = expected.shown(word.key, word.reported, word.sent);
    const next = model.underline({ state, cards });
    if (next !== word.underline) {
      highlights[word.underline]?.delete(word.range);
      highlights[next]?.add(word.range);
    }
    Object.assign(word, { state, cards, underline: next });
  }

  function restyle(key) {
    for (const word of occurrences()) if (word.key === key) show(word);
    updateBadge();
  }

  function firstOccurrence(key) {
    for (const word of occurrences()) if (word.key === key) return word;
    return undefined;
  }

  // What the word with `key` shows now, from its first occurrence on the page.
  function showing(key) {
    const word = key && firstOccurrence(key);
    return word && { state: word.state, cards: word.cards };
  }

  // Shows a change to the word with `key` everywhere on the page at once (`model.anticipate`), before
  // NeoAnki2 has saved it. Returns the change, to `settle` once saved or `revert` if not.
  function change(key, value) {
    const now = showing(key);
    if (!now) return undefined;
    const entry = expected.add(key, now, value);
    restyle(key);
    return entry;
  }

  // The change is saved: analyses asked from now on report it (call after `judged`).
  function settle(entry) {
    expected.settle(entry, epoch);
  }

  // The change wasn't saved: the word shows what it showed before at once.
  function revert(entry) {
    if (expected.revert(entry)) restyle(entry.key);
  }

  // Before a judgment: when the app's status shows no judgment of yours and the word shows what the
  // app reported (no change of yours on top), it shows what your reviews give it, which Use review
  // history goes back to.
  function noteBaseline(picked) {
    const word = picked.match && firstOccurrence(picked.match);
    const entry = word && expected.get(word.key);
    if (!word || !picked.status || picked.status.explicit || (entry && word.sent < entry.until)) return;
    baselines.set(word.key, { state: word.state, cards: word.cards });
  }

  function schedule(delay = 0) {
    if (!timer) timer = setTimeout(work, delay);
  }

  // Collects changed blocks and queues those whose text changed for analysis.
  function work() {
    clearTimeout(timer);
    timer = undefined;
    if (!mode) return;
    const nextRoot = mainRoot();
    if (!nextRoot) return;
    if (nextRoot !== root || !root.isConnected) {
      for (const block of [...blockData.keys()]) forget(block);
      root = nextRoot;
      dirty.clear();
      dirty.add(root);
    }
    const seen = new Set();
    for (const scope of dirty) {
      if (!scope.isConnected || text.within(scope.parentElement, dirty, root)) continue;
      const collected = text.collect(scope, root, mode.language);
      if (!collected.has(scope)) forget(scope);
      for (const [block, group] of collected) {
        seen.add(block);
        if (text.unchanged(blockData.get(block)?.group, group)) continue;
        forget(block);
        for (const part of group.parts) groups.set(part.node, group);
        const data = { id: idOf(block), group, words: [], epoch: -1,
          phrase: block === video?.root() && linePhrase?.text === group.text ? linePhrase : undefined };
        blockData.set(block, data);
        if (!drawCached(block, data)) queue.set(block, false);
      }
    }
    // A block hidden by an attribute change is still connected but no longer collected.
    if (restyled) {
      for (const block of [...blockData.keys()]) if (!seen.has(block) && text.within(block, dirty, root)) forget(block);
      restyled = false;
    }
    dirty.clear();
    for (const block of [...blockData.keys()]) if (!block.isConnected) forget(block);
    listenHover();
    markPending();
    updateBadge();
    pump();
  }

  // Sends the next batches while fewer than the allowed requests are on their way: the screen
  // and blocks a judgment affected first; the rest of the page only when the screen is done.
  function pump() {
    if (!mode || Date.now() < retryAt || !queue.size) return;
    while (screenRequests < SCREEN_REQUESTS) {
      const items = [];
      for (const [block, priority] of queue) {
        if (!block.isConnected || !blockData.has(block)) { queue.delete(block); continue; }
        const rect = block.getBoundingClientRect();
        items.push({ block, priority, top: rect.top, distance: text.viewportDistance(rect), length: blockData.get(block).group.text.length });
      }
      const batch = model.nextBatch(items, { screen: SCREEN_CHARACTERS, page: PAGE_CHARACTERS });
      if (!batch.items.length || (!batch.screen && (screenRequests || pageRequests >= PAGE_REQUESTS))) return;
      for (const item of batch.items) queue.delete(item.block);
      void analyze(batch.items.map(item => item.block), batch.screen);
    }
  }

  // Blocks analyzed before a change to Known Words are analyzed again: `affected` ones first
  // (the app's cache makes this cheap), then the screen, then the rest of the page.
  function outdate(affected = () => false, except = new Set()) {
    for (const [block, data] of blockData) {
      if (except.has(block)) continue;
      queue.set(block, Boolean(queue.get(block)) || affected(data));
    }
    pump();
  }

  // After a judgment: analyze every block again, those that show `key` first, and the phrases ahead.
  function judged(key) {
    epoch++;
    ahead.clear();
    outdate(data => Boolean(key) && data.words.some(word => word.key === key));
    planAhead();
  }

  // The newest reply's Known Words version and packs (`order`). A new version (a review, or another
  // device) has every block but `except` analyzed again; a new version or packs empty the lookahead
  // cache. True when the reply's analyses are current at the epoch that follows.
  function noteReply(result, number, sentEpoch, except) {
    if (!order.newest(number)) return false;
    ahead.observe(result);
    packIds = result.packIds ?? null;
    let advanced = false;
    if (version !== null && result.version !== version && sentEpoch === epoch) {
      epoch++;
      outdate(() => false, except);
      advanced = true;
    }
    version = result.version;
    return advanced;
  }

  async function analyze(list, screen) {
    const requested = session, sentEpoch = epoch, number = order.next();
    const sent = list.map(block => ({ block, data: blockData.get(block) }));
    if (screen) screenRequests++; else pageRequests++;
    try {
      const result = await send('Analyze', { blocks: sent.map(({ data }) => ({ id: data.id, text: data.group.text })) });
      if (requested !== session) return;
      offline = false;
      backoff = 0;
      // NeoAnki2 answers again: a lookahead that couldn't reach it tries again.
      if (aheadOffline) aheadRetryAt = aheadBackoff = 0;
      const units = new Map((result?.blocks || []).map(value => [value.id, value.units || []]));
      const drawn = [];
      for (const { block, data } of sent) {
        // A block collected again meanwhile waits for its own answer.
        // A reply asked before a judgment draws only a block with no words yet; the block is
        // queued again either way.
        if (blockData.get(block) !== data || !model.drawable({ sent: sentEpoch, rendered: data.epoch, current: epoch })) continue;
        render(data, units.get(data.id) || [], sentEpoch);
        data.epoch = sentEpoch;
        drawn.push(data);
      }
      // Known Words changed in the app (a review, or another device): the rest of the page too.
      const current = noteReply(result, number, sentEpoch, new Set(list));
      // The subtitle line's own analysis draws its phrase at once when it shows again.
      for (const data of drawn) if (data.phrase) remember(data.phrase, units.get(data.id) || [], result, current ? epoch : sentEpoch);
      markPending();
      planAhead();
    } catch (error) {
      if (requested !== session) return;
      for (const { block, data } of sent) if (blockData.get(block) === data && !queue.has(block)) queue.set(block, false);
      if (error.status) errorText(error);
      else offline = true;
      backoff = Math.min(backoff * 2 || 30000, 300000);
      retryAt = Date.now() + backoff;
      clearTimeout(retryTimer);
      retryTimer = setTimeout(pump, backoff);
    } finally {
      if (requested === session) {
        if (screen) screenRequests--; else pageRequests--;
        updateBadge();
        pump();
      }
    }
  }

  // Video mining's lookahead (`LOOKAHEAD`). The cache key of a phrase of the loaded `listing`
  // (video-page.js `transcript()`), and whether its cached analysis draws the line.
  const aheadKey = (phrase, listing = video?.transcript?.()) =>
    listing ? model.lookaheadKey({ videoId: listing.videoId, track: listing.track, phrase, language: mode.language, packId: mode.packId }) : null;
  const aheadVerdict = key => model.cachedUsable({ entry: key ? ahead.get(key) : undefined, epoch, version, packIds });

  function remember(phrase, units, result, sentEpoch) {
    const key = aheadKey(phrase);
    if (key) ahead.set(key, { units, version: result.version, packIds: result.packIds ?? null, epoch: sentEpoch });
  }

  // The subtitle line drawn from its phrase's cached analysis, as it appears. True when the line
  // needs no analysis of its own; one asked before a judgment draws and is analyzed again.
  function drawCached(block, data) {
    if (!linePhrase || block !== video?.root() || linePhrase.text !== data.group.text) return false;
    const key = aheadKey(linePhrase), verdict = aheadVerdict(key);
    if (verdict === 'miss') return false;
    const entry = ahead.get(key);
    render(data, entry.units, entry.epoch);
    data.epoch = entry.epoch;
    return verdict === 'draw';
  }

  // A lookahead reply for the phrase on the line, which still waits for its own: drawn now.
  function drawLine() {
    const line = video?.root(), data = line && blockData.get(line);
    if (data && data.epoch < 0 && drawCached(line, data)) queue.delete(line);
    markPending();
  }

  // The subtitle line shows `data-neoanki-pending` until an analysis has drawn it; a line of known
  // words alone is drawn without underlines.
  function markPending() {
    const line = video?.root();
    if (!line) return;
    const data = blockData.get(line);
    line.toggleAttribute('data-neoanki-pending', Boolean(line.textContent) && !(data?.epoch >= 0 && data.group.text === line.textContent));
  }

  // The video element of the player the line is in, for its time and whether it plays.
  function playerVideo() {
    const player = video?.root()?.closest('#movie_player');
    return player?.querySelector('video.html5-main-video') || player?.querySelector('video') || null;
  }

  // Plans the lookahead from the phrase on the line (`model.replan`): a seek or a jump plans from the
  // destination and drops what was queued. The line's own phrase is the screen's to analyze.
  function planAhead() {
    const listing = mode && video?.transcript?.();
    if (!listing) { aheadQueue = []; return; }
    aheadQueue = model.replan(aheadQueue, listing.phrases, listing.index, { ...LOOKAHEAD, time: playerVideo()?.currentTime,
      cached: phrase => phrase.id === linePhrase?.id || aheadWaiting.has(aheadKey(phrase, listing))
        || aheadVerdict(aheadKey(phrase, listing)) === 'draw' });
    pumpAhead();
  }

  // Sends the queued phrases, one block each, while no lookahead request is on its way and neither
  // lane is backing off.
  function pumpAhead() {
    clearTimeout(aheadTimer);
    aheadTimer = undefined;
    if (!mode || aheadBusy || !aheadQueue.length) return;
    const wait = Math.max(retryAt, aheadRetryAt) - Date.now();
    if (wait > 0) { aheadTimer = setTimeout(pumpAhead, wait); return; }
    const listing = video?.transcript?.();
    const phrases = aheadQueue;
    aheadQueue = [];
    if (listing) void analyzeAhead(phrases, listing);
  }

  async function analyzeAhead(phrases, listing) {
    const requested = session, sentEpoch = epoch, number = order.next();
    const keys = phrases.map(phrase => aheadKey(phrase, listing));
    aheadBusy = true;
    for (const key of keys) aheadWaiting.add(key);
    try {
      const result = await send('Analyze', { blocks: phrases.map(phrase => ({ id: String(phrase.id), text: phrase.text })) });
      if (requested !== session) return;
      aheadRetryAt = aheadBackoff = 0;
      aheadOffline = false;
      const current = noteReply(result, number, sentEpoch, new Set());
      const units = new Map((result?.blocks || []).map(value => [value.id, value.units || []]));
      phrases.forEach((phrase, index) => ahead.set(keys[index], { units: units.get(String(phrase.id)) || [], version: result.version,
        packIds: result.packIds ?? null, epoch: current ? epoch : sentEpoch }));
      drawLine();
    } catch (error) {
      // The subtitle line still reads and the screen's analysis goes on; the lookahead waits.
      if (requested !== session) return;
      aheadOffline = !error.status;
      aheadBackoff = Math.min(aheadBackoff * 2 || 30000, 300000);
      aheadRetryAt = Date.now() + aheadBackoff;
    } finally {
      if (requested === session) {
        aheadBusy = false;
        for (const key of keys) aheadWaiting.delete(key);
        planAhead();
      }
    }
  }

  // video-page.js shows `phrase` on the subtitle `line` (null: none). A phrase analyzed ahead draws
  // now, on the frame it appears, rather than after a mutation's 120 ms; the lookahead moves on.
  function lineShown(line, phrase) {
    if (!mode) return;
    linePhrase = phrase ?? null;
    if (phrase && aheadVerdict(aheadKey(phrase)) !== 'miss') { dirty.add(line); work(); } else markPending();
    planAhead();
  }

  // Another video, player element, or ad, or Stop (video-page.js): the panel, the hover, and the
  // lookahead belonged to the one before.
  function sessionChanged() {
    // A panel saving its sentence stays open, so a failed save can still be retried; the session
    // already let its hold go.
    if (selection?.pending && selection.composing) panelHold = null;
    else close();
    resetHover();
    aheadQueue = [];
    linePhrase = null;
  }

  // Collect only the blocks a mutation touched (`text.touch`). Removed blocks are dropped in the
  // next pass; blocks whose text didn't change keep their words.
  function changed(records) {
    if (!root) return;
    if (rootMoved()) { schedule(120); return; }
    const result = text.touch(records, root, host, dirty);
    restyled ||= result.restyled;
    if (dirty.size > 500) { dirty.clear(); dirty.add(root); }
    if (dirty.size || result.removedBlock) schedule(120);
  }

  // Page coverage from the units the app returned (`model.coverage`).
  function updateBadge() {
    if (!summary) return;
    const result = model.coverage(occurrences());
    summary.textContent = model.badgeText(mode.name, result, offline);
    restButton.disabled = offline || !result.newWords || Boolean(selection?.pending);
  }

  function captureFrom(range, unit) {
    const group = groups.get(range.startContainer);
    const expression = range.toString().trim();
    if (!expression || expression.length > 250) return null;
    const start = group && text.groupOffset(group, range.startContainer, range.startOffset);
    const end = group && text.groupOffset(group, range.endContainer, range.endOffset);
    return { expression, block: text.blockContext(group, start, end), unit, rect: range.getBoundingClientRect() };
  }

  // The word drawn at a point on the page, if any.
  function wordAt(x, y) {
    const caret = document.caretRangeFromPoint(x, y);
    const hit = caret && positions.get(caret.startContainer)?.find(value =>
      caret.startOffset >= value.lower && caret.startOffset <= value.upper
      && Array.from(value.word.range.getClientRects()).some(rect => x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom));
    return hit?.word ?? null;
  }

  // Hover on the subtitle line (`HOVER`): followed once a frame, the hold taken and released as
  // `model.hoverHold` says. A hold the panel took over is the panel's to release.
  function listenHover() {
    const line = video?.root() ?? null;
    if (line === hoverRoot) return;
    hoverRoot?.removeEventListener('pointermove', hovered);
    hoverRoot?.removeEventListener('pointerleave', unhovered);
    hoverRoot = line;
    line?.addEventListener('pointermove', hovered, { passive: true });
    line?.addEventListener('pointerleave', unhovered);
  }

  function hovered(event) {
    pointer = { x: event.clientX, y: event.clientY, altKey: event.altKey };
    hoverSoon();
  }

  function hoverSoon() {
    if (!pointer || hoverFrame) return;
    hoverFrame = requestAnimationFrame(() => {
      hoverFrame = 0;
      if (pointer) hoverDo(hover.move(wordAt(pointer.x, pointer.y), performance.now(), { altKey: pointer.altKey, paused: paused() }));
    });
  }

  function unhovered() {
    pointer = null;
    hoverDo(hover.move(null, performance.now()));
  }

  const paused = () => playerVideo()?.paused ?? false;

  function hoverDo(action) {
    if (!mode) return;
    // The panel's hold stays the panel's: a hover over the line while it is open owns nothing.
    if (action === 'hold') { const token = video?.hold(); hoverToken = token === panelHold ? null : token; }
    if (action === 'release') {
      if (hoverToken !== null) video?.release(hoverToken);
      hoverToken = null;
    }
    clearTimeout(hoverTimer);
    const wait = hover.due(performance.now());
    hoverTimer = wait === undefined ? undefined : setTimeout(() => hoverDo(hover.tick(performance.now(), { paused: paused() })), wait);
  }

  function resetHover() {
    clearTimeout(hoverTimer);
    cancelAnimationFrame(hoverFrame);
    hoverTimer = undefined;
    hoverFrame = 0;
    if (hoverToken !== null) video?.release(hoverToken);
    hoverToken = null;
    hover = model.hoverHold(HOVER);
  }

  // Click an underlined word to open it. Known and ignored words open with Option/Alt-click,
  // so an ordinary click on them still selects text.
  function findSelection(event) {
    if (!event.isTrusted || !mode || host?.contains(event.target) || event.composedPath().includes(host)
      || event.target.closest?.(text.excluded)) return;
    const picked = document.getSelection();
    if (picked && !picked.isCollapsed && picked.rangeCount > 0) {
      const capture = captureFrom(picked.getRangeAt(0));
      if (capture) void open(capture);
      return;
    }
    if (event.type !== 'pointerup' || event.button !== 0) return;
    const word = wordAt(event.clientX, event.clientY);
    if (word && model.opensOnClick(word.state, event.altKey)) {
      const capture = captureFrom(word.range, word);
      if (capture) void open(capture);
    // A click elsewhere while the cards are being saved keeps the panel, and the video paused.
    } else if (!(selection?.pending && selection.composing)) close();
  }

  const closeButton = parent => globalThis.NeoAnkiReadingPanel.closeButton(parent, () => close(true));

  function errorText(error) {
    clearTimeout(statusTimer);
    statusLasting = false;
    if (!live) return;
    live.textContent = error.message;
    toastUndo.hidden = true;
  }

  // A message in the corner, gone after a few seconds. `undo` adds an Undo button (or `label`)
  // beside it, kept a little longer and for as long as the pointer or focus is on it. A `lasting`
  // message stays until the next one: an operation still under way, or one to retry.
  function announce(message, undo, { label = 'Undo', lasting = false } = {}) {
    clearTimeout(statusTimer);
    statusLasting = lasting;
    if (!live) return;
    live.textContent = message;
    toastUndo.textContent = label;
    toastUndo.hidden = !undo;
    toastUndo.onclick = undo ? () => { toastUndo.hidden = true; undo(); } : null;
    if (lasting) return;
    const clear = () => {
      if (!toast) return;
      if (!toastUndo.hidden && toast.matches(':hover, :focus-within')) { statusTimer = setTimeout(clear, 1000); return; }
      live.textContent = '';
      toastUndo.hidden = true;
      // A card set still waiting for Retry comes back once the corner is free.
      composer.quiet();
    };
    statusTimer = setTimeout(clear, undo ? UNDO_MILLISECONDS : 4000);
  }

  // Coming back to the tab: the screen is analyzed again, which also shows whether Known Words
  // changed meanwhile (then the rest of the page follows). An earlier failure is retried now.
  function refresh() {
    if (!mode) return;
    retryAt = backoff = aheadRetryAt = aheadBackoff = 0;
    clearTimeout(retryTimer);
    if (rootMoved()) schedule();
    for (const [block] of blockData) {
      if (!queue.has(block) && text.viewportDistance(block.getBoundingClientRect()) === 0) queue.set(block, false);
    }
    pump();
    planAhead();
  }

  function scrolled() {
    if (!scrollTimer) scrollTimer = setTimeout(() => { scrollTimer = undefined; pump(); }, 100);
  }

  function close(restoreFocus = false) {
    if (!shown || (restoreFocus && selection?.pending)) return;
    const before = selection?.focus;
    panel.hidden = true;
    selection = undefined;
    shown = false;
    releaseHold();
    hover.close();
    updateBadge();
    if (restoreFocus) before?.focus?.({ preventScroll: true });
  }

  // The hold the word panel owns (a Mark the rest panel has none), released when it closes, or
  // earlier when Mine sentence no longer needs the video still; the hover may hold again.
  function releaseHold() {
    if (panelHold !== null) video?.release(panelHold);
    panelHold = null;
  }

  // Shows the panel for `picked`, a word or Mark the rest.
  function showPanel(picked) {
    selection = picked;
    shown = true;
    panel.hidden = false;
    renderPanel();
  }

  // The app's lookup of the word in its block: meanings, note, dictionary form, state, the panel's
  // status, and sentence.
  const lookup = picked => send('Lookup', { expression: picked.expression, ...(picked.block ? { block: picked.block } : {}) });

  async function open(capture) {
    if (selection?.pending) return;
    // A judgment's Undo stays while the next word opens, so marking words one after another keeps
    // it; so does the word of cards still saving.
    if (toastUndo.hidden && !statusLasting) live.textContent = '';
    touched.add(capture.expression);
    // A word on the subtitle line pauses the video while the panel is open: the hover's hold, when
    // it took one, is the same hold (video-page.js), from now on the panel's.
    hover.open();
    panelHold = video?.hold();
    hoverToken = null;
    // On the subtitle line, the word is looked up in the transcript sentence it is in, which may
    // begin or end on another phrase; without the app's sentences, in the phrase on screen.
    const phrase = video?.phrase(capture.block) ?? null;
    const block = model.sentenceBlock(phrase, capture.block) ?? capture.block;
    const picked = { ...capture, block, phrase, match: capture.unit?.key, state: capture.unit?.state, sentence: '', occurrence: 0,
      prefix: '', suffix: '', focus: document.activeElement, session,
      undo: undefined, options: null, status: undefined, pending: false, key: crypto.randomUUID() };
    showPanel(picked);
    const request = lookup(picked);
    picked.statusRequest = request;
    try {
      const options = await request;
      picked.options = options;
      // Several meanings start on the first ranked one: Mine sentence works at once.
      picked.choice ??= model.defaultChoice(options);
      picked.match ??= options.key;
      picked.state ??= options.state;
      // A judgment made while the lookup was on its way asks for the status again.
      if (picked.statusRequest === request) picked.status = options.status;
      if (options.context) {
        const { sentence, occurrence, prefix, suffix, minable } = options.context;
        Object.assign(picked, { sentence, occurrence, prefix, suffix, minable });
      }
    } catch (error) {
      picked.options = { meanings: [] };
      if (selection === picked) errorText(error);
    }
    if (selection === picked && !picked.pending && !picked.composing) renderPanel();
  }

  // The panel's status as the app now reports it, after a judgment. After Use review history the
  // panel can't tell the word's new state from the change alone, so it takes the app's (`adopt`).
  async function refreshStatus(picked, { adopt = false } = {}) {
    picked.status = undefined;
    const before = picked.state;
    const request = lookup(picked);
    picked.statusRequest = request;
    let result;
    try {
      result = await request;
    } catch (error) {
      if (selection === picked && picked.statusRequest === request) errorText(error);
      return;
    }
    if (selection !== picked || picked.statusRequest !== request) return;
    if (adopt && picked.state === before) picked.state = result?.state;
    picked.status = result?.status;
    if (!picked.pending && !picked.composing) renderPanel();
  }

  // A word panel's meanings and details arrive after it opens and are added below its buttons, so
  // the panel keeps its top and has room to grow down: it opens below the word when the usual
  // filled-in height fits there, else above it at that height, never covering the word. Content
  // beyond the room scrolls inside the panel.
  function positionPanel() {
    if (!selection) return;
    const rect = selection.kind === 'rest' ? restButton.getBoundingClientRect() : selection.rect;
    panel.style.height = panel.style.maxHeight = '';
    const width = panel.offsetWidth;
    const height = panel.offsetHeight;
    panel.style.left = Math.max(8, Math.min(rect.left, innerWidth - width - 8)) + 'px';
    if (selection.kind === 'rest' || selection.composing) {
      const top = rect.bottom + height + 8 <= innerHeight ? rect.bottom + 8 : rect.top - height - 8;
      panel.style.top = Math.max(8, Math.min(top, innerHeight - height - 8)) + 'px';
      return;
    }
    const limit = parseFloat(getComputedStyle(panel).maxHeight) || innerHeight;
    const room = Math.min(limit, Math.max(height, WORD_PANEL_HEIGHT));
    const below = innerHeight - rect.bottom - 16, above = rect.top - 16;
    if (room <= below || below >= above) {
      const top = Math.max(8, Math.min(rect.bottom + 8, innerHeight - height - 8));
      panel.style.top = top + 'px';
      panel.style.maxHeight = Math.max(height, Math.min(limit, innerHeight - top - 8)) + 'px';
    } else {
      const reserved = Math.min(room, above);
      panel.style.top = Math.max(8, rect.top - 8 - reserved) + 'px';
      panel.style.height = reserved + 'px';
    }
  }

  function renderPanel({ focus = false } = {}) {
    const picked = selection;
    if (!picked) return;
    panel.classList.toggle('bulk-panel', picked.kind === 'rest');
    if (picked.kind === 'rest') { rest.renderRest(focus); return; }
    // Keep action buttons mounted while background results arrive so a click or keyboard focus isn't lost.
    let built = false;
    if (!picked.controls?.mark.isConnected) {
      panel.replaceChildren();
      const termLine = node('div', '', panel, { class: 'top' });
      node('strong', picked.expression, termLine, { id: 'word', class: 'word', lang: mode.language });
      closeButton(termLine);
      // The buttons come first and keep their places from the moment the panel opens; everything
      // that arrives later (meanings, definition, status details) appears below them.
      // Sentence mining leads; judgments apply to the word as a whole, so only mining needs a meaning.
      const create = button(node('div', '', panel, { class: 'actions' }), 'Mine sentence', () => { void composer.showComposer(); });
      create.classList.add('primary');
      const actions = node('div', '', panel, { class: 'actions judgments' });
      const mark = button(actions, 'Remove from Known', () => { void markAndClose(); });
      // As wide as its longer label, so Ignore beside it never moves when the label changes.
      mark.style.minWidth = mark.offsetWidth + 'px';
      const ignore = button(actions, 'Ignore', () => { void judge('ignored'); });
      // Undo and Use review history come and go with judgments; their row keeps both places, so
      // neither slides under the pointer when the other appears or disappears.
      const changes = node('div', '', panel, { class: 'actions judgments' });
      const undo = button(changes, 'Undo', () => { void judge(); });
      const history = button(changes, 'Use review history', () => { void judge('reviewHistory'); });
      const label = node('label', 'Meaning', panel);
      const choices = node('select', '', label);
      choices.addEventListener('change', () => {
        picked.choice = choices.value === '' ? undefined : Number(choices.value);
        renderPanel();
      });
      const definition = node('p', '', panel, { class: 'definition' });
      const note = node('p', '', panel, { class: 'hint' });
      const status = node('div', '', panel, { class: 'status' });
      const cloze = node('div', 'Cloze recall', panel, { class: 'hint' });
      picked.controls = { label, choices, definition, note, status, cloze, mark, ignore, changes, undo, history, create };
      built = true;
    }
    const controls = picked.controls;
    // Function words (a, he, will) and words found only in other capitals (it: IT) show a note
    // and offer the dictionary's meanings only by choice (`automatic: false`, from the app). The
    // word shows its state on the page (or a change made here); the app's status line names it
    // and says why while the two agree (`model.panelView`).
    const view = model.panelView(picked);
    controls.label.hidden = !view.chooser;
    if (view.chooser && !controls.choices.options.length) {
      // Meanings offered only by choice start on none; others on the one chosen (`model.defaultChoice`).
      if (picked.options.automatic === false) controls.choices.add(new Option('Choose the meaning', ''));
      for (const [index, gloss] of picked.options.meanings.entries()) controls.choices.add(new Option(gloss.meaning, String(index)));
      controls.choices.value = picked.choice === undefined ? '' : String(picked.choice);
    }
    controls.definition.hidden = view.definition === null;
    controls.definition.textContent = view.definition ?? 'No definition found. You can enter one when you mine the sentence.';
    controls.definition.lang = view.definitionLanguage;
    controls.note.hidden = !view.note;
    controls.note.textContent = view.note;
    controls.status.textContent = view.status;
    controls.cloze.hidden = !view.cloze;
    controls.known = view.known;
    controls.mark.textContent = view.mark;
    controls.mark.disabled = picked.pending;
    controls.ignore.hidden = !view.ignore;
    controls.ignore.disabled = picked.pending;
    controls.changes.hidden = !view.changes;
    controls.undo.classList.toggle('reserved', !picked.undo);
    controls.undo.disabled = picked.pending;
    controls.history.classList.toggle('reserved', !picked.status?.explicit);
    controls.history.disabled = picked.pending;
    controls.create.disabled = !view.mine;
    // Placed once, as it opens: content arriving later never moves the panel or its buttons.
    if (built) positionPanel();
    if (focus) controls.mark.focus();
  }

  // The meaning shown for a word (`model.chosenGloss`).
  const chosenGloss = picked => model.chosenGloss(picked.options, picked.choice);

  // The term a judgment or card set saves: the dictionary form the app chose for it, if any.
  function termOf(picked, sense) {
    const lemma = picked.options ? picked.options.judgmentLemma : picked.unit?.lemma;
    return { expression: picked.expression, ...(sense ? { sense } : {}), ...(lemma ? { lemma } : {}) };
  }

  // The term a judgment saves: as `termOf`, else the dictionary form the app's status names (the
  // one the spelling's Known Words row records).
  function judgedTerm(picked) {
    const term = termOf(picked);
    term.lemma ??= picked.status?.judgmentLemma;
    return term;
  }

  // The state a judgment gives the word, and the change it makes to its underline.
  const stateAfter = (picked, judgment) => model.stateAfter(picked.status, judgment);
  const judgmentChange = (picked, judgment) => model.judgmentChange(picked.status, judgment);

  // I know this (or Remove from Known) closes the panel at once and changes the word's underline
  // everywhere on the page; the judgment is saved in the background. Its message in the corner
  // offers Undo; a failure is shown there too, and the underline goes back.
  async function markAndClose() {
    const picked = selection;
    if (!picked || picked.pending) return;
    const judgment = picked.controls.known ? 'unfamiliar' : 'known';
    const term = judgedTerm(picked);
    const state = stateAfter(picked, judgment);
    const previousState = picked.state;
    noteBaseline(picked);
    const shown = change(picked.match, judgmentChange(picked, judgment));
    close(true);
    try {
      const receipt = await send('Batch', { entries: [{ term, judgment }], key: crypto.randomUUID() });
      if (!current(picked)) return;
      const undo = receipt.recorded ? { batchIds: receipt.batchIds, key: crypto.randomUUID() } : undefined;
      saved(picked, state);
      settle(shown);
      announce(model.judgmentMessage(judgment, picked.expression), undo && (() => { void undoMark(picked, undo, previousState, shown?.prior); }));
    } catch (error) {
      revert(shown);
      if (current(picked)) errorText({ message: `${model.judgmentMessage(judgment, picked.expression, true)} ${error.message}` });
    }
  }

  // Undo in the corner: the word's underline goes back at once.
  async function undoMark(picked, { batchIds, key }, previousState, prior) {
    const shown = prior && change(picked.match, { restore: prior });
    try {
      const result = await send('UndoBatches', { batchIds, key });
      if (!current(picked)) return;
      if (result.recorded) {
        saved(picked, previousState);
        settle(shown);
      } else revert(shown);
      announce(result.recorded ? 'Undone.' : 'The word changed after you marked it.');
    } catch (error) {
      revert(shown);
      if (current(picked)) errorText(error);
    }
  }

  // A judgment saved after its panel closed: the page's underlines follow, and a panel open on the
  // same word again shows the new status.
  function saved(picked, state) {
    judged(picked.match);
    const open = selection;
    if (open && open !== picked && open.kind !== 'rest' && open.expression === picked.expression && !open.pending && !open.composing) {
      open.state = state;
      open.undo = undefined;
      void refreshStatus(open);
      renderPanel();
    }
  }

  // Ignore, Use review history, and Undo in the panel change the word's underline on the page at
  // once; it goes back if NeoAnki2 couldn't save the change. Use review history goes back to what
  // the word showed before your judgment when the page saw that; otherwise the app's analysis tells.
  async function judge(judgment) {
    const picked = selection;
    if (!picked || picked.pending) return;
    picked.pending = true;
    const prior = showing(picked.match);
    let shown;
    if (judgment === 'reviewHistory') {
      const baseline = baselines.get(picked.match);
      shown = baseline && change(picked.match, { restore: baseline });
    } else if (judgment) {
      noteBaseline(picked);
      shown = change(picked.match, judgmentChange(picked, judgment));
    } else if (picked.undo?.prior) shown = change(picked.match, { restore: picked.undo.prior });
    renderPanel();
    try {
      if (judgment) {
        // A one-word batch gives Undo the server's previous judgment even if panel details are still loading.
        if (picked.retryJudgment?.entry.judgment !== judgment) {
          picked.retryJudgment = { entry: { term: judgedTerm(picked), judgment }, key: crypto.randomUUID() };
        }
        const { entry, key } = picked.retryJudgment;
        const receipt = await send('Batch', { entries: [entry], key });
        if (current(picked)) {
          judged(picked.match);
          settle(shown);
        }
        if (selection !== picked) return;
        picked.retryJudgment = undefined;
        picked.undo = receipt.recorded ? { batchIds: receipt.batchIds, key: crypto.randomUUID(), previousState: picked.state, prior } : undefined;
        // The panel shows the new status; after Use review history the app reports it.
        if (judgment !== 'reviewHistory') picked.state = stateAfter(picked, judgment);
        announce(model.judgmentMessage(judgment, picked.expression));
      } else {
        const { batchIds, key, previousState } = picked.undo;
        const result = await send('UndoBatches', { batchIds, key });
        if (current(picked)) {
          judged(picked.match);
          if (result.recorded) settle(shown); else revert(shown);
        }
        if (selection !== picked) return;
        picked.undo = undefined;
        if (result.recorded) picked.state = previousState;
        announce(result.recorded ? 'Undone.' : 'The word changed after you marked it.');
      }
      void refreshStatus(picked, { adopt: judgment === 'reviewHistory' });
    } catch (error) {
      revert(shown);
      if (selection === picked) errorText(error);
    }
    finally {
      picked.pending = false;
      if (selection === picked) {
        updateBadge();
        renderPanel({ focus: true });
      }
    }
  }

  function start(next) {
    if (mode) { refresh(); return; }
    mode = next;
    host = document.createElement('div');
    host.setAttribute('data-neoanki-host', '');
    // Keys typed in the panel are the companion's alone: a page's shortcuts (YouTube's space, k,
    // m, f, and digits) would swallow the text and pause, mute, or seek the video. Escape still
    // closes the panel.
    for (const type of ['keydown', 'keypress', 'keyup']) {
      host.addEventListener(type, event => {
        if (type === 'keyup') keyboard(event);
        event.stopPropagation();
      });
    }
    const shadow = host.attachShadow({ mode: 'closed' });
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(css);
    shadow.adoptedStyleSheets = [sheet];
    const badge = node('div', '', shadow, { id: 'badge' });
    summary = node('span', `Reading · ${mode.name}`, badge);
    restButton = button(badge, 'Mark the rest as known', () => { void rest.offerRest(); });
    restButton.disabled = true;
    button(badge, 'Stop', async () => { try { await send('Stop'); } catch (error) { errorText(error); } });
    panel = node('section', '', shadow, { role: 'dialog', 'aria-label': 'Vocabulary', hidden: '' });
    toast = node('div', '', shadow, { class: 'toast' });
    live = node('output', '', toast, { role: 'status' });
    toastUndo = button(toast, 'Undo', () => {});
    toastUndo.hidden = true;
    // The pointer resting in the panel keeps a hover's hold.
    panel.addEventListener('pointerenter', () => hoverDo(hover.enterPanel()));
    panel.addEventListener('pointerleave', () => hoverDo(hover.leavePanel(performance.now())));
    document.documentElement.append(host);
    for (const name of underlines) {
      highlights[name] = new Highlight();
      CSS.highlights.set(`neoanki-${name}`, highlights[name]);
    }
    document.addEventListener('pointerup', findSelection);
    document.addEventListener('keyup', keyboard);
    window.addEventListener('focus', refresh);
    window.addEventListener('resize', positionPanel);
    window.addEventListener('scroll', scrolled, { passive: true, capture: true });
    video?.start({ mode, send, onLine: lineShown, onSession: sessionChanged });
    observer = new MutationObserver(changed);
    observer.observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true,
      attributeOldValue: true, attributeFilter: ['hidden', 'class', 'style', 'open', 'aria-hidden'] });
    schedule();
  }

  function keyboard(event) {
    // Escape lets the hovered word go only once no panel is left open (a saving panel stays).
    if (event.key === 'Escape') { close(true); if (!shown) hoverDo(hover.escape()); }
    if (event.shiftKey && (event.key.startsWith('Arrow') || event.key === 'Home' || event.key === 'End')) findSelection(event);
  }

  // Leaves nothing from this session behind: a later start, perhaps in another language, begins
  // fresh, and no Range keeps the page's nodes alive.
  function stop() {
    close();
    video?.stop();
    mode = undefined;
    root = undefined;
    session++;
    clearTimeout(timer);
    clearTimeout(retryTimer);
    clearTimeout(scrollTimer);
    clearTimeout(statusTimer);
    clearTimeout(aheadTimer);
    timer = retryTimer = scrollTimer = statusTimer = aheadTimer = undefined;
    resetHover();
    hoverRoot?.removeEventListener('pointermove', hovered);
    hoverRoot?.removeEventListener('pointerleave', unhovered);
    hoverRoot?.removeAttribute('data-neoanki-pending');
    hoverRoot = pointer = null;
    panelHold = null;
    observer?.disconnect();
    observer = undefined;
    document.removeEventListener('pointerup', findSelection);
    document.removeEventListener('keyup', keyboard);
    window.removeEventListener('focus', refresh);
    window.removeEventListener('resize', positionPanel);
    window.removeEventListener('scroll', scrolled, { capture: true });
    for (const name of underlines) CSS.highlights?.delete(`neoanki-${name}`);
    highlights = {};
    blockData.clear();
    dirty.clear();
    queue.clear();
    touched.clear();
    expected.clear();
    baselines.clear();
    positions = new WeakMap();
    groups = new WeakMap();
    ids = new WeakMap();
    restyled = false;
    offline = false;
    retryAt = backoff = screenRequests = pageRequests = 0;
    epoch = 0;
    version = packIds = linePhrase = null;
    order = model.replyOrder();
    ahead = model.lookaheadCache(LOOKAHEAD_ENTRIES);
    aheadQueue = [];
    aheadWaiting.clear();
    aheadBusy = aheadOffline = false;
    aheadRetryAt = aheadBackoff = 0;
    selection = undefined;
    shown = false;
    host?.remove();
    host = panel = live = toast = toastUndo = summary = restButton = undefined;
  }

  // What Mark the rest (reading-rest.js) and the composer (reading-composer.js) use of this page.
  const page = {
    model, video, send, node, button, closeButton, blockData, touched, baselines,
    get mode() { return mode; }, get session() { return session; }, get epoch() { return epoch; },
    get selection() { return selection; }, get panel() { return panel; },
    showPanel, close, releaseHold, renderPanel, positionPanel, errorText, announce, current, work, render, updateBadge, judged,
    change, settle, revert, chosenGloss, termOf,
  };
  const rest = globalThis.NeoAnkiReadingRest(page);
  const composer = globalThis.NeoAnkiReadingComposer(page);

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id) return;
    if (message.type === 'neoankiReadingStart') { start(message.mode); respond(true); }
    if (message.type === 'neoankiReadingStop') { stop(); respond(true); }
    // How saving a mined sentence goes, from the worker (reading-composer.js `saveStatus`).
    if (message.type === 'neoankiReadingSaveStatus') { if (mode) composer.saveStatus(message); respond(true); }
  });
})();
