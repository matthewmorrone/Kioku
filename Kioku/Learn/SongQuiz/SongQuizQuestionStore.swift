import Foundation

// Caches the LLM-written song questions for each note, so a song costs one request however often
// it is quizzed. Entries are tied to the hash of the lyrics they were written from; edited lyrics
// read as "no questions yet" and the next run asks again. A regenerable cache, so it stays out of
// backups. The key's version moves with the prompt's rules, so sets written under looser rules
// aren't reused.
final class SongQuizQuestionStore {
    static let shared = SongQuizQuestionStore()

    private let defaults: UserDefaults
    private let storageKey: String

    // Takes the defaults to persist into so tests can use an isolated suite.
    init(defaults: UserDefaults = .standard, storageKey: String = "kioku.songQuiz.questions.v2") {
        self.defaults = defaults
        self.storageKey = storageKey
    }

    // The cached questions for `noteID`, or nil when none exist for these exact lyrics.
    func questions(forNoteID noteID: UUID, sourceTextHash: String) -> [SongQuizSongQuestion]? {
        guard let cached = storedEntries()[noteID.uuidString], cached.sourceTextHash == sourceTextHash else {
            return nil
        }
        return cached.questions
    }

    // Stores `questions` for `noteID`, replacing any earlier set. An empty set is not stored, so a
    // failed request is retried next time.
    func setQuestions(_ questions: [SongQuizSongQuestion], forNoteID noteID: UUID, sourceTextHash: String) {
        guard questions.isEmpty == false else { return }
        var entries = storedEntries()
        entries[noteID.uuidString] = SongQuizCachedQuestions(sourceTextHash: sourceTextHash, questions: questions)
        UserDefaultsJSON.save(entries, forKey: storageKey, to: defaults, logAs: .ai)
    }

    // Drops one question the user marked wrong. The song keeps its remaining questions, even none,
    // so a rejected set isn't silently replaced by a fresh request.
    func removeQuestion(_ question: SongQuizSongQuestion, forNoteID noteID: UUID) {
        var entries = storedEntries()
        guard let cached = entries[noteID.uuidString] else { return }
        let remaining = cached.questions.filter { $0 != question }
        guard remaining.count != cached.questions.count else { return }
        entries[noteID.uuidString] = SongQuizCachedQuestions(sourceTextHash: cached.sourceTextHash, questions: remaining)
        UserDefaultsJSON.save(entries, forKey: storageKey, to: defaults, logAs: .ai)
    }

    // Drops the cached questions for `noteID`.
    func clearQuestions(forNoteID noteID: UUID) {
        var entries = storedEntries()
        guard entries.removeValue(forKey: noteID.uuidString) != nil else { return }
        UserDefaultsJSON.save(entries, forKey: storageKey, to: defaults, logAs: .ai)
    }

    // Reads the whole note-id → cached-questions map, empty when nothing is stored.
    private func storedEntries() -> [String: SongQuizCachedQuestions] {
        UserDefaultsJSON.load([String: SongQuizCachedQuestions].self, forKey: storageKey, from: defaults, logAs: .ai) ?? [:]
    }
}
