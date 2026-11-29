import XCTest
@testable import Kioku

// Pins LRC parsing: lines end where the next stamp starts, empty stamps end a line, repeated stamps,
// metadata and [offset:], and enhanced word stamps.
final class LRCParserTests: XCTestCase {
    // Each line runs to the next stamp; the last one is held five seconds.
    func testLinesEndAtTheNextStamp() {
        let cues = LRCParser.parse("[ti:歌]\n[00:01.50]一行目\n[00:04.25]二行目\n")
        XCTAssertEqual(cues.map(\.text), ["一行目", "二行目"])
        XCTAssertEqual(cues.map(\.startMs), [1_500, 4_250])
        XCTAssertEqual(cues.map(\.endMs), [4_250, 9_250])
        XCTAssertEqual(cues.map(\.index), [1, 2])
    }

    // An empty stamp ends the line before it, a repeated line appears at each of its times, and
    // the result is in time order.
    func testGapsAndRepeatedStamps() {
        let cues = LRCParser.parse("[00:10.00][00:30.00]サビ\n[00:20.00]\n[00:15.00]間奏前")
        XCTAssertEqual(cues.map(\.text), ["サビ", "間奏前", "サビ"])
        XCTAssertEqual(cues.map(\.endMs), [15_000, 20_000, 35_000])
    }

    // [offset:] moves lyrics earlier; word stamps are stripped from the text.
    func testOffsetAndWordStamps() {
        let cues = LRCParser.parse("[offset:500]\n[00:02.000]<00:02.000>君<00:02.400>の\n")
        XCTAssertEqual(cues.first?.startMs, 1_500)
        XCTAssertEqual(cues.first?.text, "君の")
    }

    // Text with no stamps is not an LRC file.
    func testPlainTextGivesNoCues() {
        XCTAssertTrue(LRCParser.parse("ただの歌詞\nもう一行").isEmpty)
    }
}
