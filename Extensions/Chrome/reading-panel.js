// Reading Mode's panel building blocks: the elements its badge, word panel, composer, and toasts
// are made of, and their styles, inside the companion's closed shadow root. video-page.js builds
// its subtitle controls with the same `node`.
// A classic script: content scripts cannot import modules, so it publishes one global.
globalThis.NeoAnkiReadingPanel = (() => {
  // A `tag` element with `text` and `attributes`, appended to `parent` when there is one.
  function node(tag, text, parent, attributes = {}) {
    const element = document.createElement(tag);
    if (text) element.textContent = text;
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, value);
    parent?.append(element);
    return element;
  }

  function button(parent, title, action) {
    const control = node('button', title, parent, { type: 'button' });
    control.addEventListener('click', action);
    return control;
  }

  function closeButton(parent, action) {
    const control = button(parent, '×', action);
    control.className = 'close';
    control.title = 'Close';
    control.setAttribute('aria-label', 'Close');
    return control;
  }

  const css = `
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
  `;

  return { button, closeButton, css, node };
})();
