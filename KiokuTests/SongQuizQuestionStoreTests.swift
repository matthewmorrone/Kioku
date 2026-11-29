import XCTest
@testable import Kioku

// Pins SongQuizQuestionStore's per-song cache, SongQuizQuestionService's reply parsing and
// SongQuizBuilder's stop placement, against an isolated UserDefaults suite.
@MainActor
final class SongQuizQuestionStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    // Gives each test its own empty defaults suite.
    override func setUp() {
        super.setUp()
        suiteName = "kioku-song-quiz-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    // Removes the suite so no state leaks between runs.
    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private let sample = SongQuizSongQuestion(
        question: "How does the singer feel?", choices: ["sad", "happy", "angry", "bored"], answerIndex: 0, afterLine: 2
    )

    // Stored questions survive into a fresh store over the same defaults.
    func testQuestionsPersist() {
        let noteID = UUID()
        SongQuizQuestionStore(defaults: defaults).setQuestions([sample], forNoteID: noteID, sourceTextHash: "h1")
        XCTAssertEqual(SongQuizQuestionStore(defaults: defaults).questions(forNoteID: noteID, sourceTextHash: "h1"), [sample])
    }

    // Edited lyrics (a different hash) read as no questions, so the next run asks again.
    func testChangedLyricsMiss() {
        let store = SongQuizQuestionStore(defaults: defaults)
        let noteID = UUID()
        store.setQuestions([sample], forNoteID: noteID, sourceTextHash: "h1")
        XCTAssertNil(store.questions(forNoteID: noteID, sourceTextHash: "h2"))
    }

    // An empty set is not stored, so a failed request is retried.
    func testEmptySetIsNotStored() {
        let store = SongQuizQuestionStore(defaults: defaults)
        let noteID = UUID()
        store.setQuestions([], forNoteID: noteID, sourceTextHash: "h1")
        XCTAssertNil(store.questions(forNoteID: noteID, sourceTextHash: "h1"))
    }

    // Clearing drops only that song's questions.
    func testClearRemovesOneSong() {
        let store = SongQuizQuestionStore(defaults: defaults)
        let kept = UUID(), cleared = UUID()
        store.setQuestions([sample], forNoteID: kept, sourceTextHash: "h")
        store.setQuestions([sample], forNoteID: cleared, sourceTextHash: "h")
        store.clearQuestions(forNoteID: cleared)
        XCTAssertNil(store.questions(forNoteID: cleared, sourceTextHash: "h"))
        XCTAssertEqual(store.questions(forNoteID: kept, sourceTextHash: "h"), [sample])
    }

    // A question marked wrong leaves the cache; the song keeps the rest and isn't asked again.
    func testRemovedQuestionStaysGone() {
        let store = SongQuizQuestionStore(defaults: defaults)
        let noteID = UUID()
        let other = SongQuizSongQuestion(question: "Where are they?", choices: ["sea", "city", "forest", "moon"], answerIndex: 0, afterLine: 1)
        store.setQuestions([sample, other], forNoteID: noteID, sourceTextHash: "h")
        store.removeQuestion(sample, forNoteID: noteID)
        XCTAssertEqual(store.questions(forNoteID: noteID, sourceTextHash: "h"), [other])
        store.removeQuestion(other, forNoteID: noteID)
        XCTAssertEqual(store.questions(forNoteID: noteID, sourceTextHash: "h"), [])
    }

    // The JSON array is read out of surrounding prose; malformed questions are dropped.
    func testParseKeepsWellFormedQuestions() {
        let reply = """
        Here you go:
        [{"question": "Q1", "choices": ["a","b","c","d"], "answerIndex": 1, "afterLine": 3},
         {"question": "Q2", "choices": ["a","b"], "answerIndex": 0, "afterLine": 1},
         {"question": "Q3", "choices": ["a","b","c","d"], "answerIndex": 7, "afterLine": 1}]
        """
        let parsed = SongQuizQuestionService.parse(reply, lineCount: 10)
        XCTAssertEqual(parsed.map(\.question), ["Q1"])
    }

    // A song question waits for the first timed line after the one it needs heard, and one that
    // needs the whole song is asked after it ends.
    func testSongQuestionsWaitForTheirLine() {
        let lines = (1...4).map { SongLine(index: $0, original: "行\($0)", romaji: nil, words: [], gist: nil, grammarNote: nil, reference: nil) }
        let ranges: [Int: (startMs: Int, endMs: Int)] = [1: (0, 1000), 2: (1000, 2000), 3: (2000, 3000), 4: (3000, 4000)]
        let early = SongQuizSongQuestion(question: "early", choices: ["a", "b", "c", "d"], answerIndex: 0, afterLine: 2)
        let late = SongQuizSongQuestion(question: "late", choices: ["a", "b", "c", "d"], answerIndex: 0, afterLine: 4)
        var generator = SystemRandomNumberGenerator()
        let stops = SongQuizBuilder.stops(lines: lines, ranges: ranges, songQuestions: [early, late], using: &generator)
        XCTAssertEqual(stops.first?.lineIndex, 3)
        XCTAssertEqual(stops.first?.questions, [.song(early)])
        XCTAssertNil(stops.last?.startMs)
        XCTAssertEqual(stops.last?.questions, [.song(late)])
    }

    // A typed word accepts its surface and its sung reading in kana.
    func testTypedAnswersIncludeSungReading() {
        let word = SongWord(surface: "愛", sungRomaji: "ai", definition: "love")
        XCTAssertEqual(SongQuizBuilder.acceptedAnswers(for: word), ["愛", "あい"])
    }
}
