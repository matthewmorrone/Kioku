import XCTest
@testable import Kioku

// Pins which reading the Learn page takes from a note for each of its words.
@MainActor
final class NoteWordReadingTests: XCTestCase {
    // An entry with these spellings and readings.
    private func entry(_ kanji: String, _ kana: [String]) -> DictionaryEntry {
        DictionaryEntry(
            entryId: 1, frequencyRank: nil, wordfreqZipf: nil, matchedSurface: kanji,
            kanjiForms: [KanjiForm(text: kanji, priority: nil, info: nil)],
            kanaForms: kana.map { KanaForm(text: $0, priority: nil, info: nil, nokanji: false) },
            senses: []
        )
    }

    // A reading set by hand counts even when the dictionary doesn't list it for the word.
    func testChosenReadingStandsWithoutTheDictionary() {
        let sky = entry("宙", ["ちゅう"])
        XCTAssertEqual(
            NoteWordReading.resolve(surface: "宙", lemma: "宙", reading: "そら", isChosen: true, entry: sky), "そら"
        )
        XCTAssertNil(
            NoteWordReading.resolve(surface: "宙", lemma: "宙", reading: "そら", isChosen: false, entry: sky),
            "a reading the app worked out has to be one of the word's"
        )
    }

    // An inflected form's reading is turned back into the dictionary form's.
    func testInflectedFormGivesTheDictionaryForm() {
        let lonely = entry("寂しい", ["さびしい", "さみしい"])
        XCTAssertEqual(
            NoteWordReading.resolve(surface: "寂しく", lemma: "寂しい", reading: "さみしく", isChosen: false, entry: lonely),
            "さみしい"
        )
        let young = entry("幼い", ["おさない"])
        XCTAssertEqual(
            NoteWordReading.resolve(surface: "幼く", lemma: "幼い", reading: "あおく", isChosen: true, entry: young), "あおい"
        )
    }

    // Kana words have no furigana, so the note says nothing about their reading.
    func testNoReadingLeavesTheWordItsOwn() {
        XCTAssertNil(
            NoteWordReading.resolve(surface: "そら", lemma: "そら", reading: "", isChosen: false, entry: entry("空", ["そら"]))
        )
    }
}
