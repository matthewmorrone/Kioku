import Foundation

// Ranks the words in the user's notes they haven't marked learned by how often they occur, for the
// What to Learn Next page: study time goes to the words that unlock the most of their own material.
// Each segment is the word the lookup sheet would show first (Lexicon.lookupCandidates), or the user's
// own pick for that segment when it is still one of the candidates — never a second resolution of
// its own. Grammar words (particles, auxiliaries, the copula) are left out, as is plain kana of one
// character and anything without letters.
nonisolated enum LearnNextRanking {
    // How many words the page lists.
    static let limit = 200
    // Parts of speech that are grammar rather than vocabulary.
    private static let grammarPOS: Set<String> = ["prt", "aux", "aux-v", "aux-adj", "cop"]

    // The ranked words, most frequent first (then in more notes, then by headword), skipping
    // entries in `excludedEntryIDs` (the ones already learned).
    static func rank(notes: [LearnNextNoteInput], lexicon: Lexicon, excludedEntryIDs: Set<Int64>) -> [LearnNextWord] {
        var entryBySurface: [String: DictionaryEntry?] = [:]
        var countByEntry: [Int64: Int] = [:]
        var notesByEntry: [Int64: Set<UUID>] = [:]
        var entryByID: [Int64: DictionaryEntry] = [:]
        for note in notes {
            for segment in note.segments {
                let surface = segment.surface.trimmingCharacters(in: .whitespacesAndNewlines)
                guard surface.contains(where: \.isLetter),
                      ScriptClassifier.isKanaText(surface) == false || surface.count > 1 else { continue }
                let entry = resolvedEntry(surface: surface, chosenEntryID: segment.chosenEntryID, lexicon: lexicon, cache: &entryBySurface)
                guard let entry, excludedEntryIDs.contains(entry.entryId) == false, isVocabulary(entry) else { continue }
                countByEntry[entry.entryId, default: 0] += 1
                notesByEntry[entry.entryId, default: []].insert(note.noteID)
                entryByID[entry.entryId] = entry
            }
        }
        return countByEntry
            .compactMap { id, count -> LearnNextWord? in
                guard let entry = entryByID[id] else { return nil }
                return LearnNextWord(entry: entry, headword: entry.primarySearchSurface, occurrences: count, noteCount: notesByEntry[id]?.count ?? 0)
            }
            .sorted { ($0.occurrences, $0.noteCount, $1.headword) > ($1.occurrences, $1.noteCount, $0.headword) }
            .prefix(limit)
            .map { $0 }
    }

    // The segment's word: the user's pick when it's still a candidate, else the first candidate.
    // Unpicked surfaces are looked up once and remembered in `cache`.
    private static func resolvedEntry(
        surface: String,
        chosenEntryID: Int64?,
        lexicon: Lexicon,
        cache: inout [String: DictionaryEntry?]
    ) -> DictionaryEntry? {
        if let chosenEntryID {
            let candidates = lexicon.lookupCandidates(surface: surface)
            if let picked = candidates.first(where: { $0.entry.entryId == chosenEntryID }) { return picked.entry }
            return candidates.first?.entry
        }
        if let cached = cache[surface] { return cached }
        let entry = lexicon.lookupCandidates(surface: surface).first?.entry
        cache[surface] = entry
        return entry
    }

    // False for grammar words: an entry whose first sense is a particle, auxiliary or the copula.
    private static func isVocabulary(_ entry: DictionaryEntry) -> Bool {
        guard let pos = entry.senses.first?.pos else { return true }
        let tags = pos.split(whereSeparator: { ", ".contains($0) }).map(String.init)
        return tags.contains(where: grammarPOS.contains) == false
    }
}
