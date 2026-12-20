import Foundation

extension DictionaryStore {
    // The words read `reading` other than the one the page is for: every entry with that kana form,
    // most common first. This is the single source for the word page's Homophones section. Entries in
    // `excluding` (the words sharing the page's own spelling, which the Same Spelling list already
    // shows) are left out, as are entries that only carry the reading as a search-only or — unless
    // `includeArchaic` — obsolete form, so a homophone is always a word actually read that way.
    nonisolated func homophones(
        ofEntryID entryID: Int64,
        reading: String,
        excluding: Set<Int64>,
        includeArchaic: Bool,
        limit: Int
    ) throws -> [DictionaryEntry] {
        let candidates = try lookupExactKana(surface: reading)
        var seen: Set<Int64> = excluding.union([entryID])
        let homophones = candidates.filter { candidate in
            seen.insert(candidate.entryId).inserted
                && candidate.offeredReadings(includeArchaic: includeArchaic).contains(reading)
        }
        return Array(homophones.sorted { DictionaryEntry.isMoreCommon($0, than: $1) }.prefix(limit))
    }
}
