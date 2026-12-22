import XCTest
@testable import Kioku

// Characterizes LearnWordPool.resolveItems' hasKanjiForm/kanji resolution — the gate Multiple
// Choice and Fill in the Blank use to decide whether a word can be asked a 漢字 direction at all.
@MainActor
final class LearnWordPoolTests: XCTestCase {
    var store: DictionaryStore!

    override func setUpWithError() throws {
        store = try DictionaryStore(databaseURL: TestReadResources.dictionaryDatabaseURL())
    }

    // A word saved in kana (surface has no kanji) must never resolve a kanji field or count as
    // having a kanji form, even when its dictionary entry has a common, everyday kanji spelling —
    // the learner never saved the word that way, so it must never be quizzed on it.
    func testKanaOnlySurfaceNeverResolvesKanji() async throws {
        let entries = try store.lookup(surface: "食べる", mode: .kanjiAndKana)
        let entry = try XCTUnwrap(entries.first)
        let word = SavedWord(canonicalEntryID: entry.entryId, surface: "たべる")

        let items = await LearnWordPool.resolveItems(for: [word], dictionaryStore: store)
        let item = try XCTUnwrap(items.first)

        XCTAssertNil(item.kanji)
        XCTAssertFalse(item.hasKanjiForm)
    }

    // A word saved with its kanji surface still resolves a kanji field and counts as having a
    // kanji form — the surface gate only withholds kanji the learner never actually saved.
    func testKanjiSurfaceStillResolvesKanji() async throws {
        let entries = try store.lookup(surface: "食べる", mode: .kanjiAndKana)
        let entry = try XCTUnwrap(entries.first)
        let word = SavedWord(canonicalEntryID: entry.entryId, surface: "食べる")

        let items = await LearnWordPool.resolveItems(for: [word], dictionaryStore: store)
        let item = try XCTUnwrap(items.first)

        XCTAssertTrue(item.hasKanjiForm)
    }

    // In a session over one note, a word is quizzed on the reading the note gives it, even one the
    // dictionary doesn't list for it; the word's own reading stays one of the accepted answers.
    func testNoteReadingWinsOverTheWordsOwn() async throws {
        let entry = try XCTUnwrap(try store.lookup(surface: "宙", mode: .kanjiAndKana).first)
        let word = SavedWord(canonicalEntryID: entry.entryId, surface: "宙")

        let own = await LearnWordPool.resolveItems(for: [word], dictionaryStore: store)
        let noted = await LearnWordPool.resolveItems(
            for: [word], dictionaryStore: store, noteReadings: [entry.entryId: "そら"]
        )

        XCTAssertEqual(own.first?.value(for: .kana), "ちゅう")
        XCTAssertEqual(noted.first?.value(for: .kana), "そら")
        XCTAssertEqual(noted.first?.acceptedAnswers(for: .kana), ["そら", "ちゅう"])
    }

    // The dictionary-wide distractor supplement (used to widen Multiple Choice's pool beyond the
    // learner's own saved words) returns a non-empty, word-class-tagged pool for every field.
    func testFetchDictionaryDistractorPoolReturnsCandidatesForEveryField() async throws {
        let pool = await LearnWordPool.fetchDictionaryDistractorPool(dictionaryStore: store)

        XCTAssertFalse(pool[.kanji]?.isEmpty ?? true)
        XCTAssertFalse(pool[.kana]?.isEmpty ?? true)
        XCTAssertFalse(pool[.meaning]?.isEmpty ?? true)
    }

    func testFetchDictionaryDistractorPoolReturnsEmptyWithoutAStore() async {
        let pool = await LearnWordPool.fetchDictionaryDistractorPool(dictionaryStore: nil)
        XCTAssertTrue(pool.isEmpty)
    }
}
