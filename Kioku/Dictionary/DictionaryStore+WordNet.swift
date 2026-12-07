import Foundation
import SQLite3

// Reads of the dictionary's Japanese WordNet tables (wordnet_words, wordnet_links), which
// WordNetClassifier turns into a named relation between two words.
extension DictionaryStore {
    // The meanings each of `words` belongs to; words WordNet lacks are absent. Throws when the
    // dictionary predates the tables.
    nonisolated func fetchWordNetSynsets(words: [String]) throws -> [String: Set<Int>] {
        try withSerializedDatabaseAccess {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql: "SELECT synset FROM wordnet_words WHERE word = ?1", statement: &statement)
            var found: [String: Set<Int>] = [:]
            for word in Set(words) {
                sqlite3_reset(statement)
                try bindText(word, index: 1, statement: statement)
                let synsets = try stepRows(statement: statement) { Int(sqlite3_column_int64($0, 0)) }
                if synsets.isEmpty == false { found[word] = Set(synsets) }
            }
            return found
        }
    }

    // Whether `answer` (kana, kanji or romaji as typed) shares a WordNet meaning with any of `words`:
    // a synonym typed where one of them was asked for.
    nonisolated func isWordNetSynonym(_ answer: String, of words: [String]) throws -> Bool {
        let typed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let japanese = ScriptClassifier.containsJapanese(typed) ? typed : RomajiToKana.convert(typed)?.kana
        guard let japanese, japanese.isEmpty == false else { return false }
        let synsets = try fetchWordNetSynsets(words: words + [japanese])
        guard let answered = synsets[japanese] else { return false }
        return words.contains { synsets[$0]?.isDisjoint(with: answered) == false }
    }

    // The links out of each of `synsets`; meanings with none are absent.
    nonisolated func fetchWordNetLinks(synsets: Set<Int>) throws -> [Int: [WordNetLink]] {
        try withSerializedDatabaseAccess {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql: "SELECT relation, target FROM wordnet_links WHERE synset = ?1", statement: &statement)
            var found: [Int: [WordNetLink]] = [:]
            for synset in synsets {
                sqlite3_reset(statement)
                sqlite3_bind_int64(statement, 1, Int64(synset))
                let links: [WordNetLink] = try stepRows(statement: statement) { stmt in
                    sqlite3_column_text(stmt, 0).map {
                        WordNetLink(relation: String(cString: $0), target: Int(sqlite3_column_int64(stmt, 1)))
                    }
                }
                if links.isEmpty == false { found[synset] = links }
            }
            return found
        }
    }
}
