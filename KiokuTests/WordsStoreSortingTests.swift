import XCTest
@testable import Kioku

// Pins what the Learn page writes: marking a word while sorting, taking that back, saving a word when its
// first answer comes in, and a word marked Not Learned earning Learned again.
@MainActor
final class WordsStoreSortingTests: XCTestCase {
    // A store over a throwaway suite.
    private func makeStore() -> WordsStore {
        let name = "WordsStoreSortingTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return WordsStore(userDefaults: defaults, storageKey: "kioku.words.test")
    }

    // Answers a word right once in each recognition direction, the default Learned bar.
    private func answerRecognition(_ store: WordsStore, _ id: Int64) {
        for direction in QuestionDirection.tier1 {
            store.recordCorrect(for: id, direction: direction, hasKanjiForm: true)
        }
    }

    // Sorting an unsaved word saves it with its mark; undoing removes it again.
    func testSortingAnUnsavedWordAndUndo() {
        let store = makeStore()
        let previous = store.markSorted(SavedWord(canonicalEntryID: 1, surface: "星"), as: .notLearned)
        XCTAssertNil(previous)
        XCTAssertEqual(store.masteryStage(for: 1), .learning)
        store.undoMarkSorted(entryID: 1, previous: previous)
        XCTAssertFalse(store.isSaved(entryID: 1))
    }

    // Sorting a word saved elsewhere keeps the user's own fields and adds this note; undoing restores it.
    func testSortingASavedWordKeepsItsCard() {
        let store = makeStore()
        let first = UUID(), second = UUID()
        store.add(SavedWord(canonicalEntryID: 1, surface: "星", sourceNoteIDs: [first], personalNote: "mine"))
        let previous = store.markSorted(
            SavedWord(canonicalEntryID: 1, surface: "星", sourceNoteIDs: [second], encounteredSurfaces: ["ほし"]),
            as: .learned
        )
        let card = store.word(forEntryID: 1)
        XCTAssertEqual(card?.personalNote, "mine")
        XCTAssertEqual(Set(card?.sourceNoteIDs ?? []), [first, second])
        XCTAssertEqual(card?.encounteredSurfaces, ["星", "ほし"])
        XCTAssertEqual(store.masteryStage(for: 1), .learned)
        store.undoMarkSorted(entryID: 1, previous: previous)
        XCTAssertEqual(store.word(forEntryID: 1)?.sourceNoteIDs, [first])
        XCTAssertEqual(store.masteryStage(for: 1), .new)
    }

    // An answer needs a card: saving for review adds one without the session's borrowed reading, and
    // leaves an existing card alone.
    func testSaveForReview() {
        let store = makeStore()
        store.saveForReview(SavedWord(canonicalEntryID: 1, surface: "刃", selectedReading: "やいば"))
        XCTAssertNil(store.word(forEntryID: 1)?.selectedReading)
        store.recordAgain(for: 1)
        store.saveForReview(SavedWord(canonicalEntryID: 1, surface: "刃"))
        XCTAssertEqual(store.stats[1]?.again, 1)
        XCTAssertEqual(store.words.count, 1)
    }

    // A word marked Not Learned becomes Learned once answered right in every required direction.
    func testNotLearnedWordIsPromoted() {
        let store = makeStore()
        store.markSorted(SavedWord(canonicalEntryID: 1, surface: "星"), as: .notLearned)
        answerRecognition(store, 1)
        XCTAssertEqual(store.masteryStage(for: 1), .learned)
    }

    // Marking a learned word Not Learned holds: earlier answers don't count towards promoting it again.
    func testMarkingNotLearnedClearsEarlierEvidence() {
        let store = makeStore()
        store.add(SavedWord(canonicalEntryID: 1, surface: "星"))
        answerRecognition(store, 1)
        XCTAssertEqual(store.masteryStage(for: 1), .learned)
        store.setLearnedState(.notLearned, for: 1)
        store.recordCorrect(for: 1, direction: .kanjiToMeaning, hasKanjiForm: true)
        XCTAssertEqual(store.masteryStage(for: 1), .learning)
        XCTAssertEqual(store.stats[1]?.correct, 4)
        answerRecognition(store, 1)
        XCTAssertEqual(store.masteryStage(for: 1), .learned)
    }

    // The two cards take a word to Mastered in four answers, each counted once however many kinds of
    // question it covers.
    func testTwoCardsMasterAWord() {
        let store = makeStore()
        store.markSorted(SavedWord(canonicalEntryID: 1, surface: "星"), as: .notLearned)
        // Answers the word's next card right, returning how many questions it had.
        func answerNextCard() -> Int {
            let steps = StudyCardPlan.steps(
                seed: 1, selection: .all, hasKanjiForm: true,
                directionStats: store.stats[1]?.directionStats ?? [:],
                learnedBar: LearnedSettings.defaultLearnedDirections
            )
            for step in steps { store.recordCorrect(for: 1, directions: step.credits, hasKanjiForm: true) }
            return steps.count
        }
        XCTAssertEqual(answerNextCard(), 2)
        XCTAssertEqual(store.masteryStage(for: 1), .learned)
        XCTAssertEqual(answerNextCard(), 2)
        XCTAssertEqual(store.masteryStage(for: 1), .mastered)
        XCTAssertEqual(store.stats[1]?.correct, 4)
    }
}
