// "Mark the rest as known" in Reading Mode's panel: every unassessed word on the page that you
// didn't open. The app analyzes the whole page again and lists them (`restOfPage`); this panel
// only shows the list, lets you ignore some instead, and saves or undoes the batch.
// A classic script: content scripts cannot import modules, so it publishes one factory that
// reading-page.js calls with the page (`page`: its live state and helpers).
globalThis.NeoAnkiReadingRest = page => {
  const { model, node, button, closeButton } = page;

  async function offerRest() {
    if (page.selection?.pending || !page.mode) return;
    const picked = { kind: 'rest', focus: document.activeElement, pending: true, session: page.session };
    page.showPanel(picked);
    page.work();
    const sent = [...page.blockData].filter(([block]) => block.isConnected);
    const byId = new Map(sent.map(([block, data]) => [data.id, data]));
    const lists = [];
    try {
      for (const list of model.requests(sent.map(([, data]) => ({ id: data.id, text: data.group.text })))) {
        const asked = page.epoch;
        const result = await page.send('Analyze', { blocks: list, restOfPage: model.restRequest(page.touched) });
        if (page.selection !== picked || !page.current(picked)) return;
        for (const value of result.blocks || []) {
          const data = byId.get(value.id);
          if (data && [...page.blockData.values()].includes(data)) page.render(data, value.units || [], asked);
        }
        lists.push(result.restOfPage);
      }
    } catch (error) {
      if (page.selection === picked) { page.errorText(error); page.close(true); }
      return;
    } finally { page.updateBadge(); }
    picked.entries = model.restEntries(lists);
    // One key for the whole save, kept with the entries so a retry replays the same batches.
    picked.key = crypto.randomUUID();
    picked.pending = false;
    page.renderPanel({ focus: true });
  }

  function renderRest(focus) {
    const picked = page.selection;
    const panel = page.panel;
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
      const status = node('p', '', panel, { class: 'status', 'aria-live': 'polite' });
      const words = node('div', '', panel, { class: 'word-preview', tabindex: '0',
        role: 'region', 'aria-label': 'Words in this batch' });
      for (const entry of picked.entries) {
        const { expression } = entry.term;
        const word = node('div', '', words, { class: 'word-entry' });
        node('span', expression, word, { lang: page.mode.language });
        const toggle = button(word, '', () => {
          model.toggleRest(entry);
          updateToggle();
          updateSummary();
        });
        function updateToggle() {
          const { text, action, ignored } = model.restToggle(entry);
          toggle.textContent = text;
          toggle.title = action;
          toggle.setAttribute('aria-label', `${action} ${expression}`);
          word.classList.toggle('word-ignored', ignored);
        }
        // Keep the submitted choices and key together if the response is lost and the user retries.
        toggle.disabled = Boolean(picked.submitted);
        updateToggle();
      }
      node('p', 'Words you opened here, words you’re learning, and words marked not known or ignored are left out.', panel, { class: 'hint' });
      const row = actions();
      primary = button(row, '', () => { void markRest(); });
      primary.disabled = picked.pending;
      button(row, 'Cancel', () => page.close(true)).disabled = picked.pending;
      function updateSummary() {
        const summary = model.restSummary(picked.entries, picked);
        status.textContent = summary.status;
        primary.textContent = summary.action;
      }
      updateSummary();
    }
    page.positionPanel();
    if (focus) primary?.focus();
  }

  async function markRest() {
    const picked = page.selection;
    if (picked?.kind !== 'rest' || picked.pending) return;
    picked.pending = true;
    picked.submitted = true;
    page.renderPanel();
    try {
      const receipt = await page.send('Batch', { entries: model.restBatch(picked.entries), key: picked.key });
      picked.receipt = receipt;
      picked.undoKey = crypto.randomUUID();
      if (!page.current(picked)) return;
      picked.resultMessage = model.restResult(picked.entries, receipt.recorded);
      page.judged();
      page.announce(picked.resultMessage);
    } catch (error) { if (page.current(picked)) page.errorText(error); }
    finally {
      picked.pending = false;
      if (page.selection === picked) page.renderPanel({ focus: true });
    }
  }

  async function undoRest() {
    const picked = page.selection;
    if (!picked?.receipt || picked.pending) return;
    picked.pending = true;
    page.renderPanel();
    try {
      await page.send('UndoBatches', { batchIds: picked.receipt.batchIds, key: picked.undoKey });
      if (!page.current(picked)) return;
      page.judged();
      page.announce('Undone. Those words are unassessed again.');
      picked.pending = false;
      page.close(true);
    } catch (error) { page.errorText(error); }
    finally {
      picked.pending = false;
      if (page.selection === picked) page.renderPanel({ focus: true });
    }
  }

  return { offerRest, renderRest };
};
