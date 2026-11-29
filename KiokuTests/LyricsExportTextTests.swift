import XCTest
@testable import Kioku

// Pins the lyrics export: furigana after each kanji run, translation under its line, ♪ left out.
final class LyricsExportTextTests: XCTestCase {
    func testFuriganaTranslationsAndInstrumentals() {
        let note = "君の歌\n明日へ"
        let cues = [
            SubtitleCue(index: 1, startMs: 0, endMs: 1_000, text: "君の歌"),
            SubtitleCue(index: 2, startMs: 1_000, endMs: 2_000, text: "♪"),
            SubtitleCue(index: 3, startMs: 2_000, endMs: 3_000, text: "明日へ"),
        ]
        let text = LyricsExportText.make(
            cues: cues,
            cueRanges: [NSRange(location: 0, length: 3), nil, NSRange(location: 4, length: 3)],
            noteText: note,
            furigana: [0: "きみ", 2: "うた", 4: "あした"],
            furiganaLength: [0: 1, 2: 1, 4: 2],
            translation: { $0 == 0 ? "Your song" : nil }
        )
        XCTAssertEqual(text, "君(きみ)の歌(うた)\nYour song\n\n明日(あした)へ")
    }
}
