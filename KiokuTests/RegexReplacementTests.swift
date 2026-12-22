import XCTest
@testable import Kioku

// The matching half of the debug menu's Regex Replace: capture groups, escapes, invalid patterns and
// the match/change counts, plus the line context its preview shows.
@MainActor
final class RegexReplacementTests: XCTestCase {

    // `text` after replacing every match, through the same edit the app makes.
    private func replacing(_ pattern: String, with template: String, in text: String) throws -> String {
        let result = try RegexReplacement.find(pattern: pattern, template: template, in: text)
        return NoteTextEdit.applying(result.changes, to: text, segments: nil).text
    }

    // $1 and $2 insert what the groups matched, in any order.
    func test_captureGroupsFillTheReplacement() throws {
        XCTAssertEqual(try replacing("(\\d+)月(\\d+)日", with: "$2/$1", in: "12月24日と1月2日"), "24/12と2/1")
    }

    // A pattern that doesn't parse throws, so the screen can say so.
    func test_invalidPatternThrows() {
        XCTAssertThrowsError(try RegexReplacement.find(pattern: "(刃", template: "", in: "刃"))
    }

    // An empty pattern finds nothing rather than matching everywhere or throwing.
    func test_emptyPatternFindsNothing() throws {
        let result = try RegexReplacement.find(pattern: "", template: "x", in: "刃")
        XCTAssertEqual(result.matchCount, 0)
        XCTAssertTrue(result.changes.isEmpty)
    }

    // A match replaced by itself counts as a match but isn't a change.
    func test_identicalReplacementIsNotAChange() throws {
        let result = try RegexReplacement.find(pattern: "[ab]", template: "a", in: "aba")
        XCTAssertEqual(result.matchCount, 3)
        XCTAssertEqual(result.changes.map(\.range.location), [1])
    }

    // ^ matches at every line, and a match may be empty.
    func test_anchorsMatchEachLine() throws {
        XCTAssertEqual(try replacing("^", with: "- ", in: "春\n夏"), "- 春\n- 夏")
    }

    // \n and \t in the replacement become the characters; \$ and \\ keep their usual meaning.
    func test_escapesInTheReplacement() throws {
        XCTAssertEqual(try replacing("、", with: "\\n", in: "春、夏"), "春\n夏")
        XCTAssertEqual(try replacing("a", with: "\\$1", in: "a"), "$1")
        XCTAssertEqual(try replacing("a", with: "\\\\n", in: "a"), "\\n")
        XCTAssertEqual(try replacing("a", with: "b\\", in: "a"), "b\\")
    }

    // Matches after an emoji (two UTF-16 units) land on the right characters.
    func test_rangesAreUTF16() throws {
        XCTAssertEqual(try replacing("刃", with: "剣", in: "🗡刃🗡刃"), "🗡剣🗡剣")
    }

    // Each match reports its own line and what surrounds it there.
    func test_lineContexts() throws {
        let text = "春の夢\n\n夏の夢と夢"
        let result = try RegexReplacement.find(pattern: "夢", template: "", in: text)
        let contexts = TextLineContext.contexts(for: result.changes.map(\.range), in: text)
        XCTAssertEqual(contexts, [
            TextLineContext(lineNumber: 1, before: "春の", after: ""),
            TextLineContext(lineNumber: 3, before: "夏の", after: "と夢"),
            TextLineContext(lineNumber: 3, before: "夏の夢と", after: ""),
        ])
    }

    // A match at the very end of a text ending in a line break belongs to the last, empty line.
    func test_lineContextAtEndOfText() {
        let contexts = TextLineContext.contexts(for: [NSRange(location: 2, length: 0)], in: "春\n")
        XCTAssertEqual(contexts, [TextLineContext(lineNumber: 2, before: "", after: "")])
    }
}
