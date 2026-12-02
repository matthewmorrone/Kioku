import SwiftUI

// The What to Learn Next page: the words in the user's notes they haven't marked learned, most
// frequent first (LearnNextRanking), so the next words studied are the ones that unlock the most of
// their own material. Layout: a list of rows — headword, reading, first meaning, how many times and
// in how many notes it occurs — each with swipe actions to save it or mark it learned. A page of the
// Learn tab's pager, after Sound Words.
struct LearnNextView: View {
    let lexicon: Lexicon?
    // Source of the JLPT words that top the page up when the notes give too few.
    let dictionaryStore: DictionaryStore?
    @EnvironmentObject private var notesStore: NotesStore
    @EnvironmentObject private var wordsStore: WordsStore

    // Every ranked word from the notes, and JLPT words held back to fill the page when those run low.
    // The page shows these minus the learned and skipped words, so a word that leaves is replaced in
    // place by the next one without ranking the notes again.
    @State private var noteWords: [LearnNextWord] = []
    @State private var fillerWords: [LearnNextWord] = []
    @State private var skipped: Set<Int64> = LearnNextSkips.activeIDs()
    @State private var isLoading = true

    // The rows shown: the note words not yet learned or skipped, topped up from the JLPT fillers
    // (easiest level first) when fewer than `LearnNextRanking.minimumRows` remain.
    private var words: [LearnNextWord] {
        let learned = wordsStore.learned
        // True while the word is neither learned nor skipped.
        func isOpen(_ word: LearnNextWord) -> Bool {
            learned.contains(word.entry.entryId) == false && skipped.contains(word.entry.entryId) == false
        }
        var shown = noteWords.filter(isOpen)
        if shown.count < LearnNextRanking.minimumRows {
            shown += fillerWords.filter(isOpen).prefix(LearnNextRanking.minimumRows - shown.count)
        }
        return Array(shown.prefix(LearnNextRanking.limit))
    }

    var body: some View {
        NavigationStack {
            content
                // Room above the Learn pager's page dots.
                .padding(.bottom, 52)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    LearnHomeTitle(title: "Learn Next", systemImage: "arrow.up.forward.circle")
                }
        }
        // Re-rank when notes change or a word is marked learned, since the page stays mounted.
        .task(id: rankingKey) { await load() }
    }

    // Spinner, an empty state, or the list.
    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if words.isEmpty {
            ContentUnavailableView("Nothing to suggest yet", systemImage: "arrow.up.forward.circle")
        } else {
            let shown = words
            List(shown) { word in
                row(word)
                    // Swipe left for both actions. A learned word leaves the ranking, and the re-rank
                    // animates it out with its replacement sliding in.
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            markLearned(word.entry)
                        } label: {
                            Label("Learned", systemImage: "checkmark.circle")
                        }
                        .tint(.green)
                        Button {
                            toggleSave(word.entry)
                        } label: {
                            let isSaved = wordsStore.isSaved(entryID: word.entry.entryId)
                            Label(isSaved ? "Unsave" : "Save", systemImage: isSaved ? "star.slash" : "star")
                        }
                        .tint(.yellow)
                        Button {
                            skip(word.entry)
                        } label: {
                            Label("Skip", systemImage: "forward.end")
                        }
                        .tint(.gray)
                    }
                    .contextMenu {
                        Button { markLearned(word.entry) } label: { Label("Learned", systemImage: "checkmark.circle") }
                        Button { toggleSave(word.entry) } label: { Label("Save", systemImage: "star") }
                        Button { skip(word.entry) } label: { Label("Skip", systemImage: "forward.end") }
                    }
            }
            .listStyle(.plain)
            // A row that leaves (learned or skipped) slides out and its replacement slides in.
            .animation(.easeInOut(duration: 0.3), value: shown.map(\.id))
        }
    }

    // One word: headword and reading, its first meaning and its counts.
    private func row(_ word: LearnNextWord) -> some View {
        let reading = word.entry.kanaForms.first?.text ?? ""
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(word.headword)
                        .font(.title3.weight(.medium))
                    if reading != word.headword {
                        Text(reading)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(word.entry.senses.first?.glosses.joined(separator: "; ") ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if let level = word.jlptLevel {
                    Text(DictionaryStore.jlptLabel(for: level))
                        .font(.callout.monospacedDigit())
                    Text("JLPT")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else {
                    Text("×\(word.occurrences)")
                        .font(.callout.monospacedDigit())
                    Text(word.noteCount == 1 ? "1 note" : "\(word.noteCount) notes")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    // Saves or unsaves the word the same way the Words browse list's star does.
    private func toggleSave(_ entry: DictionaryEntry) {
        wordsStore.toggle(
            canonicalEntryID: entry.entryId,
            storedSurface: entry.primarySearchSurface,
            defaultSenseIDs: DefaultSenseSelection.defaultSelectedSenseIDs(for: entry)
        )
    }

    // Marks the word learned (saving it first if it isn't saved), which drops it from the ranking.
    private func markLearned(_ entry: DictionaryEntry) {
        wordsStore.setLearnedState(
            .learned,
            for: entry.entryId,
            ensureSavedWithSurface: entry.primarySearchSurface,
            defaultSenseIDs: DefaultSenseSelection.defaultSelectedSenseIDs(for: entry)
        )
    }

    // Hides the word for a week (LearnNextSkips); the next word slides into its place.
    private func skip(_ entry: DictionaryEntry) {
        LearnNextSkips.skip(entry.entryId)
        skipped.insert(entry.entryId)
    }

    // Changes whenever a note's text or segmentation changes. Learning or skipping a word does not: those
    // only filter the ranking already held.
    private var rankingKey: Int {
        var hasher = Hasher()
        for note in notesStore.notes {
            hasher.combine(note.id)
            hasher.combine(note.content.count)
            hasher.combine(note.segments?.count ?? 0)
        }
        return hasher.finalize()
    }

    // Ranks the notes' words off the main actor, then tops up from the JLPT lists when they come to
    // fewer than the page's minimum.
    private func load() async {
        guard let lexicon else {
            isLoading = false
            return
        }
        let inputs = notesStore.notes.map { LearnNextNoteInput(noteID: $0.id, segments: $0.segments ?? []) }
        let learned = wordsStore.learned
        let skippedNow = skipped
        let store = dictionaryStore
        // Lexicon lookups are read-only and already run off the main thread for segmentation.
        nonisolated(unsafe) let sharedLexicon = lexicon
        let result = await Task.detached(priority: .utility) { () -> ([LearnNextWord], [LearnNextWord]) in
            let ranked = LearnNextRanking.rank(notes: inputs, lexicon: sharedLexicon, excludedEntryIDs: [])
            let open = ranked.filter { learned.contains($0.entry.entryId) == false && skippedNow.contains($0.entry.entryId) == false }
            guard open.count < LearnNextRanking.minimumRows * 2, let store else { return (ranked, []) }
            // Enough fillers to cover every note word being learned, plus the page's minimum.
            let excluded = learned.union(skippedNow).union(ranked.map(\.entry.entryId))
            let fillers = LearnNextRanking.jlptFillers(store: store, count: LearnNextRanking.minimumRows * 2, excludedEntryIDs: excluded)
            return (ranked, fillers)
        }.value
        noteWords = result.0
        fillerWords = result.1
        isLoading = false
    }
}
