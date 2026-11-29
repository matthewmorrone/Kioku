import Foundation

// One word on the What to Learn Next page: the dictionary entry, how it's written, and how often it
// occurs across the user's notes.
nonisolated struct LearnNextWord: Identifiable, Sendable {
    var id: Int64 { entry.entryId }
    let entry: DictionaryEntry
    // How the word is shown: its usual written form.
    let headword: String
    let occurrences: Int
    let noteCount: Int
}

// A note's id and saved segments: what LearnNextRanking reads.
nonisolated struct LearnNextNoteInput: Sendable {
    let noteID: UUID
    let segments: [SegmentRange]
}
