import XCTest
@testable import Kioku

// What accepting readings does to positions, segments and the song's timed lines: everything outside
// the removed parentheses keeps its split, reading, word pick and timing, moved to its new place.
@MainActor
final class ParenthesizedFuriganaPlanTests: XCTestCase {

    // A find with one pair of parentheses and one kanji run.
    private func find(removing range: NSRange, run: ParenthesizedFuriganaRun) -> ParenthesizedFurigana {
        ParenthesizedFurigana(id: range.location, removals: [range], runs: [run], markup: "", isListed: true)
    }

    // Accepting one of two leaves the other's parentheses, and later places shift by what was removed.
    func test_onlyAcceptedParenthesesGo() {
        let text = "僕(ぼく)の刃(やいば)を"
        let second = find(removing: NSRange(location: 7, length: 5), run: ParenthesizedFuriganaRun(location: 6, length: 1, reading: "やいば"))
        let plan = ParenthesizedFuriganaPlan(accepting: [second], in: text)
        XCTAssertEqual(NoteTextEdit.applying(plan.edits, to: text, segments: nil).text, "僕(ぼく)の刃を")
        XCTAssertEqual(plan.runs.map(\.location), [6])

        let first = find(removing: NSRange(location: 1, length: 4), run: ParenthesizedFuriganaRun(location: 0, length: 1, reading: "ぼく"))
        let both = ParenthesizedFuriganaPlan(accepting: [first, second], in: text)
        XCTAssertEqual(NoteTextEdit.applying(both.edits, to: text, segments: nil).text, "僕の刃を")
        XCTAssertEqual(both.runs.map(\.location), [0, 2])
    }

    // Segments around the parentheses keep readings, pins and word picks, with nothing to re-segment.
    func test_untouchedSegmentsSurviveTheRemoval() {
        let text = "涙は刃（やいば）と行った"
        let tears = FuriganaAnnotation(start: 0, end: 1, reading: "なだ")
        let segments = [
            SegmentRange(surface: "涙", furigana: [tears], readingPinned: true), SegmentRange(surface: "は"),
            SegmentRange(surface: "刃"), SegmentRange(surface: "（"), SegmentRange(surface: "やいば"),
            SegmentRange(surface: "）"), SegmentRange(surface: "と"), SegmentRange(surface: "行った", chosenEntryID: 42),
        ]
        let plan = ParenthesizedFuriganaPlan(
            accepting: [find(removing: NSRange(location: 3, length: 5), run: ParenthesizedFuriganaRun(location: 2, length: 1, reading: "やいば"))],
            in: text
        )
        let edited = NoteTextEdit.applying(plan.edits, to: text, segments: segments)
        XCTAssertEqual(edited.text, "涙は刃と行った")
        let marked = plan.markingRejoined(edited.segments ?? [], words: [0..<1, 1..<2, 2..<3, 3..<4, 4..<7])
        XCTAssertEqual(marked, [segments[0], segments[1], segments[2], segments[6], segments[7]])
        XCTAssertEqual(plan.entries(on: marked), [ParenthesizedFuriganaRun(location: 2, length: 1, reading: "やいば")])
    }

    // A word the parentheses had cut in two is handed back to the segmenter; its neighbours aren't.
    func test_wordCutByParenthesesIsRejoined() {
        let text = "君と食(た)べる"
        let segments = ["君", "と", "食", "(", "た", ")", "べる"].map { SegmentRange(surface: $0) }
        let plan = ParenthesizedFuriganaPlan(
            accepting: [find(removing: NSRange(location: 3, length: 3), run: ParenthesizedFuriganaRun(location: 2, length: 1, reading: "た"))],
            in: text
        )
        let edited = NoteTextEdit.applying(plan.edits, to: text, segments: segments)
        let marked = plan.markingRejoined(edited.segments ?? [], words: [0..<1, 1..<2, 2..<5])
        XCTAssertEqual(marked.map(\.surface), ["君", "と", "食", "べる"])
        XCTAssertEqual(marked.map { $0.needsSegmentation == true }, [false, false, true, true])
    }

    // Readings that fill a run the user keeps as one segment become that run's single reading.
    func test_readingsFillingARunAreJoined() {
        let find = ParenthesizedFurigana(
            id: 3, removals: [NSRange(location: 3, length: 7)],
            runs: [ParenthesizedFuriganaRun(location: 0, length: 2, reading: "おとな"), ParenthesizedFuriganaRun(location: 2, length: 1, reading: "たち")],
            markup: "", isListed: true
        )
        let plan = ParenthesizedFuriganaPlan(accepting: [find], in: "大人達（おとなたち）")
        XCTAssertEqual(
            plan.entries(on: [SegmentRange(surface: "大人達")]),
            [ParenthesizedFuriganaRun(location: 0, length: 3, reading: "おとなたち")]
        )
    }

    // The song's line loses the parentheses too; the words after them keep their times, moved left.
    func test_cueTimingsSurviveTheRemoval() {
        let cue = SubtitleCue(index: 1, startMs: 0, endMs: 3000, text: "刃（やいば）を", checkpoints: [
            CueCharTiming(timeMs: 100, charOffsetInCue: 0, charLength: 1),
            CueCharTiming(timeMs: 500, charOffsetInCue: 2, charLength: 3),
            CueCharTiming(timeMs: 900, charOffsetInCue: 6, charLength: 1),
        ])
        let edit = TextConversion(
            range: NSRange(location: 3, length: 5), original: "（やいば）", replacement: "", source: .parenthesizedFurigana
        )
        // The line starts at 2 in the note.
        let updated = CueTextReplacement.applying([edit], to: [cue], lineRanges: [NSRange(location: 2, length: 7)])
        XCTAssertEqual(updated?.first?.text, "刃を")
        XCTAssertEqual(updated?.first?.checkpoints, [
            CueCharTiming(timeMs: 100, charOffsetInCue: 0, charLength: 1),
            CueCharTiming(timeMs: 900, charOffsetInCue: 1, charLength: 1),
        ])
    }
}
