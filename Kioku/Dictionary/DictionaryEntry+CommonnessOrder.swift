import Foundation

extension DictionaryEntry {
    // The one ordering of entries by how common they are — wordfreq score first, then each entry's
    // own rank (a kana spelling's wordfreq count is shared by every homophone, so scores tie), then
    // entry id so the order is total. The Same Spelling list and the Homophones list both sort with
    // it, so a word never ranks differently from one screen to the next.
    nonisolated static func isMoreCommon(_ lhs: DictionaryEntry, than rhs: DictionaryEntry) -> Bool {
        let a = FrequencyData(frequencyRank: lhs.frequencyRank, wordfreqZipf: lhs.wordfreqZipf).normalizedScore ?? -1
        let b = FrequencyData(frequencyRank: rhs.frequencyRank, wordfreqZipf: rhs.wordfreqZipf).normalizedScore ?? -1
        if a != b { return a > b }
        let ranks = (lhs.frequencyRank ?? Int.max, rhs.frequencyRank ?? Int.max)
        return ranks.0 != ranks.1 ? ranks.0 < ranks.1 : lhs.entryId < rhs.entryId
    }
}
