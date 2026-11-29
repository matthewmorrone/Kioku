import Foundation
import SQLite3

// The sound-word side of the dictionary, for the Sound Words page: which kana spellings are
// onomatopoeia or mimetic words (JMdict's on-mim tag, stored in a sense's misc field) and what they mean.
extension DictionaryStore {
    // For each spelling in `surfaces` that is a sound word, the glosses of its first on-mim sense
    // ("glittering; sparkling"). Spellings that aren't sound words are absent. Queried in chunks so
    // the statement stays under SQLite's bound-parameter limit.
    nonisolated func soundWordGlosses(for surfaces: Set<String>) throws -> [String: String] {
        let all = Array(surfaces)
        var result: [String: String] = [:]
        var start = 0
        while start < all.count {
            let chunk = Array(all[start..<min(start + 500, all.count)])
            start += chunk.count
            let rows = try withSerializedDatabaseAccess { () -> [(String, String)] in
                let placeholders = chunk.map { _ in "?" }.joined(separator: ", ")
                let sql = """
                SELECT k.text, (SELECT group_concat(g.gloss, '; ') FROM (SELECT gloss FROM glosses WHERE sense_id = s.id ORDER BY order_index) g)
                FROM kana_forms k
                JOIN senses s ON s.entry_id = k.entry_id
                WHERE k.text IN (\(placeholders))
                  AND ',' || COALESCE(s.misc, '') || ',' LIKE '%,on-mim,%'
                ORDER BY k.text, s.entry_id, s.order_index
                """
                var statement: OpaquePointer?
                defer { sqlite3_finalize(statement) }
                try prepare(sql: sql, statement: &statement)
                for (index, surface) in chunk.enumerated() {
                    try bindText(surface, index: Int32(index + 1), statement: statement)
                }
                return try stepRows(statement: statement) { stmt -> (String, String)? in
                    guard let text = sqlite3_column_text(stmt, 0).map({ String(cString: $0) }),
                          let gloss = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }) else { return nil }
                    return (text, gloss)
                }
            }
            // Rows come in sense order, so the first per spelling is its first on-mim sense.
            for (text, gloss) in rows where result[text] == nil { result[text] = gloss }
        }
        return result
    }
}
