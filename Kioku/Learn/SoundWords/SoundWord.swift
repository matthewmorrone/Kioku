import Foundation

// One sound word found in the user's notes, for the Sound Words page: its spelling as most often
// written, what it means, and the lines it came from.
nonisolated struct SoundWord: Identifiable, Hashable, Sendable {
    // The hiragana form, shared by every spelling (キラキラ and きらきら are one word).
    let id: String
    let spelling: String
    let gloss: String
    let lines: [SoundWordLine]
}

// A line a sound word was met in, with its note's title.
nonisolated struct SoundWordLine: Hashable, Sendable {
    let noteTitle: String
    let text: String
}

// A note's title, text and saved segment surfaces: what SoundWordCollection reads.
nonisolated struct SoundWordNoteInput: Sendable {
    let title: String
    let content: String
    let surfaces: [String]
}
