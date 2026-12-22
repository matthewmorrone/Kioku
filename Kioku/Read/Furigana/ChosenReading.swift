import Foundation

// A reading the user set by hand on a kanji run of a note.
struct ChosenReading: Equatable {
    // The run's place in the note text (UTF-16).
    let range: NSRange
    let reading: String
    // The whole word the run belongs to (幼い for 幼).
    let word: String
}
