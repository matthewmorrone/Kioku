import SwiftUI

// Renders the Learn page for one note, a sheet over the Read tab: where the user stands with the note's
// words and the one thing to do next, sorting the words they haven't decided on, then studying the
// ones they don't know a few at a time until those are mastered.
// Major sections: progress card (count, bar, legend, next-step button, Song Quiz for a song), JLPT breakdown card, the sorting
// pass, which takes over the page while it runs, and the page's first-visit tour over it all.
struct NoteLearnView: View {
    let note: Note
    let dictionaryStore: DictionaryStore?
    // Changes when the note's segmentation does, so words read before it finished are read again.
    let segmentationRevision: Int
    // The note's words in order, each the word the Read tab shows for its segment (ReadView.noteWords).
    let loadWords: () async -> [NoteWord]

    @EnvironmentObject private var wordsStore: WordsStore
    @EnvironmentObject private var notesStore: NotesStore
    @EnvironmentObject private var wordListsStore: WordListsStore
    @EnvironmentObject private var historyStore: HistoryStore
    @EnvironmentObject private var songBreakdownStore: SongBreakdownStore

    // Nil until the words are read.
    @State private var words: [NoteWord]?
    // The words of a running sorting pass; nil shows the overview.
    @State private var sortingWords: [NoteWord]?
    @State private var pendingSelection: CoverageStudySelection?
    // Persists across launches within this view instance so re-opening the launch sheet keeps the
    // last count the user chose, mirroring how Learn's own home screens retain their last value.
    @State private var launchCount: Int = 20
    @State private var launch: CoverageLaunch?
    // The word chip tapped in an expanded level's word list — presents its WordDetailView.
    @State private var selectedWord: SavedWord?
    @State private var isShowingSongQuiz = false

    var body: some View {
        Group {
            if let sortingWords {
                NoteSortView(words: sortingWords, dictionaryStore: dictionaryStore) {
                    withAnimation(.easeInOut(duration: 0.2)) { self.sortingWords = nil }
                }
            } else if let words {
                if words.isEmpty {
                    ContentUnavailableView("No words found", systemImage: "graduationcap")
                } else {
                    overview(words)
                }
            } else {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .presentationDragIndicator(.visible)
        .task(id: segmentationRevision) {
            let loaded = await loadWords()
            guard Task.isCancelled == false else { return }
            words = loaded
            if loaded.isEmpty == false { TourCoordinator.shared.startIfUnseen(.noteLearn) }
        }
        .overlay { TourOverlay(tours: [.noteLearn]) }
        .onDisappear { TourCoordinator.shared.screenClosed(.noteLearn) }
        .sheet(item: $pendingSelection) { selection in
            CoverageStudyLaunchSheet(
                selection: selection,
                count: $launchCount,
                onStart: { mode in
                    launch = CoverageLaunch(words: selection.words, count: launchCount, mode: mode)
                    pendingSelection = nil
                }
            )
        }
        .sheet(item: $launch) { launch in
            studySheet(for: launch)
        }
        .sheet(isPresented: $isShowingSongQuiz) {
            if let songBreakdown {
                NavigationStack {
                    SongQuizView(note: note, breakdown: songBreakdown)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { isShowingSongQuiz = false } label: {
                                    Label("Close", systemImage: "xmark")
                                }
                            }
                        }
                }
            }
        }
        .sheet(item: $selectedWord) { word in
            WordDetailView(word: word, reading: nil, dictionaryStore: dictionaryStore, segmenter: nil, noteID: note.id)
                .environmentObject(wordsStore)
                .environmentObject(wordListsStore)
                .presentationDetents([.large])
        }
    }

    // The progress card over the JLPT breakdown.
    private func overview(_ words: [NoteWord]) -> some View {
        let progress = progress(of: words)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                progressCard(progress, words: words)
                CoverageLevelsCard(
                    coverage: coverage(of: words, progress: progress),
                    onStudy: { pendingSelection = $0 },
                    onOpenWord: { word in
                        historyStore.record(canonicalEntryID: word.canonicalEntryID, surface: word.surface)
                        selectedWord = word
                    }
                )
            }
            .padding(16)
            .padding(.top, 12)
        }
    }

    // The breakdown Song Quiz would ask from; nil when this note can't be quizzed that way.
    private var songBreakdown: SongBreakdown? {
        SongQuizSession.breakdown(for: note, in: songBreakdownStore)
    }

    // How many of the note's words are known, and the next step as the page's one filled button.
    private func progressCard(_ progress: NoteLearnProgress, words: [NoteWord]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                Text("\(progress.knownCount) of \(progress.total) words known")
                    .font(.title3.weight(.semibold))
                progressBar(progress)
                FlowLayout(spacing: 14) {
                    if progress.mastered.isEmpty == false {
                        legend("Mastered", count: progress.mastered.count, color: masteredColor)
                    }
                    legend("Known", count: progress.known.count + progress.toMaster.count, color: knownColor)
                    legend("To Learn", count: progress.toLearn.count, color: toLearnColor)
                    legend("Not Sorted", count: progress.unsorted.count, color: unsortedColor)
                }
            }
            .tourTarget(.noteLearnProgress)
            nextStepButtons(progress)
            if songBreakdown != nil {
                Button { isShowingSongQuiz = true } label: {
                    stepLabel("Song Quiz", systemImage: "music.quarternote.3")
                }
                .buttonStyle(.bordered)
            }
            Button("Study All Words") {
                pendingSelection = CoverageStudySelection(title: "All words", words: words.map(studyCard))
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    // The next step's button, then whatever else is already possible: studying the words sorted so far
    // before the rest are, or seeing them as flashcards rather than a quiz.
    @ViewBuilder
    private func nextStepButtons(_ progress: NoteLearnProgress) -> some View {
        let batch = progress.studyBatch
        switch progress.nextStep {
        case .sort:
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { sortingWords = progress.unsorted }
            } label: {
                stepLabel("Sort \(wordCount(progress.unsorted.count))", systemImage: "rectangle.stack")
            }
            .buttonStyle(.borderedProminent)
            .tourTarget(.noteLearnNextStep)
            if batch.isEmpty == false {
                Button { study(batch, mode: .multipleChoice) } label: {
                    stepLabel("Quiz \(wordCount(batch.count))", systemImage: CoverageStudyMode.multipleChoice.systemImage)
                }
                .buttonStyle(.bordered)
            }
        case .study:
            Button { study(batch, mode: .multipleChoice) } label: {
                stepLabel("Quiz \(wordCount(batch.count))", systemImage: CoverageStudyMode.multipleChoice.systemImage)
            }
            .buttonStyle(.borderedProminent)
            .tourTarget(.noteLearnNextStep)
            Button { study(batch, mode: .flashcards) } label: {
                stepLabel("Flashcards", systemImage: CoverageStudyMode.flashcards.systemImage)
            }
            .buttonStyle(.bordered)
        case .done:
            Label("You know every word", systemImage: "checkmark.seal.fill")
                .font(.headline)
                .foregroundStyle(knownColor)
                .frame(maxWidth: .infinity)
        }
    }

    // A full-width button label.
    private func stepLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }

    // The groups as one bar, each as wide as its share of the note's words.
    private func progressBar(_ progress: NoteLearnProgress) -> some View {
        GeometryReader { geo in
            let unit = geo.size.width / CGFloat(max(progress.total, 1))
            HStack(spacing: 0) {
                masteredColor.frame(width: unit * CGFloat(progress.mastered.count))
                knownColor.frame(width: unit * CGFloat(progress.known.count + progress.toMaster.count))
                toLearnColor.frame(width: unit * CGFloat(progress.toLearn.count))
                unsortedColor
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    // One group's color, count and name.
    private func legend(_ title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text("\(count) \(title)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // The marks' own colors, so a word is the same color here as in the note's text.
    private var knownColor: Color { LearnedStateStyle.color(for: .learned) }
    private var masteredColor: Color { .blue }
    private var toLearnColor: Color { LearnedStateStyle.color(for: .notLearned) }
    private var unsortedColor: Color { Color(.systemFill) }

    // "1 Word", "12 Words".
    private func wordCount(_ count: Int) -> String {
        count == 1 ? "1 Word" : "\(count) Words"
    }

    // The note's words grouped by where the user stands with each, from the store as it is now.
    private func progress(of words: [NoteWord]) -> NoteLearnProgress {
        NoteLearnProgress(
            words: words,
            stage: { wordsStore.masteryStage(for: $0) },
            isReviewed: { wordsStore.stats[$0] != nil },
            hasEarnedLearned: { id in
                // With nothing required for Mastered no word can reach it, so none is left to master.
                guard let stats = wordsStore.stats[id], LearnedSettings.masteredDirections().isEmpty == false else { return false }
                return AutoLearnPolicy.shouldMarkLearned(
                    directionStats: stats.directionStats, hasKanjiForm: stats.hasKanjiForm ?? true
                )
            }
        )
    }

    // The JLPT × stage grid over the same words. A word the progress card counts as To Learn is
    // Learning here too, so the two cards' numbers agree.
    private func coverage(of words: [NoteWord], progress: NoteLearnProgress) -> NoteCoverage {
        let toLearnIDs = Set(progress.toLearn.map(\.id))
        return NoteCoverageCalculator.compute(
            words: words.map(studyCard),
            level: { dictionaryStore?.jlptLevel(for: $0) },
            stage: { toLearnIDs.contains($0) ? .learning : wordsStore.masteryStage(for: $0) },
            isDue: { wordsStore.isDueForReview(id: $0) }
        )
    }

    // The card a study session or word page gets for a note word: the user's own when it is saved.
    private func studyCard(_ word: NoteWord) -> SavedWord {
        wordsStore.word(forEntryID: word.id) ?? word.card
    }

    // The readings this note gives its words, which its study sessions use (宙 sung そら, not ちゅう).
    private var noteReadings: [Int64: String] {
        (words ?? []).reduce(into: [:]) { $0[$1.id] = $1.reading }
    }

    // Opens one round of an activity straight away over exactly these words.
    private func study(_ batch: [NoteWord], mode: CoverageStudyMode) {
        launch = CoverageLaunch(words: batch.map(studyCard), count: NoteLearnProgress.batchSize, mode: mode, isRound: true)
    }

    // The words the round after this one covers, from the answers recorded so far.
    private func nextRoundWords() -> [SavedWord] {
        progress(of: words ?? []).studyBatch.map(studyCard)
    }

    // The presented scoped session, re-injecting the stores each activity requires.
    @ViewBuilder
    private func studySheet(for launch: CoverageLaunch) -> some View {
        Group {
            switch launch.mode {
            case .multipleChoice:
                MultipleChoiceView(
                    dictionaryStore: dictionaryStore, segmenter: nil,
                    presetWords: launch.words, presetQuestionCount: launch.count,
                    nextWords: launch.isRound ? { nextRoundWords() } : nil
                )
            case .flashcards:
                FlashcardsView(
                    dictionaryStore: dictionaryStore, segmenter: nil,
                    presetWords: launch.words, presetCardCount: launch.count
                )
            case .fillInBlank:
                FillInBlankView(
                    dictionaryStore: dictionaryStore,
                    presetWords: launch.words, presetQuestionCount: launch.count
                )
            }
        }
        .environmentObject(wordsStore)
        .environmentObject(notesStore)
        .environment(\.noteReadings, noteReadings)
    }
}
