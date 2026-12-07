import Foundation
import SQLite3

// Subject tags (Animals, Feelings, Time …) the dictionary build derives from WordNet, one per entry
// at most. Loaded once at startup, for the word page's chip and the saved-words filter.
extension DictionaryStore {
    // The tag of an entry; nil when it has none.
    nonisolated func tag(for entryID: Int64) -> String? {
        entryTagMap[entryID]
    }

    // Fills the in-memory map; must run before the store reaches the UI, like the JLPT level map.
    // A dictionary built before entry_tags leaves it empty, which is logged.
    nonisolated func populateEntryTagMap() throws {
        entryTagMap = try withSerializedDatabaseAccess {
            guard tableExists("entry_tags") else {
                AppLog.error(.dictionary, "entry_tags missing; words show no tags")
                return [:]
            }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            try prepare(sql: "SELECT entry_id, tag FROM entry_tags", statement: &statement)
            let rows: [(Int64, String)] = try stepRows(statement: statement) { stmt in
                sqlite3_column_text(stmt, 1).map { (Int64(sqlite3_column_int64(stmt, 0)), String(cString: $0)) }
            }
            return Dictionary(rows, uniquingKeysWith: { first, _ in first })
        }
    }
}
