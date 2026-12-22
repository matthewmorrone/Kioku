import Foundation

// One word of a note, for the Learn page: the dictionary word a segment resolves to, the line it first
// appears on, and the card it would be saved as. Built by ReadView.noteWords(), once per entry in the
// order the note introduces them.
nonisolated struct NoteWord: Identifiable, Sendable {
    // The card to save when the user sorts or studies this word: headword, note, spot and every form
    // seen in the note. Not itself saved; WordsStore holds the user's own card, if there is one.
    var card: SavedWord
    let entry: DictionaryEntry
    // The reading the note gives the word, when the note writes it in its dictionary form (刃 sung
    // やいば); nil for inflected occurrences, where the entry's own reading stands.
    let reading: String?
    // The line the word first appears on, and where in it (UTF-16).
    let line: String
    let rangeInLine: NSRange

    var id: Int64 { card.canonicalEntryID }

    // The card with the note's reading as its chosen reading, for showing or quizzing the word as
    // this note reads it. Never persisted: the reading is the note's, not a choice the user made.
    var cardWithNoteReading: SavedWord {
        var copy = card
        copy.selectedReading = reading
        return copy
    }
}
