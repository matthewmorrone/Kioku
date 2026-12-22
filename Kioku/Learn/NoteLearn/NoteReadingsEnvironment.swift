import SwiftUI

extension EnvironmentValues {
    // The readings a note gives its words, by entry id, for the study sessions its Learn page opens
    // (NoteLearnView): 宙 sung そら is quizzed as そら there. Empty in every other session, where a word
    // has its own reading. Never stored with the word, since the reading belongs to the note.
    @Entry var noteReadings: [Int64: String] = [:]
}
