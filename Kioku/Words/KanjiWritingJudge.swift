import Foundation

// Decides whether a drawing counts as the kanji asked for, from the recognizer's ranked guesses.
// Finger-written kanji often land just behind a look-alike (土 drawn for 士), so the target passes
// anywhere in the top few guesses rather than only first.
nonisolated enum KanjiWritingJudge {
    static let acceptedRank = 3

    // True when `target` is among the first `acceptedRank` of `rankedGuesses`.
    static func accepts(_ target: String, rankedGuesses: [String]) -> Bool {
        rankedGuesses.prefix(acceptedRank).contains(target)
    }

    // The recognizer's best guess when it is not the target, to show what the drawing looked like.
    static func misreading(of target: String, rankedGuesses: [String]) -> String? {
        guard let first = rankedGuesses.first, first != target else { return nil }
        return first
    }
}
