import Foundation
import NaturalLanguage
import NeoAnkiCore
import NeoAnkiReading
import NeoAnkiTimedMedia
import NeoAnkiVocabularyKit

/// Reuses Reading Mode to find words in a pasted source and Add Word to prepare their cards.
public enum VocabularyFromText {
    public static let maximumSourceBytes = 250_000
    public static let maximumCandidates = 100
    private static let subtitleContextWords = 4
    private static let maximumSentenceLength = 2_000
    private static let sentenceEnding = try! NSRegularExpression(pattern: #"[.!?…。！？؟।॥]["'”’»)\]」』）】]*$"#)

    public struct Analysis: Sendable {
        public let candidates: [Candidate]
        public let defaultSelectedIDs: Set<String>
        public let omittedCandidateCount: Int
    }

    public enum MeaningSelection: Equatable, Sendable {
        case dictionary(String)
        case custom(String)
    }

    public struct DictionaryMeaning: Identifiable, Sendable {
        public let id: String
        public let headword: String
        public let text: String
        public let examples: [Example]
        fileprivate let term: VocabularyTerm
    }

    public struct Candidate: Identifiable, Sendable {
        public let id: String
        fileprivate let sourceTerm: VocabularyTerm
        public let sentence: String
        public let isSourceExcerpt: Bool
        public let exactForm: String
        public let occurrence: Int
        public let meaningLanguage: String
        public let hasExistingCards: Bool
        public let dictionaryMeanings: [DictionaryMeaning]
        public let source: ItemSource?

        public var term: VocabularyTerm { dictionaryMeanings.first?.term ?? sourceTerm }

        public var defaultMeaning: MeaningSelection {
            dictionaryMeanings.first.map { .dictionary($0.id) } ?? .custom("")
        }

        public func dictionaryMeaning(for selection: MeaningSelection) -> DictionaryMeaning? {
            guard case let .dictionary(id) = selection else { return nil }
            return dictionaryMeanings.first { $0.id == id }
        }

        public func meaningText(for selection: MeaningSelection) -> String {
            if case let .custom(text) = selection { return text }
            return dictionaryMeaning(for: selection)?.text ?? ""
        }

        public func primary(meaning: MeaningSelection, addCloze: Bool) throws -> CardDraft {
            let text = meaningText(for: meaning)
            let selectedTerm = dictionaryMeaning(for: meaning)?.term ?? VocabularyTerm(
                language: sourceTerm.language, expression: sourceTerm.expression,
                sense: String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(250)), lemma: sourceTerm.lemma)
            return try cards(term: selectedTerm, meaning: text, sentence: sentence, form: exactForm, occurrence: occurrence,
                             sourceLabel: source?.title, itemSource: source, addCloze: addCloze)
        }

        public func additional(exampleID: Int, meaning: MeaningSelection, addCloze: Bool) throws -> CardDraft {
            guard let choice = dictionaryMeaning(for: meaning), let example = choice.examples.first(where: { $0.id == exampleID })
            else { throw Failure.exampleMeaningChanged }
            return try cards(term: choice.term, meaning: choice.text, sentence: example.sentence, form: example.exactForm,
                             occurrence: example.occurrence, sourceLabel: example.citation, itemSource: nil, addCloze: addCloze)
        }

        private func cards(term: VocabularyTerm, meaning: String, sentence: String, form: String, occurrence: Int,
                           sourceLabel: String?, itemSource: ItemSource?, addCloze: Bool) throws -> CardDraft {
            let draft = VocabularySetDraft(term: term, meaning: meaning, meaningLanguage: meaningLanguage,
                sentence: sentence, occurrence: occurrence, sentenceForm: form, source: sourceLabel)
            _ = try VocabularySet.preview(draft, cloze: false)
            let cloze = addCloze && (try? VocabularySet.preview(draft, cloze: true)) != nil
            return CardDraft(draft: draft, itemSource: itemSource, cloze: cloze)
        }
    }

    public struct Example: Identifiable, Sendable {
        public let id: Int
        public let sentence: String
        public let citation: String?
        public let translation: String?
        public let exactForm: String
        public let occurrence: Int
    }

    public struct CardDraft: Sendable {
        public let draft: VocabularySetDraft
        public let itemSource: ItemSource?
        public let cloze: Bool
        public var cardCount: Int { cloze ? 2 : 1 }
    }

    public enum Failure: LocalizedError, Equatable {
        case invalidLanguages, sourceTooLarge, invalidSubtitles, noText, exampleMeaningChanged

        public var errorDescription: String? {
            switch self {
            case .invalidLanguages: "Choose a learning language and a meaning language."
            case .sourceTooLarge: "Paste a shorter passage or divide the subtitles into smaller sections."
            case .invalidSubtitles: "No dialogue could be read from these subtitles. Try pasting the dialogue as text."
            case .noText: "Paste a passage or movie subtitles."
            case .exampleMeaningChanged: "This dictionary example belongs to a different meaning."
            }
        }
    }

    public static func analyze(text: String, title: String, pair: LanguagePair, snapshot: VocabularySnapshot,
                               packRoot: URL) async throws -> Analysis {
        let lookup = VocabularyExampleLookup.shared
        return try await analyze(text: text, title: title, pair: pair, snapshot: snapshot,
            forms: { keys in
                try await lookup.dictionaryForms(of: keys, language: pair.learningLanguage, root: packRoot)
            }, meanings: { word in
                try await lookup.meanings(for: word, language: pair.learningLanguage,
                                          meaningLanguage: pair.meaningLanguage, root: packRoot)
            })
    }

    typealias Meanings = @Sendable (String) async throws -> [VocabularyExampleLookup.Meaning]

    static func analyze(text: String, title: String, pair: LanguagePair, snapshot: VocabularySnapshot,
                        forms: @escaping ReadingFormsResolver, meanings: Meanings) async throws -> Analysis {
        let language = pair.learningLanguage
        guard VocabularyTerm.isLanguageCode(language), VocabularyTerm.isLanguageCode(pair.meaningLanguage)
        else { throw Failure.invalidLanguages }
        let source = try dialogue(in: text, language: language)
        let sentences = try sourceSentences(in: source.text, language: language, isSubtitle: source.isSubtitle)
        let blocks = sentences.enumerated().map { ReadingBlock(id: String($0.offset), text: $0.element.text) }
        let knownWords = ReadingKnownWords(snapshot)
        var analyzer = ReadingAnalyzer(language: language, knownWords: knownWords, resolveForms: forms)
        analyzer.batchLimit = VocabularyPack.maximumResolvedWords
        let english = VocabularyTerm.primaryLanguage(language) == "en"
        analyzer.joinsSpacedCompoundForms = !english
        let reading = try await analyzer.analyze(blocks)
        let names = try detectedNames(in: sentences, language: language)
        let englishTagger = english ? NLTagger(tagSchemes: [.lexicalClass]) : nil
        let phraseOptions = try sentences.indices.map { index in
            try Task.checkCancellation()
            return phrases(in: sentences[index].text, units: reading.blocks[index].units, language: language,
                           englishTagger: englishTagger)
        }
        let phraseForms = try await analyzer.forms(ofKeys: phraseOptions.flatMap { $0.flatMap(\.keys) })
        let ranked = try rankedWords(sentences: sentences, reading: reading, names: names, phraseOptions: phraseOptions,
                                     phraseForms: phraseForms, knownWords: knownWords, language: language)
        let title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ItemSource.maximumTitleLength))

        var candidates: [Candidate] = []
        var selectedIDs: Set<String> = []
        for word in ranked.prefix(maximumCandidates) {
            try Task.checkCancellation()
            let unit = word.unit
            let expression = unit.judgmentLemma ?? unit.lemma ?? unit.text
            let functionWord = ReadingFunctionWords.functionWord(of: unit.text, spelling: expression,
                language: language, initial: unit.start == 0)
            var choices: [VocabularyExampleLookup.Meaning] = []
            if functionWord?.automatic != false {
                choices = try await meanings(expression).filter(isUsableMeaning)
                if choices.isEmpty, expression != unit.text {
                    choices = try await meanings(unit.text).filter(isUsableMeaning)
                }
            }
            try Task.checkCancellation()
            guard let candidate = candidate(for: word, expression: expression, choices: choices, pair: pair, title: title)
            else { continue }
            candidates.append(candidate)
            if !candidate.hasExistingCards, !candidate.dictionaryMeanings.isEmpty {
                selectedIDs.insert(candidate.id)
            }
        }
        return Analysis(candidates: candidates, defaultSelectedIDs: selectedIDs,
                        omittedCandidateCount: max(0, ranked.count - maximumCandidates))
    }

    // MARK: Source text

    static func dialogue(in text: String, language: String) throws -> (text: String, isSubtitle: Bool) {
        guard text.utf8.count <= maximumSourceBytes else { throw Failure.sourceTooLarge }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.noText }
        let format = TimedTextParser.sniff(trimmed)
        let hasTimingLines = trimmed.range(
            of: #"(?m)^[\t ]*(?:\d{1,2}:)?\d{2}:\d{2}[,.]\d{1,3}[\t ]*-->[\t ]*\d"#,
            options: .regularExpression) != nil
        guard format == .webvtt || format == .srt || hasTimingLines else { return (trimmed, false) }
        guard let dialogue = try? TimedTextParser.dialogue(trimmed, format: format == .webvtt ? .webvtt : .srt, language: language),
              !dialogue.isEmpty else { throw Failure.invalidSubtitles }
        return (dialogue, true)
    }

    fileprivate struct SourceSentence: Sendable {
        let text: String
        let prefix: String
        let suffix: String
        let windowWords: [ReadingSegment]?

        func context(around target: NSRange) -> (text: String, prefix: String, suffix: String, target: NSRange) {
            guard let windowWords,
                  let first = windowWords.firstIndex(where: { $0.end > target.location }),
                  let last = windowWords.lastIndex(where: { $0.index < NSMaxRange(target) }) else {
                return (text, prefix, suffix, target)
            }
            let units = Array(text.utf16)
            let before = max(0, first - subtitleContextWords)
            let after = min(windowWords.count - 1, last + subtitleContextWords)
            // A malformed cue can contain extremely long runs with no spaces. Keep whole context
            // words that fit around the target, so the resulting card still passes sentence validation.
            let start = (before...first).lazy.map { windowWords[$0].index }
                .first { $0 <= target.location && target.location - $0 <= 800 } ?? target.location
            let end = (last...after).reversed().lazy.map { windowWords[$0].end }
                .first { $0 >= NSMaxRange(target) && $0 - NSMaxRange(target) <= 800 } ?? NSMaxRange(target)
            let prior = start == 0 ? prefix : String(decoding: units[max(0, start - 32)..<start], as: UTF16.self)
            let next = end == units.count ? suffix : String(decoding: units[end..<min(units.count, end + 32)], as: UTF16.self)
            return (String(decoding: units[start..<end], as: UTF16.self), prior, next,
                    NSRange(location: target.location - start, length: target.length))
        }
    }

    private static func sourceSentences(in text: String, language: String, isSubtitle: Bool) throws -> [SourceSentence] {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let segmenter = ReadingSegmenter(language: language)
        var start = 0
        let paragraphs = text.replacingOccurrences(of: #"\n[\t ]*\n+"#, with: "\u{2029}", options: .regularExpression)
        let sourceUnits = Array(paragraphs.utf16)
        var sentences: [SourceSentence] = []
        for paragraph in paragraphs.split(separator: "\u{2029}", omittingEmptySubsequences: false) {
            try Task.checkCancellation()
            // A wrapped line remains part of its sentence, while a paragraph boundary ends it.
            let paragraphText = String(paragraph)
            let segmentationText = paragraphText.replacingOccurrences(of: "\n", with: " ")
            for sentence in segmenter.miningSentences(segmentationText) {
                let offset = start + sentence.index
                let end = start + sentence.end
                let value = ReadingSegmenter.trim(String(decoding: sourceUnits[offset..<end], as: UTF16.self))
                let tooLong = value.count > maximumSentenceLength
                if !value.isEmpty, isSubtitle || !tooLong {
                    let useWindow = isSubtitle && (tooLong || sentenceEnding.firstMatch(in: value,
                        range: NSRange(value.startIndex..<value.endIndex, in: value)) == nil
                        || ReadingRules.endsWithAbbreviation(value, language: language))
                    let prefix = String(decoding: sourceUnits[max(0, offset - 32)..<offset], as: UTF16.self)
                    let suffix = String(decoding: sourceUnits[end..<min(sourceUnits.count, end + 32)], as: UTF16.self)
                    sentences.append(SourceSentence(text: value, prefix: prefix, suffix: suffix,
                                                    windowWords: useWindow ? segmenter.wordLike(value) : nil))
                }
            }
            start += paragraph.utf16.count + 1
        }
        return sentences
    }
}

private extension VocabularyFromText {
    struct TaggedName {
        let text: String
        let range: NSRange
        let unambiguous: Bool
        let isPerson: Bool
    }

    struct DetectedNames {
        let ranges: [[NSRange]]
        let personSpellings: Set<String>
    }

    static let englishHonorifics: Set<String> = [
        "Capt", "Col", "Dame", "Dr", "Lady", "Lord", "Miss", "Mr", "Mrs", "Ms", "Mx", "Prof", "Rev", "Sgt",
    ]
    static let englishPlaceQualifiers: Set<String> = [
        "Abbey", "Avenue", "Castle", "Church", "College", "Hall", "Hospital", "House", "Lane", "Manor",
        "Museum", "Park", "Road", "School", "Square", "Station", "Street", "University",
    ]
    private static let titledPerson = try! NSRegularExpression(
        pattern: #"\b(?:\#(englishHonorifics.sorted().joined(separator: "|")))\.?[ \t\n]+(\p{Lu}[\p{L}\p{M}'’\x{2D}]*)"#
    )
    private static let placeQualifier = try! NSRegularExpression(
        pattern: #"[ \t\n]+(?:\#(englishPlaceQualifiers.sorted().joined(separator: "|")))\b"#
    )

    static func detectedNames(in sentences: [SourceSentence], language: String) throws -> DetectedNames {
        guard VocabularyTerm.primaryLanguage(language) == "en" else {
            return DetectedNames(ranges: Array(repeating: [], count: sentences.count), personSpellings: [])
        }
        let tagger = NLTagger(tagSchemes: [.nameType])
        let names = try sentences.map { sentence in
            try Task.checkCancellation()
            return englishNames(in: sentence.text, tagger: tagger)
        }
        var confirmedTags: Set<String> = []
        var people: Set<String> = []
        for name in names.joined() where name.unambiguous {
            if name.isPerson {
                let parts = name.text.split(whereSeparator: \.isWhitespace)
                for part in parts {
                    let spelling = nameSpelling(part)
                    if spelling.first?.isUppercase == true,
                       !(parts.count > 1 && englishPlaceQualifiers.contains(spelling)),
                       !englishHonorifics.contains(spelling.trimmingCharacters(in: CharacterSet(charactersIn: "."))) {
                        people.insert(spelling)
                    }
                }
            }
            confirmedTags.insert(nameSpelling(name.text))
        }
        let ranges = names.map { sentenceNames in
            sentenceNames.filter { $0.unambiguous || confirmedTags.contains(nameSpelling($0.text)) }.map(\.range)
        }
        return DetectedNames(ranges: ranges, personSpellings: people)
    }

    /// Keep capitalization so ordinary "rose" remains eligible beside someone named "Rose".
    static func nameSpelling(_ text: some StringProtocol) -> String {
        let spelling = text.replacingOccurrences(of: "’", with: "'")
        return spelling.hasSuffix("'s") ? String(spelling.dropLast(2)) : spelling
    }

    static func englishNames(in sentence: String, tagger: NLTagger) -> [TaggedName] {
        let range = sentence.startIndex..<sentence.endIndex
        tagger.string = sentence
        tagger.setLanguage(.english, range: range)
        var names: [TaggedName] = []
        tagger.enumerateTags(in: range, unit: .word, scheme: .nameType,
                             options: [.omitPunctuation, .omitWhitespace, .joinNames]) { tag, span in
            if tag == .personalName || tag == .placeName || tag == .organizationName {
                let atStart = ReadingRules.startsSentence(String(sentence[..<span.lowerBound]))
                let text = String(sentence[span])
                // A single initial capital can be an ordinary word ("Turkey is delicious").
                // A multiword name or initial address ("Jane, ...") gives stronger evidence.
                let unambiguous = !atStart || text.contains(where: \.isWhitespace) || sentence[span.upperBound...].first == ","
                var location = NSRange(span, in: sentence)
                // A place tag may cover only the distinguishing part of a name such as "Gateshead Hall".
                if tag == .placeName || tag == .organizationName {
                    let tail = NSRange(span.upperBound..<sentence.endIndex, in: sentence)
                    if let qualifier = placeQualifier.firstMatch(in: sentence, options: [.anchored], range: tail) {
                        location.length = NSMaxRange(qualifier.range) - location.location
                    }
                }
                names.append(TaggedName(text: text, range: location, unambiguous: unambiguous, isPerson: tag == .personalName))
            }
            return true
        }
        for match in titledPerson.matches(in: sentence, range: NSRange(range, in: sentence)) {
            guard let name = Range(match.range(at: 1), in: sentence) else { continue }
            names.append(TaggedName(text: String(sentence[name]), range: match.range, unambiguous: true, isPerson: true))
        }
        return names
    }

    static func isName(_ unit: ReadingUnit, ranges: [NSRange], personSpellings: Set<String>) -> Bool {
        guard unit.text.first?.isUppercase == true else { return false }
        if unit.kind == .word, personSpellings.contains(nameSpelling(unit.text)) { return true }
        return ranges.contains { span in
            // A word can overlap a name (e.g. a possessive). Keep longer dictionary
            // expressions such as "Napoleon complex", where the name is just one part.
            if unit.kind == .word { return span.location < unit.end && NSMaxRange(span) > unit.start }
            return span.location <= unit.start && NSMaxRange(span) >= unit.end
        }
    }

    static func isUsableMeaning(_ meaning: VocabularyExampleLookup.Meaning) -> Bool {
        meaning.text.count <= 1_000
            && !meaning.text.lowercased().hasPrefix("used other than figuratively or idiomatically:")
    }

    struct PhraseOption {
        let start: Int
        let end: Int
        let text: String
        let keys: [String]
    }

    // Restrict English discovery to verb–particle combinations with a dictionary entry.
    // Common prepositions such as "in", "on", "to" and "with" often begin a separate phrase.
    static let phrasalVerbParticles: Set<String> = ["apart", "aside", "away", "back", "down", "off", "out", "over", "up"]

    /// Reading Mode already groups phrases the learner tracks. Look for additional dictionary expressions.
    static func phrases(in sentence: String, units: [ReadingUnit], language: String,
                        englishTagger: NLTagger?) -> [PhraseOption] {
        let text = Array(sentence.utf16)
        englishTagger?.string = sentence
        englishTagger?.setLanguage(.english, range: sentence.startIndex..<sentence.endIndex)
        let maxTerms = englishTagger == nil ? 3 : 2
        var candidates: [PhraseOption] = []
        for start in units.indices where units[start].countable && units[start].kind == .word {
            for end in (start + 1)..<min(start + maxTerms, units.count) {
                let last = units[end]
                let previous = units[end - 1]
                guard last.countable, last.kind == .word, hasWordGap(in: text, from: previous.end, to: last.start)
                else { break }
                if let englishTagger {
                    guard phrasalVerbParticles.contains(last.key),
                          let index = String.Index(utf16Offset: previous.start, in: sentence).samePosition(in: sentence),
                          englishTagger.tag(at: index, unit: .word, scheme: .lexicalClass).0 == .verb else { continue }
                }
                let written = String(decoding: text[units[start].start..<last.end], as: UTF16.self)
                let plain = VocabularyTerm.matchKey(written, language: language)
                let lemmatized = units[start...end].map { $0.lemma ?? $0.text }.joined(separator: " ")
                let base = VocabularyTerm.matchKey(lemmatized, language: language)
                candidates.append(PhraseOption(start: start, end: end, text: written,
                                               keys: base == plain ? [plain] : [plain, base]))
            }
        }
        return candidates
    }

    static func hasWordGap(in text: [UInt16], from start: Int, to end: Int) -> Bool {
        start < end && text[start..<end].allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A }
    }

    static func unitsWithPhrases(_ units: [ReadingUnit], options: [PhraseOption], forms: [String: [String]],
                                 knownWords: ReadingKnownWords, language: String) -> [ReadingUnit] {
        var matches: [Int: (PhraseOption, [String])] = [:]
        for option in options {
            let canonical = option.keys.lazy.compactMap { forms[$0]?.filter { $0.contains(where: \.isWhitespace) } }
                .first(where: { !$0.isEmpty })
            if let canonical { matches[option.start] = (option, canonical) }
        }
        var result: [ReadingUnit] = []
        var index = 0
        while index < units.count {
            if let (phrase, forms) = matches[index] {
                let key = VocabularyTerm.matchKey(phrase.text, language: language)
                let lemma = ReadingAnalyzer.lemma(of: forms, japanese: false)
                let status = knownWords.status(of: key, forms: forms)
                result.append(ReadingUnit(start: units[index].start, end: units[phrase.end].end, text: phrase.text,
                    key: key, kind: .phrase, forms: forms, lemma: lemma, judgmentLemma: lemma,
                    state: status.state, cards: status.cards, countable: true))
                index = phrase.end + 1
            } else {
                result.append(units[index])
                index += 1
            }
        }
        return result
    }

    struct Word: Sendable {
        let id: String
        var unit: ReadingUnit
        var sentence: SourceSentence
        var contextRank: Int
        var frequency: Int
        var firstSentence: Int
        var firstOffset: Int
        var hasCards: Bool
    }

    static func rankedWords(sentences: [SourceSentence], reading: ReadingAnalysis, names: DetectedNames,
                            phraseOptions: [[PhraseOption]],
                            phraseForms: [String: [String]], knownWords: ReadingKnownWords,
                            language: String) throws -> [Word] {
        var words: [String: Word] = [:]
        for index in sentences.indices {
            try Task.checkCancellation()
            let sentence = sentences[index]
            let countable = unitsWithPhrases(reading.blocks[index].units, options: phraseOptions[index], forms: phraseForms,
                                            knownWords: knownWords, language: language)
                .filter { $0.countable && !isName($0, ranges: names.ranges[index], personSpellings: names.personSpellings) }
            let unfamiliar = countable.count(where: { $0.state != .known && $0.state != .ignored })
            // Prefer shorter sentences with fewer unfamiliar neighbors, while avoiding isolated
            // words and favoring a sentence that actually demonstrates the term.
            let contextRank = unfamiliar * 2 + max(0, 4 - countable.count) * 3 + max(0, countable.count - 18)
            for unit in countable where unit.state != .known && unit.state != .ignored {
                let expression = unit.judgmentLemma ?? unit.lemma ?? unit.text
                let id = VocabularyTerm.matchKey(expression, language: language)
                guard !id.isEmpty, expression.count <= 250 else { continue }
                let cardState = knownWords.status(of: id)
                guard cardState.state != .known, cardState.state != .ignored else { continue }
                if var word = words[id] {
                    word.frequency += 1
                    word.hasCards = word.hasCards || unit.cards || cardState.cards
                    if contextRank < word.contextRank {
                        word.unit = unit
                        word.sentence = sentence
                        word.contextRank = contextRank
                    }
                    words[id] = word
                } else {
                    words[id] = Word(id: id, unit: unit, sentence: sentence, contextRank: contextRank, frequency: 1,
                                     firstSentence: index, firstOffset: unit.start, hasCards: unit.cards || cardState.cards)
                }
            }
        }
        return words.values.sorted { left, right in
            if left.hasCards != right.hasCards { return !left.hasCards }
            let leftUnfamiliar = left.unit.state == .unfamiliar
            let rightUnfamiliar = right.unit.state == .unfamiliar
            if leftUnfamiliar != rightUnfamiliar { return leftUnfamiliar }
            if left.unit.forms.isEmpty != right.unit.forms.isEmpty { return !left.unit.forms.isEmpty }
            if left.frequency != right.frequency { return left.frequency > right.frequency }
            return (left.firstSentence, left.firstOffset) < (right.firstSentence, right.firstOffset)
        }
    }

    static func candidate(for word: Word, expression: String, choices: [VocabularyExampleLookup.Meaning],
                          pair: LanguagePair, title: String) -> Candidate? {
        let unit = word.unit
        let language = pair.learningLanguage
        let sourceTerm = VocabularyTerm(language: language, expression: expression, lemma: unit.judgmentLemma)
        let context = word.sentence.context(around: NSRange(location: unit.start, length: unit.end - unit.start))
        let sentence = context.text
        guard let range = Range(context.target, in: sentence) else { return nil }
        let form = String(sentence[range])
        guard let occurrence = VocabularySet.placements(of: form, in: sentence, language: language).firstIndex(of: [range])
        else { return nil }
        let source = ItemSource(title: title.isEmpty ? nil : title, excerpt: sentence,
                                locator: .textQuote(prefix: context.prefix, exact: sentence, suffix: context.suffix))
        let meanings = choices.map { choice in
            let sense = choices.count > 1 && choice.text.count <= 250 ? choice.text : nil
            let term = VocabularyTerm(language: language, expression: expression, sense: sense, lemma: choice.lemma)
            return DictionaryMeaning(id: choice.id, headword: choice.headword, text: choice.text,
                                     examples: examples(for: choice, term: term, sentence: sentence), term: term)
        }
        let candidate = Candidate(id: word.id, sourceTerm: sourceTerm, sentence: sentence,
                                  isSourceExcerpt: word.sentence.windowWords != nil, exactForm: form, occurrence: occurrence,
                                  meaningLanguage: pair.meaningLanguage, hasExistingCards: word.hasCards, dictionaryMeanings: meanings,
                                  source: source)
        let validationMeaning = meanings.isEmpty ? .custom(VocabularyComposerRules.placeholderMeaning) : candidate.defaultMeaning
        return (try? candidate.primary(meaning: validationMeaning, addCloze: false)) == nil ? nil : candidate
    }

    static func examples(for meaning: VocabularyExampleLookup.Meaning, term: VocabularyTerm, sentence: String) -> [Example] {
        var seen = Set([VocabularyTerm.normalized(sentence)])
        var examples: [Example] = []
        for example in meaning.examples {
            guard seen.insert(VocabularyTerm.normalized(example.sentence)).inserted,
                  example.sentence.count <= 2_000 else { continue }
            let input = VocabularyComposerRules.PlacementInput(word: term.expression, sentence: example.sentence,
                language: term.language, exactForm: example.form ?? "", forms: VocabularyComposerRules.forms(of: meaning))
            guard let placement = VocabularyComposerRules.placement(for: input, packForms: [:]) else { continue }
            examples.append(Example(id: example.id, sentence: example.sentence, citation: example.citation,
                                    translation: example.translation, exactForm: placement.display, occurrence: placement.occurrence))
            if examples.count == 6 { break }
        }
        return examples
    }
}
