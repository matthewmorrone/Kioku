import XCTest
@testable import Kioku

// Pins how KanjiInfo merges KANJIDIC2's prefix/suffix hyphens for display.
final class KanjiInfoTests: XCTestCase {
    // A hyphenated reading beside its plain form shows once; a lone hyphenated one loses the hyphen.
    func testPositionHyphensMergeIntoPlainReadings() {
        let merged = KanjiInfo.mergedPositionalReadings(["うえ", "-うえ", "うわ-", "あ.がる", "-あ.がる"])
        XCTAssertEqual(merged, ["うえ", "うわ", "あ.がる"])
    }

    // A reading with okurigana carries the written word and loses the dot; one without has neither.
    func testReadingWithOkuriganaShowsTheWrittenWord() {
        let mazu = KanjiReading("ま.ず", of: "先")
        XCTAssertEqual(mazu.kana, "まず")
        XCTAssertEqual(mazu.written, "先ず")

        let saki = KanjiReading("さき", of: "先")
        XCTAssertEqual(saki.kana, "さき")
        XCTAssertNil(saki.written)
    }
}
