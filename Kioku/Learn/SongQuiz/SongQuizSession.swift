import Combine
import Foundation

// Runs one Song Quiz: plays the song from the top, pauses at each stop, asks that stop's questions,
// then plays on from there, so the answer to a question about the coming line is heard sung. Owns
// its own AudioPlaybackController so the Read tab's player state is never touched.
@MainActor
final class SongQuizSession: ObservableObject {
    @Published private(set) var phase: SongQuizPhase = .preparing
    @Published private(set) var stops: [SongQuizStop] = []
    @Published private(set) var stopIndex = 0
    @Published private(set) var questionIndex = 0
    @Published private(set) var records: [SongQuizAnswerRecord] = []
    // Song questions the user marked wrong this run; they're dropped from the score.
    @Published private(set) var flaggedCount = 0

    let player = AudioPlaybackController()
    private(set) var lines: [SongLine] = []
    private(set) var ranges: [Int: (startMs: Int, endMs: Int)] = [:]
    // Where the segment being played ends, so a paused segment can resume to the same place.
    private var segmentEndMs = 0
    // The note being quizzed, so a flagged song question can be dropped from its cache.
    private var noteID: UUID?

    // The question on screen, nil while playing or once finished.
    var currentQuestion: SongQuizQuestion? {
        guard stops.indices.contains(stopIndex) else { return nil }
        let questions = stops[stopIndex].questions
        return questions.indices.contains(questionIndex) ? questions[questionIndex] : nil
    }

    // The answer given to the question on screen, once it has been answered.
    var lastRecord: SongQuizAnswerRecord? {
        if case .answered = phase { return records.last }
        return nil
    }

    // Total questions in this run, for the progress label.
    var questionCount: Int { stops.reduce(0) { $0 + $1.questions.count } }

    // The 1-based number of the question on screen, counting flagged ones as asked.
    var questionNumber: Int { records.count + flaggedCount + (lastRecord == nil ? 1 : 0) }

    // The breakdown a quiz of `note` asks from: nil when the note has no audio, or no breakdown of its
    // current lyrics, so it can't be quizzed.
    static func breakdown(for note: Note, in store: SongBreakdownStore) -> SongBreakdown? {
        guard note.audioAttachmentID != nil,
              let breakdown = store.breakdown(forNoteID: note.id),
              breakdown.lines.isEmpty == false,
              breakdown.sourceTextHash == SongBreakdownService.sha256(note.content) else { return nil }
        return breakdown
    }

    // Loads the audio and cues, fetches (or reuses) the song questions, builds the stops and
    // starts playing. Ends in `.failed` with a reason when the song can't be quizzed.
    // Also restarts a finished run ("Play Again"), with freshly chosen stops.
    func prepare(note: Note, breakdown: SongBreakdown) async {
        phase = .preparing
        stops = []
        stopIndex = 0
        questionIndex = 0
        records = []
        flaggedCount = 0
        noteID = note.id
        guard let attachmentID = note.audioAttachmentID,
              let audioURL = NotesAudioStore.shared.audioURL(for: attachmentID) else {
            phase = .failed("This song has no audio.")
            return
        }
        let cues = NotesAudioStore.shared.loadCues(for: attachmentID)
        lines = breakdown.lines
        ranges = SongLineCueMatcher.computeRanges(lines: lines, cues: cues)
        guard ranges.isEmpty == false else {
            phase = .failed("This song's lines aren't timed yet. Align the lyrics on the Read tab first.")
            return
        }
        let songQuestions = await SongQuizQuestionService.questions(for: note, breakdown: breakdown)
        // Left while the questions were being written: stop here instead of starting the song.
        guard Task.isCancelled == false else { return }
        var generator = SystemRandomNumberGenerator()
        stops = SongQuizBuilder.stops(lines: lines, ranges: ranges, songQuestions: songQuestions, using: &generator)
        guard stops.isEmpty == false else {
            phase = .failed("This song's breakdown has no words to ask about.")
            return
        }
        do {
            try player.load(audioURL: audioURL, cues: cues, title: note.resolvedTitle)
        } catch {
            AppLog.error(.audioPlayback, "song quiz: could not load audio — \(error.localizedDescription)")
            phase = .failed("The song's audio couldn't be opened.")
            return
        }
        player.onDidFinishRange = { [weak self] in self?.segmentFinished() }
        player.onDidFinishPlayingNaturally = { [weak self] in self?.segmentFinished() }
        playSegment(from: 0)
    }

    // Grades `given` against the question on screen and records it.
    func answer(_ given: String) {
        guard phase == .asking, let question = currentQuestion else { return }
        let isCorrect = Self.grade(given, for: question)
        records.append(SongQuizAnswerRecord(question: question, given: given, isCorrect: isCorrect))
        phase = .answered(isCorrect: isCorrect)
    }

    // Moves past an answered question: the stop's next question, or on with the song from where it
    // paused.
    func proceed() {
        guard case .answered = phase else { return }
        advance()
    }

    // Marks the song question on screen as wrong: it leaves the song's cache for good, any answer
    // to it leaves the score, and the quiz moves on as if it had been answered.
    func flagCurrentQuestion() {
        guard phase == .asking || isAnswered, case .song(let songQuestion)? = currentQuestion else { return }
        if let noteID { SongQuizQuestionStore.shared.removeQuestion(songQuestion, forNoteID: noteID) }
        if isAnswered { records.removeLast() }
        flaggedCount += 1
        advance()
    }

    // Whether the question on screen has been answered.
    private var isAnswered: Bool {
        if case .answered = phase { return true }
        return false
    }

    // Moves to the stop's next question, or on with the song from where it paused.
    private func advance() {
        let stop = stops[stopIndex]
        if questionIndex + 1 < stop.questions.count {
            questionIndex += 1
            phase = .asking
            return
        }
        stopIndex += 1
        questionIndex = 0
        guard let resumeMs = stop.startMs else {
            phase = .finished
            return
        }
        playSegment(from: resumeMs)
    }

    // Pauses or resumes the segment being played.
    func togglePause() {
        guard phase == .playing else { return }
        if player.isPlaying {
            player.pause()
        } else {
            player.playRange(startMs: player.currentTimeMs, endMs: segmentEndMs)
        }
    }

    // Stops and releases the audio when the quiz screen goes away.
    func end() {
        player.onDidFinishRange = nil
        player.onDidFinishPlayingNaturally = nil
        player.unload()
    }

    // The breakdown line being sung at the playhead, for the "now playing" text.
    func lineText(atMs ms: Int) -> String? {
        let index = ranges.first { ms >= $0.value.startMs && ms < $0.value.endMs }?.key
        return index.flatMap { index in lines.first { $0.index == index }?.original }
    }

    // Plays from `startMs` up to the next stop, or to the end of the song.
    private func playSegment(from startMs: Int) {
        let songEndMs = Int(player.duration * 1000)
        let nextStopMs = stops.indices.contains(stopIndex) ? stops[stopIndex].startMs : nil
        segmentEndMs = nextStopMs ?? songEndMs
        phase = .playing
        if segmentEndMs <= startMs {
            segmentFinished()
            return
        }
        player.playRange(startMs: startMs, endMs: segmentEndMs)
    }

    // A played segment reached its end: ask the next stop's questions, or finish.
    private func segmentFinished() {
        guard phase == .playing else { return }
        phase = stops.indices.contains(stopIndex) ? .asking : .finished
    }

    // Whether `given` answers `question`. Typed words go through AnswerScorer, which accepts kana,
    // romaji and either kana script; choices must match exactly.
    static func grade(_ given: String, for question: SongQuizQuestion) -> Bool {
        switch question {
        case .fillTyped(_, _, let accepted):
            return AnswerScorer.grade(input: given, anyOf: accepted).isCorrect
        default:
            return given == correctAnswer(for: question)
        }
    }

    // The right answer to `question`, as shown after answering.
    static func correctAnswer(for question: SongQuizQuestion) -> String {
        switch question {
        case .fillChoice(_, let answer, _), .fillTyped(_, let answer, _), .meaning(_, _, let answer, _),
             .lineMeaning(_, let answer, _):
            return answer
        case .song(let songQuestion):
            return songQuestion.choices[songQuestion.answerIndex]
        }
    }
}
