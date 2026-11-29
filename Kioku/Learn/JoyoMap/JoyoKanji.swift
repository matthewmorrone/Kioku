import Foundation

// One jōyō kanji and its KANJIDIC2 grade (1–6, or 8 for the secondary-school rest of the list).
nonisolated struct JoyoKanji: Hashable, Sendable {
    let literal: String
    let grade: Int
}

// Where the user stands with a kanji on the Jōyō Kanji map.
nonisolated enum JoyoKanjiStanding {
    case unseen
    case seen
    case known
}
