import SwiftUI

// One assembled question: a prompt, the correct Japanese-script answer, and the direction it
// exercises — parallel to MultipleChoiceQuestion, but graded by typing instead of picking.
struct FillInBlankQuestion: Identifiable {
    let id: Int64
    let prompt: String
    let correct: String
    let direction: QuestionDirection
    // The accepted answers: every everyday spelling of the asked kind for a Japanese answer (分かる,
    // 解る); every gloss of the word's selected senses when the answer is English.
    let accepted: [String]
    // The word's own spellings, which a typed synonym is compared with: kanji where it has them, since
    // a kana spelling is shared by unrelated words.
    let wordForms: [String]
    // Whether the word has a kanji form, so answering can tell WordsStore which promotion bar
    // applies (see `QuestionDirection.applicable`).
    let hasKanjiForm: Bool
}

// Renders the fill-in-the-blank study mode: type the answer instead of picking it (Multiple
// Choice) or flipping a card (Flashcards) — a dedicated, always-typed production drill. Modeled on
// MultipleChoiceView's scope/note/JLPT pickers and session flow, but grades via AnswerScorer.
// Major sections: toolbar, question header, prompt + text field, review home form, summary.
struct FillInBlankView: View {
    let dictionaryStore: DictionaryStore?
    // When non-nil, opens directly into a scoped session over these words (from the Learn page).
    var presetWords: [SavedWord]? = nil
    // The question cap the Learn page's launch sheet's count field settled on; nil means "use the
    // saved default".
    var presetQuestionCount: Int? = nil

    @EnvironmentObject private var wordsStore: WordsStore
    @Environment(\.noteReadings) private var noteReadings
    @Environment(\.dismiss) private var dismiss

    @State private var questions: [FillInBlankQuestion] = []
    @State private var index: Int = 0
    @State private var typedAnswer: String = ""
    @State private var verdict: AnswerScorer.Verdict?
    // Set when the user gave up and revealed the answer rather than typing one. Graded the same as a
    // wrong answer (a revealed answer isn't recall), but labeled differently so the feedback doesn't
    // accuse them of getting something wrong that they never attempted.
    @State private var didReveal: Bool = false
    // Set when the typed answer was a synonym of the word asked for.
    @State private var wasSynonym: Bool = false
    @State private var sessionActive: Bool = false
    @State private var isResolving: Bool = false
    // Guards the preset auto-start so it fires exactly once.
    @State private var didAutoStartPreset: Bool = false
    // True for the lifetime of a sheet launched from the Learn page, where End closes the sheet rather than
    // returning to a home screen the user never came from.
    @State private var isPresetSession: Bool = false
    // The original preset words, kept so Restart can rebuild the same scoped set rather than
    // falling back to the home screen's own pickers.
    @State private var presetWordsSnapshot: [SavedWord] = []
    @FocusState private var isFocused: Bool

    @State private var sessionCorrect: Int = 0
    @State private var sessionWrong: Int = 0
    // The words this session was built from, and which of them were answered wrong: the end screen
    // offers those again.
    @State private var sessionWords: [SavedWord] = []
    @State private var missedIDs: Set<Int64> = []

    // Note / JLPT / scope / direction / count, persisted under this activity's own key prefix.
    @StateObject private var options = LearnActivityOptions(activity: .fillInBlank)
    private let activity = LearnActivity.fillInBlank
    // Skip words already at the Learned/Mastered stage. Shared with the other Learn modes via
    // LearnedSettings; toggled in Settings → Learning. See StudyWordPool.
    @AppStorage(LearnedSettings.excludeLearnedKey) private var excludeLearned = LearnedSettings.defaultExcludeLearned

    var body: some View {
        NavigationStack {
            Group {
                if wordsStore.words.isEmpty && isPresetSession == false {
                    emptySavedState
                } else if sessionActive == false {
                    reviewHome
                } else if isResolving {
                    resolvingState
                } else if index >= questions.count {
                    sessionCompleteState
                } else {
                    VStack(spacing: 16) {
                        sessionHeader
                        Spacer(minLength: 8)
                        questionCard
                        Spacer(minLength: 8)
                    }
                    .padding()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LearnHomeTitle(title: "Fill in the Blank", systemImage: "square.and.pencil")
                ToolbarItem(placement: .topBarLeading) {
                    if isPresetSession {
                        Button {
                            if sessionActive { endSession() }
                            dismiss()
                        } label: {
                            Label(sessionActive ? "End" : "Close", systemImage: sessionActive ? "xmark.circle" : "xmark")
                        }
                    } else if sessionActive {
                        Button { endSession() } label: {
                            Label("End", systemImage: "xmark.circle")
                        }
                    }
                }
            }
        }
        // Suppress the Learn tab page dots and swipe-between-modes while a quiz is in progress.
        .preference(key: CardsPageDotsHiddenPreferenceKey.self, value: sessionActive)
        .preference(key: CardsStudySessionActivePreferenceKey.self, value: sessionActive)
        .onAppear {
            if let presetWords, didAutoStartPreset == false {
                didAutoStartPreset = true
                isPresetSession = true
                presetWordsSnapshot = presetWords
                startSession(with: presetWords)
            }
        }
    }

    // Shows question position and running correct/wrong tallies.
    private var sessionHeader: some View {
        HStack {
            Text("\(min(index + 1, questions.count)) / \(questions.count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 12) {
                Label("\(sessionWrong)", systemImage: "xmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Label("\(sessionCorrect)", systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // The prompt headline plus the typed-answer field, or the verdict once checked.
    private var questionCard: some View {
        let question = questions[index]
        return VStack(spacing: 24) {
            Text(question.prompt)
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .topTrailing) {
                    // Escape hatch: Check is disabled on an empty field, so without this a blanked
                    // question the user can't answer would strand the whole session. Kept on the
                    // prompt line, away from Check.
                    if verdict == nil {
                        Button { reveal(question: question) } label: {
                            Image(systemName: "eye")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Show Answer")
                    }
                }

            if let verdict {
                feedback(for: verdict, correct: question.correct)
            } else {
                TextField("Type the answer", text: $typedAnswer)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFocused)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .submitLabel(.done)
                    .onSubmit { check(question: question) }
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                Button { check(question: question) } label: {
                    Label("Check", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { isFocused = true }
    }

    // Correct/incorrect result plus a Next/Finish button, replacing the text field once checked. A
    // revealed answer shows the answer neutrally rather than as an incorrect attempt, even though
    // it's scored the same.
    @ViewBuilder
    private func feedback(for verdict: AnswerScorer.Verdict, correct: String) -> some View {
        VStack(spacing: 12) {
            Label(
                didReveal ? correct : verdict.isCorrect ? "Correct" : wasSynonym ? "Same meaning — this card is \(correct)" : "Incorrect — \(correct)",
                systemImage: didReveal ? "eye" : (verdict.isCorrect || wasSynonym ? "checkmark.circle.fill" : "xmark.circle.fill")
            )
            .foregroundStyle(didReveal ? Color.secondary : (verdict.isCorrect || wasSynonym ? .green : .red))
            .font(.headline)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)

            Button { advance() } label: {
                Label(index + 1 >= questions.count ? "Finish" : "Next", systemImage: "arrow.right.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // Grades the typed answer against the current question and records it against WordsStore.
    private func check(question: FillInBlankQuestion) {
        guard typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else { return }
        let result = AnswerScorer.grade(input: typedAnswer, anyOf: question.accepted)
        verdict = result
        isFocused = false
        if result.isCorrect {
            record(question, isCorrect: true)
        } else if isSynonym(typedAnswer, for: question) {
            // Right meaning, different word: counted for the session, but not as recall of this word,
            // so its review history is left alone.
            wasSynonym = true
            sessionCorrect += 1
        } else {
            record(question, isCorrect: false)
        }
    }

    // Whether a Japanese answer that missed is a synonym of the word asked for.
    private func isSynonym(_ answer: String, for question: FillInBlankQuestion) -> Bool {
        guard ScriptClassifier.containsJapanese(question.correct), let dictionaryStore else { return false }
        return logged({ try dictionaryStore.isWordNetSynonym(answer, of: question.wordForms) }) ?? false
    }

    // Gives up on the current question: shows the answer and scores it as wrong, so a word the user
    // couldn't produce still comes back around in review rather than being silently passed over.
    private func reveal(question: FillInBlankQuestion) {
        didReveal = true
        verdict = AnswerScorer.grade(input: "", anyOf: question.accepted)
        isFocused = false
        record(question, isCorrect: false)
    }

    // Clears the answer field and verdict, and advances to the next question (or the summary).
    private func advance() {
        typedAnswer = ""
        verdict = nil
        didReveal = false
        wasSynonym = false
        index += 1
        isFocused = true
    }

    // Shown while the dictionary lookups that build the question pool are in flight.
    private var resolvingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Preparing questions…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Shown when the user has no saved words yet.
    private var emptySavedState: some View {
        ContentUnavailableView(
            "No saved words",
            systemImage: "book",
            description: Text("Save words from the Read tab to start quizzing.")
        )
    }

    // Shown after the last question is answered.
    private var sessionCompleteState: some View {
        let missed = sessionWords.filter { missedIDs.contains($0.canonicalEntryID) }
        return QuizCompleteView(
            correct: sessionCorrect,
            wrong: sessionWrong,
            missed: missed,
            isPreset: isPresetSession,
            onPracticeMissed: { startSession(with: missed) },
            onRestart: {
                if isPresetSession { startSession(with: presetWordsSnapshot) } else { startSessionFromHome() }
            },
            onDone: {
                if isPresetSession { dismiss() } else { endSession() }
            }
        )
    }

    // The shared start screen — identical for every activity.
    private var reviewHome: some View {
        LearnActivityHome(
            activity: activity,
            options: options,
            dictionaryStore: dictionaryStore,
            pool: pool(),
            onStart: { startSessionFromHome() }
        )
    }

    // Words passing every filter and askable in at least one selected direction, plus the count
    // the learned exclusion held back.
    private func pool() -> StudyWordSelection {
        LearnWordPool.eligible(
            in: wordsStore.words, options: options, excludeLearned: excludeLearned,
            wordsStore: wordsStore, dictionaryStore: dictionaryStore
        )
    }

    // Resolves the question pool asynchronously, then activates the session.
    private func startSessionFromHome() {
        startSession(with: pool().words)
    }

    // Builds and activates a session over an explicit word set — shared by the home picker and by
    // the Learn page's scoped launch.
    private func startSession(with words: [SavedWord]) {
        sessionWords = words
        missedIDs = []
        sessionActive = true
        isResolving = true
        sessionCorrect = 0
        sessionWrong = 0
        index = 0
        typedAnswer = ""
        verdict = nil
        didReveal = false
        questions = []
        let selection = options.directions
        // A preset session's length is the launch's own; it isn't written over the count the user set
        // on this activity's start screen.
        let limit = isPresetSession ? (presetQuestionCount ?? options.count) : options.count
        Task {
            let items = await LearnWordPool.resolveItems(for: words, dictionaryStore: dictionaryStore, noteReadings: noteReadings)
            let built = buildQuestions(from: items, selection: selection)
            // A positive limit caps the quiz; 0 (or blank field) means quiz everything.
            questions = limit > 0 ? Array(built.prefix(limit)) : built
            isResolving = false
        }
    }

    // Builds one question per item, in whichever of the ticked directions that word is eligible
    // for. Items where the prompt and answer would read identically (no distinct dictionary form to
    // ask about) are skipped, mirroring MultipleChoiceView's equivalent guard. The list is shuffled.
    private func buildQuestions(from items: [StudyItem], selection: DirectionSelection) -> [FillInBlankQuestion] {
        var result: [FillInBlankQuestion] = []
        for item in items {
            guard let direction = selection.resolved(
                seed: item.id,
                hasKanjiForm: item.hasKanjiForm,
                directionStats: wordsStore.stats[item.id]?.directionStats ?? [:]
            ) else { continue }
            let fields = direction.fields
            let prompt = item.value(for: fields.prompt)
            let correct = item.value(for: fields.answer)
            guard prompt != correct, correct.isEmpty == false else { continue }
            result.append(FillInBlankQuestion(
                id: item.id,
                prompt: prompt,
                correct: correct,
                direction: direction,
                // An English answer passes on any of the word's glosses; a Japanese answer on any
                // of the word's everyday spellings of the asked kind.
                accepted: item.acceptedAnswers(for: fields.answer),
                wordForms: item.acceptedAnswers(for: item.hasKanjiForm ? .kanji : .kana),
                hasKanjiForm: item.hasKanjiForm
            ))
        }
        result.shuffle()
        return result
    }

    // Records one answer. A preset session can hold words the user hasn't saved; one is saved as its
    // first answer comes in, since an unsaved word has nowhere to keep it.
    private func record(_ question: FillInBlankQuestion, isCorrect: Bool) {
        if isPresetSession, let card = sessionWords.first(where: { $0.canonicalEntryID == question.id }) {
            wordsStore.saveForReview(card)
        }
        if isCorrect {
            sessionCorrect += 1
            wordsStore.recordCorrect(for: question.id, direction: question.direction, hasKanjiForm: question.hasKanjiForm)
        } else {
            sessionWrong += 1
            missedIDs.insert(question.id)
            wordsStore.recordAgain(for: question.id, direction: question.direction, hasKanjiForm: question.hasKanjiForm)
        }
    }

    // Clears all session state, returning to the home screen.
    private func endSession() {
        sessionActive = false
        isResolving = false
        questions = []
        index = 0
        typedAnswer = ""
        verdict = nil
        didReveal = false
        wasSynonym = false
        sessionCorrect = 0
        sessionWrong = 0
    }
}
