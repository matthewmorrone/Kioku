import XCTest
@testable import Kioku

// Pins the Sound Words collection against the test dictionary: katakana and hiragana spellings are
// one word, non-sound words are left out, and each line is listed once.
@MainActor
final class SoundWordCollectionTests: XCTestCase {
    func testGroupsSpellingsAndListsLines() throws {
        let store = try DictionaryStore(databaseURL: TestReadResources.dictionaryDatabaseURL())
        let notes = [
            SoundWordNoteInput(title: "A", content: "星がキラキラ\n心がドキドキ", surfaces: ["星", "が", "キラキラ", "\n", "心", "が", "ドキドキ"]),
            SoundWordNoteInput(title: "B", content: "きらきら光る", surfaces: ["きらきら", "光る"]),
        ]
        let words = try SoundWordCollection.collect(from: notes, dictionary: store)
        let sparkle = try XCTUnwrap(words.first { $0.id == "きらきら" })
        XCTAssertEqual(sparkle.lines.map(\.noteTitle), ["A", "B"])
        XCTAssertTrue(words.contains { $0.id == "どきどき" })
        XCTAssertFalse(words.contains { $0.id == "が" })
    }
}
