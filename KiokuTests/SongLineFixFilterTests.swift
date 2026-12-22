import XCTest
@testable import Kioku

// Pins which suggested fixes are held back for going against a reading the user chose.
@MainActor
final class SongLineFixFilterTests: XCTestCase {
    // Whether a fix is held back for the line 運命の風, where the user gave 運命 the reading さだめ.
    private func isHeldBack(_ markup: String, text: String = "運命の風", isWord: Bool = true) throws -> Bool {
        // Index of a UTF-16 offset in the text.
        func idx(_ o: Int) -> String.Index { String.Index(utf16Offset: o, in: text) }
        let snapshot = NoteReadingSnapshot(
            text: text,
            segmentRanges: [idx(0)..<idx(2), idx(2)..<idx(3), idx(3)..<idx(4)],
            furiganaBySegmentLocation: [0: "さだめ", 3: "ふう"],
            furiganaLengthBySegmentLocation: [0: 2, 3: 1],
            pinnedReadingByLocation: [0: "さだめ"]
        )
        return SongLineFixFilter.contradictsChosenReading(
            try XCTUnwrap(SongLineFix(markup: markup)), inLine: NSRange(location: 0, length: 4), of: snapshot,
            isWord: { _ in isWord }
        )
    }

    // Neither the reading nor the word it is on is questioned.
    func testHoldsBackFixesToTheChosenReading() throws {
        XCTAssertTrue(try isHeldBack("reading 運命[さだめ] → 運命[うんめい]"))
        XCTAssertTrue(try isHeldBack("typo 運命 → 定め"))
    }

    // Fixes to the rest of the line still show, also when they quote the chosen word unchanged.
    func testKeepsFixesBesideIt() throws {
        XCTAssertFalse(try isHeldBack("reading 風[ふう] → 風[かぜ]"))
        XCTAssertFalse(try isHeldBack("reading 運命[さだめ]の風[ふう] → 運命[さだめ]の風[かぜ]"))
        XCTAssertFalse(try isHeldBack("typo 運命の風 → 運命の嵐"))
        XCTAssertFalse(try isHeldBack("split 運命|の → 運命の"))
    }

    // Kanji that make no word are still a typo, whatever reading they were given.
    func testKeepsATypoThatIsNoWord() throws {
        XCTAssertFalse(try isHeldBack("typo 弧独 → 孤独", text: "弧独の風", isWord: false))
    }
}
