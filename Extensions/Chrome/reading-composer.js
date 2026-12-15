// Reading Mode's composer: mines the word's sentence into a meaning card and a Cloze card. The
// sentence is the page's (or a dictionary example), the meaning the panel's; a sentence from a
// video can bring the video's frame and audio. The worker builds the card set and its source, and
// saves it in the background: the composer closes once the worker has it, and the corner says how
// saving goes (`saveStatus`), with Retry when trying again can help.
// A classic script: content scripts cannot import modules, so it publishes one factory that
// reading-page.js calls with the page (`page`: its live state and helpers).
globalThis.NeoAnkiReadingComposer = page => {
  const { model, node, button, video } = page;
  // The decks, loaded once a page session and refreshed in the background each time the composer
  // opens, so the form never waits for them: `decks` (null until the first answer) and `lastDeck`,
  // the deck last picked for the language (changed here at once, remembered by the worker).
  let deckState;
  // Card sets the worker is saving, by key: what Retry sends again, the underline it changed, and
  // the failure Retry is offered for (`failure`).
  const saves = new Map();

  function deckSource() {
    if (deckState?.session !== page.session) deckState = { session: page.session, decks: null, lastDeck: '', loading: null, listeners: new Set() };
    return deckState;
  }

  function refreshDecks() {
    const state = deckSource();
    state.loading ??= page.send('Decks').then(value => {
      if (deckState !== state) return;
      state.decks = Array.isArray(value?.decks) ? value.decks : [];
      if (!state.picked) state.lastDeck = value?.lastDeck || '';
    }, error => {
      if (deckState !== state) return;
      // Without the decks, the cards can still go to Unassigned.
      state.decks ??= [];
      if (page.selection?.composing) page.errorText(error);
    }).finally(() => {
      if (deckState !== state) return;
      state.loading = null;
      for (const listener of state.listeners) listener();
    });
    return state.loading;
  }

  async function showComposer() {
    const picked = page.selection;
    if (!picked || picked.pending || picked.composing) return;
    picked.composing = true;
    const mode = page.mode, panel = page.panel;
    const decksNow = deckSource();
    panel.replaceChildren();
    const top = node('div', '', panel, { class: 'top' });
    node('strong', 'Mine sentence', top);
    const back = button(top, 'Back', () => { picked.composing = false; decksNow.listeners.delete(fillDecks); page.renderPanel(); });
    const form = node('form', '', panel);
    const gloss = page.chosenGloss(picked);
    // The app says which dictionary examples Mine sentence can use (their form once, with letters
    // beside it, and not the page's own sentence) and whether the page's sentence can be mined.
    const choices = model.mineChoices(picked, gloss);
    const { examples, pageSentence } = choices;
    let { readingExample } = choices;
    // The sentence leads: it is what is mined. The Cloze preview sits right under it.
    const sentence = node('textarea', '', node('label', 'Example sentence', form), { rows: '3', required: '', maxlength: '2000', lang: mode.language });
    sentence.value = choices.sentence;
    let dictionaryChoice;
    if (examples.length) {
      const label = pageSentence ? 'Dictionary example for Cloze' : 'Dictionary example';
      dictionaryChoice = node('select', '', node('label', label, form));
      dictionaryChoice.add(new Option(pageSentence ? 'Use the reading sentence' : 'Enter a sentence', ''));
      for (const [index, example] of examples.entries()) {
        dictionaryChoice.add(new Option([example.sentence, example.translation, example.source].filter(Boolean).join(' — '),
          String(index)));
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
    const deckNote = node('p', '', form, { class: 'hint', hidden: '' });
    // The decks as last loaded, the remembered one chosen; a deck chosen here stays chosen while it
    // exists. Until the first answer the deck waits (`Loading decks…`), and Save waits for it.
    let chosenDeck = null;
    function fillDecks() {
      if (page.selection !== picked || !picked.composing) { decksNow.listeners.delete(fillDecks); return true; }
      const { decks, lastDeck } = decksNow;
      const wanted = chosenDeck ?? lastDeck;
      deck.replaceChildren();
      if (!decks) {
        deck.add(new Option('Loading decks…', ''));
        deck.disabled = true;
        return true;
      }
      deck.add(new Option('Unassigned', ''));
      for (const value of decks) deck.add(new Option(value.name, value.id));
      deck.disabled = Boolean(picked.pending);
      deck.value = model.defaultDeck(decks, wanted);
      const gone = Boolean(wanted) && deck.value !== wanted;
      deckNote.hidden = !gone;
      deckNote.textContent = gone ? 'The deck you used last is gone from NeoAnki2: the cards go to Unassigned unless you pick another.' : '';
      if (gone) chosenDeck = '';
      return !gone;
    }
    decksNow.listeners.add(fillDecks);
    fillDecks();
    void refreshDecks();
    deck.addEventListener('change', () => {
      chosenDeck = deck.value;
      decksNow.picked = true;
      decksNow.lastDeck = deck.value;
      deckNote.hidden = true;
      void page.send('RememberDeck', { deckID: deck.value }).catch(page.errorText);
    });
    const meaningLanguage = node('input', '', node('label', 'Meaning in', row, { class: 'narrow' }), { required: '' });
    meaningLanguage.value = gloss?.language || mode.meaningLanguage;
    // A phrase from a video can bring the video's frame and its audio, when the app and the grant
    // take them (asked as the composer opens).
    let withMedia, capturable, mediaBlocked = false;
    if (picked.phrase) {
      const label = node('label', '', form, { class: 'check' });
      withMedia = node('input', '', label, { type: 'checkbox' });
      withMedia.checked = true;
      label.append(' Screenshot and audio');
      // The clip and the moment follow the word's sentence; this says when they can't exactly.
      // It goes with the recording: hidden when nothing will be recorded.
      const note = model.mediaNote(picked.phrase);
      const clipNote = note ? node('p', note, form, { class: 'hint' }) : null;
      if (clipNote) withMedia.addEventListener('change', () => { clipNote.hidden = !withMedia.checked; });
      const mediaNote = node('p', '', form, { class: 'hint', hidden: '' });
      capturable = page.send('CanCapture').catch(() => ({ capture: true }));
      void capturable.then(result => {
        if (result?.capture !== false) return;
        mediaBlocked = true;
        withMedia.checked = false;
        withMedia.disabled = true;
        if (clipNote) clipNote.hidden = true;
        mediaNote.hidden = false;
        mediaNote.textContent = result.reason || '';
      });
    }
    node('button', 'Save cards', node('div', '', form, { class: 'actions end' }), { type: 'submit', class: 'primary' });
    const chosenExample = () => model.chosenExample(examples, dictionaryChoice?.value);
    const secondExample = () => model.secondExample(choices, dictionaryChoice?.value);
    const previewText = () => {
      preview.textContent = model.clozePreview({ sentence: sentence.value, second: secondExample(), readingExample,
        expression: picked.expression, occurrence: model.sentenceOccurrence(picked, sentence.value, mode.language), language: mode.language });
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
    const enable = on => {
      back.disabled = !on;
      for (const field of form.elements) field.disabled = !on || (field === withMedia && mediaBlocked) || (field === deck && !decksNow.decks);
    };
    form.addEventListener('submit', async event => {
      event.preventDefault();
      if (picked.pending) return;
      picked.pending = true;
      enable(false);
      const recording = Boolean(withMedia?.checked && picked.phrase);
      // Without the screenshot and audio, the video plays on at once.
      if (!recording) page.releaseHold();
      let shown, key;
      try {
        // The chosen deck must still exist: the decks on their way are waited for.
        if (decksNow.loading) await decksNow.loading;
        if (!fillDecks()) return;
        const second = secondExample();
        const sense = picked.choice === undefined ? undefined : picked.options.meanings[picked.choice].meaning;
        // The page, or the subtitle phrase the page's sentence is on, is the source only of its own
        // sentence; the worker builds the item's source from it.
        const { draft, spelling } = model.mineDraft({ picked, term: page.termOf(picked, sense), sentence: sentence.value,
          meaning: meaning.value, meaningLanguage: meaningLanguage.value, deckID: deck.value, pageSentence, readingExample, second });
        // Saving gives the word the cards underline everywhere on the page at once; it goes back if
        // the cards weren't saved.
        shown = page.change(picked.match, { mined: true, spelling });
        // The phrase is played once to record it, under the panel's hold; a retry sends the same
        // recording. The video plays on as soon as the recording ends.
        let media;
        if (recording && draft.video && (await capturable)?.capture !== false) {
          page.announce('Recording the phrase…', null, { lasting: true });
          picked.media ??= await video.capture(picked.phrase);
          const { screenshot, audio } = picked.media;
          if (screenshot || audio) media = { ...(screenshot ? { screenshot } : {}), ...(audio ? { audio } : {}) };
        }
        if (recording) page.releaseHold();
        key = picked.key;
        const problem = recording && withMedia.checked ? picked.media?.problem : undefined;
        const message = { draft, key, ...(media ? { media } : {}), ...(problem ? { problem } : {}) };
        saves.set(key, { picked, shown, spelling, message });
        page.announce('Saving…', null, { lasting: true });
        await page.send('EnqueueCreate', message);
        picked.pending = false;
        // A new word may open while these cards save.
        if (page.selection === picked) page.close(true);
      } catch (error) {
        if (key) saves.delete(key);
        page.revert(shown);
        page.errorText(error);
      } finally {
        picked.pending = false;
        if (page.selection === picked) enable(true);
      }
    });
    page.positionPanel();
    meaning.focus();
  }

  // How saving a card set goes, from the worker. Saved: the word follows the app's report, now
  // with cards. Failed: the underline goes back, with Retry when trying again can help.
  function saveStatus({ key, state, message, retryable }) {
    const record = saves.get(key);
    if (state === 'saving') { page.announce(message || 'Saving…', null, { lasting: true }); return; }
    if (state === 'saved') {
      saves.delete(key);
      if (record && page.current(record.picked)) {
        page.judged(record.picked.match);
        page.settle(record.shown);
        // The word now has cards: what it showed before no longer follows from your reviews alone.
        page.baselines.delete(record.picked.match);
      }
      page.announce(message);
      return;
    }
    if (state !== 'failed') return;
    if (record) { page.revert(record.shown); record.shown = undefined; }
    if (!retryable) { saves.delete(key); page.errorText({ message }); return; }
    if (record) record.failure = message;
    else saves.set(key, { failure: message });
    offerRetry(key);
  }

  const offerRetry = key => page.announce(saves.get(key).failure, () => { void retry(key); }, { label: 'Retry', lasting: true });

  // The corner is free again (another message came and went): the newest card set still waiting
  // for Retry is offered again, so Retry outlasts the messages after it.
  function quiet() {
    const waiting = [...saves].reverse().find(([, record]) => record.failure && (!record.picked || page.current(record.picked)));
    if (waiting) offerRetry(waiting[0]);
  }

  // Retry sends the same key: the worker saves the card set it kept, as it was.
  async function retry(key) {
    const record = saves.get(key);
    if (!record) return;
    const { failure } = record;
    delete record.failure;
    if (record.picked && page.current(record.picked)) record.shown = page.change(record.picked.match, { mined: true, spelling: record.spelling });
    page.announce('Saving…', null, { lasting: true });
    try {
      await page.send('EnqueueCreate', record.message ?? { key });
    } catch (error) {
      page.revert(record.shown);
      record.shown = undefined;
      // The worker no longer has the card set: nothing is left to retry.
      if (record.message) record.failure = failure;
      else saves.delete(key);
      page.errorText(error);
    }
  }

  return { showComposer, saveStatus, quiet };
};
