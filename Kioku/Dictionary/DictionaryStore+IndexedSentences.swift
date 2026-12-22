import Foundation
import SQLite3

// Example sentences found through the sentence_tokens table Resources/generate_db.py builds from
// Tatoeba's Japanese indices (import_sentence_tokens): which dictionary entries each sentence uses, and
// how each is written there.
// A dictionary built before the table has none, and callers fall back to the spelling scan.
extension DictionaryStore {
    // Sentences whose tokens include the entry, shortest first, capped at 20. Matches the word itself
    // (痛み) and its inflections, never another word that merely contains its spelling (痛みます is 痛む).
    // Tatoeba's index often takes the particle の into a noun's token (先の for 先); the highlight leaves it
    // out unless the entry itself is written with it (この).
    // Empty without the table or when the entry has no indexed sentence.
    nonisolated public func fetchIndexedSentencePairs(entryID: Int64) throws -> [SentencePair] {
        try withSerializedDatabaseAccess {
            guard tableExists("sentence_tokens") else { return [] }
            let sql = """
            WITH forms AS (
                SELECT text FROM kanji WHERE entry_id = ?1
                UNION SELECT text FROM kana_forms WHERE entry_id = ?1
            )
            SELECT sp.ja_id, sp.japanese, sp.english,
                   CASE WHEN st.surface LIKE '_%の'
                             AND st.surface NOT IN (SELECT text FROM forms)
                             AND SUBSTR(st.surface, 1, LENGTH(st.surface) - 1) IN (SELECT text FROM forms)
                        THEN SUBSTR(st.surface, 1, LENGTH(st.surface) - 1)
                        ELSE st.surface END
            FROM sentence_tokens st
            JOIN sentence_pairs sp ON sp.ja_id = st.ja_id
            WHERE st.entry_id = ?1
            ORDER BY LENGTH(sp.japanese) ASC
            LIMIT 40
            """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql: sql, statement: &statement)
            try bindInt64(entryID, index: 1, statement: statement)
            let hasRuby = tableExists("sentence_ruby")
            let rows = try stepRows(statement: statement) { stmt -> SentencePair? in
                guard
                    let japanesePointer = sqlite3_column_text(stmt, 1),
                    let englishPointer = sqlite3_column_text(stmt, 2),
                    let surfacePointer = sqlite3_column_text(stmt, 3)
                else { return nil }
                return SentencePair(
                    japanese: String(cString: japanesePointer),
                    english: String(cString: englishPointer),
                    highlight: String(cString: surfacePointer),
                    ruby: hasRuby ? try indexedRuby(jaID: sqlite3_column_int64(stmt, 0)) : []
                )
            }
            // A sentence with several translations comes back once per translation.
            return Array(SentencePairDedup.dedupe(rows).prefix(20))
        }
    }

    // The readings the token index gives one sentence's kanji runs (the sentence_ruby rows), in
    // sentence order. Lets the example sentence show the index's readings instead of resolving them
    // again. Called inside the serialized database access of the caller; empty when the sentence has none.
    nonisolated private func indexedRuby(jaID: Int64) throws -> [IndexedRuby] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try prepare(sql: "SELECT loc, len, reading FROM sentence_ruby WHERE ja_id = ?1 ORDER BY loc", statement: &statement)
        try bindInt64(jaID, index: 1, statement: statement)
        return try stepRows(statement: statement) { stmt -> IndexedRuby? in
            guard let readingPointer = sqlite3_column_text(stmt, 2) else { return nil }
            return IndexedRuby(
                location: Int(sqlite3_column_int(stmt, 0)),
                length: Int(sqlite3_column_int(stmt, 1)),
                reading: String(cString: readingPointer)
            )
        }
    }
}
