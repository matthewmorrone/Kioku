import Foundation

// Finds the onomatopoeia and mimetic words in the user's notes (ドキドキ, キラキラ, ふわふわ), for the
// Sound Words page. Reads each note's saved segmentation, asks the dictionary which kana segments are
// sound words (DictionaryStore.soundWordGlosses), and groups spellings of one word under its hiragana
// form, most-met first. A note not segmented yet contributes nothing until it has been opened.
nonisolated enum SoundWordCollection {
    // The sound words across `notes`, each with the lines it appears in (one per line, in note order).
    static func collect(from notes: [SoundWordNoteInput], dictionary: DictionaryStore) throws -> [SoundWord] {
        let candidates = Set(notes.flatMap(\.surfaces).filter(ScriptClassifier.isKanaText))
        guard candidates.isEmpty == false else { return [] }
        // Katakana spellings are also tried in hiragana, which is how most sound words are listed.
        let lookups = candidates.union(candidates.map(hiragana))
        let glosses = try dictionary.soundWordGlosses(for: lookups)

        var spellingsByWord: [String: [String: Int]] = [:]
        var linesByWord: [String: [SoundWordLine]] = [:]
        var glossByWord: [String: String] = [:]
        for note in notes {
            let lines = note.content.components(separatedBy: .newlines)
            var seenInNote = Set<String>()
            for surface in note.surfaces where candidates.contains(surface) {
                let key = hiragana(surface)
                guard let gloss = glosses[surface] ?? glosses[key] else { continue }
                glossByWord[key] = gloss
                spellingsByWord[key, default: [:]][surface, default: 0] += 1
                guard seenInNote.insert(key).inserted else { continue }
                for line in lines where line.contains(surface) || line.contains(key) {
                    linesByWord[key, default: []].append(SoundWordLine(noteTitle: note.title, text: line))
                }
            }
        }
        return glossByWord.keys
            .map { key in
                let spellings = spellingsByWord[key] ?? [:]
                let spelling = spellings.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? key
                return SoundWord(id: key, spelling: spelling, gloss: glossByWord[key] ?? "", lines: linesByWord[key] ?? [])
            }
            .sorted { ($0.lines.count, $1.id) > ($1.lines.count, $0.id) }
    }

    // The hiragana form of a kana spelling.
    private static func hiragana(_ text: String) -> String {
        text.applyingTransform(.hiraganaToKatakana, reverse: true) ?? text
    }
}
