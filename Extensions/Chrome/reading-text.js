// Reading Mode's page text: which text it reads, grouped by block, the DOM positions of UTF-16
// offsets in a block, the blocks a mutation touched, and the block around a selection.
// A classic script: content scripts cannot import modules, so it publishes one global.
globalThis.NeoAnkiReadingText = (() => {
  // Text Reading Mode never reads: controls, code, hidden text, and the companion's own UI.
  const excluded = 'a,button,input,textarea,select,[contenteditable]:not([contenteditable="false"]),nav,script,style,noscript,svg,code,pre,[aria-hidden="true"],[hidden],[data-neoanki-ui]';
  const blocks = 'p,li,td,dd,dt,blockquote,h1,h2,h3,h4,h5,h6,article,section,div,main,body';
  // The lookup endpoint takes at most 100,000 UTF-16 code units of block context.
  const CONTEXT_CHARACTERS = 100000;

  // The nearest block element around `element` inside `root`, else `root`.
  function blockOf(element, root) {
    const nearest = element.closest(blocks);
    return nearest && root.contains(nearest) ? nearest : root;
  }

  // Visible text in `language` under `scope`, grouped by its nearest block element in `root`:
  // block → `{ text, parts: [{ node, start }] }`.
  function collect(scope, root, language) {
    const byBlock = new Map();
    const walker = document.createTreeWalker(scope, NodeFilter.SHOW_TEXT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const parent = node.parentElement;
      if (!parent || !node.data || parent.closest(excluded)) continue;
      const declared = parent.closest('[lang]');
      if (declared && declared !== document.documentElement
          && declared.lang.toLowerCase().split('-')[0] !== language.split('-')[0]) continue;
      if (!parent.getClientRects().length || getComputedStyle(parent).visibility === 'hidden') continue;
      const block = blockOf(parent, root);
      const group = byBlock.get(block) || { text: '', parts: [] };
      group.parts.push({ node, start: group.text.length });
      group.text += node.data;
      byBlock.set(block, group);
    }
    return byBlock;
  }

  // The text node and offset in it of block offset `offset`; at a boundary between two nodes, the
  // later node, or (`end`) the earlier one, so a range never starts or ends in a neighbour.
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

  // The DOM range of UTF-16 offsets `start`..`end` in a collected block.
  function makeRange(group, start, end) {
    const range = document.createRange();
    range.setStart(...point(group, start));
    range.setEnd(...point(group, end, true));
    return range;
  }

  // The block offset of a DOM position, when it is in one of the block's text nodes.
  function groupOffset(group, node, offset) {
    if (node.nodeType !== Node.TEXT_NODE) return undefined;
    const part = group.parts.find(value => value.node === node);
    return part ? part.start + offset : undefined;
  }

  // The block around a selection, as UTF-16 offsets, for the app to find its sentence. A very long
  // block is cut to a window around the selection. The worker makes it well formed.
  function blockContext(group, start, end) {
    if (!group || start === undefined || end === undefined || start > end) return undefined;
    let text = group.text, offset = 0;
    if (text.length > CONTEXT_CHARACTERS) {
      const margin = Math.max(0, Math.floor((CONTEXT_CHARACTERS - (end - start)) / 2));
      offset = Math.max(0, start - margin);
      text = text.slice(offset, Math.min(text.length, end + margin));
      if (text.length > CONTEXT_CHARACTERS) return undefined;
    }
    return { text, start: start - offset, end: end - offset };
  }

  // Whether a block collected again (`group`) reads exactly as before (`prior`), so its units still
  // stand. Attribute changes often collect a block again without changing what it shows.
  function unchanged(prior, group) {
    return prior?.text === group.text && prior.parts.length === group.parts.length
      && prior.parts.every((part, index) => part.node === group.parts[index].node && part.start === group.parts[index].start);
  }

  // Whether `element`, or an element above it up to `root`, is one of `scopes`.
  function within(element, scopes, root) {
    for (let value = element; value && value !== root.parentElement; value = value.parentElement) {
      if (scopes.has(value)) return true;
    }
    return false;
  }

  // How far a block (`rect`) is from the viewport: 0 on screen, otherwise pixels above or below it.
  function viewportDistance(rect) {
    return rect.bottom < 0 ? -rect.bottom : Math.max(0, rect.top - innerHeight);
  }

  // Adds to `dirty` the blocks under `root` that mutation `records` touched, outside `host` (the
  // companion's UI). Attribute changes (hidden, class, style, open, aria-hidden) can show or hide
  // text, so they collect the element's block again (`restyled`). Removed blocks aren't added;
  // `removedBlock` says one was removed, for the next pass to drop.
  function touch(records, root, host, dirty) {
    let restyled = false, removedBlock = false;
    const mark = node => {
      const element = node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement;
      if (element && root.contains(element)) dirty.add(blockOf(element, root));
    };
    for (const record of records) {
      if (record.type === 'attributes') {
        const target = record.target;
        if (host?.contains(target) || record.oldValue === target.getAttribute(record.attributeName)) continue;
        if (root.contains(target)) { dirty.add(blockOf(target, root)); restyled = true; }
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
    return { restyled, removedBlock };
  }

  return { blockContext, collect, excluded, groupOffset, makeRange, point, touch, unchanged, viewportDistance, within };
})();
