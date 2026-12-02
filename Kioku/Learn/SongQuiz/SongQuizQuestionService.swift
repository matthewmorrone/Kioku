import Foundation

// Writes the Song Quiz's general questions about a song (mood, story, what the singer means) with
// the breakdown's model, from the numbered lyrics and each line's breakdown gist. Answers are cached
// per song in SongQuizQuestionStore. Every failure returns an empty set: the quiz still runs on its
// word questions, which need no model.
enum SongQuizQuestionService {
    static let questionCount = 6

    // The cached questions for `note`, or a fresh set from the model (stored for next time).
    @MainActor
    static func questions(
        for note: Note,
        breakdown: SongBreakdown,
        store: SongQuizQuestionStore = .shared
    ) async -> [SongQuizSongQuestion] {
        let hash = SongBreakdownService.sha256(note.content)
        if let cached = store.questions(forNoteID: note.id, sourceTextHash: hash) { return cached }
        guard LLMSettings.isEnabled(), let reply = await askModel(prompt: prompt(lines: breakdown.lines)) else {
            return []
        }
        guard Task.isCancelled == false else { return [] }
        let parsed = parse(reply, lineCount: breakdown.lines.count)
        if parsed.isEmpty { AppLog.error(.ai, "song quiz questions: reply had no usable questions") }
        store.setQuestions(parsed, forNoteID: note.id, sourceTextHash: hash)
        return parsed
    }

    // The request: numbered lines with their gists and word glosses, and a strict JSON reply shape.
    // The rules keep the questions to what the lyrics state outright: left to interpret, the model
    // invented who a song addresses (a name in the lyrics taken for the beloved).
    static func prompt(lines: [SongLine]) -> String {
        let numbered = lines.map { line -> String in
            var text = "\(line.index). \(line.original)"
            if let gist = line.gist { text += "\n   Gist: \(gist)" }
            let glosses = line.words
                .map { "\($0.surface) = \(SongDefinitionCleaner.clean($0.definition))" }
                .filter { $0.hasSuffix("= ") == false }
            if glosses.isEmpty == false { text += "\n   Words: \(glosses.joined(separator: "; "))" }
            return text
        }.joined(separator: "\n")
        return """
        Here are the lyrics of a Japanese song, one numbered line each, with an English gist and \
        word glosses:
        \(numbered)

        Write up to \(questionCount) multiple-choice questions in English that check whether a \
        listener understood what the lyrics say. Rules:
        - Ask only about what a line states outright: an action, an image, a feeling the line \
        names, a place, a time. The right answer must be a plain restatement of one line.
        - Never ask who the speaker is, who is being addressed, or what the song is "really" \
        about, unless a line says it in so many words. A name or word in the lyrics is not the \
        person being addressed unless a line says so.
        - Read the word glosses before using any word: do not guess what a name or loanword refers to.
        - The three wrong choices must be clearly contradicted by the lyrics or absent from them.
        - If a question could be argued either way, leave it out. Fewer questions are better \
        than a doubtful one.
        - "afterLine" is the number of the line the right answer comes from.
        Reply with only a JSON array, like:
        [{"question": "...", "choices": ["...", "...", "...", "..."], "answerIndex": 0, "afterLine": 4}]
        """
    }

    // Reads the JSON array out of the reply, dropping malformed questions.
    static func parse(_ reply: String, lineCount: Int) -> [SongQuizSongQuestion] {
        guard let start = reply.firstIndex(of: "["), let end = reply.lastIndex(of: "]"), start < end else {
            return []
        }
        let data = Data(reply[start...end].utf8)
        let decoded: [SongQuizSongQuestion]
        do {
            decoded = try JSONDecoder().decode([SongQuizSongQuestion].self, from: data)
        } catch {
            AppLog.error(.ai, "song quiz questions: reply did not decode — \(error.localizedDescription)")
            return []
        }
        return decoded.compactMap { question in
            guard question.choices.count == 4,
                  question.choices.indices.contains(question.answerIndex),
                  question.question.isEmpty == false else { return nil }
            return SongQuizSongQuestion(
                question: question.question,
                choices: question.choices,
                answerIndex: question.answerIndex,
                afterLine: min(max(question.afterLine, 0), lineCount)
            )
        }
    }

    // Sends the prompt to the breakdown's remote provider. nil when none is configured or the
    // request fails (logged).
    private static func askModel(prompt: String) async -> String? {
        let provider = LLMSettings.breakdownProvider()
        guard let apiKey = LLMSettings.apiKey(for: provider), apiKey.isEmpty == false else { return nil }
        let session = LLMStreamingClient.makeLongTimeoutSession()
        do {
            switch provider {
            case .openAI:
                return try await LLMStreamingClient.streamOpenAI(
                    apiKey: apiKey,
                    model: LLMSettings.openAIModel(),
                    messages: [["role": "user", "content": prompt]],
                    maxTokens: 2000,
                    urlSession: session,
                    onDelta: { _ in }
                )
            case .claude:
                return try await LLMStreamingClient.streamClaude(
                    apiKey: apiKey,
                    model: LLMSettings.claudeModel(),
                    system: [["type": "text", "text": "You write listening-comprehension quizzes about Japanese songs."]],
                    userContent: prompt,
                    maxTokens: 2000,
                    urlSession: session,
                    onDelta: { _ in }
                )
            case .none, .appleIntelligence, .appleIntelligenceCloud, .appleIntelligenceCloudPro:
                return nil
            }
        } catch is CancellationError {
            return nil
        } catch {
            AppLog.error(.ai, "song quiz questions request failed: \(error)")
            return nil
        }
    }
}
