import SwiftUI

// One assembled question: a prompt, the shuffled options (including the correct one), and which
// option is correct. Options are plain strings so comparison and feedback colouring are trivial.
struct MultipleChoiceQuestion: Identifiable {
    let id: Int64
    let prompt: String
    let options: [String]
    let correct: String
    // Which of the 6 directions this question exercises, so answering it feeds that direction's
    // own evidence in WordsStore (see QuestionDirection).
    let direction: QuestionDirection
    // Carried from the source item so answering can tell WordsStore which promotion bar applies.
    let hasKanjiForm: Bool
    // Which side of the word the options are written on, and every answer that would have been
    // accepted — both needed by the on-device refinement pass, which has to know what kind of
    // option it's writing and must never offer a second correct one.
    let answerField: StudyField
    let acceptedAnswers: [String]
    // The wider set of pool options this question's distractors were drawn from, kept so the
    // model can re-pick from the same shortlist rather than being handed only the heuristic's
    // three. Capped: the on-device context window is small and a long list degrades its answer.
    let candidatePool: [String]

    // The wrong answers currently on offer — what a refinement pass replaces, and what it falls
    // back to when the model returns too few usable options.
    var distractors: [String] { options.filter { $0 != correct } }
}

// Renders the multiple-choice study mode: home configuration, active quiz, and summary.
// Modeled on FlashcardsView (same scope/note pickers, same WordsStore grading) but objective:
// a tap is unambiguously right or wrong, so it grades automatically instead of self-assessment.
// Major sections: toolbar, question header, prompt + option buttons, review home form, summary.
struct MultipleChoiceView: View {
    let dictionaryStore: DictionaryStore?
    let segmenter: (any TextSegmenting)?
    // Finds wrong answers close in meaning to the word asked; without it they come from the pools alone.
    var lexicon: Lexicon? = nil
    @Environment(\.sharedLexicon) private var sharedLexicon
    // When non-nil, opens directly into a scoped session over these words (Coverage drill-down).
    var presetWords: [SavedWord]? = nil
    // The question cap the Coverage launch sheet's count field settled on; nil means "use the
    // default".
    var presetQuestionCount: Int? = nil

    @EnvironmentObject private var wordsStore: WordsStore
    @EnvironmentObject private var notesStore: NotesStore
    @Environment(\.dismiss) private var dismiss

    @State private var questions: [MultipleChoiceQuestion] = []
    // Guards the preset auto-start so it fires exactly once.
    @State private var didAutoStartPreset: Bool = false
    // True for the lifetime of a Coverage-launched sheet — see FlashcardsView's isPresetSession for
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

    // Note / JLPT / scope / direction / count, persisted under this activity's own key prefix.
    @StateObject private var options = LearnActivityOptions(activity: .multipleChoice)
    private let activity = LearnActivity.multipleChoice
    // Skip words already at the Learned/Mastered stage. Shared with the other Learn modes via
    // LearnedSettings; toggled in Settings → Learning. See StudyWordPool.
    @AppStorage(LearnedSettings.excludeLearnedKey) private var excludeLearned = LearnedSettings.defaultExcludeLearned

    // Number of answer choices presented per question (correct + up to three distractors).
    private let optionCount = 4
    // How many pool candidates the on-device refinement pass is shown per question. Enough to give
    // it a real choice, short enough that the small context window doesn't blunt its judgement.
    private static let refinementCandidateCount = 10

    // The in-flight refinement pass, cancelled when the session ends so it can't outlive the quiz
    // it was improving.
    @State private var refinementTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if wordsStore.words.isEmpty {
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
                let delay = wasCorrect ? Self.autoAdvanceCorrectDelay : Self.autoAdvanceMissDelay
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
                if let presetQuestionCount { options.count = presetQuestionCount }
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

    // The prompt headline plus the stack of tappable answer options.
    private var questionCard: some View {
        let question = questions[index]
        return VStack(spacing: 24) {
            Text(question.prompt)
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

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
        sessionWrong += 1
        wordsStore.recordAgain(
            for: question.id, direction: question.direction, hasKanjiForm: question.hasKanjiForm
        )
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

    // The one action button directly below the options: "Show Answer" before answering,
    // "Next"/"Finish" after — the same slot in both states (not two separately-positioned views)
    // so nothing on screen shifts the moment the question is answered.
    @ViewBuilder
    private var nextControl: some View {
        if selected != nil {
            Button { advance() } label: {
                Label(index + 1 >= questions.count ? "Finish" : "Next",
                      systemImage: "arrow.right.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        } else {
            // Every other activity offers a way past a question you can't answer; without this the
            // only exit here is a deliberate wrong guess, which reads as a worse answer than
            // admitting you don't know.
            Button { reveal(question: questions[index]) } label: {
                Label("Show Answer", systemImage: "eye")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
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
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle)
            Text("Quiz complete").font(.headline)

            let total = sessionCorrect + sessionWrong
            HStack(spacing: 16) {
                Label("\(sessionCorrect) correct", systemImage: "checkmark.circle.fill")
                Label("\(sessionWrong) wrong", systemImage: "xmark.circle")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if total > 0 {
                Text("This quiz: \(Int((Double(sessionCorrect) / Double(total) * 100).rounded()))%")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Button {
                if isPresetSession {
                    startSession(with: presetWordsSnapshot)
                } else {
                    startSessionFromHome()
                }
            } label: {
                Label("Restart", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)

            Button {
                if isPresetSession {
                    dismiss()
                } else {
                    endSession()
                }
            } label: {
                Label(
                    isPresetSession ? "Done" : "Choose Different Cards",
                    systemImage: isPresetSession ? "checkmark.circle" : "slider.horizontal.3"
                )
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    // the Coverage screen's scoped launch.
    private func startSession(with words: [SavedWord]) {
        sessionActive = true
        isResolving = true
        sessionCorrect = 0
        sessionWrong = 0
        index = 0
        selected = nil
        didReveal = false
        questions = []
        let selection = options.directions
        let limit = options.count
        Task {
            async let itemsTask = LearnWordPool.resolveItems(for: words, dictionaryStore: dictionaryStore)
            async let dictionaryPoolTask = LearnWordPool.fetchDictionaryDistractorPool(dictionaryStore: dictionaryStore)
            let items = await itemsTask
            let dictionaryDistractorPool = await dictionaryPoolTask
            let built = buildQuestions(from: items, selection: selection, dictionaryDistractorPool: dictionaryDistractorPool)
            // A positive limit caps the quiz; 0 (or blank field) means quiz everything.
            questions = limit > 0 ? Array(built.prefix(limit)) : built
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
            guard wrong.count < optionCount - 1 else { break }
            guard candidate != question.correct, wrong.contains(candidate) == false else { continue }
            wrong.append(candidate)
        }
        guard wrong.isEmpty == false, Set(wrong) != Set(question.distractors) else { return }
        var options = wrong + [question.correct]
        options.shuffle()
        questions[position] = MultipleChoiceQuestion(
            id: question.id,
            prompt: question.prompt,
            options: options,
            correct: question.correct,
            direction: question.direction,
            hasKanjiForm: question.hasKanjiForm,
            answerField: question.answerField,
            acceptedAnswers: question.acceptedAnswers,
            candidatePool: question.candidatePool
        )
    }

    // Records the answer against WordsStore (correct feeds SRS, wrong marks for relearn) and
    // freezes the option buttons so the feedback colours stay until the user taps Next.
    private func answer(_ option: String, correct: String) {
        guard selected == nil, didReveal == false else { return }
        selected = option
        let id = questions[index].id
        let direction = questions[index].direction
        let hasKanjiForm = questions[index].hasKanjiForm
        if option == correct {
            sessionCorrect += 1
            wordsStore.recordCorrect(for: id, direction: direction, hasKanjiForm: hasKanjiForm)
        } else {
            sessionWrong += 1
            wordsStore.recordAgain(for: id, direction: direction, hasKanjiForm: hasKanjiForm)
        }
    }

    // Seconds the feedback stays up before auto-advancing: brief after a correct answer, longer
    // after a miss or "Show Answer" so the correct option can actually be read.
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

    // This word's near misses (Lexicon.nearMissEntries) written in the field the question answers in.
    private func nearMissCandidates(for item: StudyItem, field: StudyField) -> [DistractorCandidate] {
        let forms = [item.kanji, item.surface, item.kana].compactMap { $0 }
        let entries = (lexicon ?? sharedLexicon)?.nearMissEntries(forms: forms, ownEntryID: item.id, count: 6) ?? []
        return entries.compactMap { entry in
            let text: String? = switch field {
            case .kanji: entry.firstEverydayKanji?.text
            case .kana: entry.kanaForms.first?.text
            case .meaning: entry.senses.first?.glosses.first
            }
            let tags = entry.senses.compactMap(\.pos).flatMap { $0.components(separatedBy: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            return text.map { DistractorCandidate(text: $0, wordClass: WordClass.from(posTags: tags)) }
        }
    }

    // Builds one question per item, drawing up to three distinct distractors from the other
    // items' answer-side strings plus the dictionary-wide supplement. Items the selection can't
    // ask at all, whose prompt and answer would read identically, or whose answer side has no
    // distinct distractors are dropped. The final question list is shuffled.
    private func buildQuestions(
        from items: [StudyItem],
        selection: DirectionSelection,
        dictionaryDistractorPool: [StudyField: [DistractorCandidate]]
    ) -> [MultipleChoiceQuestion] {
        // Per-field answer pools so distractor selection stays O(1) per question. Each candidate
        // carries its owner's word class, which is what lets the selector keep an option set from
        // being three nouns and the verb that must therefore be the answer. The learner's own
        // saved words lead; the dictionary-wide pool only fills in behind them (and never
        // reintroduces a spelling already offered by a saved word).
        let fieldPools: [StudyField: [DistractorCandidate]] = [
            .kanji: merged(candidates(from: items, field: .kanji), dictionaryDistractorPool[.kanji] ?? []),
            .kana: merged(candidates(from: items, field: .kana), dictionaryDistractorPool[.kana] ?? []),
            .meaning: merged(candidates(from: items, field: .meaning), dictionaryDistractorPool[.meaning] ?? []),
        ]

        var result: [MultipleChoiceQuestion] = []
        for item in items {
            // One direction per word, picked from the ticked set it's eligible for and stable per
            // entry id so the question doesn't reshape between re-renders.
            guard let direction = selection.resolved(
                seed: item.id,
                hasKanjiForm: item.hasKanjiForm,
                directionStats: wordsStore.stats[item.id]?.directionStats ?? [:]
            ) else { continue }
            let fields = direction.fields
            let prompt = item.value(for: fields.prompt)
            let correct = item.value(for: fields.answer)
            // A word whose kanji and kana both fall back to the same surface has no real
            // distinction between the two sides — skip rather than ask it.
            guard prompt != correct else { continue }

            // Every other item whose own prompt-side value also equals this question's prompt is
            // "correct-equivalent" (e.g. やみ and くらやみ both meaning "darkness") — its answer-side
            // value must be excluded from the distractor pool, not just the literal `correct`
            // string, or a synonym gets offered as a "wrong" option.
            let collidingAnswers = Set(
                items.filter { $0.value(for: fields.prompt) == prompt }.map { $0.value(for: fields.answer) }
            )
            // An English answer also rules out every other meaning of the same word: ただ asked as
            // "ordinary" can't offer "usual", which is the same sense's next gloss.
            let ownMeanings = fields.answer == .meaning ? item.glosses + item.entryGlosses : []
            let nearCandidates = nearMissCandidates(for: item, field: fields.answer)
            var distractorPool = merged(nearCandidates, fieldPools[fields.answer] ?? [])
                .filter { collidingAnswers.contains($0.text) == false && $0.text != correct }
                .filter { candidate in
                    ownMeanings.contains { DistractorRefinementPolicy.matchesLoosely($0, candidate.text) } == false
                }
            guard distractorPool.isEmpty == false else { continue }

            // Shuffled first so the selector's ties break randomly; it then reorders by how well
            // each candidate imitates the answer's word class and okurigana. Ranked once for up to
            // `refinementCandidateCount` candidates — the on-screen options take the top
            // `optionCount - 1` of that ranking, and the AI refinement pass gets the same ranked
            // shortlist (rather than an unranked random slice, which could hand the model options
            // no better than what the heuristic already picked).
            distractorPool.shuffle()
            // Words close in meaning to this one go to the front, since the selector keeps candidate
            // order among equally good ones. Only those that passed the filters above.
            let near = Set(nearCandidates.map(\.text))
            distractorPool = distractorPool.filter { near.contains($0.text) } + distractorPool.filter { near.contains($0.text) == false }
            let ranked = DistractorSelector.choose(
                from: distractorPool,
                answer: DistractorCandidate(text: correct, wordClass: item.wordClass),
                prompt: prompt,
                count: Self.refinementCandidateCount
            )
            let distractors = Array(ranked.prefix(optionCount - 1))

            var options = distractors + [correct]
            options.shuffle()
            result.append(MultipleChoiceQuestion(
                id: item.id,
                prompt: prompt,
                options: options,
                correct: correct,
                direction: direction,
                hasKanjiForm: item.hasKanjiForm,
                answerField: fields.answer,
                acceptedAnswers: fields.answer == .meaning ? item.glosses + item.entryGlosses : [correct],
                candidatePool: ranked
            ))
        }
        result.shuffle()
        return result
    }

    // The distinct answer-side strings available for one field, each tagged with the word class of
    // the item it came from. Deduplicated by text: two items sharing a spelling would otherwise let
    // the same string be offered twice in one question.
    private func candidates(from items: [StudyItem], field: StudyField) -> [DistractorCandidate] {
        var seen: Set<String> = []
        var result: [DistractorCandidate] = []
        for item in items {
            let text = item.value(for: field)
            guard seen.insert(text).inserted else { continue }
            result.append(DistractorCandidate(text: text, wordClass: item.wordClass))
        }
        return result
    }

    // Combines two candidate lists, keeping `primary`'s entries over `supplement`'s wherever both
    // offer the same text — a saved word's own word-class read is more precise than the bulk
    // dictionary pool's (computed from every sense rather than the ones actually studied).
    private func merged(_ primary: [DistractorCandidate], _ supplement: [DistractorCandidate]) -> [DistractorCandidate] {
        var seen: Set<String> = []
        var result: [DistractorCandidate] = []
        for candidate in primary + supplement {
            guard seen.insert(candidate.text).inserted else { continue }
            result.append(candidate)
        }
        return result
    }
}
