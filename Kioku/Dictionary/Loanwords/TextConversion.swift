import Foundation

// One text replacement in a note: a Cleanup proposal (English → katakana, a width fix) awaiting the
// user's review in TextConversionSheet, a Breakdown typo fix, or an edit from a Read-tab debug tool.
nonisolated struct TextConversion: Identifiable, Equatable {
    let id = UUID()
    // UTF-16 range of the replaced run in the note text the proposal was made against.
    let range: NSRange
    let original: String
    var replacement: String
    let source: TextConversionSource
    var isAccepted = true
}

// Where a proposal came from: a dictionary loanword, the English spelling rules, width
// normalization, a Breakdown typo fix, or a debug tool.
nonisolated enum TextConversionSource: Equatable {
    case dictionary
    case rules
    case width
    // A typo the song's Breakdown flagged (SongLineFix).
    case breakdown
    // A match of the debug menu's Regex Replace (RegexReplacement).
    case regex
    // A reading in parentheses removed by the debug menu (ParenthesizedFuriganaPlan).
    case parenthesizedFurigana
}

// A katakana-only dictionary form whose gloss is the English word being converted.
struct LoanwordCandidate: Equatable {
    let kana: String
    let frequency: Double
}
