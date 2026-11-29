import Foundation
import SQLite3

// The jōyō kanji, for the Jōyō Kanji map: KANJIDIC2 grades 1–6 (taught in elementary school) and 8
// (the rest of the jōyō list), 2,136 in all.
extension DictionaryStore {
    // Every jōyō kanji with its grade, by grade and then by newspaper frequency within it.
    nonisolated func fetchJoyoKanji() throws -> [JoyoKanji] {
        try withSerializedDatabaseAccess {
            let sql = """
            SELECT literal, grade
            FROM kanji_characters
            WHERE grade BETWEEN 1 AND 6 OR grade = 8
            ORDER BY grade ASC, freq_mainichi IS NULL, freq_mainichi ASC, literal ASC
            """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql: sql, statement: &statement)
            return try stepRows(statement: statement) { stmt -> JoyoKanji? in
                guard let literal = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }) else { return nil }
                return JoyoKanji(literal: literal, grade: Int(sqlite3_column_int(stmt, 1)))
            }
        }
    }
}
