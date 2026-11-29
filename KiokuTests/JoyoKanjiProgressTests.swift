import XCTest
@testable import Kioku

// Pins the Jōyō map's standings: seen from notes, known from learned spellings, known winning.
final class JoyoKanjiProgressTests: XCTestCase {
    // A kanji in a note is seen; one in a learned word is known even if also in a note; kana is ignored.
    func testStandings() {
        let progress = JoyoKanjiProgress(noteTexts: ["雨が降る", "空"], learnedSpellings: ["空"])
        XCTAssertEqual(progress.standing(of: "雨"), .seen)
        XCTAssertEqual(progress.standing(of: "空"), .known)
        XCTAssertEqual(progress.standing(of: "海"), .unseen)
        XCTAssertFalse(progress.seen.contains("が"))
    }
}
