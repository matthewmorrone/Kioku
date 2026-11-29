import XCTest
@testable import Kioku

// Pins how KanjiInfo merges KANJIDIC2's prefix/suffix hyphens for display.
final class KanjiInfoTests: XCTestCase {
    // A hyphenated reading beside its plain form shows once; a lone hyphenated one loses the hyphen.
    func testPositionHyphensMergeIntoPlainReadings() {
        let merged = KanjiInfo.mergedPositionalReadings(["うえ", "-うえ", "うわ-", "あ.がる", "-あ.がる"])
        XCTAssertEqual(merged, ["うえ", "うわ", "あ.がる"])
    }
}
