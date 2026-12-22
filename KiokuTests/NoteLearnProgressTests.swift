import XCTest
@testable import Kioku

// Pins the Learn page's rules: which group a note's word falls in, what the page offers next, and which
// words a study session takes.
@MainActor
final class NoteLearnProgressTests: XCTestCase {
    // A note word with nothing but an identity; the rules look at nothing else.
    private func word(_ id: Int64) -> NoteWord {
        NoteWord(
            card: SavedWord(canonicalEntryID: id, surface: "w\(id)"),
            entry: DictionaryEntry(
                entryId: id, frequencyRank: nil, wordfreqZipf: nil, matchedSurface: "w\(id)",
                kanjiForms: [], kanaForms: [], senses: []
            ),
            reading: nil, line: "w\(id)", rangeInLine: NSRange(location: 0, length: 2)
        )
    }

    // Marks decide the group; an unmarked word is unsorted until a session has recorded an answer for it.
    func testGroupsByStageInNoteOrder() {
        let progress = NoteLearnProgress(
            words: [1, 2, 3, 4, 5, 6].map(word),
            stage: { [1: .learned, 2: .mastered, 3: .learning][$0] ?? .new },
            isReviewed: { $0 == 5 }
        )
        XCTAssertEqual(progress.known.map(\.id), [1, 2])
        XCTAssertEqual(progress.toLearn.map(\.id), [3, 5])
        XCTAssertEqual(progress.unsorted.map(\.id), [4, 6])
        XCTAssertEqual(progress.total, 6)
    }

    // Sorting is offered until nothing is undecided, then studying until nothing is left to learn.
    func testNextStepAdvances() {
        // The step for two words at the given stages.
        func step(_ stages: [Int64: MasteryStage]) -> NoteLearnStep {
            NoteLearnProgress(words: [1, 2].map(word), stage: { stages[$0] ?? .new }, isReviewed: { _ in false }).nextStep
        }
        XCTAssertEqual(step([1: .learning]), .sort)
        XCTAssertEqual(step([1: .learning, 2: .learned]), .study)
        XCTAssertEqual(step([1: .learned, 2: .mastered]), .done)
    }

    // A session takes the first words still to learn, so a learned one makes room for the next.
    func testStudyBatchIsTheFirstWordsStillToLearn() {
        let words = (1...12).map { word(Int64($0)) }
        // The batch when the given words are learned and the rest are not.
        func batch(learned: Set<Int64>) -> [Int64] {
            NoteLearnProgress(
                words: words, stage: { learned.contains($0) ? .learned : .learning }, isReviewed: { _ in false }
            ).studyBatch.map(\.id)
        }
        XCTAssertEqual(batch(learned: []), Array(1...10))
        XCTAssertEqual(batch(learned: [2, 5]), [1, 3, 4, 6, 7, 8, 9, 10, 11, 12])
    }
}
