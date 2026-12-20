import Foundation

// A Japanese–English sentence pair sourced from the Tatoeba corpus.
nonisolated public struct SentencePair: Equatable, Sendable {
    public let japanese: String
    public let english: String
    // How the word the sentence was found for is written in it (突きつけられた for 突きつける), when the
    // dictionary's token index says so; nil for a sentence found by scanning for a spelling.
    public let highlight: String?
    // The readings the token index gives the sentence's kanji runs; empty for a sentence found by a
    // spelling scan or a dictionary built before the index recorded them.
    public let ruby: [IndexedRuby]

    public init(japanese: String, english: String, highlight: String? = nil, ruby: [IndexedRuby] = []) {
        // Stores one bilingual sentence pair for example-sentence display.
        self.japanese = japanese
        self.english = english
        self.highlight = highlight
        self.ruby = ruby
    }
}

// One kanji run of an indexed sentence with the reading the token index gives it: a UTF-16 location
// and length in the sentence, and the hiragana to show above it.
nonisolated public struct IndexedRuby: Equatable, Sendable {
    public let location: Int
    public let length: Int
    public let reading: String

    public init(location: Int, length: Int, reading: String) {
        self.location = location
        self.length = length
        self.reading = reading
    }
}
