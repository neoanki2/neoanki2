// Pure Known Words rules shared by Reading Mode, the worker, and Settings.
// A classic script: content scripts cannot import modules, so it publishes one global.
// Keep matchKey and stateFor in sync with VocabularyTerm.matchKey and
// VocabularySnapshot.state(of:lemmas:) in NeoAnkiCore.
globalThis.NeoAnkiReadingModel = (() => {
  // Unicode White_Space, which Swift's Character.isWhitespace uses (JavaScript's \s differs).
  const whitespace = /[\t-\r \u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]+/u;
  const stressMarked = new Set(['uk', 'ru', 'be']);
  const apostrophes = new Set(['uk', 'be']);
  const labels = { known: 'Known', learning: 'Learning', unfamiliar: 'Not known', unassessed: 'Unassessed', ignored: 'Ignored' };
  const explicit = new Set(['known', 'unfamiliar', 'ignored']);
  const batchLimit = 20000;

  const primaryLanguage = language => String(language || '').trim().replaceAll('_', '-').toLowerCase().split('-')[0];

  // Dictionaries mark stress in uk/ru/be (\u043a\u043d\u0438\u0301\u0436\u043a\u0430); text and match keys leave it out. Case is kept.
  function withoutStress(text, language) {
    const value = String(text);
    return stressMarked.has(primaryLanguage(language)) ? value.normalize('NFD').replace(/[\u0300\u0301]/gu, '').normalize('NFC') : value;
  }

  function matchKey(text, language) {
    // JavaScript lowercases a final \u03a3 to \u03c2; Swift always to \u03c3. Keys use \u03c3 in every language.
    let value = String(text).normalize('NFC').toLowerCase().split(whitespace).filter(Boolean).join(' ').replaceAll('\u03c2', '\u03c3');
    value = withoutStress(value, language);
    if (apostrophes.has(primaryLanguage(language))) value = value.replace(/[\u2019\u02bc]/gu, "'");
    return value;
  }

  // Words such as "constructor" must not read inherited properties.
  const lookup = (map, key) => map && Object.hasOwn(map, key) ? map[key] : undefined;

  // A copy of a snapshot map without a prototype, so `map[key] = state` is safe for "__proto__".
  const record = (map = {}) => Object.assign(Object.create(null), map);

  // The dictionary forms a pack resolved for `word`, from a `{ word: [forms] }` reply.
  const formsIn = (data, word) => {
    const value = lookup(data, word);
    return Array.isArray(value) ? value.filter(form => typeof form === 'string') : [];
  };

  // Words whose endings look inflected but are not, and whose stripped stem is a common word
  // (news → new, its → it, evening → even, number → numb, forest → for).
  const englishLexical = new Set(('news his its series species always perhaps evening during ' +
    'number corner brother mother flower shower tower offer poster master cover border finger hunger shoulder liver ' +
    'proper sober forest honest modest digest interest protest contest harvest earnest').split(' '));
  // Comparatives that double their final consonant (bigger, hottest); other doubled -er words
  // are usually nouns (letter, butter, summer), so only these undouble.
  const doublingAdjectives = new Set('big hot fat thin wet sad red fit flat slim dim mad glad grim trim'.split(' '));

  // Possible base forms of an English word under the regular inflection rules: possessives,
  // plurals and third person, past tense, -ing, and comparatives. Candidates need not be words;
  // Reading Mode only uses one that the learner has already marked.
  function englishBases(word) {
    const bases = new Set();
    const vowel = /[aeiouy]/;
    const add = base => { if (base.length >= 2 && vowel.test(base) && base !== word) bases.add(base); };
    // A one-syllable stem such as "not" or "hop" would have doubled its consonant (hopped),
    // so "noted" and "hoping" come from "note" and "hope", never "not" or "hop".
    const plain = stem => { if (!/^[^aeiou]*[aeiou][b-df-hj-np-tvz]$/.test(stem)) add(stem); };
    const undoubled = stem => /([b-df-hj-np-tv-z])\1$/.test(stem) ? stem.slice(0, -1) : null;
    function inflections(value) {
      if (!/^[a-z]+$/.test(value) || englishLexical.has(value)) return;
      if (value.endsWith('s') && !/(?:ss|us|is)$/.test(value)) {
        if (value.endsWith('ies') && value.length > 4) add(value.slice(0, -3) + 'y');
        // boxes → box and goes → go, but not notes → not.
        if (/(?:[sxzo]|[cs]h)es$/.test(value)) add(value.slice(0, -2));
        add(value.slice(0, -1));
      }
      if (value.endsWith('ed') && value.length >= 4) {
        const stem = value.slice(0, -2);
        // carried → carry, but died → die, not "dy".
        if (value.endsWith('ied') && value.length > 4) add(value.slice(0, -3) + 'y');
        if (vowel.test(stem)) {
          plain(stem);
          if (undoubled(stem)) add(undoubled(stem));
          // liked → like, but not shed → she, seed → see, or need → nee.
          if (!value.endsWith('eed') || value.length >= 5) add(value.slice(0, -1));
        }
      }
      if (value.endsWith('ing') && value.length >= 5) {
        const stem = value.slice(0, -3);
        if (vowel.test(stem)) {
          if (stem.endsWith('y')) add(stem.slice(0, -1) + 'ie');
          plain(stem);
          if (undoubled(stem)) add(undoubled(stem));
          // taking → take, but not being → bee.
          else if (/[^aeiouy]$/.test(stem)) add(stem + 'e');
        }
      }
      // women → woman, gentlemen → gentleman: dictionaries such as Open English WordNet rarely
      // list the plural of a noun in -man.
      if (value.endsWith('men') && value.length > 4) add(value.slice(0, -3) + 'man');
      for (const suffix of ['er', 'est']) {
        if (!value.endsWith(suffix) || value.length < suffix.length + 3) continue;
        const stem = value.slice(0, -suffix.length);
        if (!vowel.test(stem)) continue;
        if (stem.endsWith('i')) add(stem.slice(0, -1) + 'y');
        plain(stem);
        if (/[^aeiouy]$/.test(stem)) add(stem + 'e');
        if (doublingAdjectives.has(undoubled(stem))) add(undoubled(stem));
      }
    }
    const key = String(word);
    if (key === 'cannot') return ['can'];
    // Contractions: you're → you, we've → we, don't → do, can't → can, won't → will.
    const negative = /^(.+)n['\u2019]t$/u.exec(key);
    if (negative) {
      const irregular = { ca: 'can', wo: 'will', sha: 'shall' }[negative[1]];
      if (irregular) bases.add(irregular);
      else add(negative[1]);
      return [...bases];
    }
    const contraction = /^(.+)['\u2019](?:re|ve|ll|d|m)$/u.exec(key);
    if (contraction) {
      add(contraction[1]);
      if (contraction[1] === 'i') bases.add('i');
      return [...bases];
    }
    const possessive = /^(.+)['\u2019]s$/u.exec(key) || /^(.+s)['\u2019]$/u.exec(key);
    if (possessive) {
      add(possessive[1]);
      inflections(possessive[1]);
    } else inflections(key);
    return [...bases];
  }

  // Whether a word starts its sentence, given the sentence's text before it: nothing but spaces,
  // opening quotes, brackets, and dashes; or an opening quote after punctuation and a space,
  // which starts quoted speech ('No,' said Lizzie, 'No, no'), but not a quoted word (in “May”).
  // A capitalized word there may be an ordinary lowercase
  // word (He, Do, In, No), which dictionary lookups rank accordingly.
  const startsSentence = before => /^[\s\p{Ps}\p{Pi}\p{Pd}"'*_]*$/u.test(String(before ?? ''))
    || /[.!?,:;\u2014][\p{Pe}\p{Pf}"']*\s+[\p{Ps}\p{Pi}"']+$/u.test(String(before ?? ''));

  // Hyphenated compounds. Intl.Segmenter splits door-nail into door | nail; Reading Mode joins
  // the parts again when the dictionary knows the compound (`joinCompounds`), and otherwise keeps
  // them apart (whisk-tailed). Parts are joined by exactly one hyphen (U+002D, U+2010, U+2011);
  // "--" and dashes separate words. A compound has at most `compoundParts` parts.
  const hyphen = /^[-\u2010\u2011]$/u;
  const compoundParts = 4;

  // Runs of 2 to `compoundParts` word pieces joined by single hyphens in `text`, from word-like
  // segmenter output: `{ first, last, text }`, with indexes into `pieces`.
  function hyphenChains(pieces, text) {
    const chains = [];
    const letters = piece => /\p{L}/u.test(piece.segment);
    for (let first = 0; first < pieces.length;) {
      let last = first;
      while (last + 1 < pieces.length
        && hyphen.test(text.slice(pieces[last].index + pieces[last].segment.length, pieces[last + 1].index))) last++;
      const size = last - first + 1;
      if (size >= 2 && size <= compoundParts && pieces.slice(first, last + 1).every(letters)) {
        chains.push({ first, last, text: text.slice(pieces[first].index, pieces[last].index + pieces[last].segment.length) });
      }
      first = last + 1;
    }
    return chains;
  }

  // The spellings a dictionary may list a hyphenated compound under, or [] for other words:
  // hyphenated with U+002D; in English also spaced and closed (rabbit-hole: rabbit hole,
  // to-morrow: tomorrow), then each with a regular base of its last part (pine-apples: pineapple).
  // After re-, co-, and pre- the hyphen keeps a different word apart before a consonant
  // (re-cover is not recover, re-sign not resign), so those are closed up only before a vowel,
  // where the hyphen only separates two vowels (co-operate, pre-eminent, re-establish).
  const englishPrefixes = new Set(['re', 'co', 'pre']);
  function compoundSpellings(word, language) {
    const parts = String(word).split(/[-\u2010\u2011]/u);
    if (parts.length < 2 || parts.length > compoundParts || parts.some(part => !/^[\p{L}\p{M}'\u2019]+$/u.test(part))) return [];
    if (primaryLanguage(language) !== 'en') return [parts.join('-')];
    const spellings = new Set();
    const gaps = englishPrefixes.has(parts[0].toLowerCase()) && !/^[aeiou]/iu.test(parts[1]) ? ['-', ' '] : ['-', ' ', ''];
    const add = values => { for (const gap of gaps) spellings.add(values.join(gap)); };
    add(parts);
    const head = parts.slice(0, -1);
    for (const base of englishBases(parts[parts.length - 1].toLowerCase())) add([...head, base]);
    return [...spellings];
  }

  // Segmenter pieces with each hyphenated compound that `known(text)` accepts joined into one
  // piece (`compound: true`).
  function joinCompounds(pieces, text, known) {
    const result = [];
    let next = 0;
    for (const chain of hyphenChains(pieces, text)) {
      if (!known(chain.text)) continue;
      result.push(...pieces.slice(next, chain.first), { ...pieces[chain.first], segment: chain.text, compound: true });
      next = chain.last + 1;
    }
    return next ? [...result, ...pieces.slice(next)] : pieces;
  }

  // The packs Reading Mode asks for dictionary forms in `language`, from `GET /v1/vocabulary-packs`:
  // the selected pack when it covers the language and has morphology; otherwise the selected pack
  // if it covers the language, then other installed packs for the language with morphology.
  function formsPacks(packs, selectedId, language, limit = 3) {
    const primary = primaryLanguage(language);
    const covers = pack => Array.isArray(pack?.languages) && pack.languages.some(code => primaryLanguage(code) === primary);
    const morphology = pack => Array.isArray(pack?.capabilities) && pack.capabilities.includes('morphology');
    const list = Array.isArray(packs) ? packs.filter(pack => typeof pack?.id === 'string' && covers(pack)) : [];
    const selected = list.find(pack => pack.id === selectedId);
    if (selected && morphology(selected)) return [selected.id];
    const others = list.filter(pack => pack.id !== selectedId && morphology(pack)).map(pack => pack.id);
    return [...(selected ? [selected.id] : []), ...others].slice(0, limit);
  }

  const stateOfKey = (snapshot, key) => lookup(snapshot.lemmas, key) ?? lookup(snapshot.expressions, key) ?? 'unassessed';

  // The state of a word in text, given the dictionary forms a pack resolves it to.
  // Every pack form must be known or ignored, which keeps ambiguous forms unassessed, except in
  // Japanese, where the first of the ranked forms decides.
  // In English, a regular inflection of a known (or learning) word is known (or learning) too;
  // this rule is Reading Mode's own and is not part of VocabularySnapshot.
  function stateFor(snapshot, text, lemmaCandidates = []) {
    const language = snapshot.language;
    const key = matchKey(text, language);
    const own = lookup(snapshot.expressions, key);
    if (typeof own === 'string') return own;
    const ranked = (Array.isArray(lemmaCandidates) ? lemmaCandidates : []).map(form => stateOfKey(snapshot, matchKey(form, language)));
    const states = new Set(ranked);
    // Japanese packs list a word's dictionary forms best first (ある: 有る, then 或る): the word
    // reads as its first form unless another form is marked not known.
    if (primaryLanguage(language) === 'ja' && ['known', 'ignored', 'learning'].includes(ranked[0]) && !states.has('unfamiliar')) {
      return ranked[0];
    }
    if (states.size && [...states].every(state => state === 'known' || state === 'ignored')) {
      return states.has('known') ? 'known' : 'ignored';
    }
    if (states.has('learning')) return 'learning';
    if (primaryLanguage(language) !== 'en' || states.has('unfamiliar')) return 'unassessed';
    // An English form a pack lists under several entries (said: the adjective and "say") is
    // known when any of them is known and none is marked not known.
    if (states.has('known')) return 'known';
    const bases = new Set(englishBases(key).map(base => stateOfKey(snapshot, base)));
    return bases.has('known') ? 'known' : bases.has('learning') ? 'learning' : 'unassessed';
  }

  // Word-like segments with at least one letter. Numbers and symbols are not vocabulary.
  // Japanese particles are not vocabulary either (`language` 'ja').
  function isCountableWord(segment, language) {
    if (typeof segment === 'object' && segment?.isWordLike === false) return false;
    const text = typeof segment === 'string' ? segment : segment?.segment;
    if (primaryLanguage(language) === 'ja' && (japaneseParticles.has(text) || japanesePrefixes.has(text))) return false;
    return /\p{L}/u.test(text || '');
  }

  // Japanese particles that only mark grammar. Reading Mode does not count them as vocabulary,
  // like numbers; their dictionary matches are unrelated homographs (の → 乃, 幅, 箆, 野).
  const japaneseParticles = new Set(('は が を に へ で と も の や か ね よ わ ぞ ぜ さ な から まで より ほど だけ しか ' +
    'ばかり のみ など とか やら こそ さえ すら でも とも けど けれど けれども のに ので ずつ には では とは にも へは からは までは').split(' '));
  // Honorific prefixes (お困り, ご飯 aside, ご主人): grammar like particles, but they join the word
  // after them when the dictionary lists the whole (お母さん). ん, spoken の, is grammar too
  // (喰べたい|ん|だが) and joins words the dictionary lists (んだ).
  const japanesePrefixes = new Set(['お', 'ご', 'ん']);
  // The copula's dictionary forms, which で begins (で|ある, で|した).
  const japaneseCopula = new Set(['だ', 'です', 'である']);
  // Sentence-final particles, which close a clause instead of leading into the next word, so
  // a span may start with one: よ|かった is 良かった.
  const japaneseFinalParticles = new Set('よ ね わ ぞ ぜ さ な'.split(' '));
  // Particle pieces that also begin verbs joined to a stem (飛び|か|かって → 飛びかかる).
  const japaneseVerbInitials = new Set('か は と も'.split(' '));
  // Longest run of pieces Reading Mode joins into one Japanese word, in pieces and characters.
  const japaneseLimits = { segments: 12, characters: 12 };

  // Pieces of Japanese text joined without a gap, from word-like segmenter output, in order.
  // The segmenter's kana pieces often straddle words (に|わか|っ|た for に + わかった, 見|く|び|っ|
  // たん|だ, あまりの, ん|だが, そうだ|ろう), so a hiragana piece is split into its characters,
  // marked `fused`: they rejoin into the piece, or into other words, as the dictionary allows.
  // The segmenter also fuses a particle with kanji (上の, 一方で, が解, と同時に); the particle is split off,
  // and a particle after the kanji may rejoin them when the whole is a word (確かに).
  const kanjiParticle = /^([\p{scx=Han}々]+)([のにでとはがをもへや])$/u;
  const particleKanji = /^([のにでとはがをも])(\p{scx=Han}.*)$/u;
  function unfused(segment) {
    const text = segment.segment;
    if (japaneseParticles.has(text)) return [segment];
    const after = kanjiParticle.exec(text);
    if (after) {
      return [{ ...segment, segment: after[1] },
        { ...segment, segment: after[2], index: segment.index + after[1].length, fused: true }];
    }
    const before = particleKanji.exec(text);
    if (before) return [{ ...segment, segment: before[1] }, ...unfused({ ...segment, segment: before[2], index: segment.index + 1 })];
    const characters = Array.from(text);
    if (characters.length < 2 || !/^[\p{scx=Hiragana}ー]+$/u.test(text)) return [segment];
    let offset = 0;
    return characters.map(character => {
      const piece = { ...segment, segment: character, index: segment.index + offset, fused: true,
        piece: { index: segment.index, length: text.length, text } };
      offset += character.length;
      return piece;
    });
  }

  // Whether pieces are exactly one piece of the segmenter's, split by `unfused`: shown whole while
  // the dictionary has nothing better.
  const wholePiece = segments => {
    const first = segments[0], last = segments[segments.length - 1];
    return Boolean(first.piece && last.piece) && first.piece.index === last.piece.index && first.index === first.piece.index
      && last.index + last.segment.length === first.piece.index + first.piece.length;
  };


  function japaneseRuns(segments) {
    const runs = [];
    let run = [];
    for (const segment of segments.flatMap(unfused)) {
      const previous = run[run.length - 1];
      if (previous && previous.index + previous.segment.length !== segment.index) { runs.push(run); run = []; }
      run.push(segment);
    }
    if (run.length) runs.push(run);
    return runs;
  }

  const noWordStart = /^[っッーゃゅょぁぃぅぇぉゎ]/u;
  const joined = (run, start, end) => run.slice(start, end).map(segment => segment.segment).join('');

  // The text of every run of two or more adjacent pieces that could be one word. Reading Mode asks
  // the pack for their dictionary forms before joining them with `japaneseWords`.
  function japaneseSpans(segments) {
    const spans = new Set();
    for (const run of japaneseRuns(segments)) {
      for (let start = 0; start < run.length; start++) {
        // No word begins with a small kana or ー.
        if (noWordStart.test(run[start].segment)) continue;
        for (let end = start + 2; end <= Math.min(run.length, start + japaneseLimits.segments); end++) {
          const text = joined(run, start, end);
          if (text.length > japaneseLimits.characters) break;
          spans.add(text);
        }
      }
    }
    return [...spans];
  }

  // Whether adjacent pieces read as one word, given the dictionary forms the pack resolves their
  // text to and `formsOf` for other text. Particle pieces (`japaneseParticles`) mark where one
  // word ends and the next begins, so a span is not one word when:
  // - it is a word followed by a particle (ないと, これは);
  // - its dictionary form keeps a particle piece that stands between two words (を|して → をして,
  //   事|が|ある → 事がある, 気|を|つけ|ながら → 気をつける): a phrase whose words are judged one
  //   by one.
  // Pieces that only look like particles stay in their word: 行|か|ない → 行く, 抜|か|した →
  // 抜かす, よ|かった → 良い, 飛び|か|かって → 飛びかかる (かかって is a word with that か).
  function japaneseSpanIsWord(segments, forms, formsOf, previous = '') {
    // A particle split off a fused piece (`unfused`) is not a word boundary of its own.
    const pieces = segments.map(segment => segment.fused ? '' : segment.segment);
    if (!forms?.length) return false;
    // No word begins with a small kana or ー (って in 可愛|が|って is an ending, not the particle).
    const word = text => Boolean(formsOf(text)?.length) && !noWordStart.test(text);
    const text = (start, end) => segments.slice(start, end).map(segment => segment.segment).join('');
    // Particles side by side stay particles: のに|と, not 二兎.
    if (segments.every(segment => !segment.fused && japaneseParticles.has(segment.segment))) return false;
    // A word and the particle after it are two words (ない|と, これ|は); け|が is 怪我. で and だ
    // also end the te- and ta-forms of verbs in ぐ, ぬ, ぶ and む: かい|で is 嗅いで.
    const last = pieces[pieces.length - 1];
    if (japaneseParticles.has(last) && word(text(0, segments.length - 1))
      && !(['で', 'だ'].includes(last) && forms.every(form => /[ぐぬぶむ]$/u.test(form)))) return false;
    // A particle followed by a word is that particle and that word: に|なって, not 担う, unless the
    // dictionary writes the whole span as a word of its own or it is the copula (である, でした).
    // No particle follows が or を, so after them the piece is part of the word: 霧|が|か|かって|いる
    // is かかっている. を is always a particle of its own.
    // The particle's kana also begin a compound verb the dictionary writes with a kanji and the
    // particle's last kana, followed by the next word's form: のみ|込み is 飲み込む (飲み + 込み).
    const compound = () => (formsOf(text(1)) || []).some(rest => forms.some(form => {
      const head = form.slice(0, -rest.length);
      return form.length > rest.length && form.endsWith(rest) && /^\p{Script=Han}/u.test(head)
        && head.length > 1 && head.endsWith(pieces[0].slice(-1));
    }));
    if (pieces[0] === 'を' || (japaneseParticles.has(pieces[0]) && !japaneseFinalParticles.has(pieces[0]) && word(text(1))
      && !forms.includes(text(0)) && !forms.some(form => japaneseCopula.has(form)) && !['が', 'を'].includes(previous)
      && !compound())) return false;
    for (let index = 1; index < pieces.length - 1; index++) {
      const piece = pieces[index];
      // を only ever marks an object.
      if (piece === 'を') return false;
      // A sentence-final particle never stands between two words: 構|わ|ない is 構わない.
      if (!japaneseParticles.has(piece) || japaneseFinalParticles.has(piece) || !word(text(0, index)) || !word(text(index + 1))) continue;
      if (japaneseVerbInitials.has(piece) && word(text(index))) continue;
      if (forms.some(form => String(form).slice(1).includes(piece))) return false;
    }
    return true;
  }

  // Words that begin or end inside one of the segmenter's pieces cost more than words that keep
  // its boundaries, so に|かえって wins over にか|えって. Breaking a piece that is a word itself
  // costs most: な|もの|に, not なも (南無) and のに; a piece that is not a word is more often the
  // segmenter's mistake (珍重|し|てく|れた is 珍重して and くれた).
  function seams(run, start, end, formsOf) {
    const first = run[start], last = run[end - 1], next = run[end];
    // The segmenter also glues the copula to the word before it (そうだ|ろう is そう and だろう).
    const cost = (piece, after) => after.segment !== 'だ' && formsOf(piece.text)?.length ? 0.5 : 0.1;
    return (first.piece && first.index !== first.piece.index ? cost(first.piece, first) : 0)
      + (last.piece && last.index + last.segment.length !== last.piece.index + last.piece.length ? cost(last.piece, next) : 0);
  }

  // A particle before a word is that particle alone (と|おもって, not 十 and 持つ), more so right
  // after a word (兄|は|やに, not はや), unless nothing else fits (である, け|が for 怪我).
  function particleStart(run, start, end) {
    if (end - start < 2) return 0;
    const first = run[start], previous = run[start - 1], last = run[end - 1];
    const particle = piece => !piece.fused && japaneseParticles.has(piece.segment) && !japaneseFinalParticles.has(piece.segment);
    // Ending with one is as unlikely: が|な|い|と is が and ない, not がな and 意図.
    return (particle(first) ? (previous && !japaneseParticles.has(previous.segment) ? 0.6 : 0.3) : 0)
      + (particle(last) ? 0.6 : 0);
  }

  // A word that starts with a particle's kana yields to the particle when the kana after it
  // begin a longer word written with a kanji: 斜|に|つき出した, not につき (に付き) and 出した.
  // (な|もの keeps もの, which nothing longer follows.) The copula's forms instead take what
  // follows: そう|だろう, not そうだ|ろう.
  function leadingParticle(run, start, end, forms, formsOf) {
    if (end - start < 2) return 0;
    if (/^[だで]/u.test(run[start].segment) && forms.some(form => japaneseCopula.has(form))) return -0.3;
    // After a word, a particle and the copula are those two (しまった|から|だ, not 体).
    const previous = run[start - 1];
    if (previous && !japaneseParticles.has(previous.segment)) {
      for (let middle = start + 1; middle < end; middle++) {
        const particle = joined(run, start, middle);
        if (particle.length > 1 && japaneseParticles.has(particle)
          && (formsOf(joined(run, middle, end)) || []).some(form => japaneseCopula.has(form))) return 1.5;
      }
    }
    const first = run[start];
    if (!first.fused || !japaneseParticles.has(first.segment) || japaneseFinalParticles.has(first.segment)) return 0;
    for (let later = end + 1; later <= Math.min(run.length, start + 1 + japaneseLimits.segments); later++) {
      const text = joined(run, start + 1, later);
      if (text.length > japaneseLimits.characters) break;
      if (/\p{Script=Han}/u.test(text) && formsOf(text)?.length) return 1;
    }
    return 0;
  }

  // Joins the pieces Intl.Segmenter splits Japanese into back into dictionary words: 食|べ|ま|した
  // → 食べました, 云|っ|た → 云った, 下|人 → 下人. `formsOf(text)` gives the dictionary forms the
  // pack resolves a span to; `marked(text)` says whether the reader judged the span as written.
  // Each run is split into the words that leave the fewest characters outside any word, then into
  // the fewest words (see `seams` and the particle rule for ties), preferring longer words first. A piece that is not a word stays on its own.
  // Returns segment-like `{ segment, index, isWordLike }` values.
  function japaneseWords(segments, formsOf, marked = () => false) {
    const words = [];
    const known = text => japaneseParticles.has(text) || japanesePrefixes.has(text) || !/\p{L}/u.test(text) || marked(text) || Boolean(formsOf(text)?.length);
    for (const run of japaneseRuns(segments)) {
      const cost = [0], from = [0];
      for (let end = 1; end <= run.length; end++) {
        cost[end] = Infinity;
        for (let start = Math.max(0, end - japaneseLimits.segments); start < end; start++) {
          const text = joined(run, start, end);
          if (end - start > 1 && text.length > japaneseLimits.characters) continue;
          const pieces = run.slice(start, end);
          if (end - start > 1 && !(marked(text) || japaneseSpanIsWord(pieces, formsOf(text), formsOf, run[start - 1]?.segment) || wholePiece(pieces))) continue;
          const value = cost[start] + 1 + (known(text) ? 0 : 1000 * text.length) + seams(run, start, end, formsOf)
            + particleStart(run, start, end)
            // A lone particle is likelier than a word that swallows it (に|わかった, not 庭|かった).
            - (end - start === 1 && japaneseParticles.has(text) ? 0.05 : 0)
            + leadingParticle(run, start, end, formsOf(text) || [], formsOf);
          if (value <= cost[end]) { cost[end] = value; from[end] = start; }
        }
      }
      const cuts = [];
      for (let end = run.length; end > 0; end = from[end]) cuts.unshift([from[end], end]);
      for (const [start, end] of cuts) words.push({ segment: joined(run, start, end), index: run[start].index, isWordLike: true });
    }
    return words;
  }

  // Tracked phrases: the snapshot's spellings of two or more words (`wordCount`), which Reading
  // Mode matches before single words, and the most words one spans (at most 32). In languages
  // written with spaces, a run of letters is one word and is not segmented.
  function phraseSet(keys, language, wordCount) {
    const phrases = new Set();
    let limit = 1;
    const spaced = !['ja', 'zh', 'th', 'lo', 'km', 'my'].includes(primaryLanguage(language));
    for (const key of keys) {
      if (spaced && /^[\p{L}\p{M}]+$/u.test(key)) continue;
      const length = wordCount(key);
      if (length < 2) continue;
      phrases.add(key);
      limit = Math.max(limit, Math.min(32, length));
    }
    return { phrases, limit };
  }

  // The units Reading Mode underlines in a block: each tracked phrase (`phrases`, up to `limit`
  // tokens, longest first) and each other countable token. Tokens are segment-like
  // `{ segment, index }` values in `text`. Returns `{ start, end, text, key, phrase }`.
  function readingUnits(tokens, text, { phrases, limit = 1, language, keyOf = value => matchKey(value, language) }) {
    const units = [];
    for (let index = 0; index < tokens.length; index++) {
      const head = tokens[index];
      let last = head;
      for (let candidate = Math.min(tokens.length - 1, index + limit - 1); candidate > index; candidate--) {
        const tail = tokens[candidate];
        if (phrases.has(keyOf(text.slice(head.index, tail.index + tail.segment.length)))) {
          last = tail;
          index = candidate;
          break;
        }
      }
      if (last === head && !isCountableWord(head, language)) continue;
      const start = head.index, end = last.index + last.segment.length;
      const value = text.slice(start, end);
      units.push({ start, end, text: value, key: keyOf(value), phrase: last !== head });
    }
    return units;
  }

  // The sentence around `start`..`end` of a block's `text`, from segmenters for the page language
  // (`word` and `sentence` granularity): its text, whether the selection starts it (`initial`),
  // how often `expression` occurs as whole words before it there (`occurrence`), and up to 32
  // characters of the block on each side (`prefix`, `suffix`), so a card's source finds it again.
  function sentenceContext(text, start, end, expression, language, segmenters) {
    const context = start !== undefined && end !== undefined
      ? Array.from(segmenters.sentence.segment(text)).find(value => start >= value.index && end <= value.index + value.segment.length)
      : null;
    const sentence = context?.segment?.trim() || '';
    // A capitalized word that starts its sentence (He, Do) may be an ordinary lowercase word.
    const initial = Boolean(context) && startsSentence(context.segment.slice(0, start - context.index));
    let occurrence = 0;
    if (context) {
      const prefix = context.segment.slice(0, start - context.index).toLocaleLowerCase(language);
      const sought = expression.toLocaleLowerCase(language);
      const starts = new Set(Array.from(segmenters.word.segment(prefix), part => part.index));
      for (let match = prefix.indexOf(sought); match >= 0; match = prefix.indexOf(sought, match + sought.length)) {
        if (starts.has(match) && (match + sought.length === prefix.length || starts.has(match + sought.length))) occurrence++;
      }
    }
    const collapse = value => value.replace(/\s+/g, ' ');
    const prefix = start !== undefined ? collapse(text.slice(0, start)).trimStart().slice(-32) : '';
    const suffix = end !== undefined ? collapse(text.slice(end)).trimEnd().slice(0, 32) : '';
    return { sentence, occurrence, prefix, suffix, initial };
  }

  // Share of word occurrences that are known. Ignored words are left out; `newWords`
  // counts distinct unassessed words. Takes `{ key, state }` occurrences.
  function coverage(words) {
    let counted = 0, known = 0;
    const fresh = new Set();
    for (const { key, state } of words) {
      if (state === 'ignored') continue;
      counted++;
      if (state === 'known') known++;
      if (state === 'unassessed') fresh.add(key);
    }
    return { counted, known, newWords: fresh.size, percent: counted ? Math.floor(known * 100 / counted) : null };
  }

  // What the panel says about one spelling, from its `GET /v1/known-words?expression=` rows.
  // `fallback` is the snapshot state, used when the spelling has no rows (for example, known
  // through its dictionary form).
  function describe(rows, fallback = 'unassessed') {
    const general = rows.find(row => !row.term?.sense);
    const state = rows.find(row => row.expressionState)?.expressionState || fallback;
    let detail = '';
    if (state === 'known') {
      const marked = general?.judgment === 'known' ? general : rows.find(row => row.judgment === 'known');
      detail = marked ? (marked.origin === 'archivedReviews' ? 'Kept from deleted cards' : 'Marked by you')
        : rows.some(row => row.readingMature) ? 'From reviews' : rows.length ? '' : 'Through its dictionary form';
    }
    return {
      state, label: labels[state] || labels.unassessed, detail,
      clozeMature: rows.some(row => row.clozeMature), explicit: explicit.has(general?.judgment),
      previous: general?.judgment || 'reviewHistory',
    };
  }

  // The dictionary form of an exact pack search, when every entry agrees on one.
  function lemmaFromEntries(entries, language) {
    const forms = (entries || []).map(entry => entry.canonicalForm?.text?.value?.trim()).filter(Boolean);
    return new Set(forms.map(form => matchKey(form, language))).size === 1 ? forms[0] : undefined;
  }

  // "Mark the rest as known": each distinct unassessed single word on the page, except words
  // the reader opened here (`touched` match keys) or whose dictionary form they opened. A word
  // is listed lowercase when the page has it lowercase anywhere, else as first written. Takes
  // `{ key, text, state, phrase }` occurrences; `formsOf` and `lemmaOf` take a match key.
  function restOfPage(words, { language, touched = new Set(), formsOf = () => [], lemmaOf = () => undefined }) {
    const lower = text => text.toLocaleLowerCase(language);
    const chosen = new Map();
    const opened = word => touched.has(word.key) || (formsOf(word.key) || []).some(form => touched.has(matchKey(form, language)));
    for (const word of words) {
      if (word.phrase || word.state !== 'unassessed' || opened(word)) continue;
      const prior = chosen.get(word.key);
      if (!prior || (prior !== lower(prior) && word.text === lower(word.text))) chosen.set(word.key, word.text);
    }
    return Array.from(chosen, ([key, expression]) => {
      const lemma = lemmaOf(key);
      return { key, term: { expression, ...(lemma ? { lemma } : {}) }, judgment: 'known' };
    });
  }

  function chunks(values, size = batchLimit) {
    const result = [];
    for (let index = 0; index < values.length; index += size) result.push(values.slice(index, index + size));
    return result;
  }

  // `items` from the nearest to the viewport to the farthest, by `distance(item)`: 0 on screen,
  // otherwise pixels above or below it. Ties keep page order.
  function nearestFirst(items, distance) {
    return items.map((item, index) => [distance(item), index, item])
      .sort((left, right) => left[0] - right[0] || left[1] - right[1]).map(([, , item]) => item);
  }

  // The next keys to ask the pack about, the screen first. `blocks` are segmented blocks nearest
  // first, each `{ visible, top, words, spans }` of match keys (`top`: its position on the page);
  // `open(key)` is whether a key still needs asking. While the screen has open keys, they are split
  // into `batches` of about `screen` keys, from the top of the screen down, each block's words and
  // shorter spans before its longer ones and a block's keys in one batch where they fit, so each
  // answer joins whole paragraphs and the screen fills in from the top. Otherwise one batch takes
  // the rest, nearest first. Returns `{ words, batches, screen }`.
  function formsBatch(blocks, open, { screen = 1000, page = 20000 } = {}) {
    const taken = new Set();
    const fresh = key => !taken.has(key) && open(key) && taken.add(key);
    const batches = [];
    let current = [];
    const visible = blocks.filter(block => block.visible)
      .map((block, index) => [block.top ?? 0, index, block]).sort((left, right) => left[0] - right[0] || left[1] - right[1]);
    for (const [, , block] of visible) {
      const keys = [...block.words, ...[...block.spans].sort((left, right) => left.length - right.length)].filter(fresh);
      if (current.length && current.length + keys.length > screen) { batches.push(current); current = []; }
      for (const key of keys) {
        current.push(key);
        if (current.length >= screen) { batches.push(current); current = []; }
      }
    }
    if (current.length) batches.push(current);
    if (batches.length) return { words: batches.flat(), batches, screen: true };
    const words = [];
    for (const block of blocks) {
      for (const key of [...block.words, ...block.spans]) {
        if (words.length >= page) break;
        if (fresh(key)) words.push(key);
      }
      if (words.length >= page) break;
    }
    return { words, batches: words.length ? [words] : [], screen: false };
  }

  // Bands are `{ end, sample, known }` from most frequent. Returns how many top words to mark:
  // every band up to the first one where the learner knows less than 80% of the sample.
  function placementTarget(bands, total = Infinity) {
    let end = 0;
    for (const band of bands) {
      if (!band.sample || band.known / band.sample < 0.8) break;
      end = band.end;
    }
    return Math.min(end, total);
  }

  return { batchLimit, chunks, compoundSpellings, coverage, describe, englishBases, formsBatch, formsIn, formsPacks, hyphenChains, isCountableWord,
    japaneseSpans, japaneseWords, joinCompounds, lemmaFromEntries, lookup, matchKey, phraseSet, readingUnits, sentenceContext,
    startsSentence, nearestFirst, placementTarget, primaryLanguage, record, restOfPage, stateFor, withoutStress };
})();
