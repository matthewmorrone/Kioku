import XCTest
@testable import Kioku

// Covers when a drawing counts as the kanji asked for, and which wrong guess is shown back.
final class KanjiWritingJudgeTests: XCTestCase {
    // The target passes anywhere in the top three guesses, not only first.
    func testAcceptsTargetWithinTopThree() {
        XCTAssertTrue(KanjiWritingJudge.accepts("川", rankedGuesses: ["川", "八", "小"]))
        XCTAssertTrue(KanjiWritingJudge.accepts("士", rankedGuesses: ["土", "工", "士", "上"]))
    }

    // Fourth place or absent is a miss, as is an empty drawing's empty ranking.
    func testRejectsTargetBelowTopThreeOrMissing() {
        XCTAssertFalse(KanjiWritingJudge.accepts("上", rankedGuesses: ["土", "工", "士", "上"]))
        XCTAssertFalse(KanjiWritingJudge.accepts("川", rankedGuesses: ["八", "小"]))
        XCTAssertFalse(KanjiWritingJudge.accepts("川", rankedGuesses: []))
    }

    // The misreading is the top guess, and only when it isn't the target.
    func testMisreadingIsTopGuessOtherThanTarget() {
        XCTAssertEqual(KanjiWritingJudge.misreading(of: "士", rankedGuesses: ["土", "士"]), "土")
        XCTAssertNil(KanjiWritingJudge.misreading(of: "川", rankedGuesses: ["川", "八"]))
        XCTAssertNil(KanjiWritingJudge.misreading(of: "川", rankedGuesses: []))
    }
}
