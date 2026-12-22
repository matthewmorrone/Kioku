import Foundation

// KANJIDIC2 metadata for one kanji character — readings, English meanings, and learner metadata.
// Identifiable via `literal` so SwiftUI `.sheet(item:)` can present one kanji at a time.
struct KanjiInfo: Identifiable {
    var id: String { literal }
    let literal: String
    let grade: Int?
    let strokeCount: Int?
    let jlptLevel: Int?
    // The traditional radical number (1–214) the kanji is filed under in the Kangxi system.
    let radical: Int?
    // Mainichi Shimbun newspaper frequency rank, 1 = most common; KANJIDIC2 only ships this for ~2500 kanji.
    let freqMainichi: Int?
    let onReadings: [String]
    let kunReadings: [String]
    let meanings: [String]

    // On'yomi as shown on screen: folded to hiragana (KANJIDIC2 stores them as katakana) and
    // merged like the kun readings below.
    var displayOnReadings: [KanjiReading] {
        Self.mergedPositionalReadings(onReadings.map(KanaNormalizer.katakanaToHiragana))
            .map { KanjiReading($0, of: literal) }
    }

    // Kun'yomi as shown on screen, merged so a reading appears once, each with the written word when
    // it has okurigana.
    var displayKunReadings: [KanjiReading] {
        Self.mergedPositionalReadings(kunReadings).map { KanjiReading($0, of: literal) }
    }

    // Drops KANJIDIC2's position hyphens ("-あがる" only after another element, "うわ-" only before
    // one) and the duplicates that leaves, keeping first-seen order. Beside the plain form the
    // hyphenated one reads as the same reading listed twice.
    nonisolated static func mergedPositionalReadings(_ readings: [String]) -> [String] {
        var seen = Set<String>()
        return readings.compactMap { reading in
            let bare = reading.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            return bare.isEmpty == false && seen.insert(bare).inserted ? bare : nil
        }
    }
}
