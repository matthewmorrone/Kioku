import Foundation

// Pure data for the Song Quiz: the page that plays a song and stops before chosen lines to ask about
// them. Grouped here because none of these types carries logic of its own.

// A general question about the song (mood, story, what a line means), written by the breakdown
// model once per song and cached in SongQuizQuestionStore. `afterLine` is the last breakdown line
// the listener must have heard to answer it, so the quiz never asks before the song has said it.
nonisolated struct SongQuizSongQuestion: Codable, Equatable, Sendable {
    let question: String
    let choices: [String]
    let answerIndex: Int
    let afterLine: Int
}

// The cached song questions for one note, tied to the lyrics they were written from.
nonisolated struct SongQuizCachedQuestions: Codable, Equatable, Sendable {
    let sourceTextHash: String
    let questions: [SongQuizSongQuestion]
}

// One question the quiz asks at a stop.
//   .fillChoice — the upcoming line with one word blanked; pick the word from four
//   .fillTyped  — the same, typed (romaji or kana is accepted, graded by AnswerScorer)
//   .meaning    — what a word in the upcoming line means; pick from four glosses
//   .lineMeaning — what the line just sung says; pick from four lines' gists
//   .song       — a general question about the song from the cached LLM set
enum SongQuizQuestion: Equatable {
    case fillChoice(blankedLine: String, answer: String, choices: [String])
    case fillTyped(blankedLine: String, answer: String, accepted: [String])
    case meaning(surface: String, line: String, answer: String, choices: [String])
    case lineMeaning(line: String, answer: String, choices: [String])
    case song(SongQuizSongQuestion)
}

// A point in the song where playback pauses and questions are asked. `startMs` is where it pauses and
// plays on from: the start of the line about to be sung, or the end of the line just sung when that
// line is what's asked about. nil means the stop comes after the song has finished.
struct SongQuizStop: Equatable {
    let lineIndex: Int?
    let startMs: Int?
    let questions: [SongQuizQuestion]
}

// One answered question, for the results screen.
struct SongQuizAnswerRecord: Equatable {
    let question: SongQuizQuestion
    let given: String
    let isCorrect: Bool
}

// Where the session is.
enum SongQuizPhase: Equatable {
    case preparing
    case playing
    case asking
    case answered(isCorrect: Bool)
    case finished
    case failed(String)
}
