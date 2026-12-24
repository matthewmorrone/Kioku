import Foundation

// One reading of a kanji as shown on screen: the whole reading in kana and, when part of it is
// okurigana, the word as it is written. KANJIDIC2 marks that boundary with a dot (先 "ま.ず" means the
// kanji is read ま and ず follows it in kana); the dot says nothing to a reader who doesn't know the
// convention, so the written form (先ず) says it instead.
nonisolated struct KanjiReading: Equatable {
    let kana: String
    // Nil when the kanji alone carries the whole reading (先 さき).
    let written: String?

    // Splits a KANJIDIC2 reading of `literal` at its okurigana dot.
    init(_ reading: String, of literal: String) {
        let parts = reading.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        kana = parts.joined()
        written = parts.count == 2 && parts[1].isEmpty == false ? literal + parts[1] : nil
    }
}
