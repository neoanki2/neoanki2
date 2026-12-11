(() => {
  if (globalThis.neoankiReadingInstalled) return;
  globalThis.neoankiReadingInstalled = true;

  const model = globalThis.NeoAnkiReadingModel;
  const excluded = 'a,button,input,textarea,select,[contenteditable]:not([contenteditable="false"]),nav,script,style,noscript,svg,code,pre,[aria-hidden="true"],[hidden]';
  const blocks = 'p,li,td,dd,dt,blockquote,h1,h2,h3,h4,h5,h6,article,section,div,main,body';
  // Underlined states. Known and ignored words appear as ordinary text.
  const underlined = ['unassessed', 'unfamiliar', 'learning'];
  // Words segmented per pass, and milliseconds a pass may take: larger pages continue in later
  // tasks so the page keeps scrolling and painting while it is segmented.
  const passLimit = 20000, passMilliseconds = 40;
  const send = async (action, data) => {
    const reply = await chrome.runtime.sendMessage({ type: `neoankiReading${action}`, ...data });
    if (reply?.error) throw Object.assign(new Error(reply.error), { status: reply.status });
    return reply?.value;
  };

  let mode, host, panel, live, summary, restButton, observer, timer, refreshTimer, statusTimer, selection;
  let wordSegmenter, sentenceSegmenter, languageName, snapshot, root, stale;
  let offline = false, dictionary = false, formsRequest = null;
  // After a dictionary-forms failure, lookups pause until `formsRetryAt`, doubling up to 5 minutes.
  let formsRetryAt = 0, formsBackoff = 0;
  // `session` changes on every stop, so replies for an earlier session are dropped.
  let refreshGeneration = 0, session = 0, shown = false, phraseLimit = 1, layout = 0, restyled = false;
  let highlights = {}, phrases = new Set(), positions = new WeakMap(), groups = new WeakMap();
  // Block element → its segmented words. `pending` blocks are collected but not yet segmented;
  // `dirty` blocks changed and must be collected again. `restyled` means an attribute changed,
  // which can hide blocks that are still connected.
  const blockData = new Map(), pending = new Map(), dirty = new Set();
  // Dictionary forms by match key, for words the snapshot doesn't list. In Japanese, `spans` are
  // runs of segmenter pieces still to be asked about, which may join into one word.
  const forms = new Map(), asked = new Set(), spans = new Set();
  // Span key → the blocks whose pieces could join into it, so a span that turns out to be a word
  // redraws only those blocks.
  const spanBlocks = new Map();
  // Block → the span keys its pieces could form, so the blocks on screen are asked about first.
  const blockSpans = new Map();
  let japanese = false;
  // Hyphenated compounds (door-nail), by match key: `compounds` the dictionary knows, joined
  // into one word; `chains` still to be asked about, with the blocks they occur in.
  const compounds = new Set(), chains = new Map();
  // Words opened on this page; "Mark the rest as known" leaves them out.
  const touched = new Set();

  const keyOf = text => model.matchKey(text, mode.language);
  const stateOf = key => model.stateFor(snapshot, key, forms.get(key) || []);
  const wordCount = text => Array.from(wordSegmenter.segment(text)).filter(value => value.isWordLike).length;
  const mainRoot = () => document.querySelector('main, [role="main"]') || document.querySelector('article') || document.body;
  // Single-page apps can replace <main>; the next pass then collects the new root.
  const rootMoved = () => Boolean(root) && (!root.isConnected || mainRoot() !== root);
  // A panel's reply still belongs to this page's Reading Mode, and its snapshot.
  const current = picked => Boolean(snapshot) && picked?.session === session;
  function* occurrences() { for (const { words } of blockData.values()) yield* words; }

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
      groups.set(node, group);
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

  function setState(word, state) {
    if (word.state === state) return;
    highlights[word.state]?.delete(word.range);
    word.state = state;
    highlights[state]?.add(word.range);
  }

  function forget(block) {
    for (const word of blockData.get(block)?.words || []) highlights[word.state]?.delete(word.range);
    blockData.delete(block);
    blockSpans.delete(block);
  }

  // Japanese pieces of the segmenter, joined into dictionary words once the pack has resolved
  // the spans they could form (`model.japaneseWords`). Other languages keep the segmenter's words.
  function wordsOf(text, block) {
    const pieces = Array.from(wordSegmenter.segment(text)).filter(value => value.isWordLike);
    if (!japanese) {
      for (const chain of model.hyphenChains(pieces, text)) {
        const key = keyOf(chain.text);
        if (compounds.has(key) || forms.has(key)) continue;
        if (!chains.has(key)) chains.set(key, new Set());
        chains.get(key).add(block);
      }
      return model.joinCompounds(pieces, text, value => compounds.has(keyOf(value)));
    }
    const own = new Set();
    blockSpans.set(block, own);
    for (const span of model.japaneseSpans(pieces)) {
      const key = keyOf(span);
      if (forms.has(key)) continue;
      own.add(key);
      if (!asked.has(key)) spans.add(key);
      if (!spanBlocks.has(key)) spanBlocks.set(key, new Set());
      spanBlocks.get(key).add(block);
    }
    return model.japaneseWords(pieces, text => forms.get(keyOf(text)),
      text => Boolean(snapshot) && Object.hasOwn(snapshot.expressions, keyOf(text)));
  }

  // Split one block into words and tracked phrases. Returns the number of segments it read.
  function segment(block, group) {
    forget(block);
    stale?.delete(block);
    const tokens = wordsOf(group.text, block);
    const words = [];
    for (const part of group.parts) positions.set(part.node, []);
    let first = 0;
    for (let index = 0; index < tokens.length; index++) {
      const head = tokens[index];
      let last = head;
      for (let candidate = Math.min(tokens.length - 1, index + phraseLimit - 1); candidate > index; candidate--) {
        const tail = tokens[candidate];
        if (phrases.has(keyOf(group.text.slice(head.index, tail.index + tail.segment.length)))) {
          last = tail;
          index = candidate;
          break;
        }
      }
      if (last === head && !model.isCountableWord(head, mode.language)) continue;
      const start = head.index, end = last.index + last.segment.length;
      const text = group.text.slice(start, end);
      const word = { key: keyOf(text), text, phrase: last !== head, range: makeRange(group, start, end) };
      setState(word, stateOf(word.key));
      words.push(word);
      while (first < group.parts.length && group.parts[first].start + group.parts[first].node.length <= start) first++;
      for (let next = first; next < group.parts.length && group.parts[next].start < end; next++) {
        const part = group.parts[next];
        positions.get(part.node).push({ word, lower: Math.max(0, start - part.start), upper: Math.min(part.node.length, end - part.start) });
      }
    }
    blockData.set(block, { words, text: group.text, parts: group.parts, layout });
    return tokens.length;
  }

  // Whether a collected block reads exactly as when it was segmented, so its words still stand.
  // Attribute changes often collect a block again without changing what it shows.
  function unchanged(block, group) {
    const prior = blockData.get(block);
    return prior?.layout === layout && prior.text === group.text && prior.parts.length === group.parts.length
      && prior.parts.every((part, index) => part.node === group.parts[index].node && part.start === group.parts[index].start);
  }

  // Whether `block` is `scope` or inside one of `scopes`.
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

  // Redraw changed blocks, at most `passLimit` words per task. Returns whether work remains.
  function work() {
    clearTimeout(timer);
    timer = undefined;
    if (!mode || !snapshot) return false;
    const nextRoot = mainRoot();
    if (!nextRoot) return false;
    if (nextRoot !== root || !root.isConnected) {
      for (const block of [...blockData.keys()]) forget(block);
      root = nextRoot;
      stale = undefined;
      pending.clear();
      dirty.clear();
      dirty.add(root);
    }
    const seen = new Set();
    for (const scope of dirty) {
      if (!scope.isConnected || hasDirtyAncestor(scope)) continue;
      const collected = collect(scope);
      if (!collected.has(scope)) forget(scope);
      for (const [block, group] of collected) { pending.set(block, group); seen.add(block); }
    }
    // Blocks on screen are segmented first, then the nearest, even when the page opened scrolled
    // down a long text: their words are asked about and joined before the rest of the page.
    // Measured before any block is redrawn, so the page is laid out once.
    const distance = new Map([...pending.keys()].map(block => [block, viewportDistance(block)]));
    if (pending.size > 1) {
      const ordered = model.nearestFirst([...pending], ([block]) => distance.get(block));
      pending.clear();
      for (const [block, group] of ordered) pending.set(block, group);
    }
    // A block hidden by an attribute change is still connected but no longer collected.
    if (restyled) {
      for (const block of [...blockData.keys()]) {
        if (!seen.has(block) && within(block, dirty)) { forget(block); pending.delete(block); }
      }
      restyled = false;
    }
    dirty.clear();
    for (const block of [...blockData.keys()]) if (!block.isConnected) forget(block);
    let budget = passLimit, onScreen = false;
    const deadline = performance.now() + passMilliseconds;
    for (const [block, group] of pending) {
      // A pass that segmented the screen ends there, so its words are asked about before the
      // rest of the page is segmented again.
      if (onScreen && distance.get(block) > 0) break;
      // The screen is segmented in one pass; the rest of the page in passes of a few milliseconds.
      if (distance.get(block) > 0 && performance.now() >= deadline) break;
      pending.delete(block);
      if (unchanged(block, group)) { stale?.delete(block); continue; }
      onScreen ||= distance.get(block) === 0;
      budget -= segment(block, group);
      if (budget <= 0) break;
    }
    if (!pending.size && stale) {
      for (const block of stale) forget(block);
      stale = undefined;
    }
    updateBadge();
    // Forms are asked for as soon as the first blocks are segmented, not after the whole page.
    void resolveForms();
    if (pending.size || dirty.size) { schedule(); return true; }
    return false;
  }

  // Segment the whole page again. Old underlines stay until each block is redrawn.
  function redrawAll() {
    layout++;
    if (root) {
      stale = new Set(blockData.keys());
      dirty.add(root);
    }
    pending.clear();
    clearTimeout(timer);
    timer = undefined;
    schedule();
  }

  // Segment `blocks` again, as after a change to their text. Returns whether any is still shown.
  function redrawBlocks(blocks) {
    let any = false;
    for (const block of blocks) {
      const data = blockData.get(block);
      if (!data || !block.isConnected) continue;
      data.layout = -1;
      dirty.add(block);
      any = true;
    }
    if (any) schedule();
    return any;
  }

  // Recompute states without segmenting again, after a judgment or new dictionary forms (only
  // the words whose match keys are in `keys`, when given).
  function restate(keys) {
    for (const word of occurrences()) if (!keys || keys.has(word.key)) setState(word, stateOf(word.key));
    updateBadge();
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

  // Tracked phrases from the snapshot, matched before single words. Returns whether they changed.
  function updatePhrases() {
    const next = new Set();
    let limit = 1;
    // In languages written with spaces, a run of letters is one word; skip segmenting it.
    const spaced = !['ja', 'zh', 'th', 'lo', 'km', 'my'].includes(model.primaryLanguage(mode.language));
    for (const key of Object.keys(snapshot.expressions)) {
      if (spaced && /^[\p{L}\p{M}]+$/u.test(key)) continue;
      const length = wordCount(key);
      if (length < 2) continue;
      next.add(key);
      limit = Math.max(limit, Math.min(32, length));
    }
    const same = next.size === phrases.size && [...next].every(key => phrases.has(key));
    phrases = next;
    phraseLimit = limit;
    return !same;
  }

  // Apply a change locally until the next snapshot arrives.
  function setLocal(key, state) {
    if (!snapshot) return;
    if (state) snapshot.expressions[key] = state;
    else delete snapshot.expressions[key];
    const length = wordCount(key);
    if (length > 1 && !phrases.has(key)) {
      phrases.add(key);
      phraseLimit = Math.max(phraseLimit, Math.min(32, length));
      // A judged Japanese word changes how only the blocks that contain it join their pieces.
      if (!japanese) return redrawAll();
      restate();
      redrawBlocks([...blockData].filter(([, data]) => keyOf(data.text).includes(key)).map(([block]) => block));
    } else restate();
  }

  // How far `block` is from the viewport: 0 on screen, otherwise pixels above or below it.
  function viewportDistance(block) {
    const rect = block.getBoundingClientRect();
    return rect.bottom < 0 ? -rect.bottom : Math.max(0, rect.top - innerHeight);
  }

  // Segmented blocks from the nearest to the viewport to the farthest.
  function byViewport() {
    return model.nearestFirst([...blockData.keys()], viewportDistance);
  }

  // Ask the pack for the dictionary forms of words the snapshot doesn't list, and of the spans
  // Japanese pieces could form, starting with the blocks on screen. The screen is asked in several
  // batches at once, from its top down, and each answer is shown as it arrives.
  function resolveForms() {
    if (!dictionary || formsRequest || !snapshot || Date.now() < formsRetryAt) return formsRequest;
    const blocks = byViewport().map(block => {
      const rect = block.getBoundingClientRect();
      return {
        visible: rect.bottom >= 0 && rect.top <= innerHeight, top: rect.top,
        words: blockData.get(block).words.filter(word => !word.phrase && !Object.hasOwn(snapshot.expressions, word.key))
          .map(word => word.key),
        spans: [...(blockSpans.get(block) || [])],
      };
    });
    const open = key => !forms.has(key) && !asked.has(key);
    // The worker answers at most 20,000 words a message.
    const { batches, screen } = model.formsBatch(blocks, open, { page: 20000 });
    const last = () => batches.at(-1) ?? (batches.push([]), batches[0]);
    // Spans whose blocks are gone are still asked about, after the page's own.
    if (!screen) {
      const words = last(), chosen = new Set(words);
      for (const key of spans) {
        if (words.length >= 20000) break;
        if (!open(key)) spans.delete(key);
        else if (!chosen.has(key)) words.push(key);
      }
    }
    // Hyphenated compounds are asked about by every spelling a dictionary may list them under.
    const compoundsAsked = new Map();
    for (const [key, blocksOf] of chains) {
      const words = last();
      if (words.length >= 20000) break;
      const spellings = [...new Set([key, ...model.compoundSpellings(key, mode.language).map(keyOf)])];
      compoundsAsked.set(key, { spellings, blocks: blocksOf });
      chains.delete(key);
      for (const spelling of spellings) if (open(spelling) && !words.includes(spelling)) words.push(spelling);
    }
    const sent = batches.filter(words => words.length);
    for (const key of sent.flat()) { asked.add(key); spans.delete(key); }
    if (!sent.length) return null;
    const requested = session;
    let failed = false;
    const answers = sent.map((words, index) => send('Forms', { words }).then(result => {
      if (requested !== session || !mode) return;
      const joined = new Set();
      for (const word of words) {
        forms.set(word, model.formsIn(result, word));
        // Spans inside one segmenter piece (まって in まっていた) count too: kana pieces split.
        if (japanese && forms.get(word).length > 0) {
          for (const block of spanBlocks.get(word) || []) joined.add(block);
        }
        spanBlocks.delete(word);
      }
      // A compound the dictionary knows under one of its spellings joins into one word with
      // that spelling's forms (door-nail: doornail); otherwise its parts stay apart.
      const answered = new Set(words);
      if (index === sent.length - 1) {
        for (const [key, { spellings, blocks: blocksOf }] of compoundsAsked) {
          const found = spellings.map(spelling => forms.get(spelling) || []).find(value => value.length);
          if (!found) continue;
          compounds.add(key);
          forms.set(key, found);
          answered.add(key);
          for (const block of blocksOf) joined.add(block);
        }
        compoundsAsked.clear();
      }
      restate(answered);
      // Pieces that turned out to form a word are joined when their blocks are segmented again,
      // those on screen first.
      if (joined.size) redrawBlocks(byViewport().filter(block => joined.has(block)));
    }, () => {
      // Until a later refresh succeeds, Reading Mode matches exact spellings only.
      if (requested !== session) return;
      failed = true;
      for (const word of words) {
        asked.delete(word);
        if (japanese) spans.add(word);
      }
    }));
    formsRequest = Promise.all(answers).then(() => {
      if (requested !== session) return;
      formsRequest = null;
      if (failed) {
        for (const [key, { blocks: blocksOf }] of compoundsAsked) chains.set(key, blocksOf);
        formsBackoff = Math.min(formsBackoff * 2 || 30000, 300000);
        formsRetryAt = Date.now() + formsBackoff;
        return;
      }
      formsBackoff = 0;
      // Blocks still to be segmented again ask about their new spans when they are.
      if (mode && !dirty.size && !pending.size) return resolveForms();
    });
    return formsRequest;
  }

  function lemmaFor(key, options) {
    if (options?.lemma) return options.lemma;
    if (options?.otherCapitalization) return undefined;
    const resolved = forms.get(key);
    // Japanese forms come best first; the first is the word's dictionary form. A form that is
    // the word itself in other capitals (it: IT) is not a lemma.
    const lemma = resolved?.length === 1 || (japanese && resolved?.length) ? resolved[0] : undefined;
    return lemma !== undefined && keyOf(lemma) === key && lemma !== lemma.toLowerCase() ? undefined : lemma;
  }

  function updateBadge() {
    if (!summary) return;
    const result = model.coverage(occurrences());
    const parts = [`Reading · ${languageName}`];
    if (result.percent !== null) parts.push(`${result.percent}% known`, `${result.newWords.toLocaleString()} new`);
    if (offline) parts.push('NeoAnki2 is not running — showing saved words');
    summary.textContent = parts.join(' · ');
    restButton.disabled = offline || !result.newWords || Boolean(selection?.pending);
  }

  function groupOffset(group, node, offset) {
    if (node.nodeType !== Node.TEXT_NODE) return undefined;
    const part = group.parts.find(value => value.node === node);
    return part ? part.start + offset : undefined;
  }

  function captureFrom(range) {
    const group = groups.get(range.startContainer);
    const expression = range.toString().trim();
    if (!expression || expression.length > 250) return null;
    const start = group && groupOffset(group, range.startContainer, range.startOffset);
    const end = group && groupOffset(group, range.endContainer, range.endOffset);
    const context = start !== undefined && end !== undefined
      ? Array.from(sentenceSegmenter.segment(group.text)).find(value => start >= value.index && end <= value.index + value.segment.length)
      : null;
    const sentence = context?.segment?.trim() || '';
    // A capitalized word that starts its sentence (He, Do) may be an ordinary lowercase word.
    const initial = Boolean(context) && model.startsSentence(context.segment.slice(0, start - context.index));
    let occurrence = 0;
    if (context) {
      const prefix = context.segment.slice(0, start - context.index).toLocaleLowerCase(mode.language);
      const sought = expression.toLocaleLowerCase(mode.language);
      const starts = new Set(Array.from(wordSegmenter.segment(prefix), part => part.index));
      for (let match = prefix.indexOf(sought); match >= 0; match = prefix.indexOf(sought, match + sought.length)) {
        if (starts.has(match) && (match + sought.length === prefix.length || starts.has(match + sought.length))) occurrence++;
      }
    }
    // Up to 32 characters around the word, so a card's source can find this passage again.
    const collapse = value => value.replace(/\s+/g, ' ');
    const prefix = start !== undefined ? collapse(group.text.slice(0, start)).trimStart().slice(-32) : '';
    const suffix = end !== undefined ? collapse(group.text.slice(end)).trimEnd().slice(0, 32) : '';
    return { expression, sentence, occurrence, prefix, suffix, initial, rect: range.getBoundingClientRect() };
  }

  // Click an underlined word to open it. Known and ignored words open with Option/Alt-click,
  // so an ordinary click on them still selects text.
  function findSelection(event) {
    if (!event.isTrusted || !mode || !snapshot || host?.contains(event.target) || event.composedPath().includes(host)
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
      const capture = captureFrom(hit.word.range);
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

  function errorText(error) {
    clearTimeout(statusTimer);
    if (live) live.textContent = error.message;
  }

  function announce(message) {
    clearTimeout(statusTimer);
    if (!live) return;
    live.textContent = message;
    statusTimer = setTimeout(() => { if (live) live.textContent = ''; }, 4000);
  }

  // Cheap when nothing changed: the worker answers from its cache after a one-line check.
  async function refresh() {
    const generation = ++refreshGeneration;
    clearTimeout(refreshTimer);
    try {
      const result = await send('Snapshot', { since: snapshot?.version });
      if (!mode || generation !== refreshGeneration) return;
      offline = result.offline;
      dictionary = result.dictionary;
      if (!result.unchanged) {
        const fresh = result.snapshot;
        snapshot = { ...fresh, expressions: model.record(fresh.expressions), lemmas: model.record(fresh.lemmas) };
        if (updatePhrases() || !root) redrawAll();
        else restate();
      } else updateBadge();
      if (rootMoved()) schedule();
      void resolveForms();
    } catch (error) {
      if (!mode || generation !== refreshGeneration) return;
      errorText(error);
    }
  }

  function refreshSoon() {
    clearTimeout(refreshTimer);
    refreshTimer = setTimeout(refresh, 1500);
  }

  function close(restoreFocus = false) {
    if (!shown || (restoreFocus && selection?.pending)) return;
    const before = selection?.focus;
    panel.hidden = true;
    selection = undefined;
    shown = false;
    updateBadge();
    if (restoreFocus) before?.focus?.({ preventScroll: true });
  }

  function touch(text) {
    touched.add(keyOf(text));
    for (const part of wordSegmenter.segment(text)) if (part.isWordLike) touched.add(keyOf(part.segment));
  }

  async function open(capture) {
    if (selection?.pending) return;
    live.textContent = '';
    touch(capture.expression);
    const picked = { ...capture, match: keyOf(capture.expression), focus: document.activeElement, session,
      undo: undefined, options: null, rows: null, pending: false, key: crypto.randomUUID() };
    selection = picked;
    shown = true;
    panel.hidden = false;
    renderPanel();
    void loadDetails(picked);
    try {
      picked.options = await send('Options', { expression: picked.expression, initial: picked.initial === true });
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
      applyRows(picked);
      if (!picked.pending && !picked.composing) renderPanel();
    } catch (error) {
      if (selection === picked && picked.detailsRequest === request) errorText(error);
    }
  }

  // The rows' combined state is the truth for this spelling; correct the page if it differs.
  function applyRows(picked) {
    if (!current(picked)) return;
    const state = picked.rows.find(row => row.expressionState)?.expressionState;
    if (state !== model.lookup(snapshot.expressions, picked.match)) setLocal(picked.match, state);
  }

  function positionPanel() {
    if (!selection) return;
    const rect = selection.kind === 'rest' ? restButton.getBoundingClientRect() : selection.rect;
    const width = panel.offsetWidth;
    const height = panel.offsetHeight;
    const top = rect.bottom + height + 8 <= innerHeight ? rect.bottom + 8 : rect.top - height - 8;
    panel.style.left = Math.max(8, Math.min(rect.left, innerWidth - width - 8)) + 'px';
    panel.style.top = Math.max(8, Math.min(top, innerHeight - height - 8)) + 'px';
  }

  function renderPanel({ focus = false } = {}) {
    const picked = selection;
    if (!picked) return;
    panel.classList.toggle('bulk-panel', picked.kind === 'rest');
    if (picked.kind === 'rest') { renderRest(focus); return; }
    // Keep action buttons mounted while background results arrive so a click or keyboard focus isn't lost.
    if (!picked.controls?.mark.isConnected) {
      panel.replaceChildren();
      const termLine = node('div', '', panel, { class: 'top' });
      node('strong', picked.expression, termLine, { id: 'word', lang: mode.language });
      button(termLine, 'Close', () => close(true));
      const label = node('label', 'Meaning', panel);
      const choices = node('select', '', label);
      choices.addEventListener('change', () => {
        picked.choice = choices.value === '' ? undefined : Number(choices.value);
        renderPanel();
      });
      const definition = node('p', '', panel, { class: 'definition' });
      const note = node('p', '', panel, { class: 'hint' });
      const status = node('div', '', panel, { class: 'status' });
      const cloze = node('div', 'Cloze recall', panel);
      const actions = node('div', '', panel, { class: 'actions' });
      // Reading judgments apply to the word as a whole; only a card set needs a meaning.
      const mark = button(actions, '', () => {
        void judge(picked.controls.known ? 'unfamiliar' : 'known');
      });
      const ignore = button(actions, 'Ignore', () => { void judge('ignored'); });
      const undo = button(actions, 'Undo', () => { void judge(); });
      const history = button(actions, 'Use review history', () => { void judge('reviewHistory'); });
      const card = button(actions, 'Create card', () => { void openCreator(); });
      const create = button(actions, 'Create card set', () => { void showComposer(); });
      const hint = node('p', 'Choose a meaning to create a card set.', panel, { class: 'hint' });
      picked.controls = { label, choices, definition, note, status, cloze, mark, ignore, undo, history, card, create, hint };
    }
    const controls = picked.controls;
    const meanings = picked.options?.meanings || [];
    // Function words (a, he, will) and words found only in other capitals (it: IT) show a note
    // and offer the dictionary's meanings only by choice.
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
    controls.definition.textContent = gloss?.meaning || note || 'No definition found. You can enter one in the card set.';
    controls.definition.lang = gloss?.meaning ? gloss.language || '' : '';
    controls.note.hidden = !(gloss?.meaning && note);
    controls.note.textContent = gloss?.meaning && note ? note : '';

    const info = model.describe(picked.rows || [], stateOf(picked.match));
    controls.status.textContent = [info.label, picked.rows && info.detail].filter(Boolean).join(' — ');
    controls.cloze.hidden = !info.clozeMature;
    controls.known = info.state === 'known';
    controls.mark.textContent = controls.known ? 'Remove from Known' : 'I know this';
    controls.mark.disabled = picked.pending;
    controls.ignore.hidden = info.state === 'ignored';
    controls.ignore.disabled = picked.pending;
    controls.undo.hidden = !picked.undo;
    controls.undo.disabled = picked.pending;
    controls.history.hidden = !info.explicit;
    controls.history.disabled = picked.pending;
    const unresolved = automatic && meanings.length > 1 && picked.choice === undefined;
    controls.card.disabled = picked.pending;
    controls.create.disabled = picked.pending || !picked.options || unresolved;
    controls.hint.hidden = !unresolved;
    positionPanel();
    if (focus) controls.mark.focus();
  }

  // The meaning shown for a word: the one chosen, else the first unless the meanings are
  // offered only by choice (`automatic: false`).
  function chosenGloss(picked) {
    const meanings = picked.options?.meanings || [];
    return picked.choice !== undefined ? meanings[picked.choice] : picked.options?.automatic === false ? undefined : meanings[0];
  }

  function termOf(picked, sense) {
    const lemma = lemmaFor(picked.match, picked.options);
    return { expression: picked.expression, ...(sense ? { sense } : {}), ...(lemma ? { lemma } : {}) };
  }

  const judged = {
    known: expression => `${expression} marked as known.`,
    unfamiliar: expression => `${expression} removed from Known.`,
    ignored: expression => `${expression} will be ignored.`,
    reviewHistory: expression => `${expression} now follows your reviews.`,
  };

  async function judge(judgment) {
    const picked = selection;
    if (!picked || picked.pending) return;
    picked.pending = true;
    renderPanel();
    try {
      if (judgment) {
        // A one-word batch gives Undo the server's previous judgment even if panel details are still loading.
        const previousState = model.lookup(snapshot.expressions, picked.match);
        if (picked.retryJudgment?.entry.judgment !== judgment) {
          const term = termOf(picked);
          term.lemma ??= picked.rows?.find(row => !row.term.sense && row.term.lemma)?.term.lemma;
          picked.retryJudgment = { entry: { term, judgment }, key: crypto.randomUUID() };
        }
        const { entry, key } = picked.retryJudgment;
        const receipt = await send('Batch', { entries: [entry], keys: [key] });
        if (selection !== picked) return;
        picked.retryJudgment = undefined;
        picked.undo = receipt.recorded ? { batchIds: receipt.batchIds, keys: [crypto.randomUUID()], previousState } : undefined;
        const learning = judgment === 'unfamiliar' && picked.rows?.some(row => row.hasReviewedCards);
        setLocal(picked.match, judgment === 'reviewHistory' ? undefined : learning ? 'learning' : judgment);
        announce(judged[judgment](picked.expression));
      } else {
        const { batchIds, keys, previousState } = picked.undo;
        const result = await send('UndoBatches', { batchIds, keys });
        if (selection !== picked) return;
        picked.undo = undefined;
        if (result.recorded) setLocal(picked.match, previousState);
        announce(result.recorded ? 'Undone.' : 'The word changed after you marked it.');
      }
      picked.rows = null;
      refreshGeneration++;
      void loadDetails(picked);
      refreshSoon();
    } catch (error) {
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

  // "Mark the rest as known": every unassessed word on the page that you didn't open.
  async function offerRest() {
    if (selection?.pending || !snapshot) return;
    const picked = { kind: 'rest', focus: document.activeElement, pending: true, session };
    selection = picked;
    shown = true;
    panel.hidden = false;
    renderPanel();
    while (work());
    // Wait for dictionary forms, which may show that a word is already known or being learned.
    while (formsRequest) await formsRequest;
    if (selection !== picked) return;
    picked.entries = model.restOfPage(occurrences(), { language: mode.language, touched,
      formsOf: key => forms.get(key), lemmaOf: key => lemmaFor(key) });
    picked.keys = model.chunks(picked.entries).map(() => crypto.randomUUID());
    picked.pending = false;
    renderPanel({ focus: true });
  }

  function renderRest(focus) {
    const picked = selection;
    panel.replaceChildren();
    const top = node('div', '', panel, { class: 'top' });
    node('strong', 'Mark the rest as known', top);
    button(top, 'Close', () => close(true));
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
        toggle.disabled = Boolean(picked.previous);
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
        primary.textContent = picked.pending ? 'Saving…' : picked.previous ? 'Retry save' : ignoredCount ? 'Apply changes' : 'Mark as known';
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
    // The states to restore on Undo, read before the batch can change them (a retry keeps the first).
    picked.previous ||= new Map(picked.entries.map(entry => [entry.key, model.lookup(snapshot.expressions, entry.key)]));
    renderPanel();
    try {
      const receipt = await send('Batch', { entries: picked.entries.map(({ term, judgment }) => ({ term, judgment })), keys: picked.keys });
      picked.receipt = receipt;
      picked.undoKeys = receipt.batchIds.map(() => crypto.randomUUID());
      if (!current(picked)) return;
      for (const entry of picked.entries) snapshot.expressions[entry.key] = entry.judgment;
      const changed = `${receipt.recorded.toLocaleString()} ${receipt.recorded === 1 ? 'word' : 'words'}`;
      picked.resultMessage = picked.entries.some(entry => entry.judgment === 'ignored')
        ? `Updated ${changed}.` : `Marked ${changed} as known.`;
      restate();
      refreshSoon();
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
      for (const [key, state] of picked.previous) {
        if (state) snapshot.expressions[key] = state;
        else delete snapshot.expressions[key];
      }
      restate();
      refreshSoon();
      announce('Undone. Those words are unassessed again.');
      picked.pending = false;
      close(true);
    } catch (error) { errorText(error); }
    finally {
      picked.pending = false;
      if (selection === picked) renderPanel({ focus: true });
    }
  }

  // Opens the Card Creator with this word, its sentence, and the meaning chosen here. Without a
  // chosen meaning, the creator looks one up itself.
  async function openCreator() {
    const picked = selection;
    if (!picked || picked.pending) return;
    const meanings = picked.options?.meanings || [];
    const unresolved = picked.options?.automatic !== false && meanings.length > 1 && picked.choice === undefined;
    const meaning = unresolved ? '' : chosenGloss(picked)?.meaning || '';
    close();
    try {
      await send('OpenCreator', { text: picked.expression, sentence: picked.sentence, prefix: picked.prefix,
        suffix: picked.suffix, meaning });
    } catch (error) { errorText(error); }
  }

  async function showComposer() {
    const picked = selection;
    if (!picked || picked.pending) return;
    picked.composing = true;
    panel.replaceChildren();
    const top = node('div', '', panel, { class: 'top' });
    node('strong', 'Create card set', top);
    const back = button(top, 'Back', () => { picked.composing = false; renderPanel(); });
    const form = node('form', '', panel);
    const gloss = chosenGloss(picked);
    const meaning = node('input', '', node('label', 'Meaning', form), { required: '', maxlength: '1000' });
    const meaningLanguage = node('input', '', node('label', 'Meaning language', form), { required: '' });
    const sentence = node('textarea', '', node('label', 'Example sentence', form), { rows: '3', required: '', maxlength: '2000' });
    const deck = node('select', '', node('label', 'Deck', form));
    const decks = picked.options?.decks || [];
    deck.add(new Option('Unassigned', ''));
    for (const value of decks) deck.add(new Option(value.name, value.id));
    if (decks.some(value => value.id === picked.options.lastDeck)) deck.value = picked.options.lastDeck;
    deck.addEventListener('change', () => {
      picked.options.lastDeck = deck.value;
      void send('RememberDeck', { deckID: deck.value }).catch(errorText);
    });
    meaning.value = gloss?.meaning || '';
    meaningLanguage.value = gloss?.language || mode.meaningLanguage;
    const examples = (gloss?.examples || []).filter(example =>
      example.sentence.toLocaleLowerCase(mode.language).split(example.form.toLocaleLowerCase(mode.language)).length === 2 &&
      /\p{L}/u.test(example.sentence.replace(example.form, '')) &&
      keyOf(example.sentence) !== keyOf(picked.sentence));
    const pageSentence = /\p{L}/u.test(picked.sentence.replace(picked.expression, '')) ? picked.sentence : '';
    let readingExample = pageSentence ? null : examples[0];
    sentence.value = pageSentence || readingExample?.sentence || picked.sentence || '';
    const preview = node('p', '', form, { class: 'status', 'aria-live': 'polite' });
    const hint = node('p', '', form, { class: 'hint' });
    node('button', 'Create card set', form, { type: 'submit', class: 'primary' });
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
        dictionarySources: [...new Set([readingExample?.source, second?.source].filter(Boolean))] };
      back.disabled = true;
      for (const field of form.elements) field.disabled = true;
      try {
        await send('Create', { draft, key: picked.key });
        await refresh();
        announce('Vocabulary card set added.');
        picked.pending = false;
        if (selection === picked) close(true);
      } catch (error) { errorText(error); }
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
    if (mode) { void refresh(); return; }
    mode = next;
    wordSegmenter = new Intl.Segmenter(mode.language, { granularity: 'word' });
    japanese = model.primaryLanguage(mode.language) === 'ja';
    sentenceSegmenter = new Intl.Segmenter(mode.language, { granularity: 'sentence' });
    host = document.createElement('div');
    const shadow = host.attachShadow({ mode: 'closed' });
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(`
      :host { all: initial; color-scheme: light dark; }
      div, section, p, label, button, input, select, textarea { box-sizing: border-box; }
      #badge, section, output { position: fixed; z-index: 2147483647; font: 14px system-ui; color: CanvasText; background: Canvas; }
      #badge { right: 12px; top: 12px; max-width: min(460px, calc(100vw - 24px)); display: flex; flex-wrap: wrap; gap: 6px; align-items: center; padding: 7px 9px; border: 1px solid GrayText; border-radius: 7px; }
      section { width: min(340px, calc(100vw - 16px)); max-height: min(72vh, 460px); overflow: auto; padding: 14px; border: 1px solid GrayText; border-radius: 10px; box-shadow: 0 6px 24px #0003; }
      section.bulk-panel { width: min(640px, calc(100vw - 16px)); max-height: min(84vh, 620px); }
      section.bulk-panel:not([hidden]) { display: flex; flex-direction: column; }
      .bulk-panel > :not(.word-preview) { flex: none; }
      [hidden], output:empty { display: none; }
      .top, .actions { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
      .top { justify-content: space-between; overflow-wrap: anywhere; }
      .status { margin-block: 8px; line-height: 1.4; white-space: pre-wrap; }
      .definition { margin-block: 8px; line-height: 1.4; overflow-wrap: anywhere; }
      .word-preview { display: flex; flex-wrap: wrap; align-content: flex-start; gap: 4px 8px;
        min-height: 0; max-height: min(52vh, 26rem); overflow: auto; overflow-wrap: anywhere;
        margin-block: 8px; padding: 8px; border: 1px solid GrayText; border-radius: 6px; }
      .word-entry { display: inline-flex; align-items: center; gap: 2px; max-inline-size: 100%; }
      .word-entry > span { min-inline-size: 0; }
      .word-entry button { display: grid; place-items: center; flex: none; inline-size: 1.5rem; min-height: 1.5rem;
        padding: 0; border: 0; border-radius: 4px; background: transparent; font-size: 1.2em; line-height: 1; }
      .word-entry button:not(:disabled):hover { background: color-mix(in srgb, currentColor 12%, transparent); }
      .word-ignored > span { text-decoration: line-through; }
      .hint { color: GrayText; font-size: 12px; line-height: 1.4; }
      button, input, select, textarea { font: inherit; color: inherit; }
      button { padding: 4px 8px; min-height: 30px; cursor: pointer; }
      button:disabled { cursor: default; }
      label { display: block; margin-block: 9px; }
      input, select, textarea { display: block; width: 100%; margin-top: 3px; }
      output { right: 12px; bottom: 12px; padding: 8px 12px; border: 1px solid GrayText; border-radius: 7px; max-width: min(360px, calc(100vw - 24px)); }
    `);
    shadow.adoptedStyleSheets = [sheet];
    languageName = new Intl.DisplayNames([navigator.language], { type: 'language' }).of(mode.language);
    const badge = node('div', '', shadow, { id: 'badge' });
    summary = node('span', `Reading · ${languageName}`, badge);
    restButton = button(badge, 'Mark the rest as known', () => { void offerRest(); });
    restButton.disabled = true;
    button(badge, 'Stop', async () => { try { await send('Stop'); } catch (error) { errorText(error); } });
    panel = node('section', '', shadow, { role: 'dialog', 'aria-label': 'Vocabulary', hidden: '' });
    live = node('output', '', shadow, { role: 'status' });
    document.documentElement.append(host);
    for (const state of underlined) {
      highlights[state] = new Highlight();
      CSS.highlights.set(`neoanki-${state}`, highlights[state]);
    }
    document.addEventListener('pointerup', findSelection);
    document.addEventListener('keyup', keyboard);
    window.addEventListener('focus', refresh);
    window.addEventListener('resize', positionPanel);
    observer = new MutationObserver(changed);
    observer.observe(document.body, { subtree: true, childList: true, characterData: true, attributes: true,
      attributeOldValue: true, attributeFilter: ['hidden', 'class', 'style', 'open', 'aria-hidden'] });
    void refresh();
  }

  function keyboard(event) {
    if (event.key === 'Escape') close(true);
    if (event.shiftKey && (event.key.startsWith('Arrow') || event.key === 'Home' || event.key === 'End')) findSelection(event);
  }

  // Leaves nothing from this session behind: a later start, perhaps in another language, begins
  // fresh, and no Range keeps the page's nodes alive.
  function stop() {
    close();
    mode = undefined;
    snapshot = undefined;
    root = undefined;
    stale = undefined;
    refreshGeneration++;
    session++;
    clearTimeout(timer);
    clearTimeout(refreshTimer);
    clearTimeout(statusTimer);
    timer = refreshTimer = statusTimer = undefined;
    observer?.disconnect();
    observer = undefined;
    document.removeEventListener('pointerup', findSelection);
    document.removeEventListener('keyup', keyboard);
    window.removeEventListener('focus', refresh);
    window.removeEventListener('resize', positionPanel);
    for (const state of underlined) CSS.highlights?.delete(`neoanki-${state}`);
    highlights = {};
    blockData.clear();
    pending.clear();
    dirty.clear();
    forms.clear();
    asked.clear();
    spans.clear();
    spanBlocks.clear();
    blockSpans.clear();
    compounds.clear();
    chains.clear();
    japanese = false;
    touched.clear();
    positions = new WeakMap();
    groups = new WeakMap();
    phrases = new Set();
    phraseLimit = 1;
    layout = 0;
    restyled = false;
    offline = dictionary = false;
    formsRequest = null;
    formsRetryAt = formsBackoff = 0;
    selection = undefined;
    shown = false;
    host?.remove();
    host = panel = live = summary = restButton = undefined;
    wordSegmenter = sentenceSegmenter = languageName = undefined;
  }

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id) return;
    if (message.type === 'neoankiReadingStart') { start(message.mode); respond(true); }
    if (message.type === 'neoankiReadingStop') { stop(); respond(true); }
  });
})();
