// Reading Mode's composer: mines the word's sentence into a meaning card and a Cloze card. The
// sentence is the page's (or a dictionary example), the meaning the panel's; a phrase from a video
// can bring the video's frame and audio. The worker builds the card set and its source.
// A classic script: content scripts cannot import modules, so it publishes one factory that
// reading-page.js calls with the page (`page`: its live state and helpers).
globalThis.NeoAnkiReadingComposer = page => {
  const { node, button, video } = page;

  // The same sentence, ignoring case and spacing: a dictionary example equal to the page's is
  // not offered again.
  const sameSentence = (left, right) => {
    const plain = value => String(value || '').normalize('NFC').toLocaleLowerCase(page.mode.language).replace(/\s+/gu, ' ').trim();
    return plain(left) === plain(right);
  };

  async function showComposer() {
    const picked = page.selection;
    if (!picked || picked.pending || picked.composing) return;
    picked.composing = true;
    // The decks load when a panel first composes, not with every word opened.
    if (!picked.decks) {
      try { picked.decks = await page.send('Decks'); } catch (error) { page.errorText(error); }
      if (page.selection !== picked || !picked.composing) return;
    }
    const mode = page.mode, panel = page.panel;
    panel.replaceChildren();
    const top = node('div', '', panel, { class: 'top' });
    node('strong', 'Mine sentence', top);
    const back = button(top, 'Back', () => { picked.composing = false; page.renderPanel(); });
    const form = node('form', '', panel);
    const gloss = page.chosenGloss(picked);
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
    const { decks = [], lastDeck = '' } = picked.decks || {};
    deck.add(new Option('Unassigned', ''));
    for (const value of decks) deck.add(new Option(value.name, value.id));
    if (decks.some(value => value.id === lastDeck)) deck.value = lastDeck;
    deck.addEventListener('change', () => {
      if (picked.decks) picked.decks.lastDeck = deck.value;
      void page.send('RememberDeck', { deckID: deck.value }).catch(page.errorText);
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
      const term = page.termOf(picked, sense);
      if (readingExample) {
        term.lemma ??= picked.expression;
        term.expression = readingExample.form;
      }
      const fromPage = Boolean(pageSentence && sentence.value === pageSentence);
      const draft = { term, meaning: meaning.value, meaningLanguage: meaningLanguage.value,
        sentence: sentence.value, occurrence: sentence.value === picked.sentence ? picked.occurrence : 0,
        deckID: deck.value, productionSentence: second?.sentence, productionForm: second?.form,
        usePageSource: fromPage, quote: { prefix: picked.prefix || '', suffix: picked.suffix || '' },
        // The subtitle phrase the page's sentence is on: the worker makes it the item's source.
        ...(picked.phrase && fromPage ? { video: picked.phrase } : {}),
        dictionarySources: [...new Set([readingExample?.source, second?.source].filter(Boolean))] };
      back.disabled = true;
      for (const field of form.elements) field.disabled = true;
      // Saving gives the word the cards underline everywhere on the page at once; it goes back if
      // the cards weren't saved.
      const shown = page.change(picked.match, { mined: true, spelling: !readingExample });
      try {
        // The phrase is played once to record it; a retry sends the same recording.
        if (withMedia?.checked && draft.video) {
          page.announce('Recording the phrase…');
          picked.media ??= await video.capture(picked.phrase);
        }
        const media = withMedia?.checked && draft.video && (picked.media.screenshot || picked.media.audio) ? picked.media : undefined;
        const saved = await page.send('Create', { draft, key: picked.key, ...(media ? { media } : {}) });
        if (page.current(picked)) {
          page.judged(picked.match);
          page.settle(shown);
          // The word now has cards: what it showed before no longer follows from your reviews alone.
          page.baselines.delete(picked.match);
        }
        page.announce(saved?.notice || (withMedia?.checked && picked.media?.problem)
          || (media ? 'Sentence mined with its screenshot and audio: its cards are in NeoAnki2.' : 'Sentence mined: its cards are in NeoAnki2.'));
        picked.pending = false;
        if (page.selection === picked) page.close(true);
      } catch (error) {
        page.revert(shown);
        page.errorText(error);
      }
      finally {
        picked.pending = false;
        back.disabled = false;
        for (const field of form.elements) field.disabled = false;
      }
    });
    page.positionPanel();
    meaning.focus();
  }

  return { showComposer };
};
