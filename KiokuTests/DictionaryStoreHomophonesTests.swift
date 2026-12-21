import XCTest
@testable import Kioku

// Characterizes DictionaryStore.homophones — the lookup behind the word page's Homophones section.
@MainActor
final class DictionaryStoreHomophonesTests: XCTestCase {
    var store: DictionaryStore!

    override func setUpWithError() throws {
        store = try DictionaryStore(databaseURL: TestReadResources.dictionaryDatabaseURL())
    }

    // 駆ける shares かける with 掛ける and 賭ける: they are listed, 駆ける itself is not, and every
    // result is read かける.
    func testHomophonesOfKakeruListOtherWordsReadTheSameWay() throws {
        let kakeru = try XCTUnwrap(store.lookup(surface: "駆ける", mode: .kanjiAndKana).first)
        let found = try store.homophones(
            ofEntryID: kakeru.entryId, reading: "かける", excluding: [], includeArchaic: false, limit: 20
        )

        XCTAssertFalse(found.isEmpty)
        XCTAssertFalse(found.contains { $0.entryId == kakeru.entryId })
        XCTAssertTrue(found.contains { $0.kanjiForms.contains { $0.text == "掛ける" } })
        XCTAssertTrue(found.allSatisfy { $0.kanaForms.contains { $0.text == "かける" } })
    }

    // Excluded entries (the page's same-spelling words) never come back, and the limit holds.
    func testHomophonesHonourExclusionsAndLimit() throws {
        let kakeru = try XCTUnwrap(store.lookup(surface: "駆ける", mode: .kanjiAndKana).first)
        let all = try store.homophones(
            ofEntryID: kakeru.entryId, reading: "かける", excluding: [], includeArchaic: false, limit: 20
        )
        let skipped = try XCTUnwrap(all.first).entryId
        let rest = try store.homophones(
            ofEntryID: kakeru.entryId, reading: "かける", excluding: [skipped], includeArchaic: false, limit: 2
        )

        XCTAssertFalse(rest.contains { $0.entryId == skipped })
        XCTAssertLessThanOrEqual(rest.count, 2)
    }

    // Results come most common first, by the same ordering the Same Spelling list uses.
    func testHomophonesAreOrderedMostCommonFirst() throws {
        let kakeru = try XCTUnwrap(store.lookup(surface: "駆ける", mode: .kanjiAndKana).first)
        let found = try store.homophones(
            ofEntryID: kakeru.entryId, reading: "かける", excluding: [], includeArchaic: false, limit: 20
        )

        for (earlier, later) in zip(found, found.dropFirst()) {
            XCTAssertFalse(DictionaryEntry.isMoreCommon(later, than: earlier))
        }
    }
}
