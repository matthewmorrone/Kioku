import Foundation

// What one regex search over a text found: how many places matched, and the edits for the ones the
// replacement would actually change (a match replaced by itself is counted but isn't an edit).
nonisolated struct RegexReplacementResult: Sendable {
    var matchCount = 0
    var changes: [TextConversion] = []
}
