import SwiftUI

// Renders the multiple-choice study mode: home configuration, active quiz, and summary.
// Modeled on FlashcardsView (same scope/note pickers, same WordsStore grading) but objective:
// a tap is unambiguously right or wrong, so it grades automatically instead of self-assessment.
// Each word is one card of up to two questions (StudyCardPlan): its reading, then the far side.
// Major sections: toolbar, question header, prompt + option buttons, review home form, summary.
struct MultipleChoiceView: View {
    let dictionaryStore: DictionaryStore?
    let segmenter: (any TextSegmenting)?
    // Finds wrong answers close in meaning to the word asked; without it they come from the pools alone.
    var lexicon: Lexicon? = nil
    @Environment(\.sharedLexicon) private var sharedLexicon
    @Environment(\.noteReadings) private var noteReadings
    // When non-nil, opens directly into a scoped session over these words (from the Learn page).
    var presetWords: [SavedWord]? = nil
    // The question cap the Learn page's launch sheet's count field settled on; nil means "use the
    // default".
    var presetQuestionCount: Int? = nil
    // The words the next round would cover, for a session that is one round of many; asked at the end,
    // once this round's answers are in. Nil offers Restart instead.
    var nextWords: (@MainActor () -> [SavedWord])? = nil

    @EnvironmentObject private var wordsStore: WordsStore
    @EnvironmentObject private var notesStore: NotesStore
    @Environment(\.dismiss) private var dismiss

    @State private var questions: [MultipleChoiceQuestion] = []
    // Guards the preset auto-start so it fires exactly once.
    @State private var didAutoStartPreset: Bool = false
    // True for the lifetime of a sheet launched from the Learn page — see FlashcardsView's isPresetSession for
    // why "End"/"Choose Different Cards"/"Restart" all need to behave differently here than they do
    // for a normal, home-screen-launched session.
    @State private var isPresetSession: Bool = false
    // The original preset words, kept around so Restart can rebuild the same scoped set — unlike
    // `startSessionFromHome()`, which always pulls from the unfiltered note/scope/level pickers.
    @State private var presetWordsSnapshot: [SavedWord] = []
    @State private var index: Int = 0
    @State private var selected: String?
    // Set when the user gave up rather than picking. Scored wrong like any miss, but it highlights
    // the answer without blaming a choice the user never made.
    @State private var didReveal: Bool = false
    @State private var sessionActive: Bool = false
    @State private var isResolving: Bool = false

    @State private var sessionCorrect: Int = 0
    @State private var sessionWrong: Int = 0
    // The words this session was built from, and which of them were answered wrong: the end screen
    // offers those again.
    @State private var sessionWords: [SavedWord] = []
    @State private var missedIDs: Set<Int64> = []

    // Note / JLPT / scope / direction / count, persisted under this activity's own key prefix.
    @StateObject private var options = LearnActivityOptions(activity: .multipleChoice)
    private let activity = LearnActivity.multipleChoice
    // Skip words already at the Learned/Mastered stage. Shared with the other Learn modes via
    // LearnedSettings; toggled in Settings → Learning. See StudyWordPool.
    @AppStorage(LearnedSettings.excludeLearnedKey) private var excludeLearned = LearnedSettings.defaultExcludeLearned

    // The in-flight refinement pass, cancelled when the session ends so it can't outlive the quiz
    // it was improving.
    @State private var refinementTask: Task<Void, Never>?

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
            // Moves on by itself a few seconds after a question is answered (or revealed). Keyed on
            // the answered question's index so it restarts per question, and is cancelled by
            // SwiftUI the moment the user taps Next/Finish (index changes) or ends the session
            // (key goes back to -1), so a manual advance can never be doubled by the timer.
            .task(id: autoAdvanceKey) {
                guard autoAdvanceKey >= 0 else { return }
                let wasCorrect = selected == questions[index].correct && didReveal == false
                let delay = wasCorrect
                    ? (continuesCard ? Self.autoAdvanceStepDelay : Self.autoAdvanceCorrectDelay)
                    : Self.autoAdvanceMissDelay
                try? await Task.sleep(for: .seconds(delay))
                guard Task.isCancelled == false else { return }
                advance()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LearnHomeTitle(title: "Multiple Choice", systemImage: "checklist")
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

    // Shows which word the quiz is on and running correct/wrong tallies. Counts words, not questions:
    // a card's two questions are one word.
    private var sessionHeader: some View {
        HStack {
            Text("\(Set(questions.prefix(index + 1).map(\.entryID)).count) / \(Set(questions.map(\.entryID)).count)")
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

    // The prompt headline plus the stack of tappable answer options.
    private var questionCard: some View {
        let question = questions[index]
        return VStack(spacing: 24) {
            VStack(spacing: 8) {
                Text(question.prompt)
                    .font(.largeTitle.weight(.bold))
                    // Keeps a long prompt clear of the Show Answer eye.
                    .padding(.horizontal, 36)
                // The reading joins the prompt for a card's second question. Its line is there from the
                // first one, so the options below don't move.
                if question.shown != nil || continuesCard {
                    Text(question.shown ?? " ")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .topTrailing) {
                // Every other activity offers a way past a question you can't answer; without this the
                // only exit here is a deliberate wrong guess, which reads as a worse answer than
                // admitting you don't know. Kept on the prompt line, away from Next, so a second tap
                // can't skip the answer it just showed.
                if selected == nil {
                    Button { reveal(question: question) } label: {
                        Image(systemName: "eye")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Show Answer")
                }
            }

            VStack(spacing: 12) {
                ForEach(question.options, id: \.self) { option in
                    optionButton(option, correct: question.correct)
                }
            }

            nextControl
        }
    }

    // Gives up on the current question: highlights the correct option and scores it wrong, so the
    // word stays in rotation rather than being silently passed over.
    private func reveal(question: MultipleChoiceQuestion) {
        guard selected == nil else { return }
        didReveal = true
        selected = question.correct
        record(question, isCorrect: false)
    }

    // One answer option. Before answering it's a neutral filled capsule; after answering the
    // correct option turns green (✓) and a wrong pick turns red (✗), while the rest fade. Feedback
    // is painted with an explicit background/foreground (not `.tint`) so it survives the answered
    // state — a `.disabled` button greys out and would hide the colours. Re-taps are blocked via
    // `allowsHitTesting` instead, which has no dimming side effect.
    private func optionButton(_ option: String, correct: String) -> some View {
        Button { answer(option, correct: correct) } label: {
            HStack(spacing: 8) {
                Text(option)
                    .font(.title3.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let icon = optionIcon(option, correct: correct) {
                    Image(systemName: icon).font(.title3.weight(.semibold))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(optionBackground(option, correct: correct))
            .foregroundStyle(optionForeground(option, correct: correct))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .allowsHitTesting(selected == nil)
        .animation(.easeOut(duration: 0.15), value: selected)
    }

    // Background fill for one option given the current answered state.
    private func optionBackground(_ option: String, correct: String) -> Color {
        guard let selected else { return Color(.secondarySystemBackground) }
        if option == correct { return .green }
        if option == selected { return .red }
        return Color(.secondarySystemBackground).opacity(0.5)
    }

    // Label/icon colour for one option: white on the green/red result fills, primary otherwise.
    private func optionForeground(_ option: String, correct: String) -> Color {
        guard let selected else { return .primary }
        if option == correct || option == selected { return .white }
        return .secondary
    }

    // The trailing icon for one option after answering: ✓ on the correct answer, ✗ on a wrong pick.
    private func optionIcon(_ option: String, correct: String) -> String? {
        guard let selected else { return nil }
        if option == correct { return "checkmark.circle.fill" }
        if option == selected { return "xmark.circle.fill" }
        return nil
    }

    // "Next"/"Finish" directly below the options. Invisible until the question is answered, but its
    // space is always there, so nothing on screen shifts when it appears.
    private var nextControl: some View {
        Button { advance() } label: {
            Label(index + 1 >= questions.count ? "Finish" : "Next",
                  systemImage: "arrow.right.circle.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .opacity(selected == nil ? 0 : 1)
        .allowsHitTesting(selected != nil)
        .accessibilityHidden(selected == nil)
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
        let next = nextWords?()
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
            },
            nextCount: next?.count,
            onNext: { startSession(with: next ?? []) }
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
        selected = nil
        didReveal = false
        questions = []
        // A session over handed-in words covers whatever each still needs; only sessions started here
        // follow this activity's own direction picker.
        let selection = isPresetSession ? .all : options.directions
        // A preset session's length is the launch's own; it isn't written over the count the user set
        // on this activity's start screen.
        let limit = isPresetSession ? (presetQuestionCount ?? options.count) : options.count
        Task {
            async let itemsTask = LearnWordPool.resolveItems(
                for: words, dictionaryStore: dictionaryStore, noteReadings: noteReadings
            )
            async let dictionaryPoolTask = LearnWordPool.fetchDictionaryDistractorPool(dictionaryStore: dictionaryStore)
            let items = await itemsTask
            let dictionaryDistractorPool = await dictionaryPoolTask
            let cards = MultipleChoiceQuestionBuilder(
                lexicon: lexicon ?? sharedLexicon,
                directionStats: { wordsStore.stats[$0]?.directionStats ?? [:] }
            ).cards(from: items, selection: selection, dictionaryDistractorPool: dictionaryDistractorPool)
            // A positive limit caps the quiz's words; 0 (or blank field) means quiz everything.
            questions = Array((limit > 0 ? Array(cards.prefix(limit)) : cards).joined())
            // Question 1 is refined here, before the quiz is shown, rather than by the background
            // loop below (which never touches whichever question is currently on screen) — without
            // this the very first question of every quiz would always ship with the plain
            // heuristic distractors. Awaited under the same resolving spinner already covering the
            // dictionary lookup above, so the cost is one brief, expected wait rather than an
            // in-session rewrite.
            if AppleIntelligenceAvailability.isAvailable, #available(iOS 26.0, *),
               let refinement = await fetchRefinement(for: 0) {
                apply(refinement, to: 0)
            }
            isResolving = false
            startRefinement()
        }
    }

    // Asks the model to judge/upgrade one question's options; does not apply the result. Callers
    // each have their own rule for whether it's still safe to rewrite that question by the time the
    // model answers, so the apply step is theirs, not this one's.
    @available(iOS 26.0, *)
    private func fetchRefinement(for position: Int) async -> DistractorRefinement? {
        guard position < questions.count, let dictionaryStore else { return nil }
        let question = questions[position]
        guard question.candidatePool.count > question.distractors.count else { return nil }
        let request = DistractorRequest(
            prompt: question.prompt,
            correct: question.correct,
            acceptedAnswers: question.acceptedAnswers,
            candidates: question.candidatePool,
            answerField: question.answerField
        )
        return await AppleIntelligenceDistractorClient.refine(
            request: request,
            isRealWord: { word in
                ((try? dictionaryStore.lookup(surface: word, mode: .kanjiAndKana)) ?? []).isEmpty == false
            }
        )
    }

    // Walks the rest of the question list in the background, asking the on-device model to improve
    // each option set. Deliberately runs after the quiz has started rather than before: the model
    // takes roughly a second per question, and a learner shouldn't wait on the whole quiz to see
    // question one (which `startSession(with:)` above already refined on its own). Each question is
    // upgraded only while it's still ahead of the user — an option set is never rewritten under
    // someone who is looking at it.
    private func startRefinement() {
        refinementTask?.cancel()
        guard AppleIntelligenceAvailability.isAvailable else { return }
        refinementTask = Task { @MainActor in
            guard #available(iOS 26.0, *) else { return }
            for position in questions.indices {
                if Task.isCancelled { return }
                // The list can be replaced out from under this loop (End, or a Restart building a
                // new one), so its bounds are re-checked rather than trusted from `indices`.
                guard position < questions.count else { return }
                // Only questions the user hasn't reached. `index` moves while this runs, so the
                // check has to happen here rather than being decided up front.
                guard position > index else { continue }
                guard let refinement = await fetchRefinement(for: position) else { continue }
                // Re-checked after the await: the user may have answered their way past this
                // question while the model was thinking, and it must not be rewritten if so.
                guard Task.isCancelled == false, position > index, position < questions.count else { continue }
                apply(refinement, to: position)
            }
        }
    }

    // Rebuilds one question's options from a refinement. The model's picks lead, its vetted
    // inventions follow, and the heuristic's own distractors backfill whatever is still missing —
    // so a thin or unusable answer never costs the question its four options.
    private func apply(_ refinement: DistractorRefinement, to position: Int) {
        let question = questions[position]
        var wrong: [String] = []
        for candidate in refinement.chosen + refinement.invented + question.distractors {
            guard wrong.count < MultipleChoiceQuestionBuilder.optionCount - 1 else { break }
            guard candidate != question.correct, wrong.contains(candidate) == false else { continue }
            wrong.append(candidate)
        }
        guard wrong.isEmpty == false, Set(wrong) != Set(question.distractors) else { return }
        var options = wrong + [question.correct]
        options.shuffle()
        questions[position].options = options
    }

    // Records the answer against WordsStore (correct feeds SRS, wrong marks for relearn) and
    // freezes the option buttons so the feedback colours stay until the user taps Next.
    private func answer(_ option: String, correct: String) {
        guard selected == nil, didReveal == false else { return }
        selected = option
        record(questions[index], isCorrect: option == correct)
    }

    // Whether the question after this one belongs to the same card.
    private var continuesCard: Bool {
        questions.indices.contains(index + 1) && questions[index + 1].entryID == questions[index].entryID
    }

    // Seconds the feedback stays up before auto-advancing: briefest within a card, brief after a
    // correct answer, longer after a miss or "Show Answer" so the correct option can actually be read.
    private static let autoAdvanceStepDelay: Double = 0.5
    private static let autoAdvanceCorrectDelay: Double = 1
    private static let autoAdvanceMissDelay: Double = 2.5

    // The index of the question currently showing answer feedback, or -1 when none is. Drives the
    // auto-advance task's identity.
    private var autoAdvanceKey: Int {
        guard sessionActive, isResolving == false, selected != nil, index < questions.count else { return -1 }
        return index
    }

    // Advances to the next question, or falls through to the summary when the pool is exhausted.
    private func advance() {
        selected = nil
        didReveal = false
        index += 1
    }

    // Records one answer. A preset session can hold words the user hasn't saved; one is saved as its
    // first answer comes in, since an unsaved word has nowhere to keep it.
    private func record(_ question: MultipleChoiceQuestion, isCorrect: Bool) {
        if isPresetSession, let card = sessionWords.first(where: { $0.canonicalEntryID == question.entryID }) {
            wordsStore.saveForReview(card)
        }
        if isCorrect {
            sessionCorrect += 1
            wordsStore.recordCorrect(for: question.entryID, directions: question.credits, hasKanjiForm: question.hasKanjiForm)
        } else {
            sessionWrong += 1
            missedIDs.insert(question.entryID)
            wordsStore.recordAgain(for: question.entryID, directions: question.credits, hasKanjiForm: question.hasKanjiForm)
        }
    }

    // Clears all session state, returning to the home screen.
    private func endSession() {
        refinementTask?.cancel()
        refinementTask = nil
        sessionActive = false
        isResolving = false
        questions = []
        index = 0
        selected = nil
        didReveal = false
        sessionCorrect = 0
        sessionWrong = 0
    }
}
