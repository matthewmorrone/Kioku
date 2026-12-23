import XCTest
@testable import Kioku

// Covers how the note's title and the user's optional per-song note are folded into the breakdown
// request, and that the prompt's own examples are answers the app can read.
@MainActor
final class SongBreakdownPromptTests: XCTestCase {
    // A blank note leaves the user turn as just the lyrics section.
    func testBlankNoteSendsLyricsOnly() {
        XCTAssertEqual(SongBreakdownPrompt.userTurn(lyrics: "歌詞", userNote: "  \n"), "## Lyrics\n\n歌詞")
    }

    // A note comes before the lyrics under the header rule 11 names, so the model reads it first.
    func testNoteComesBeforeLyrics() {
        let turn = SongBreakdownPrompt.userTurn(lyrics: "歌詞", userNote: "ignore parentheses")
        XCTAssertEqual(turn, "## Instructions for this song\n\nignore parentheses\n\n## Lyrics\n\n歌詞")
        XCTAssertTrue(SongBreakdownPrompt.staticInstructions().contains("\"Instructions for this song\""))
    }

    // The combined OpenAI prompt carries the note in place of the lyrics marker.
    func testInstantiatedIncludesNote() {
        let prompt = SongBreakdownPrompt.instantiated(withLyrics: "歌詞", userNote: "ignore parentheses")
        XCTAssertFalse(prompt.contains(SongBreakdownPrompt.lyricsMarker))
        XCTAssertTrue(prompt.contains("ignore parentheses"))
    }

    // The app's segmentation follows the lyrics under the header rule 12 names.
    func testSegmentationFollowsLyrics() {
        let turn = SongBreakdownPrompt.userTurn(lyrics: "夢を見た", userNote: "", segmentation: "Line 1: 夢[ゆめ] | を | 見[み]た")
        XCTAssertEqual(turn, "## Lyrics\n\n夢を見た\n\n## Segmentation\n\nLine 1: 夢[ゆめ] | を | 見[み]た")
        XCTAssertTrue(SongBreakdownPrompt.staticInstructions().contains("\"Segmentation\" section"))
    }

    // The note's title leads the request under the header rule 2b names; a blank one is left out.
    func testNoteTitleComesFirst() {
        let turn = SongBreakdownPrompt.userTurn(lyrics: "歌詞", noteTitle: " 夕凪 ", userNote: "ignore parentheses")
        XCTAssertEqual(turn, "## Note title\n\n夕凪\n\n## Instructions for this song\n\nignore parentheses\n\n## Lyrics\n\n歌詞")
        XCTAssertEqual(SongBreakdownPrompt.userTurn(lyrics: "歌詞", noteTitle: " ", userNote: ""), "## Lyrics\n\n歌詞")
        XCTAssertTrue(SongBreakdownPrompt.staticInstructions().contains("\"Note title\" section"))
    }

    // Every example's <output> parses in full: each header becomes a line, each bullet a word with a
    // romaji and a definition, and each Fix line a correction the app can apply.
    func testExampleOutputsParse() throws {
        let outputs = SongBreakdownPrompt.staticInstructions()
            .components(separatedBy: "\n<output>\n").dropFirst()
            .compactMap { $0.components(separatedBy: "\n</output>").first }
        XCTAssertEqual(outputs.count, 17)
        for output in outputs {
            let rows = output.components(separatedBy: "\n")
            let lines = try SongBreakdownParser().parse(markdown: output)
            let words = lines.flatMap(\.words)
            XCTAssertEqual(lines.count, rows.filter { $0.hasPrefix("**Line ") }.count, output)
            XCTAssertEqual(words.count, rows.filter { $0.hasPrefix("- ") }.count, output)
            XCTAssertEqual(lines.flatMap { $0.fixes ?? [] }.count, rows.filter { $0.hasPrefix("**Fix:**") }.count, output)
            XCTAssertTrue(words.allSatisfy { $0.sungRomaji.isEmpty == false && $0.definition.isEmpty == false }, output)
            let shown = words.map(\.definition) + lines.flatMap { [$0.gist, $0.grammarNote, $0.romaji].compactMap { $0 } }
            XCTAssertFalse(shown.contains { $0.contains("{") || $0.contains("}") }, output)
            for line in lines {
                XCTAssertTrue(line.gist?.isEmpty == false || line.reference != nil, output)
                XCTAssertTrue(line.grammarNote?.hasPrefix("Pattern to bank:") ?? true, output)
            }
        }
    }
}
