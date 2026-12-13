(() => {
  if (globalThis.neoankiReadingInstalled) return;
  globalThis.neoankiReadingInstalled = true;

  // Reading Mode on the page: collects text blocks, sends them to NeoAnki2 for analysis
  // (POST /v1/reading/analysis, through the worker), and underlines the units it returns by
  // their UTF-16 offsets. Segmentation, dictionary forms, and Known Words states are the app's.
  const model = globalThis.NeoAnkiReadingModel;
  // On a video page, Reading Mode reads the subtitle line video-page.js draws (video mining).
  const video = globalThis.NeoAnkiVideo;
  const excluded = 'a,button,input,textarea,select,[contenteditable]:not([contenteditable="false"]),nav,script,style,noscript,svg,code,pre,[aria-hidden="true"],[hidden],[data-neoanki-ui]';
  const blocks = 'p,li,td,dd,dt,blockquote,h1,h2,h3,h4,h5,h6,article,section,div,main,body';
  // Underline highlights (`model.underline`), named `neoanki-new` and `neoanki-cards` and styled in
  // reading.css. Known and ignored words appear as ordinary text.
  const underlines = ['new', 'cards'];
  // The screen is analyzed in small batches, several at once, so each answer shows as it arrives
  // and the screen fills in from the top; the rest of the page in larger batches, nearest first,
  // once nothing on screen is waiting. Japanese costs the app about 0.3 ms a character, so a page
  // batch stays near 2 s: a screen scrolled into view never waits behind a long request.
  const SCREEN_CHARACTERS = 600, PAGE_CHARACTERS = 6000, SCREEN_REQUESTS = 4, PAGE_REQUESTS = 2;
  // The lookup endpoint takes at most 100,000 UTF-16 code units of block context.
  const CONTEXT_CHARACTERS = 100000;
  // The height a word panel usually reaches once its meanings and details arrive (two meanings, a
  // definition, and the word's status), kept free for it when it opens above the word.
  const WORD_PANEL_HEIGHT = 300;
  // How long a judgment's message keeps its Undo.
  const UNDO_MILLISECONDS = 8000;
  const send = async (action, data) => {
    const reply = await chrome.runtime.sendMessage({ type: `neoankiReading${action}`, ...data });
    if (reply?.error) throw Object.assign(new Error(reply.error), { status: reply.status });
    return reply?.value;
  };

  let mode, host, panel, live, toast, toastUndo, summary, restButton, observer, timer, retryTimer, scrollTimer, statusTimer, selection;
  let languageName, root;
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
  // Changes shown before NeoAnki2 has saved them, by match key (`change`): every occurrence of the
  // word shows its new underline at once. Each entry `{ key, state, cards, until, prior, previous }`
  // applies to units the app reported at an epoch before `until`, Infinity while it is saved; the
  // first analysis asked after the save reports the app's own state. `prior` is what the word showed
  // before, for Undo; `previous` the entry it replaced, restored if this one fails.
  const expected = new Map();
  // What each word showed while it followed your reviews, by match key, as the panel last saw it
  // with no judgment of yours: Use review history goes back to it at once.
  const baselines = new Map();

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

  function blockOf(element) {
    const nearest = element.closest(blocks);
    return nearest && root.contains(nearest) ? nearest : root;
  }

  // Visible text in the learning language, grouped by its nearest block element.
  function collect(scope) {
    const byBlock = new Map();
    const walker = document.createTreeWalker(scope, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const parent = node.parentElement;
      if (!parent || !node.data || parent.closest(excluded)) continue;
      const declared = parent.closest('[lang]');
      if (declared && declared !== document.documentElement
          && declared.lang.toLowerCase().split('-')[0] !== mode.language.split('-')[0]) continue;
      if (!parent.getClientRects().length || getComputedStyle(parent).visibility === 'hidden') continue;
      const block = blockOf(parent);
      const group = byBlock.get(block) || { text: '', parts: [] };
      group.parts.push({ node, start: group.text.length });
      group.text += node.data;
      byBlock.set(block, group);
    }
    return byBlock;
  }

  function point(group, offset, end = false) {
    const { parts } = group;
    let low = 0, high = parts.length - 1;
    while (low < high) {
      const middle = (low + high) >> 1;
      const limit = parts[middle].start + parts[middle].node.length;
      if (offset < limit || (end && offset === limit)) high = middle;
      else low = middle + 1;
    }
    const part = parts[low];
    return [part.node, Math.max(0, Math.min(part.node.length, offset - part.start))];
  }

  function makeRange(group, start, end) {
    const range = document.createRange();
    range.setStart(...point(group, start));
    range.setEnd(...point(group, end, true));
    return range;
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
      const word = { key: unit.key, text: unit.text, phrase: unit.kind === 'phrase', lemma: unit.judgmentLemma,
        reported: { state: unit.state, cards: unit.cards }, sent, underline: null, range: makeRange(group, start, end) };
      show(word);
      data.words.push(word);
      while (first < group.parts.length && group.parts[first].start + group.parts[first].node.length <= start) first++;
      for (let next = first; next < group.parts.length && group.parts[next].start < end; next++) {
        const part = group.parts[next];
        positions.get(part.node).push({ word, lower: Math.max(0, start - part.start), upper: Math.min(part.node.length, end - part.start) });
      }
    }
  }

  // Shows `word` as the app reported it, or as a change on the page made it (`expected`).
  function show(word) {
    const { state, cards } = model.shown(word.reported, expected.get(word.key), word.sent);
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
    const entry = { key, ...model.anticipate(now, value), until: Infinity, prior: now, previous: expected.get(key) };
    expected.set(key, entry);
    restyle(key);
    return entry;
  }

  // The change is saved: analyses asked from now on report it (call after `judged`).
  function settle(entry) {
    if (entry) entry.until = epoch;
  }

  // The change wasn't saved: the word shows what it showed before at once.
  function revert(entry) {
    if (!entry) return;
    entry.failed = true;
    if (expected.get(entry.key) !== entry) return;
    let previous = entry.previous;
    while (previous?.failed) previous = previous.previous;
    if (previous) expected.set(entry.key, previous); else expected.delete(entry.key);
    restyle(entry.key);
  }

  // Before a judgment: when the panel's rows show no judgment of yours and the word shows what the
  // app reported (no change of yours on top), it shows what your reviews give it, which Use review
  // history goes back to.
  function noteBaseline(picked) {
    const word = picked.match && firstOccurrence(picked.match);
    const entry = word && expected.get(word.key);
    if (!word || !picked.rows || model.describe(picked.rows, picked.state).explicit || (entry && word.sent < entry.until)) return;
    baselines.set(word.key, { state: word.state, cards: word.cards });
  }

  // Whether a collected block reads exactly as when it was last collected, so its units still stand.
  // Attribute changes often collect a block again without changing what it shows.
  function unchanged(block, group) {
    const prior = blockData.get(block)?.group;
    return prior?.text === group.text && prior.parts.length === group.parts.length
      && prior.parts.every((part, index) => part.node === group.parts[index].node && part.start === group.parts[index].start);
  }

  // Whether `block` is inside one of `scopes`.
  function within(block, scopes) {
    for (let element = block; element && element !== root.parentElement; element = element.parentElement) {
      if (scopes.has(element)) return true;
    }
    return false;
  }

  function hasDirtyAncestor(scope) {
    for (let parent = scope.parentElement; parent && parent !== root.parentElement; parent = parent.parentElement) {
      if (dirty.has(parent)) return true;
    }
    return false;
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
      if (!scope.isConnected || hasDirtyAncestor(scope)) continue;
      const collected = collect(scope);
      if (!collected.has(scope)) forget(scope);
      for (const [block, group] of collected) {
        seen.add(block);
        if (unchanged(block, group)) continue;
        forget(block);
        for (const part of group.parts) groups.set(part.node, group);
        blockData.set(block, { id: idOf(block), group, words: [], epoch: -1 });
        queue.set(block, false);
      }
    }
    // A block hidden by an attribute change is still connected but no longer collected.
    if (restyled) {
      for (const block of [...blockData.keys()]) if (!seen.has(block) && within(block, dirty)) forget(block);
      restyled = false;
    }
    dirty.clear();
    for (const block of [...blockData.keys()]) if (!block.isConnected) forget(block);
    updateBadge();
    pump();
  }

  // How far `block` is from the viewport: 0 on screen, otherwise pixels above or below it.
  function viewportDistance(rect) {
    return rect.bottom < 0 ? -rect.bottom : Math.max(0, rect.top - innerHeight);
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
        items.push({ block, priority, top: rect.top, distance: viewportDistance(rect), length: blockData.get(block).group.text.length });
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

  // After a judgment: analyze every block again, those that show `key` first.
  function judged(key) {
    epoch++;
    outdate(data => Boolean(key) && data.words.some(word => word.key === key));
  }

  async function analyze(list, screen) {
    const requested = session, sentEpoch = epoch, number = order.next();
    const sent = list.map(block => ({ block, data: blockData.get(block) }));
    if (screen) screenRequests++; else pageRequests++;
    try {
      const result = await send('Analyze', { blocks: sent.map(({ data }) => ({ id: data.id, text: data.group.text.toWellFormed() })) });
      if (requested !== session) return;
      offline = false;
      backoff = 0;
      const units = new Map((result?.blocks || []).map(value => [value.id, value.units || []]));
      for (const { block, data } of sent) {
        // A block collected again meanwhile waits for its own answer.
        // A reply asked before a judgment draws only a block with no words yet; the block is
        // queued again either way.
        if (blockData.get(block) !== data || !model.drawable({ sent: sentEpoch, rendered: data.epoch, current: epoch })) continue;
        render(data, units.get(data.id) || [], sentEpoch);
        data.epoch = sentEpoch;
      }
      // Known Words changed in the app (a review, or another device): the rest of the page too.
      if (order.newest(number)) {
        if (version !== null && result.version !== version && sentEpoch === epoch) {
          epoch++;
          outdate(() => false, new Set(list));
        }
        version = result.version;
      }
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

  // Collect only the blocks a mutation touched. Removed blocks are dropped in the next pass.
  // Attribute changes (hidden, class, style, open, aria-hidden) can show or hide text, so they
  // collect the element's block again; blocks whose text didn't change keep their words.
  function changed(records) {
    if (!root) return;
    if (rootMoved()) { schedule(120); return; }
    let removedBlock = false;
    const mark = node => {
      const element = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
      if (element && root.contains(element)) dirty.add(blockOf(element));
    };
    for (const record of records) {
      if (record.type === 'attributes') {
        const target = record.target;
        if (host?.contains(target) || record.oldValue === target.getAttribute(record.attributeName)) continue;
        if (root.contains(target)) { dirty.add(blockOf(target)); restyled = true; }
        else if (target.contains(root)) { dirty.add(root); restyled = true; }
        continue;
      }
      if (record.type !== 'childList') { mark(record.target); continue; }
      for (const added of record.addedNodes) mark(added.nodeType === Node.ELEMENT_NODE && added.matches(blocks) ? added : record.target);
      for (const removed of record.removedNodes) {
        if (removed.nodeType !== Node.ELEMENT_NODE || !removed.matches(blocks)) mark(record.target);
        else removedBlock ||= root.contains(record.target);
      }
    }
    if (dirty.size > 500) { dirty.clear(); dirty.add(root); }
    if (dirty.size || removedBlock) schedule(120);
  }

  // Page coverage from the units the app returned: known occurrences of countable units, without
  // ignored ones, and distinct unassessed match keys. The app counts each request alike; the page
  // adds its batches up.
  function coverage() {
    let counted = 0, known = 0;
    const fresh = new Set();
    for (const { key, state } of occurrences()) {
      if (state === 'ignored') continue;
      counted++;
      if (state === 'known') known++;
      if (state === 'unassessed') fresh.add(key);
    }
    return { percent: counted ? Math.floor(known * 100 / counted) : null, newWords: fresh.size };
  }

  function updateBadge() {
    if (!summary) return;
    const result = coverage();
    const parts = [`Reading · ${languageName}`];
    if (result.percent !== null) parts.push(`${result.percent}% known`, `${result.newWords.toLocaleString()} new`);
    if (offline) parts.push('NeoAnki2 is not running — showing words already read');
    summary.textContent = parts.join(' · ');
    restButton.disabled = offline || !result.newWords || Boolean(selection?.pending);
  }

  function groupOffset(group, node, offset) {
    if (node.nodeType !== Node.TEXT_NODE) return undefined;
    const part = group.parts.find(value => value.node === node);
    return part ? part.start + offset : undefined;
  }

  // The block around a selection, as UTF-16 offsets, for the app to find its sentence. A very long
  // block is cut to a window around the selection.
  function blockContext(group, start, end) {
    if (!group || start === undefined || end === undefined || start > end) return undefined;
    let text = group.text, offset = 0;
    if (text.length > CONTEXT_CHARACTERS) {
      const margin = Math.max(0, Math.floor((CONTEXT_CHARACTERS - (end - start)) / 2));
      offset = Math.max(0, start - margin);
      text = text.slice(offset, Math.min(text.length, end + margin));
      if (text.length > CONTEXT_CHARACTERS) return undefined;
    }
    // Well formed, as the app requires; a window's cut through a surrogate pair included.
    return { text: text.toWellFormed(), start: start - offset, end: end - offset };
  }

  function captureFrom(range, unit) {
    const group = groups.get(range.startContainer);
    const expression = range.toString().trim();
    if (!expression || expression.length > 250) return null;
    const start = group && groupOffset(group, range.startContainer, range.startOffset);
    const end = group && groupOffset(group, range.endContainer, range.endOffset);
    return { expression, block: blockContext(group, start, end), unit, rect: range.getBoundingClientRect() };
  }

  // Click an underlined word to open it. Known and ignored words open with Option/Alt-click,
  // so an ordinary click on them still selects text.
  function findSelection(event) {
    if (!event.isTrusted || !mode || host?.contains(event.target) || event.composedPath().includes(host)
      || event.target.closest?.(excluded)) return;
    const picked = document.getSelection();
    if (picked && !picked.isCollapsed && picked.rangeCount > 0) {
      const capture = captureFrom(picked.getRangeAt(0));
      if (capture) void open(capture);
      return;
    }
    if (event.type !== 'pointerup' || event.button !== 0) return;
    const caret = document.caretRangeFromPoint(event.clientX, event.clientY);
    const hit = caret && positions.get(caret.startContainer)?.find(value =>
      caret.startOffset >= value.lower && caret.startOffset <= value.upper
      && Array.from(value.word.range.getClientRects()).some(rect => event.clientX >= rect.left
        && event.clientX <= rect.right && event.clientY >= rect.top && event.clientY <= rect.bottom));
    const quiet = hit && ['known', 'ignored'].includes(hit.word.state);
    if (hit && (!quiet || event.altKey)) {
      const capture = captureFrom(hit.word.range, hit.word);
      if (capture) void open(capture);
    } else { close(); }
  }

  function node(tag, text, parent, attributes = {}) {
    const element = document.createElement(tag);
    if (text) element.textContent = text;
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value);
    parent.append(element);
    return element;
  }

  function button(parent, title, action) {
    const control = node('button', title, parent, { type: 'button' });
    control.addEventListener('click', action);
    return control;
  }

  function closeButton(parent) {
    const control = button(parent, '×', () => close(true));
    control.className = 'close';
    control.title = 'Close';
    control.setAttribute('aria-label', 'Close');
    return control;
  }

  function errorText(error) {
    clearTimeout(statusTimer);
    if (!live) return;
    live.textContent = error.message;
    toastUndo.hidden = true;
  }

  // A message in the corner, gone after a few seconds. `undo` adds an Undo button beside it, kept a
  // little longer and for as long as the pointer or focus is on it.
  function announce(message, undo) {
    clearTimeout(statusTimer);
    if (!live) return;
    live.textContent = message;
    toastUndo.hidden = !undo;
    toastUndo.onclick = undo ? () => { toastUndo.hidden = true; undo(); } : null;
    const clear = () => {
      if (!toast) return;
      if (!toastUndo.hidden && toast.matches(':hover, :focus-within')) { statusTimer = setTimeout(clear, 1000); return; }
      live.textContent = '';
      toastUndo.hidden = true;
    };
    statusTimer = setTimeout(clear, undo ? UNDO_MILLISECONDS : 4000);
  }

  // Coming back to the tab: the screen is analyzed again, which also shows whether Known Words
  // changed meanwhile (then the rest of the page follows). An earlier failure is retried now.
  function refresh() {
    if (!mode) return;
    retryAt = backoff = 0;
    clearTimeout(retryTimer);
    if (rootMoved()) schedule();
    for (const [block] of blockData) {
      if (!queue.has(block) && viewportDistance(block.getBoundingClientRect()) === 0) queue.set(block, false);
    }
    pump();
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
    video?.release();
    updateBadge();
    if (restoreFocus) before?.focus?.({ preventScroll: true });
  }

  async function open(capture) {
    if (selection?.pending) return;
    // A judgment's Undo stays while the next word opens, so marking words one after another keeps it.
    if (toastUndo.hidden) live.textContent = '';
    touched.add(capture.expression);
    // A word on the subtitle line pauses the video while the panel is open.
    video?.hold();
    const phrase = video?.phrase() ?? null;
    const picked = { ...capture, phrase, match: capture.unit?.key, state: capture.unit?.state, sentence: '', occurrence: 0,
      prefix: '', suffix: '', focus: document.activeElement, session,
      undo: undefined, options: null, rows: null, pending: false, key: crypto.randomUUID() };
    selection = picked;
    shown = true;
    panel.hidden = false;
    renderPanel();
    void loadDetails(picked);
    picked.optionsRequest = send('Options', { expression: picked.expression.toWellFormed(), ...(picked.block ? { block: picked.block } : {}) });
    try {
      const options = await picked.optionsRequest;
      picked.options = options;
      picked.match ??= options.key;
      picked.state ??= options.state;
      if (options.context) {
        const { sentence, occurrence, prefix, suffix } = options.context;
        Object.assign(picked, { sentence, occurrence, prefix, suffix });
      }
    } catch (error) {
      picked.options = { decks: [], meanings: [] };
      if (selection === picked) errorText(error);
    }
    if (selection === picked && !picked.pending && !picked.composing) renderPanel();
  }

  async function loadDetails(picked) {
    const request = send('Details', { expression: picked.expression });
    picked.detailsRequest = request;
    try {
      const rows = await request;
      if (selection !== picked || picked.detailsRequest !== request) return;
      picked.rows = rows;
      if (!picked.pending && !picked.composing) renderPanel();
    } catch (error) {
      if (selection === picked && picked.detailsRequest === request) errorText(error);
    }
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
    if (picked.kind === 'rest') { renderRest(focus); return; }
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
      const create = button(node('div', '', panel, { class: 'actions' }), 'Mine sentence', () => { void showComposer(); });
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
      const hint = node('p', 'Choose a meaning below to mine this sentence.', panel, { class: 'hint' });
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
      picked.controls = { label, choices, definition, note, status, cloze, mark, ignore, changes, undo, history, create, hint };
      built = true;
    }
    const controls = picked.controls;
    const meanings = picked.options?.meanings || [];
    // Function words (a, he, will) and words found only in other capitals (it: IT) show a note
    // and offer the dictionary's meanings only by choice (`automatic: false`, from the app).
    const automatic = picked.options?.automatic !== false;
    controls.label.hidden = meanings.length < (automatic ? 2 : 1);
    if (!controls.label.hidden && !controls.choices.options.length) {
      controls.choices.add(new Option('Choose the meaning', ''));
      for (const [index, gloss] of meanings.entries()) controls.choices.add(new Option(gloss.meaning, String(index)));
      if (picked.choice !== undefined) controls.choices.value = String(picked.choice);
    }
    const gloss = chosenGloss(picked);
    const note = picked.options?.note;
    controls.definition.hidden = !picked.options;
    controls.definition.textContent = gloss?.meaning || note || 'No definition found. You can enter one when you mine the sentence.';
    controls.definition.lang = gloss?.meaning ? gloss.language || '' : '';
    controls.note.hidden = !(gloss?.meaning && note);
    controls.note.textContent = gloss?.meaning && note ? note : '';

    const info = model.describe(picked.rows || [], picked.state);
    controls.status.textContent = [info.label, picked.rows && info.detail].filter(Boolean).join(' — ');
    controls.cloze.hidden = !info.clozeMature;
    controls.known = info.state === 'known';
    controls.mark.textContent = controls.known ? 'Remove from Known' : 'I know this';
    controls.mark.disabled = picked.pending;
    controls.ignore.hidden = info.state === 'ignored';
    controls.ignore.disabled = picked.pending;
    controls.changes.hidden = !picked.undo && !info.explicit;
    controls.undo.classList.toggle('reserved', !picked.undo);
    controls.undo.disabled = picked.pending;
    controls.history.classList.toggle('reserved', !info.explicit);
    controls.history.disabled = picked.pending;
    const unresolved = automatic && meanings.length > 1 && picked.choice === undefined;
    controls.create.disabled = picked.pending || !picked.options || unresolved;
    controls.hint.hidden = !unresolved;
    // Placed once, as it opens: content arriving later never moves the panel or its buttons.
    if (built) positionPanel();
    if (focus) controls.mark.focus();
  }

  // The meaning shown for a word: the one chosen, else the first unless the meanings are
  // offered only by choice (`automatic: false`).
  function chosenGloss(picked) {
    const meanings = picked.options?.meanings || [];
    return picked.choice !== undefined ? meanings[picked.choice] : picked.options?.automatic === false ? undefined : meanings[0];
  }

  // The term a judgment or card set saves: the dictionary form the app chose for it, if any.
  function termOf(picked, sense) {
    const lemma = picked.options ? picked.options.judgmentLemma : picked.unit?.lemma;
    return { expression: picked.expression, ...(sense ? { sense } : {}), ...(lemma ? { lemma } : {}) };
  }

  const judgedMessage = {
    known: expression => `${expression} marked as known.`,
    unfamiliar: expression => `${expression} removed from Known.`,
    ignored: expression => `${expression} will be ignored.`,
    reviewHistory: expression => `${expression} now follows your reviews.`,
  };

  const failedMessage = {
    known: expression => `${expression} wasn't marked as known.`,
    unfamiliar: expression => `${expression} wasn't removed from Known.`,
  };

  // The change a judgment makes to the word's underline (`model.anticipate`).
  function judgmentChange(picked, judgment) {
    return { judgment, learning: judgment === 'unfamiliar' && picked.rows?.some(row => row.hasReviewedCards),
      cards: picked.rows?.some(row => row.hasCards) };
  }

  // I know this (or Remove from Known) closes the panel at once and changes the word's underline
  // everywhere on the page; the judgment is saved in the background. Its message in the corner
  // offers Undo; a failure is shown there too, and the underline goes back.
  async function markAndClose() {
    const picked = selection;
    if (!picked || picked.pending) return;
    const judgment = picked.controls.known ? 'unfamiliar' : 'known';
    const term = termOf(picked);
    term.lemma ??= picked.rows?.find(row => !row.term.sense && row.term.lemma)?.term.lemma;
    const learning = judgment === 'unfamiliar' && picked.rows?.some(row => row.hasReviewedCards);
    const previousState = picked.state;
    noteBaseline(picked);
    const shown = change(picked.match, judgmentChange(picked, judgment));
    close(true);
    try {
      const receipt = await send('Batch', { entries: [{ term, judgment }], keys: [crypto.randomUUID()] });
      if (!current(picked)) return;
      const undo = receipt.recorded ? { batchIds: receipt.batchIds, keys: [crypto.randomUUID()] } : undefined;
      saved(picked, learning ? 'learning' : judgment);
      settle(shown);
      announce(judgedMessage[judgment](picked.expression), undo && (() => { void undoMark(picked, undo, previousState, shown?.prior); }));
    } catch (error) {
      revert(shown);
      if (current(picked)) errorText({ message: `${failedMessage[judgment](picked.expression)} ${error.message}` });
    }
  }

  // Undo in the corner: the word's underline goes back at once.
  async function undoMark(picked, { batchIds, keys }, previousState, prior) {
    const shown = prior && change(picked.match, { restore: prior });
    try {
      const result = await send('UndoBatches', { batchIds, keys });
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
      open.rows = null;
      open.undo = undefined;
      renderPanel();
      void loadDetails(open);
    }
  }

  // The word's status as the app now reports it (its lookup state, which accounts for dictionary
  // forms), when the panel can't tell it from the change alone. Without one, the rows decide.
  async function refreshState(picked) {
    const before = picked.state;
    let state;
    try {
      state = (await send('Options', { expression: picked.expression.toWellFormed(), ...(picked.block ? { block: picked.block } : {}) }))?.state;
    } catch {}
    if (selection !== picked || picked.state !== before) return;
    picked.state = state;
    if (!picked.pending && !picked.composing) renderPanel();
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
          const term = termOf(picked);
          term.lemma ??= picked.rows?.find(row => !row.term.sense && row.term.lemma)?.term.lemma;
          picked.retryJudgment = { entry: { term, judgment }, key: crypto.randomUUID() };
        }
        const { entry, key } = picked.retryJudgment;
        const receipt = await send('Batch', { entries: [entry], keys: [key] });
        if (current(picked)) {
          judged(picked.match);
          settle(shown);
        }
        if (selection !== picked) return;
        picked.retryJudgment = undefined;
        picked.undo = receipt.recorded ? { batchIds: receipt.batchIds, keys: [crypto.randomUUID()], previousState: picked.state, prior } : undefined;
        // The panel shows the new status; after Use review history the app reports it again.
        const learning = judgment === 'unfamiliar' && picked.rows?.some(row => row.hasReviewedCards);
        if (judgment !== 'reviewHistory') picked.state = learning ? 'learning' : judgment;
        else void refreshState(picked);
        announce(judgedMessage[judgment](picked.expression));
      } else {
        const { batchIds, keys, previousState } = picked.undo;
        const result = await send('UndoBatches', { batchIds, keys });
        if (current(picked)) {
          judged(picked.match);
          if (result.recorded) settle(shown); else revert(shown);
        }
        if (selection !== picked) return;
        picked.undo = undefined;
        if (result.recorded) picked.state = previousState;
        announce(result.recorded ? 'Undone.' : 'The word changed after you marked it.');
      }
      picked.rows = null;
      void loadDetails(picked);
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

  // "Mark the rest as known": every unassessed word on the page that you didn't open. The app
  // analyzes the whole page again and lists them (`restOfPage`); this page only shows the list.
  async function offerRest() {
    if (selection?.pending || !mode) return;
    const picked = { kind: 'rest', focus: document.activeElement, pending: true, session };
    selection = picked;
    shown = true;
    panel.hidden = false;
    renderPanel();
    work();
    const sent = [...blockData].filter(([block]) => block.isConnected);
    const byId = new Map(sent.map(([block, data]) => [data.id, data]));
    const chosen = new Map();
    try {
      for (const list of model.requests(sent.map(([, data]) => ({ id: data.id, text: data.group.text.toWellFormed() })))) {
        const asked = epoch;
        const result = await send('Analyze', { blocks: list, restOfPage: { touched: [...touched].slice(-10000).map(value => value.toWellFormed()) } });
        if (selection !== picked || !current(picked)) return;
        for (const value of result.blocks || []) {
          const data = byId.get(value.id);
          if (data && [...blockData.values()].includes(data)) render(data, value.units || [], asked);
        }
        for (const entry of result.restOfPage || []) if (!chosen.has(entry.key)) chosen.set(entry.key, entry);
      }
    } catch (error) {
      if (selection === picked) { errorText(error); close(true); }
      return;
    } finally { updateBadge(); }
    picked.entries = [...chosen.values()].map(({ key, expression, lemma, judgment }) =>
      ({ key, term: { expression, ...(lemma ? { lemma } : {}) }, judgment: judgment || 'known' }));
    // One key per batch of 20,000 judgments, kept with the entries so a retry replays them.
    picked.keys = Array.from({ length: Math.ceil(picked.entries.length / 20000) }, () => crypto.randomUUID());
    picked.pending = false;
    renderPanel({ focus: true });
  }

  function renderRest(focus) {
    const picked = selection;
    panel.replaceChildren();
    const top = node('div', '', panel, { class: 'top' });
    node('strong', 'Mark the rest as known', top);
    closeButton(top);
    let primary;
    const actions = () => node('div', '', panel, { class: 'actions' });
    if (!picked.entries) {
      node('p', 'Collecting the words on this page…', panel, { class: 'status' });
    } else if (picked.receipt) {
      node('p', picked.resultMessage, panel, { class: 'status' });
      if (picked.receipt.recorded) {
        primary = button(actions(), 'Undo', () => { void undoRest(); });
        primary.disabled = picked.pending;
      }
    } else if (!picked.entries.length) {
      node('p', 'Every word on this page already has a status, or you opened it.', panel, { class: 'status' });
    } else {
      const count = picked.entries.length;
      let ignoredCount = picked.entries.filter(entry => entry.judgment === 'ignored').length;
      const status = node('p', '', panel, { class: 'status', 'aria-live': 'polite' });
      const words = node('div', '', panel, { class: 'word-preview', tabindex: '0',
        role: 'region', 'aria-label': 'Words in this batch' });
      for (const entry of picked.entries) {
        const { expression } = entry.term;
        const word = node('div', '', words, { class: 'word-entry' });
        node('span', expression, word, { lang: mode.language });
        const toggle = button(word, '', () => {
          const ignore = entry.judgment === 'known';
          entry.judgment = ignore ? 'ignored' : 'known';
          ignoredCount += ignore ? 1 : -1;
          updateToggle();
          updateSummary();
        });
        function updateToggle() {
          const ignored = entry.judgment === 'ignored';
          const action = ignored ? 'Keep' : 'Ignore';
          toggle.textContent = ignored ? '↶' : '×';
          toggle.title = action;
          toggle.setAttribute('aria-label', `${action} ${expression}`);
          word.classList.toggle('word-ignored', ignored);
        }
        // Keep the submitted choices and keys together if the response is lost and the user retries.
        toggle.disabled = Boolean(picked.submitted);
        updateToggle();
      }
      node('p', 'Words you opened here, words you’re learning, and words marked not known or ignored are left out.', panel, { class: 'hint' });
      const row = actions();
      primary = button(row, '', () => { void markRest(); });
      primary.disabled = picked.pending;
      button(row, 'Cancel', () => close(true)).disabled = picked.pending;
      function updateSummary() {
        const knownCount = count - ignoredCount;
        status.textContent = ignoredCount
          ? `Mark as known: ${knownCount.toLocaleString()}. Ignore: ${ignoredCount.toLocaleString()}.`
          : `Mark ${count.toLocaleString()} ${count === 1 ? 'word' : 'words'} on this page as known?`;
        primary.textContent = picked.pending ? 'Saving…' : picked.submitted ? 'Retry save' : ignoredCount ? 'Apply changes' : 'Mark as known';
      }
      updateSummary();
    }
    positionPanel();
    if (focus) primary?.focus();
  }

  async function markRest() {
    const picked = selection;
    if (picked?.kind !== 'rest' || picked.pending) return;
    picked.pending = true;
    picked.submitted = true;
    renderPanel();
    try {
      const receipt = await send('Batch', { entries: picked.entries.map(({ term, judgment }) => ({ term, judgment })), keys: picked.keys });
      picked.receipt = receipt;
      picked.undoKeys = receipt.batchIds.map(() => crypto.randomUUID());
      if (!current(picked)) return;
      const changedCount = `${receipt.recorded.toLocaleString()} ${receipt.recorded === 1 ? 'word' : 'words'}`;
      picked.resultMessage = picked.entries.some(entry => entry.judgment === 'ignored')
        ? `Updated ${changedCount}.` : `Marked ${changedCount} as known.`;
      judged();
      announce(picked.resultMessage);
    } catch (error) { if (current(picked)) errorText(error); }
    finally {
      picked.pending = false;
      if (selection === picked) renderPanel({ focus: true });
    }
  }

  async function undoRest() {
    const picked = selection;
    if (!picked?.receipt || picked.pending) return;
    picked.pending = true;
    renderPanel();
    try {
      await send('UndoBatches', { batchIds: picked.receipt.batchIds, keys: picked.undoKeys });
      if (!current(picked)) return;
      judged();
      announce('Undone. Those words are unassessed again.');
      picked.pending = false;
      close(true);
    } catch (error) { errorText(error); }
    finally {
      picked.pending = false;
      if (selection === picked) renderPanel({ focus: true });
    }
  }

  // The same sentence, ignoring case and spacing: a dictionary example equal to the page's is
  // not offered again.
  const sameSentence = (left, right) => {
    const plain = value => String(value || '').normalize('NFC').toLocaleLowerCase(mode.language).replace(/\s+/gu, ' ').trim();
    return plain(left) === plain(right);
  };

  async function showComposer() {
    const picked = selection;
    if (!picked || picked.pending) return;
    picked.composing = true;
    panel.replaceChildren();
    const top = node('div', '', panel, { class: 'top' });
    node('strong', 'Mine sentence', top);
    const back = button(top, 'Back', () => { picked.composing = false; renderPanel(); });
    const form = node('form', '', panel);
    const gloss = chosenGloss(picked);
    const examples = (gloss?.examples || []).filter(example =>
      example.sentence.toLocaleLowerCase(mode.language).split(example.form.toLocaleLowerCase(mode.language)).length === 2 &&
      /\p{L}/u.test(example.sentence.replace(example.form, '')) &&
      !sameSentence(example.sentence, picked.sentence));
    const pageSentence = /\p{L}/u.test(picked.sentence.replace(picked.expression, '')) ? picked.sentence : '';
    let readingExample = pageSentence ? null : examples[0];
    // The sentence leads: it is what is mined. The Cloze preview sits right under it.
    const sentence = node('textarea', '', node('label', 'Example sentence', form), { rows: '3', required: '', maxlength: '2000', lang: mode.language });
    sentence.value = pageSentence || readingExample?.sentence || picked.sentence || '';
    let dictionaryChoice;
    if (examples.length) {
      const label = pageSentence ? 'Dictionary example for Cloze' : 'Dictionary example';
      dictionaryChoice = node('select', '', node('label', label, form));
      dictionaryChoice.add(new Option(pageSentence ? 'Use the reading sentence' : 'Enter a sentence', ''));
      for (const [index, example] of examples.entries()) {
        dictionaryChoice.add(new Option([example.sentence, example.source].filter(Boolean).join(' — '), String(index)));
      }
      if (readingExample) dictionaryChoice.value = '0';
      dictionaryChoice.addEventListener('change', () => {
        if (!pageSentence) {
          readingExample = chosenExample();
          sentence.value = readingExample?.sentence || '';
        }
        picked.key = crypto.randomUUID();
        previewText();
      });
    }
    const preview = node('p', '', form, { class: 'preview', 'aria-live': 'polite' });
    const meaning = node('input', '', node('label', 'Meaning', form), { required: '', maxlength: '1000' });
    meaning.value = gloss?.meaning || '';
    const hint = node('p', '', form, { class: 'hint' });
    const row = node('div', '', form, { class: 'row' });
    const deck = node('select', '', node('label', 'Deck', row));
    const decks = picked.options?.decks || [];
    deck.add(new Option('Unassigned', ''));
    for (const value of decks) deck.add(new Option(value.name, value.id));
    if (decks.some(value => value.id === picked.options.lastDeck)) deck.value = picked.options.lastDeck;
    deck.addEventListener('change', () => {
      picked.options.lastDeck = deck.value;
      void send('RememberDeck', { deckID: deck.value }).catch(errorText);
    });
    const meaningLanguage = node('input', '', node('label', 'Meaning in', row, { class: 'narrow' }), { required: '' });
    meaningLanguage.value = gloss?.language || mode.meaningLanguage;
    // A phrase from a video can bring the video's frame and its audio.
    let withMedia;
    if (picked.phrase) {
      const label = node('label', '', form, { class: 'check' });
      withMedia = node('input', '', label, { type: 'checkbox' });
      withMedia.checked = true;
      label.append(' Screenshot and audio');
    }
    node('button', 'Save cards', node('div', '', form, { class: 'actions end' }), { type: 'submit', class: 'primary' });
    const chosenExample = () => dictionaryChoice?.value ? examples[Number(dictionaryChoice.value)] : null;
    const secondExample = () => pageSentence ? chosenExample() : null;
    const previewText = () => {
      const second = secondExample();
      const text = second?.sentence || sentence.value;
      const target = second?.form || readingExample?.form || picked.expression;
      const index = text.toLowerCase().indexOf(target.toLowerCase());
      preview.textContent = index < 0 ? 'Use an example containing the selected word or phrase.'
        : `Cloze preview: ${text.slice(0, index)}[…]${text.slice(index + target.length)}`;
      const definition = meaning.value.trim();
      hint.hidden = !definition;
      hint.textContent = `Cloze hint · ${definition}`;
    };
    previewText();
    for (const field of [meaning, meaningLanguage, sentence, deck]) field.addEventListener('input', () => {
      if (field === sentence && readingExample?.sentence !== sentence.value) {
        readingExample = null;
        if (!pageSentence && dictionaryChoice) dictionaryChoice.value = '';
      }
      picked.key = crypto.randomUUID();
      previewText();
    });
    form.addEventListener('submit', async event => {
      event.preventDefault();
      if (picked.pending) return;
      picked.pending = true;
      const second = secondExample();
      const sense = picked.choice === undefined ? undefined : picked.options.meanings[picked.choice].meaning;
      const term = termOf(picked, sense);
      if (readingExample) {
        term.lemma ??= picked.expression;
        term.expression = readingExample.form;
      }
      const draft = { term, meaning: meaning.value, meaningLanguage: meaningLanguage.value,
        sentence: sentence.value, occurrence: sentence.value === picked.sentence ? picked.occurrence : 0,
        deckID: deck.value, productionSentence: second?.sentence, productionForm: second?.form,
        usePageSource: Boolean(pageSentence && sentence.value === pageSentence),
        quote: { prefix: picked.prefix || '', suffix: picked.suffix || '' },
        ...(picked.phrase && pageSentence && sentence.value === pageSentence ? { itemSource: video.source(picked.phrase) } : {}),
        dictionarySources: [...new Set([readingExample?.source, second?.source].filter(Boolean))] };
      back.disabled = true;
      for (const field of form.elements) field.disabled = true;
      // Saving gives the word the cards underline everywhere on the page at once; it goes back if
      // the cards weren't saved.
      const shown = change(picked.match, { mined: true, spelling: !readingExample });
      try {
        // The phrase is played once to record it; a retry sends the same recording.
        if (withMedia?.checked && draft.itemSource) {
          announce('Recording the phrase…');
          picked.media ??= await video.capture(picked.phrase);
        }
        const media = withMedia?.checked && draft.itemSource && (picked.media.screenshot || picked.media.audio) ? picked.media : undefined;
        const saved = await send('Create', { draft, key: picked.key, ...(media ? { media } : {}) });
        if (current(picked)) {
          judged(picked.match);
          settle(shown);
          // The word now has cards: what it showed before no longer follows from your reviews alone.
          baselines.delete(picked.match);
        }
        announce(saved?.notice || (withMedia?.checked && picked.media?.problem)
          || (media ? 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.' : 'Sentence mined: its cards are in NeoAnki2.'));
        picked.pending = false;
        if (selection === picked) close(true);
      } catch (error) {
        revert(shown);
        errorText(error);
      }
      finally {
        picked.pending = false;
        back.disabled = false;
        for (const field of form.elements) field.disabled = false;
      }
    });
    positionPanel();
    meaning.focus();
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
    sheet.replaceSync(`
      :host { all: initial; color-scheme: light dark;
        --text: light-dark(#1f2328, #ecedef); --muted: light-dark(#5f6670, #a4a9b2);
        --surface: light-dark(#ffffff, #23252a); --raised: light-dark(#f3f4f6, #2e3137);
        --line: light-dark(#dfe1e5, #3b3f46); --accent: light-dark(#2f6fe4, #8ab4ff);
        --on-accent: light-dark(#ffffff, #0d1b33); --danger: light-dark(#b42318, #ff9e94); }
      * { box-sizing: border-box; }
      #badge, section, .toast { position: fixed; z-index: 2147483647; color: var(--text); background: var(--surface);
        font: 13px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif;
        border: 1px solid var(--line); box-shadow: 0 8px 28px rgb(0 0 0 / .18), 0 1px 3px rgb(0 0 0 / .08); }
      #badge { right: 14px; top: 14px; max-width: min(620px, calc(100vw - 28px)); display: flex; flex-wrap: wrap;
        gap: 4px 6px; align-items: center; padding: 4px 4px 4px 12px; border-radius: 18px; }
      #badge > span { font-weight: 550; margin-right: 4px; }
      #badge button { border-radius: 999px; }
      section { width: min(340px, calc(100vw - 16px)); max-height: min(72vh, 480px); overflow: auto; padding: 14px 16px 16px; border-radius: 12px; }
      section.bulk-panel { width: min(640px, calc(100vw - 16px)); max-height: min(84vh, 620px); }
      section.bulk-panel:not([hidden]) { display: flex; flex-direction: column; }
      .bulk-panel > :not(.word-preview) { flex: none; }
      [hidden], .toast:has(output:empty) { display: none !important; }
      .reserved { visibility: hidden; }
      .top, .actions, .row { display: flex; gap: 6px; flex-wrap: wrap; align-items: center; }
      .top { justify-content: space-between; flex-wrap: nowrap; gap: 12px; overflow-wrap: anywhere; margin-bottom: 4px; }
      .top strong { font-size: 15px; font-weight: 650; }
      .top .word { font-size: 20px; line-height: 1.3; }
      .actions { margin-top: 10px; }
      .actions.end { justify-content: flex-end; }
      .row { flex-wrap: nowrap; align-items: flex-end; gap: 8px; }
      .row > label { flex: 1; min-width: 0; }
      .row > label.narrow { flex: 0 0 30%; }
      .status { margin: 6px 0; color: var(--muted); white-space: pre-wrap; }
      .definition { margin: 6px 0 8px; font-size: 14px; overflow-wrap: anywhere; }
      .preview { margin: 6px 0 2px; padding: 8px 10px; border-radius: 8px; background: var(--raised); overflow-wrap: anywhere; }
      .hint { margin: 6px 0; color: var(--muted); font-size: 12px; }
      .word-preview { display: flex; flex-wrap: wrap; align-content: flex-start; gap: 4px 8px;
        min-height: 0; max-height: min(52vh, 26rem); overflow: auto; overflow-wrap: anywhere;
        margin-block: 8px; padding: 8px; border: 1px solid var(--line); border-radius: 8px; }
      .word-entry { display: inline-flex; align-items: center; gap: 2px; max-inline-size: 100%; }
      .word-entry > span { min-inline-size: 0; }
      .word-entry button { display: grid; place-items: center; flex: none; inline-size: 1.5rem; min-height: 1.5rem;
        padding: 0; border: 0; border-radius: 4px; background: transparent; font-size: 1.2em; line-height: 1; }
      .word-entry button:not(:disabled):hover { background: var(--raised); }
      .word-ignored > span { text-decoration: line-through; color: var(--muted); }
      button, input, select, textarea { font: inherit; color: inherit; }
      button { padding: 5px 11px; min-height: 30px; cursor: pointer; border-radius: 7px; border: 1px solid var(--line);
        background: var(--surface); font-weight: 500; }
      button:not(:disabled):hover { background: var(--raised); }
      button.primary { background: var(--accent); border-color: var(--accent); color: var(--on-accent); font-weight: 600; }
      button.primary:not(:disabled):hover { background: var(--accent); filter: brightness(1.08); }
      .actions > button.primary:only-child { flex: 1; min-height: 34px; }
      button.close { flex: none; inline-size: 28px; min-height: 28px; padding: 0; border: 0; border-radius: 50%;
        background: transparent; color: var(--muted); font-size: 18px; line-height: 1; }
      button:disabled { cursor: default; opacity: .55; }
      :focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
      label { display: block; margin-block: 8px; color: var(--muted); font-size: 12px; font-weight: 550; }
      label.check { display: flex; gap: 6px; align-items: center; color: var(--text); font-size: 13px; font-weight: 400; }
      label.check input { display: inline; width: auto; margin: 0; }
      input, select, textarea { display: block; width: 100%; margin-top: 4px; padding: 6px 8px; border: 1px solid var(--line);
        border-radius: 7px; background: var(--surface); color: var(--text); font-size: 13px; font-weight: 400; }
      textarea { resize: vertical; }
      .toast { right: 14px; bottom: 14px; display: flex; gap: 10px; align-items: center; padding: 9px 14px; border-radius: 10px;
        max-width: min(360px, calc(100vw - 28px)); }
      .toast button { flex: none; }
    `);
    shadow.adoptedStyleSheets = [sheet];
    languageName = new Intl.DisplayNames([navigator.language], { type: 'language' }).of(mode.language);
    const badge = node('div', '', shadow, { id: 'badge' });
    summary = node('span', `Reading · ${languageName}`, badge);
    restButton = button(badge, 'Mark the rest as known', () => { void offerRest(); });
    restButton.disabled = true;
    button(badge, 'Stop', async () => { try { await send('Stop'); } catch (error) { errorText(error); } });
    panel = node('section', '', shadow, { role: 'dialog', 'aria-label': 'Vocabulary', hidden: '' });
    toast = node('div', '', shadow, { class: 'toast' });
    live = node('output', '', toast, { role: 'status' });
    toastUndo = button(toast, 'Undo', () => {});
    toastUndo.hidden = true;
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
    video?.start({ mode, send });
    observer = new MutationObserver(changed);
    observer.observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true,
      attributeOldValue: true, attributeFilter: ['hidden', 'class', 'style', 'open', 'aria-hidden'] });
    schedule();
  }

  function keyboard(event) {
    if (event.key === 'Escape') close(true);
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
    timer = retryTimer = scrollTimer = statusTimer = undefined;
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
    version = null;
    order = model.replyOrder();
    selection = undefined;
    shown = false;
    host?.remove();
    host = panel = live = toast = toastUndo = summary = restButton = undefined;
    languageName = undefined;
  }

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id) return;
    if (message.type === 'neoankiReadingStart') { start(message.mode); respond(true); }
    if (message.type === 'neoankiReadingStop') { stop(); respond(true); }
  });
})();
