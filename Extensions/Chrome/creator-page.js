// In-page Card Creator panel and confirmation. Runs in the extension's
// isolated world inside a closed shadow root; it holds no credentials and
// sends only the learner's choices to the service worker.
(() => {
  if (globalThis.neoankiCreatorInstalled) return;
  globalThis.neoankiCreatorInstalled = true;

  const ROLES = [['selection', 'Selection'], ['sentence', 'Sentence'], ['meaning', 'Meaning'], ['notes', 'Notes']];
  const send = async (action, data = {}) => {
    const reply = await chrome.runtime.sendMessage({ type: `neoankiCreator${action}`, ...data });
    if (reply?.error) {
      throw Object.assign(new Error(reply.error), { retryable: reply.retryable, status: reply.status, pendingId: reply.pendingId });
    }
    return reply?.value;
  };

  let host, shadow, panel, toast, toastTimer, view, mapping, busy = false;

  function node(tag, text, parent, attributes = {}) {
    const element = document.createElement(tag);
    if (text) element.textContent = text;
    for (const [name, value] of Object.entries(attributes)) element.setAttribute(name, value);
    parent?.append(element);
    return element;
  }

  function button(parent, label, action, attributes = {}) {
    const element = node('button', label, parent, { type: 'button', ...attributes });
    element.addEventListener('click', action);
    return element;
  }

  function mount() {
    if (host?.isConnected) return;
    host = document.createElement('neoanki-card-creator');
    shadow = host.attachShadow({ mode: 'closed' });
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(`
      :host { all: initial; color-scheme: light dark; }
      * { box-sizing: border-box; }
      section, output { position: fixed; z-index: 2147483647; font: 14px system-ui; color: CanvasText; background: Canvas; }
      section { right: 12px; bottom: 12px; width: min(380px, calc(100vw - 24px)); max-height: min(86vh, 640px); overflow: auto;
        padding: 14px; border: 1px solid GrayText; border-radius: 10px; box-shadow: 0 6px 24px #0003; }
      output { right: 12px; bottom: 12px; display: flex; flex-wrap: wrap; gap: 8px; align-items: center;
        padding: 8px 12px; border: 1px solid GrayText; border-radius: 8px; max-width: min(380px, calc(100vw - 24px)); }
      [hidden] { display: none !important; }
      h2 { font-size: 15px; margin: 0 0 8px; }
      label { display: block; margin-block: 8px; }
      textarea, select, input { display: block; width: 100%; margin-top: 3px; font: inherit; color: inherit; }
      textarea { resize: vertical; }
      button { font: inherit; padding: 4px 10px; min-height: 30px; cursor: pointer; }
      .actions { display: flex; gap: 8px; justify-content: flex-end; flex-wrap: wrap; margin-top: 10px; }
      .hint { color: GrayText; font-size: 12px; line-height: 1.4; margin: 6px 0; overflow-wrap: anywhere; }
      .warning { margin: 8px 0; line-height: 1.4; }
      .error { margin: 8px 0; color: #c62828; line-height: 1.4; }
      details { margin-block: 8px; }
    `);
    shadow.adoptedStyleSheets = [sheet];
    panel = node('section', '', shadow, { role: 'dialog', 'aria-label': 'Card Creator', hidden: '' });
    toast = node('output', '', shadow, { role: 'status', 'aria-label': 'Card Creator status', hidden: '' });
    panel.addEventListener('keydown', event => {
      if (event.key === 'Escape') { event.preventDefault(); close(); }
      if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) { event.preventDefault(); void submit(); }
    });
    document.documentElement.append(host);
  }

  function close() {
    panel.hidden = true;
    panel.replaceChildren();
  }

  function choices(select, values, selected) {
    for (const { value, label } of values) select.add(new Option(label, value, false, value === selected));
  }

  function currentType() {
    return view.types?.find(type => type.id === panel.querySelector('[data-choice="type"]')?.value);
  }

  function readDraft() {
    const values = {};
    for (const [role] of ROLES) values[role] = panel.querySelector(`[data-role="${role}"]`)?.value || '';
    return {
      values,
      deckId: panel.querySelector('[data-choice="deck"]')?.value || '',
      itemTypeId: currentType()?.id || '',
      tags: (panel.querySelector('[data-choice="tags"]')?.value || '').split(','),
    };
  }

  function renderFields(fieldset) {
    fieldset.replaceChildren();
    const type = currentType();
    if (!type) return;
    node('summary', 'Fields', fieldset);
    node('p', `Choose which ${type.name} field each part fills.`, fieldset, { class: 'hint' });
    for (const [role, label] of ROLES) {
      const field = node('label', `${label} field`, fieldset);
      const select = node('select', '', field, { 'data-mapping': role, 'aria-label': `${label} field` });
      choices(select, [{ value: '', label: 'Not used' }, ...type.fields.map(value => ({ value: value.id, label: value.name }))], mapping[role] || '');
      select.addEventListener('change', () => {
        if (select.value) mapping[role] = select.value; else delete mapping[role];
      });
    }
  }

  function message(text, kind) {
    const area = panel.querySelector('[data-area="message"]');
    area.textContent = text || '';
    area.className = kind || 'hint';
    area.hidden = !text;
  }

  function duplicateText(count) {
    return count ? `Possible duplicate: ${count === 1 ? 'a similar item already exists' : `${count} similar items already exist`}.` : '';
  }

  function render(next) {
    mount();
    view = next;
    toast.hidden = true;
    panel.replaceChildren();
    panel.hidden = false;
    node('h2', view.mode === 'edit' ? 'Edit card' : 'Create card', panel);
    if (view.source && (view.source.title || view.source.host)) {
      node('p', `From ${[view.source.title, view.source.host].filter(Boolean).join(' · ')}`, panel, { class: 'hint' });
    }
    const messageArea = node('p', '', panel, { 'data-area': 'message', hidden: '' });
    messageArea.setAttribute('role', 'status');
    const actions = node('div', '', null, { class: 'actions' });
    if (view.needsConnection || (!view.types && view.error && !view.pending)) {
      message(view.error, 'error');
      if (view.needsConnection) button(actions, 'Open Settings', () => { void send('Settings'); close(); });
      button(actions, 'Close', close);
      panel.append(actions);
      actions.querySelector('button')?.focus();
      return;
    }
    if (view.pending) {
      message(view.error, 'error');
      button(actions, 'Retry', () => { void retry(); });
      button(actions, 'Discard', async () => {
        if (!confirm('The card may already be in NeoAnki2. Discard it here?')) return;
        await send('Discard', { pendingId: view.pendingId }).catch(() => {});
        close();
      });
      button(actions, 'Close', close);
      panel.append(actions);
      actions.querySelector('button')?.focus();
      return;
    }
    mapping = { ...(view.types.find(type => type.id === view.draft.itemTypeId)?.mapping || {}) };
    for (const [role, label] of ROLES) {
      const field = node('label', label, panel);
      const area = node('textarea', '', field, { 'data-role': role, rows: role === 'selection' ? '2' : '3', 'aria-label': label });
      area.value = view.draft.values[role] || '';
      if (role === 'selection') area.addEventListener('change', () => { void recheck(); });
    }
    const deck = node('select', '', node('label', 'Deck', panel), { 'data-choice': 'deck', 'aria-label': 'Deck' });
    choices(deck, [{ value: '', label: 'Unassigned' }, ...view.decks.map(value => ({ value: value.id, label: value.label }))], view.draft.deckId);
    const type = node('select', '', node('label', 'Card setup', panel), { 'data-choice': 'type', 'aria-label': 'Card setup' });
    choices(type, view.types.map(value => ({ value: value.id, label: value.name })), view.draft.itemTypeId);
    type.disabled = view.mode === 'edit';
    const tags = node('input', '', node('label', 'Tags', panel), { 'data-choice': 'tags', 'aria-label': 'Tags', placeholder: 'Comma-separated' });
    tags.value = (view.draft.tags || []).join(', ');
    const fieldset = node('details', '', panel);
    renderFields(fieldset);
    type.addEventListener('change', () => {
      mapping = { ...(currentType()?.mapping || {}) };
      const open = fieldset.open;
      renderFields(fieldset);
      fieldset.open = open;
    });
    node('p', duplicateText(view.duplicateCount), panel, { 'data-area': 'duplicate', class: 'warning', ...(view.duplicateCount ? {} : { hidden: '' }) });
    if (view.error) message(view.error, 'error');
    else if (view.notice) message(view.notice, 'hint');
    button(actions, 'Cancel', close);
    button(actions, view.mode === 'edit' ? 'Save changes' : 'Create card', () => { void submit(); }, { 'data-action': 'submit' });
    panel.append(actions);
    const focus = view.draft.values.selection ? panel.querySelector('[data-role="meaning"]') : panel.querySelector('[data-role="selection"]');
    focus?.focus();
  }

  async function recheck() {
    try {
      const { duplicateCount } = await send('Check', { draft: readDraft(), mapping });
      const area = panel.querySelector('[data-area="duplicate"]');
      if (!area) return;
      area.textContent = duplicateText(duplicateCount);
      area.hidden = !duplicateCount;
    } catch { /* Advisory only. */ }
  }

  function setBusy(value) {
    busy = value;
    for (const control of panel.querySelectorAll('button, textarea, select, input')) control.disabled = value
      || (control.matches('[data-choice="type"]') && view?.mode === 'edit');
  }

  async function submit() {
    if (busy || panel.hidden || !view?.types) return;
    setBusy(true);
    message('Saving…', 'hint');
    try {
      const saved = await send('Submit', { draft: readDraft(), mapping,
        ...(view.mode === 'edit' ? { itemId: view.itemId, revision: view.revision } : {}) });
      close();
      confirmSaved(saved);
    } catch (error) {
      setBusy(false);
      if (error.retryable) {
        render({ ...view, pending: true, pendingId: error.pendingId, error: error.message });
      } else {
        message(error.message, 'error');
      }
    } finally { busy = false; }
  }

  async function retry() {
    setBusy(true);
    message('Retrying…', 'hint');
    try {
      const saved = await send('Retry', { pendingId: view.pendingId });
      close();
      confirmSaved(saved);
    } catch (error) {
      setBusy(false);
      message(error.message, 'error');
    } finally { busy = false; }
  }

  function confirmSaved(saved) {
    mount();
    clearTimeout(toastTimer);
    toast.replaceChildren();
    toast.hidden = false;
    node('span', saved.edited ? `Saved changes in ${saved.deck}.` : `Added to ${saved.deck}.`, toast);
    if (saved.duplicateCount) node('span', 'Possible duplicate.', toast);
    if (!saved.edited) {
      button(toast, 'Edit', async () => {
        clearTimeout(toastTimer);
        try { render(await send('Edit', { itemId: saved.itemId })); }
        catch (error) { toast.firstChild.textContent = error.message; }
      });
      button(toast, 'Undo', async event => {
        clearTimeout(toastTimer);
        event.currentTarget.disabled = true;
        try {
          await send('Undo', { itemId: saved.itemId });
          toast.replaceChildren(node('span', 'Card removed.'));
        } catch (error) { toast.firstChild.textContent = error.message; }
        toastTimer = setTimeout(() => { toast.hidden = true; }, 6000);
      });
    }
    button(toast, 'Dismiss', () => { toast.hidden = true; });
    toastTimer = setTimeout(() => { toast.hidden = true; }, 12000);
  }

  chrome.runtime.onMessage.addListener((message, sender, respond) => {
    if (sender.id !== chrome.runtime.id) return;
    if (message?.type === 'neoankiCreatorShow') { render(message.view); respond(true); }
    if (message?.type === 'neoankiCreatorToast') { close(); confirmSaved(message.toast); respond(true); }
  });
})();
