import Foundation

// Which kanji the user has met and which they know, for the Jōyō Kanji map. Seen: written somewhere
// in a note. Known: written in a saved word the user marked learned. Built once per map opening from
// the notes and saved words, so the grid's cells only look kanji up.
nonisolated struct JoyoKanjiProgress {
    let seen: Set<Character>
    let known: Set<Character>

    // Collects the kanji in the notes' text and in the spellings of learned saved words.
    init(noteTexts: [String], learnedSpellings: [String]) {
        var seen = Set<Character>()
        for text in noteTexts {
            for character in text where ScriptClassifier.containsKanji(String(character)) { seen.insert(character) }
        }
        var known = Set<Character>()
        for spelling in learnedSpellings {
            for character in spelling where ScriptClassifier.containsKanji(String(character)) { known.insert(character) }
        }
        self.seen = seen
        self.known = known
    }

    // The kanji's standing; known wins over seen.
    func standing(of literal: String) -> JoyoKanjiStanding {
        guard let character = literal.first else { return .unseen }
        if known.contains(character) { return .known }
        return seen.contains(character) ? .seen : .unseen
    }
}
