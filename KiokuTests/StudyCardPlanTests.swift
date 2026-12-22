import XCTest
@testable import Kioku

// Pins which questions a word's next card asks, and what each one counts for.
@MainActor
final class StudyCardPlanTests: XCTestCase {
    // The next card for a word that has the given directions answered right already.
    private func steps(
        cleared: [QuestionDirection] = [], kanji: Bool = true, selection: DirectionSelection = .all, seed: Int64 = 2
    ) -> [StudyCardStep] {
        StudyCardPlan.steps(
            seed: seed, selection: selection, hasKanjiForm: kanji,
            directionStats: Dictionary(uniqueKeysWithValues: cleared.map { ($0.rawValue, DirectionStats(correct: 1)) }),
            learnedBar: LearnedSettings.defaultLearnedDirections
        )
    }

    // A new word gets the reading card, which covers all of recognition.
    func testReadingCard() {
        XCTAssertEqual(steps(), [
            StudyCardStep(prompt: .kanji, shown: nil, answer: .kana, credits: [.kanjiToKana]),
            StudyCardStep(prompt: .kanji, shown: .kana, answer: .meaning, credits: [.kanjiToMeaning, .kanaToMeaning]),
        ])
    }

    // With recognition cleared, the recall card covers all of production.
    func testRecallCard() {
        XCTAssertEqual(steps(cleared: QuestionDirection.tier1), [
            StudyCardStep(prompt: .meaning, shown: nil, answer: .kana, credits: [.meaningToKana]),
            StudyCardStep(prompt: .meaning, shown: .kana, answer: .kanji, credits: [.meaningToKanji, .kanaToKanji]),
        ])
    }

    // Only the missed half comes back.
    func testOnlyTheMissedHalfComesBack() {
        XCTAssertEqual(steps(cleared: [.kanjiToMeaning, .kanaToMeaning]), [
            StudyCardStep(prompt: .kanji, shown: nil, answer: .kana, credits: [.kanjiToKana]),
        ])
        XCTAssertEqual(steps(cleared: [.kanjiToKana]), [
            StudyCardStep(prompt: .kanji, shown: .kana, answer: .meaning, credits: [.kanjiToMeaning, .kanaToMeaning]),
        ])
    }

    // A single kind left over from another activity is asked as it is.
    func testASingleKindIsAskedPlainly() {
        XCTAssertEqual(steps(cleared: [.kanjiToKana, .kanjiToMeaning]), [
            StudyCardStep(prompt: .kana, shown: nil, answer: .meaning, credits: [.kanaToMeaning]),
        ])
        XCTAssertEqual(steps(selection: DirectionSelection(directions: [.kanjiToMeaning])), [
            StudyCardStep(prompt: .kanji, shown: nil, answer: .meaning, credits: [.kanjiToMeaning]),
        ])
    }

    // A kana-only word has one question on each card.
    func testKanaOnlyWord() {
        XCTAssertEqual(steps(kanji: false), [
            StudyCardStep(prompt: .kana, shown: nil, answer: .meaning, credits: [.kanaToMeaning]),
        ])
        XCTAssertEqual(steps(cleared: [.kanaToMeaning], kanji: false), [
            StudyCardStep(prompt: .meaning, shown: nil, answer: .kana, credits: [.meaningToKana]),
        ])
    }

    // A word with everything cleared still gets a whole card, one or the other.
    func testReviewingAMasteredWord() {
        XCTAssertEqual(steps(cleared: QuestionDirection.allCases, seed: 2).map(\.prompt), [.kanji, .kanji])
        XCTAssertEqual(steps(cleared: QuestionDirection.allCases, seed: 3).map(\.prompt), [.meaning, .meaning])
    }

    // Nothing the session allows can be asked of this word.
    func testNothingAskable() {
        XCTAssertEqual(steps(kanji: false, selection: DirectionSelection(directions: [.kanjiToKana])), [])
    }
}
