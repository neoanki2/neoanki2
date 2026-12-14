import NeoAnkiVocabularyKit
import Testing

/// A letter's alphabet is its Unicode Script, as JavaScript's `\p{Script=…}` defines it.
@Test func wordAlphabetsFollowTheUnicodeScriptOfEachLetter() {
    #expect(WordAlphabet.alphabets(of: "ja") == [.latin])
    #expect(WordAlphabet.alphabets(of: "я") == [.cyrillic])
    #expect(WordAlphabet.alphabets(of: "λόγος") == [.greek])
    #expect(WordAlphabet.alphabets(of: "Ки́їв") == [.cyrillic])
    #expect(WordAlphabet.alphabets(of: "naïve façade") == [.latin])
    #expect(WordAlphabet.alphabets(of: "Ｈα線") == [.latin, .greek])
    // Fullwidth, IPA, and ligature letters are Latin.
    #expect(WordAlphabet.alphabets(of: "おｋ") == [.latin])
    #expect(WordAlphabet.alphabets(of: "ɔ") == [.latin])
    #expect(WordAlphabet.alphabets(of: "ﬁ") == [.latin])
    // Digits, punctuation, other scripts, combining Cyrillic marks, and Coptic letters are none.
    #expect(WordAlphabet.alphabets(of: "12-?").isEmpty)
    #expect(WordAlphabet.alphabets(of: "犬").isEmpty)
    #expect(WordAlphabet.alphabets(of: "\u{2DE0}").isEmpty)
    #expect(WordAlphabet.alphabets(of: "Ϣϣ").isEmpty)
}

@Test func wordAlphabetFilterKeepsCandidatesInTheWordsAlphabet() {
    let candidates = ["ja", "я", "12", "犬"]
    #expect(WordAlphabet.filter(candidates, writtenLike: "ja") { $0 } == ["ja", "12", "犬"])
    #expect(WordAlphabet.filter(candidates, writtenLike: "я") { $0 } == ["я", "12", "犬"])
    #expect(WordAlphabet.filter(candidates, writtenLike: "ｊａ") { $0 } == ["ja", "12", "犬"])
    #expect(WordAlphabet.filter(candidates, writtenLike: "犬") { $0 } == candidates)
}
