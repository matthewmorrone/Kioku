import XCTest
@testable import Kioku

// Pins which part of an indexed example sentence is highlighted as the word.
@MainActor
final class DictionaryStoreIndexedSentencesTests: XCTestCase {
    // Tatoeba's index writes 先 as 先の in 彼は先の細い鉛筆を使う; the particle is not part of the word.
    func testHighlightLeavesOutTheParticleNo() throws {
        let store = try DictionaryStore(databaseURL: TestReadResources.dictionaryDatabaseURL())
        let entry = try XCTUnwrap(store.lookup(surface: "先", mode: .kanjiAndKana).first {
            $0.kanaForms.contains { $0.text == "さき" }
        })
        let pairs = try store.fetchIndexedSentencePairs(entryID: entry.entryId)
        let pencil = try XCTUnwrap(pairs.first { $0.japanese == "彼は先の細い鉛筆を使う。" })

        XCTAssertEqual(pencil.highlight, "先")
        XCTAssertFalse(pairs.contains { $0.highlight == "先の" })
    }

    // この ends in の but is itself the word, so it stays whole.
    func testHighlightKeepsNoThatBelongsToTheWord() throws {
        let store = try DictionaryStore(databaseURL: TestReadResources.dictionaryDatabaseURL())
        let entry = try XCTUnwrap(store.lookup(surface: "この", mode: .kanjiAndKana).first {
            $0.kanjiForms.contains { $0.text == "此の" }
        })
        let pairs = try store.fetchIndexedSentencePairs(entryID: entry.entryId)

        XCTAssertFalse(pairs.isEmpty)
        XCTAssertTrue(pairs.allSatisfy { $0.highlight?.hasSuffix("の") == true })
    }
}
