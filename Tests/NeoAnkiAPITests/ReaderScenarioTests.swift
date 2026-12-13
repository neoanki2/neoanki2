import Foundation
import NeoAnkiTestSupport
@testable import NeoAnkiAPI
import NeoAnkiCore
import NeoAnkiVocabularyKit
import Testing

// Reader scenarios over the committed corpus: a learner reads public-domain English, Japanese,
// and Ukrainian texts with real dictionary entries, through the endpoints the Chrome companion
// calls. Known words come from each test, never from a user's library.

private func sortedJSON(_ value: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
}

/// Words whose exact lookups are recorded for the reader scenarios (packs/lookups.json).
private let lookupSamples: [String: [String]] = [
    "en": ["said", "say", "bank", "lead", "days", "taking", "was", "went", "better", "rabbit", "alice", "sister",
           "pictures", "don't", "o'clock", "shew", "to-day", "colour", "favourable", "the", "netherfield", "a",
           "variation", "door-nail", "pigeons", "goblin", "cherries", "wanted", "animals", "animal", "looked", "look", "its", "it", "i", "am", "be",
           "good", "picture", "pictures", "xvii", "mr", "scrooge's", "scrooge", "fortune", "truth",
           // Homographs, capitals, function words, compounds, and archaic spellings (docs/testing/dictionary-quirks.md).
           "come", "see", "have", "do", "in", "he", "no", "windows", "window", "will", "can", "cannot", "at", "may",
           "died", "die", "dy", "di", "women", "woman", "develope", "develop", "door-nail", "door nail", "doornail",
           "to-morrow", "to morrow", "tomorrow", "whisk-tailed", "whisk tailed", "whisktailed", "whisk-tail",
           "whisk tail", "whisktail", "whisk-taile", "whisk taile", "whisktaile", "pine-apples", "pineapple",
           // Common inflections before rare own entries; function words by case and base form.
           "are", "fell", "fall", "felt", "feel", "found", "find", "saw", "spoke", "speak", "thought", "think",
           "wound", "wind", "ground", "lay", "lie", "us", "as", "if", "that", "while", "like", "up",
           "mrs", "christmas", "cans", "likes"],
    "ja": ["親譲り", "無鉄砲", "損", "小学校", "二階", "飛び降りる", "飛び降りて", "腰", "事", "ある", "知れぬ", "冗談",
           "紳士", "鉄砲", "犬", "山奥", "下人", "羅生門", "雨", "科学者", "あたま", "頭", "食べる", "云う", "云った",
           "大門", "見返り柳", "々", "一週間", "ぴかぴか", "下", "人", "云", "思う", "っ", "の", "ない", "地震",
           "ありま", "ました", "といふ", "抜かす", "抜かした", "為る", "している", "死ぬ", "食べました"],
    "uk": ["лис", "лиса", "лисі", "микита", "м'ясо", "м'яса", "м’яса", "мʼяса", "хитрий", "ліс", "лісі", "його",
           "стрільці", "псами", "заліза", "нічим", "кінця", "день", "руками", "гордим", "весна", "думи", "сльози",
           "ґрунт", "що", "умру", "могилі", "intermezzo", "contra", "ja", "мене", "я", "в", "осїннї", "соціольоґії",
           "соціології", "лисиця", "пес", "кни́жка", "i", "кровъю"],
]

/// The dictionary forms of every corpus word (and Japanese span) from each pack, and exact lookups
/// of sample words, match the recorded fixtures the JavaScript scenario tests read. Record them again after
/// rebuilding the packs: `NEOANKI_RECORD_READING_FORMS=1 swift test --filter ReaderScenario`.
@Test func readerScenarioRecordedDictionaryAnswersMatchThePacks() async throws {
    let reader = try await Reader.start()
    let words = try ReadingCorpus.requestedKeys()
    var forms: [String: [String: [String]]] = [:]
    var lookups: [String: [String: [String: Any]]] = [:]
    for pack in try ReadingCorpus.packs() {
        let language = pack.language
        forms[pack.id] = try await reader.dictionaryForms(pack: pack.id, language: language, words: words[language] ?? [])
        for word in lookupSamples[language] ?? [] {
            lookups[language, default: [:]][word, default: [:]][pack.id] = try await reader.lookUp(word, pack: pack.id, language: language)
        }
    }
    let formsURL = ReadingCorpus.packsDirectory.appendingPathComponent("dictionary-forms.json")
    let lookupsURL = ReadingCorpus.packsDirectory.appendingPathComponent("lookups.json")
    let recordedForms = try sortedJSON(forms)
    let recordedLookups = try sortedJSON(lookups)
    if ProcessInfo.processInfo.environment["NEOANKI_RECORD_READING_FORMS"] == "1" {
        try recordedForms.write(to: formsURL)
        try recordedLookups.write(to: lookupsURL)
    }
    let committedForms = try JSONSerialization.jsonObject(with: Data(contentsOf: formsURL)) as? [String: [String: [String]]]
    #expect(committedForms == forms, "Record dictionary-forms.json again after rebuilding the packs.")
    let committedLookups = try JSONSerialization.jsonObject(with: Data(contentsOf: lookupsURL))
    #expect(try sortedJSON(committedLookups) == recordedLookups, "Record lookups.json again after rebuilding the packs.")
}

/// Opt-in dictionary audit for the quirk catalogue (docs/testing/dictionary-quirks.md): every
/// corpus word through dictionary forms and exact lookup in each pack for its language, and the
/// dictionary forms of the Japanese spans Reading Mode asks about (`spanForms`).
/// `NEOANKI_READING_AUDIT=/path/audit.json swift test --filter readerScenarioDictionaryAudit`.
/// `NEOANKI_READING_AUDIT_PACKS=/path/Vocabulary Packs` audits another pack directory instead;
/// point it only at a disposable copy, because the service may write caches beside the packs.
@Test func readerScenarioDictionaryAudit() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let output = environment["NEOANKI_READING_AUDIT"] else { return }
    var reader = try await Reader.start()
    if let packs = environment["NEOANKI_READING_AUDIT_PACKS"] {
        let store = try ItemStore(databaseURL: apiTestDatabaseURL())
        try await store.bootstrap()
        let api = NeoAnkiAPIService(
            store: store, authorization: APIAuthorizationStore(persistence: InMemoryAPICredentialPersistence()),
            pairingApprover: ApproveAllPairings(), applicationVersion: "test",
            vocabularyRootURL: URL(fileURLWithPath: packs, isDirectory: true)
        )
        reader = Reader(api: api, store: store, token: try await pair(api, scopes: ["vocabulary.read"]), origin: nil)
    }
    let listed = try await reader.call(.get, "/v1/vocabulary-packs")
    let installed = (listed.body as? [String: Any])?["data"] as? [[String: Any]] ?? []
    let words = try ReadingCorpus.wordCounts()
    let requested = try ReadingCorpus.requestedKeys()
    var report: [String: Any] = ["packs": installed]
    var spanForms: [String: [String: [String]]] = [:]
    var byLanguage: [String: Any] = [:]
    for language in ReadingCorpus.languages {
        let packs = installed.filter { ($0["languages"] as? [String] ?? []).contains { $0.hasPrefix(language) } }
        var rows: [String: Any] = [:]
        let list = (words[language] ?? [:]).keys.sorted()
        var forms: [String: [String: [String]]] = [:]
        for pack in packs {
            let id = try #require(pack["id"] as? String)
            if (pack["capabilities"] as? [String] ?? []).contains("morphology") {
                let resolved = try await reader.dictionaryForms(pack: id, language: language, words: requested[language] ?? list)
                forms[id] = resolved
                if language == "ja" { spanForms[id] = resolved }
            }
        }
        for word in list {
            var row: [String: Any] = ["count": words[language]?[word] ?? 0]
            for pack in packs {
                let id = try #require(pack["id"] as? String)
                let entries = try await reader.lookUp(word, pack: id, language: language)
                row[id] = [
                    "forms": forms[id]?[word] as Any,
                    "entries": entries.map { entry -> [String: Any] in
                        let canonical = entry["canonicalForm"] as? [String: Any]
                        let senses = entry["senses"] as? [[String: Any]] ?? []
                        return [
                            "canonical": (canonical?["text"] as? [String: Any])?["value"] as Any,
                            "traits": canonical?["grammaticalFeatures"] as Any,
                            "senses": senses.count,
                            "labels": senses.map { $0["labels"] as? [String] ?? [] },
                            "definitions": senses.prefix(3).map { sense in
                                (sense["definitions"] as? [[String: Any]] ?? []).map { ($0["text"] as? [String: Any]) as Any }
                            },
                        ]
                    },
                ]
            }
            rows[word] = row
        }
        byLanguage[language] = rows
    }
    report["languages"] = byLanguage
    report["spanForms"] = spanForms
    try sortedJSON(report).write(to: URL(fileURLWithPath: output))
}

/// One language's reading scenario: a word on the page known through its dictionary forms.
struct ReaderLanguage: Sendable, CustomTestStringConvertible {
    let language: String
    let pack: String
    /// The dictionary forms the reader knows, and a corpus spelling that resolves only to them.
    let lemmas: [String]
    let inflected: String
    var testDescription: String { language }

    static let all = [
        ReaderLanguage(language: "en", pack: "fixture.oewn.en", lemmas: ["be"], inflected: "was"),
        ReaderLanguage(language: "ja", pack: "fixture.jmdict.ja-en", lemmas: ["或る", "有る"], inflected: "ある"),
        ReaderLanguage(language: "uk", pack: "fixture.kaikki.uk", lemmas: ["ліс"], inflected: "лісу"),
    ]
}

/// The language's whole corpus through `POST /v1/reading/analysis`, as Reading Mode reads it:
/// every unit, coverage per thousand, and what "Mark the rest as known" would record.
private struct CorpusReading {
    var units: [[String: Any]] = []
    var counted = 0
    var known = 0
    var rest: [[String: Any]] = []
    var share: Int { known * 1_000 / max(counted, 1) }

    func state(of key: String) -> String? { units.first { $0["key"] as? String == key }?["state"] as? String }
}

private func readCorpus(_ reader: Reader, _ scenario: ReaderLanguage) async throws -> CorpusReading {
    var reading = CorpusReading()
    for text in try ReadingCorpus.texts(scenario.language) {
        let response = try await reader.call(.post, "/v1/reading/analysis", json: [
            "language": scenario.language, "packId": scenario.pack, "restOfPage": [:] as [String: Any],
            "blocks": text.blocks.enumerated().map { ["id": "\($0.offset)", "text": $0.element] },
        ])
        #expect(response.status == 200, "\(text.slug): \(String(describing: response.body))")
        let body = try #require(response.body as? [String: Any])
        for block in body["blocks"] as? [[String: Any]] ?? [] { reading.units += block["units"] as? [[String: Any]] ?? [] }
        let coverage = try #require(body["coverage"] as? [String: Any])
        reading.counted += coverage["counted"] as? Int ?? 0
        reading.known += coverage["known"] as? Int ?? 0
        // Each text is one page: a word new on two pages is listed by both.
        let listed = Set(reading.rest.compactMap { $0["key"] as? String })
        reading.rest += (body["restOfPage"] as? [[String: Any]] ?? []).filter { !listed.contains($0["key"] as? String ?? "") }
    }
    return reading
}

/// The state Reading Mode shows for `word` on a page of its own.
private func pageState(_ reader: Reader, _ scenario: ReaderLanguage, _ word: String) async throws -> String? {
    let response = try await reader.call(.post, "/v1/reading/analysis", json: [
        "language": scenario.language, "packId": scenario.pack, "blocks": [["id": "word", "text": word]],
    ])
    let units = ((response.body as? [String: Any])?["blocks"] as? [[String: Any]])?.first?["units"] as? [[String: Any]] ?? []
    #expect(units.count == 1, "\(word): \(units)")
    return units.first?["state"] as? String
}

/// A reader marks a book's frequent words known in one batch, judges single words known, not
/// known, and ignored, marks the rest, and undoes; the page Reading Mode analyzes follows each
/// step, through dictionary forms from the language's real pack.
@Test(arguments: ReaderLanguage.all)
func readerScenarioMarksWordsAndUndoes(_ scenario: ReaderLanguage) async throws {
    let reader = try await Reader.start()
    let language = scenario.language
    let counts = try #require(try ReadingCorpus.wordCounts()[language])
    let forms = try await reader.dictionaryForms(pack: scenario.pack, language: language, words: counts.keys.sorted())
    let empty = try await readCorpus(reader, scenario)
    #expect(empty.known == 0 && empty.counted > 1_000)
    #expect(try await pageState(reader, scenario, scenario.inflected) == "unassessed")

    // The 200 most frequent dictionary forms of the book, as a returning learner would import them.
    var totals: [String: Int] = [:]
    for (word, count) in counts {
        let found = forms[word] ?? []
        totals[found.count == 1 ? VocabularyTerm.matchKey(found[0], language: language) : word, default: 0] += count
    }
    // The scenario's inflected spelling is left for the reader to meet on the page.
    let frequent = totals.filter { $0.key != scenario.inflected }
        .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(200).map(\.key)
    let imported = try await reader.judge(frequent.map { ($0, $0, "known") }, language: language)
    let learner = try await readCorpus(reader, scenario)
    // Reading Mode does not count Japanese particles, the most frequent pieces of the text.
    #expect(learner.share > (language == "ja" ? 200 : 300) && learner.share < 1_000, "\(language): \(learner.share)‰ known")

    // Knowing the dictionary forms makes the inflected spelling known; one not-known form keeps it unassessed.
    try await reader.judge(scenario.lemmas.map { ($0, $0, "known") }, language: language)
    #expect(try await pageState(reader, scenario, scenario.inflected) == "known")
    if scenario.lemmas.count > 1 {
        let doubt = try await reader.judge([(scenario.lemmas[0], scenario.lemmas[0], "unfamiliar")], language: language)
        #expect(try await pageState(reader, scenario, scenario.inflected) == "unassessed")
        try await reader.undo(batch: doubt)
    }

    // Single judgments from the panel: not known, then ignored (a name), each visible at once.
    let rare = try #require(learner.units.filter { $0["countable"] as? Bool == true && $0["kind"] as? String == "word"
        && $0["state"] as? String == "unassessed" }.compactMap { $0["key"] as? String }.sorted().first)
    for (judgment, state) in [("unfamiliar", "unfamiliar"), ("ignored", "ignored")] {
        let response = try await reader.call(.post, "/v1/known-words/judgments", key: UUID().uuidString,
                                             json: ["term": ["language": language, "expression": rare], "judgment": judgment])
        #expect(response.status == 200)
        #expect(try await pageState(reader, scenario, rare) == state)
    }

    // Mark the rest: every still-unassessed word in one batch, as the analysis lists them; a
    // retried request replays it.
    let current = try await reader.snapshot(language)
    let rest = try await readCorpus(reader, scenario).rest
    #expect(!rest.isEmpty)
    #expect(!rest.contains { $0["key"] as? String == rare })
    let entries = rest.map { entry -> [String: Any] in
        var term: [String: Any] = ["language": language, "expression": entry["expression"] as? String ?? ""]
        if let lemma = entry["lemma"] as? String { term["lemma"] = lemma }
        return ["term": term, "judgment": entry["judgment"] as? String ?? ""]
    }
    let key = "mark-the-rest-\(language)"
    let marked = try await reader.call(.post, "/v1/known-words/judgment-batches", key: key, json: ["entries": entries])
    let retried = try await reader.call(.post, "/v1/known-words/judgment-batches", key: key, json: ["entries": entries])
    #expect(marked.status == 201 && retried.status == 201)
    #expect(try sortedJSON(marked.body ?? [:]) == sortedJSON(retried.body ?? [:]))
    #expect((marked.body as? [String: Any])?["recorded"] as? Int == rest.count)
    let finished = try await readCorpus(reader, scenario)
    // Known words can join Japanese pieces differently (ちんと), so a page may show a word or
    // two it did not before; every word marked is known wherever it still appears.
    #expect(finished.rest.count * 100 <= rest.count, "\(finished.rest.prefix(8))")
    #expect(language == "ja" || finished.rest.isEmpty)
    #expect(rest.allSatisfy { finished.state(of: $0["key"] as? String ?? "").map { $0 == "known" } ?? true })
    #expect(rest.filter { finished.state(of: $0["key"] as? String ?? "") != nil }.count * 100 >= rest.count * 99)
    #expect(finished.state(of: rare) == "ignored")

    // Undo restores the page as it was before marking the rest, then before the import.
    try await reader.undo(batch: try #require((marked.body as? [String: Any])?["batchId"] as? String))
    #expect(try await reader.snapshot(language).expressions == current.expressions)
    #expect(try await readCorpus(reader, scenario).rest.count == rest.count)
    try await reader.undo(batch: imported)
    let undone = try await reader.snapshot(language)
    #expect(frequent.allSatisfy { undone.lemmas[$0] != .known || scenario.lemmas.contains($0) })
}

/// A sentence from each language's corpus, with the word a reader saves an item for.
private let cardSentences: [(language: String, slug: String, word: String, sentence: String)] = [
    ("en", "pride-and-prejudice-chapters-1-2", "fortune",
     "It is a truth universally acknowledged, that a single man in possession of a good fortune must be in want of a wife."),
    ("ja", "botchan-1", "親譲り", "親譲りの無鉄砲で小供の時から損ばかりしている。"),
    ("uk", "farbovanyi-lys", "м'яса",
     "Скільки разів гонили його стрільці, тровили його Псами, заставляли на нього заліза або підкидали йому затроєного м'яса, нічим не могли йому доїхати кінця."),
]

/// An API client saves a corpus word as an item with its dictionary meaning, its sentence, and
/// the sentence's source: a create with a source, a retry after a lost response that yields one
/// item, a duplicate warning for the next item from the same word, an edit (PUT with the current
/// ETag, keeping the source), a stale edit refused, and a delete.
@Test func readerScenarioSavesSourcedItemsFromCorpusSentences() async throws {
    let reader = try await Reader.start()
    let basic = BuiltInItemTypes.basicID.uuidString.lowercased()
    let front = BuiltInItemTypes.frontFieldID.uuidString.lowercased()
    let back = BuiltInItemTypes.backFieldID.uuidString.lowercased()
    let packs = try ReadingCorpus.packs()
    for (language, slug, word, sentence) in cardSentences {
        let text = try String(contentsOf: ReadingCorpus.directory.appendingPathComponent("\(language)/\(slug).txt"), encoding: .utf8)
        #expect(text.contains(sentence), "\(slug) quotes the sentence")
        let pack = try #require(packs.first { $0.language == language })
        let entry = try #require(try await reader.lookUp(word, pack: pack.id, language: language).first)
        let senses = entry["senses"] as? [[String: Any]] ?? []
        let meaning = try #require(((senses.first?["definitions"] as? [[String: Any]])?.first?["text"] as? [String: Any])?["value"] as? String)
        let range = try #require(sentence.range(of: word))
        let source: [String: Any] = [
            "title": slug, "url": "https://example.org/\(slug)", "capturedAt": "2026-12-10T08:00:00Z",
            "excerpt": sentence,
            "locator": ["kind": "textQuote", "prefix": String(sentence[..<range.lowerBound].suffix(32)), "exact": word,
                        "suffix": String(sentence[range.upperBound...].prefix(32))],
        ]
        func body(_ id: String?, back value: String, source: Any? = nil) -> [String: Any] {
            var item: [String: Any] = [
                "itemTypeId": basic, "deckId": NSNull(), "tags": ["reading"],
                "fields": [["fieldId": front, "value": ["type": "text", "text": word, "lang": language]],
                           ["fieldId": back, "value": ["type": "text", "text": value]]],
            ]
            if let id { item["id"] = id }
            if let source { item["source"] = source }
            return item
        }
        let id = UUID().uuidString.lowercased()
        let create = body(id, back: "\(sentence)\n\n\(meaning)", source: source)
        let key = "create-\(language)"
        let created = try await reader.call(.post, "/v1/items", key: key, json: create)
        let retried = try await reader.call(.post, "/v1/items", key: key, json: create)
        #expect(created.status == 201 && retried.status == 201)
        #expect(try sortedJSON(created.body ?? [:]) == sortedJSON(retried.body ?? [:]))
        let saved = try await reader.store.listItems().filter { $0.id.uuidString.lowercased() == id }
        #expect(saved.count == 1)
        let locator = ((created.body as? [String: Any])?["source"] as? [String: Any])?["locator"] as? [String: Any]
        #expect(locator?["exact"] as? String == word)

        // The next card for the same word warns before saving anything.
        let check = try await reader.call(.post, "/v1/item-duplicate-checks", json: body(UUID().uuidString.lowercased(), back: meaning))
        #expect(check.status == 200)
        let candidates = (check.body as? [String: Any])?["candidates"] as? [[String: Any]] ?? []
        #expect(candidates.map { $0["itemId"] as? String } == [id])
        #expect(candidates.first?["reasonCodes"] as? [String] == ["same_first_field"])

        // Edit keeps the source when the body omits it; an edit from a stale copy is refused.
        let etag = try #require(created.headers["ETag"])
        let edited = try await reader.call(.put, "/v1/items/\(id)", ifMatch: etag, json: body(nil, back: meaning))
        #expect(edited.status == 200, "\(String(describing: edited.body))")
        #expect(((edited.body as? [String: Any])?["source"] as? [String: Any])?["excerpt"] as? String == sentence)
        let stale = try await reader.call(.put, "/v1/items/\(id)", ifMatch: etag, json: body(nil, back: "stale"))
        #expect(stale.status == 412)

        // Deleting removes the item.
        let deleted = try await reader.call(.delete, "/v1/items/\(id)", ifMatch: try #require(edited.headers["ETag"]))
        #expect(deleted.status == 204)
        #expect(try await reader.call(.get, "/v1/items/\(id)").status == 404)
    }
    #expect(try await reader.store.listItems().isEmpty)
}

/// Exact lookups find a word as it appears in text: stressed Ukrainian headwords and forms,
/// every apostrophe spelling, older Ukrainian spellings, and listed irregular forms, through the
/// companion's endpoint.
@Test func readerScenarioLooksUpWordsAsWritten() async throws {
    let reader = try await Reader.start()
    let canonical = { (entries: [[String: Any]]) in
        entries.map { (($0["canonicalForm"] as? [String: Any])?["text"] as? [String: Any])?["value"] as? String ?? "" }
    }
    #expect(canonical(try await reader.lookUp("лісу", pack: "fixture.kaikki.uk", language: "uk")) == ["ліс"])
    // Older spellings that the pack does not know find the entry of their modern spelling.
    #expect(canonical(try await reader.lookUp("осїннї", pack: "fixture.kaikki.uk", language: "uk")) == ["осінній"])
    #expect(canonical(try await reader.lookUp("кровъю", pack: "fixture.kaikki.uk", language: "uk")) == ["кров"])
    for spelling in ["м'яса", "м’яса", "мʼяса"] {
        let found = canonical(try await reader.lookUp(spelling, pack: "fixture.kaikki.uk", language: "uk"))
        #expect(found == ["м'ясо"], "\(spelling): \(found). Rebuilt packs list м'яса under м'ясо.")
    }
    let was = canonical(try await reader.lookUp("was", pack: "fixture.oewn.en", language: "en"))
    #expect(was == ["be"], "Exact lookups also match listed forms: OEWN lists was under be.")
    #expect(canonical(try await reader.lookUp("親譲り", pack: "fixture.jmdict.ja-en", language: "ja")) == ["親譲り"])
}

/// Japanese conjugations from the corpus resolve to their dictionary forms through the companion's
/// endpoint, checked against the parts of speech of the corpus pack's real JMdict entries, best
/// first. The same answers hold for a pack built without frequencies (JMdict priority tags), as
/// packs installed before them were.
@Test(arguments: [false, true])
func readerScenarioResolvesJapaneseConjugations(withoutFrequencies: Bool) async throws {
    let reader = try await Reader.start(withoutFrequencies: withoutFrequencies)
    let top: [String: String] = [
        // Ordinary conjugations.
        "云った": "云う", "抜かした": "抜かす", "死んだ": "死ぬ", "飛び降りて": "飛び降りる", "している": "為る",
        "知れぬ": "知れる", "使えぬ": "使える", "思わなかった": "思う", "見くびった": "見くびる", "わかった": "分かる",
        // An expression, interjection, or prenominal entry with the same spelling does not hide
        // the verb, which comes first (来た "here it comes", 困った "troublesome", 飛んで "zero").
        "来た": "来る", "困った": "困る", "飛んで": "飛ぶ", "出来た": "出来る", "尖った": "尖る", "構わない": "構う",
        "すれば": "為る",
        // The copula and its conjugations.
        "だった": "だ", "だろう": "だ", "でした": "です", "である": "である",
        // Kana spellings of common verbs and words, which a learner knows by their kanji headword.
        "する": "為る", "した": "為る", "いる": "居る", "いた": "居る", "ある": "有る", "あった": "有る", "なる": "成る",
        "なって": "成る", "この": "此の", "その": "其の", "こと": "事", "ない": "無い", "きた": "来る",
        // Endings and compounds the rules read (はずし, 白くって, さびれ方), a kanji variant read as a
        // verb stem (見え), an attested conjugation (とまっている, たって), and a listed kana-kanji spelling.
        "はずし": "外す", "白くって": "白い", "さびれ方": "寂れる", "見え": "見える", "とまっている": "止まる",
        "たって": "立つ", "つき出した": "突き出す",
        // An entry that is only archaic (出ず, the classical 出る) does not stop the conjugation either,
        // and a verb in がる that JMdict lists is that verb (こわがる: 怖がる, not 怖い).
        "出ず": "出る", "出ずに": "出る", "こわがる": "怖がる",
        // A kanji verb is its own headword before an entry whose examples tag it as an inflection (振れる).
        "触れる": "触れる",
    ]
    // Kana homophones by how often the BCCWJ corpus uses each word: 誰, not the sauce だれ; 付く
    // (44,047 uses), not 吐く, which JMdict marks usually kana when read つく (1,471); 履く for
    // はいた (3,145, over 排他, 350); 寝る (10,679), not 練る (893). A pack compiled without
    // frequencies still lists the same words, ranked by JMdict's other notes, except はいた: only
    // the counts show 履く is common enough to read before the words written はいた.
    var common: [String: String] = ["だれ": "誰", "とうとう": "到頭", "つれて": "連れる", "いと": "糸",
                                    "はいた": "履く", "ねられそう": "寝る", "そう": "然う", "どう": "如何"]
    for word in ["つく", "ついた", "ついたり", "ついて", "つかない", "つかなく"] { common[word] = "付く" }
    // Counts follow the reading and leave out affix uses: いそ is 磯, not ５０ (81,261 uses, all read
    // ごじゅう); せい is 所為, not 性 (75,759 of its uses are the suffix 〜性). A noun not usually
    // written in kana counts little for a kana spelling: おや, not 親; めいめい, 銘々 before 命名. A
    // verb that lists とき only as its bare stem (解く) follows the noun 時, and a noun that takes
    // する, a Sino-Japanese compound, counts less again: いと is 糸 before 意図.
    for (word, form) in ["いそ": "磯", "よそ": "余所", "せい": "所為", "おや": "おや", "めいめい": "銘々",
                         "ともした": "灯す", "動かされて": "動かす", "とき": "時"] { common[word] = form }
    let forms = try await reader.dictionaryForms(pack: "fixture.jmdict.ja-en", language: "ja",
                                                 words: Array(top.keys) + Array(common.keys) + ["二階", "だ", "です", "もんだ", "れた", "てく", "云", "っ"])
    for (word, form) in top.sorted(by: { $0.key < $1.key }) {
        #expect(forms[word]?.first == form, "\(word): \(forms[word] ?? [])")
    }
    for (word, form) in common.sorted(by: { $0.key < $1.key }) {
        if withoutFrequencies { if word != "はいた" { #expect(forms[word]?.contains(form) == true, "\(word): \(forms[word] ?? [])") } }
        else { #expect(forms[word]?.first == form, "\(word): \(forms[word] ?? [])") }
    }
    #expect(forms["来た"]?.contains("来た") == true, "The interjection follows the verb.")
    #expect(forms["とまっている"]?.contains("とまっている") == true, "An attested kana spelling is listed so the reader can join it.")
    #expect(forms["二階"] == ["二階"])
    // だ and です are only the copula, not 駄, 打, or 出す.
    #expect(forms["だ"] == ["だ"])
    #expect(forms["です"] == ["です"])
    // もんだ is もん and だ, not 揉んだ; endings and auxiliaries alone are not words.
    for word in ["もんだ", "れた", "てく", "云", "っ"] { #expect(forms[word] == nil, "\(word): \(forms[word] ?? [])") }
}
