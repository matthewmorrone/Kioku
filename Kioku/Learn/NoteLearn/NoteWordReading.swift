import Foundation

// The reading a note gives one of its words, in the word's dictionary form, from one place the note
// writes it. Decides what the Learn page's cards and quizzes show for that word.
enum NoteWordReading {
    // `reading` is what the note shows over `surface`, which is `lemma` or a form of it. A reading the
    // user set by hand stands whatever the dictionary says (宙 read そら, 速度 read スピード); one the
    // app worked out counts only when the word has it. Nil leaves the word its own reading.
    static func resolve(
        surface: String, lemma: String, reading: String, isChosen: Bool, entry: DictionaryEntry
    ) -> String? {
        guard reading.isEmpty == false else { return nil }
        if let own = WordPageTarget.baseReading(of: reading, openedSurface: surface, entry: entry) { return own }
        guard isChosen else { return nil }
        return surface == lemma ? reading : WordPageTarget.swappingEnding(of: reading, from: surface, to: lemma)
    }
}
