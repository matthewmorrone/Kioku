import Foundation

// One note's regex matches, for the Regex Replace preview: the text they were found in, the edits and
// where each sits. `changes` and `contexts` run in parallel, in text order.
nonisolated struct RegexNoteMatches: Identifiable, Sendable {
    let noteID: UUID
    let isOpenNote: Bool
    let title: String
    let text: String
    let matchCount: Int
    let changes: [TextConversion]
    let contexts: [TextLineContext]

    var id: UUID { noteID }
}
