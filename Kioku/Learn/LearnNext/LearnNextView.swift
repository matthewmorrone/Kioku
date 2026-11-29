import SwiftUI

// The What to Learn Next page: the words in the user's notes they haven't marked learned, most
// frequent first (LearnNextRanking), so the next words studied are the ones that unlock the most of
// their own material. Layout: a list of rows — headword, reading, first meaning, how many times and
// in how many notes it occurs — each with a star that saves it to the word list. A page of the
// Learn tab's pager, after Sound Words.
struct LearnNextView: View {
    let lexicon: Lexicon?
    @EnvironmentObject private var notesStore: NotesStore
    @EnvironmentObject private var wordsStore: WordsStore

    @State private var words: [LearnNextWord] = []
    @State private var isLoading = true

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
            List(words) { word in
                row(word)
            }
            .listStyle(.plain)
        }
    }

    // One word: headword and reading, its first meaning, its counts, and the save star.
    private func row(_ word: LearnNextWord) -> some View {
        let reading = word.entry.kanaForms.first?.text ?? ""
        let isSaved = wordsStore.words.contains { $0.canonicalEntryID == word.entry.entryId }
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
                Text("×\(word.occurrences)")
                    .font(.callout.monospacedDigit())
                Text(word.noteCount == 1 ? "1 note" : "\(word.noteCount) notes")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Button {
                toggleSave(word.entry)
            } label: {
                Image(systemName: isSaved ? "star.fill" : "star")
                    .foregroundStyle(isSaved ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSaved ? "Remove from Words" : "Save to Words")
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

    // Changes whenever a note's text or segmentation changes or the learned set does.
    private var rankingKey: Int {
        var hasher = Hasher()
        for note in notesStore.notes {
            hasher.combine(note.id)
            hasher.combine(note.content.count)
            hasher.combine(note.segments?.count ?? 0)
        }
        hasher.combine(wordsStore.learned)
        return hasher.finalize()
    }

    // Ranks the words off the main actor.
    private func load() async {
        guard let lexicon else {
            isLoading = false
            return
        }
        let inputs = notesStore.notes.map { LearnNextNoteInput(noteID: $0.id, segments: $0.segments ?? []) }
        let learned = wordsStore.learned
        // Lexicon lookups are read-only and already run off the main thread for segmentation.
        nonisolated(unsafe) let sharedLexicon = lexicon
        let ranked = await Task.detached(priority: .utility) {
            LearnNextRanking.rank(notes: inputs, lexicon: sharedLexicon, excludedEntryIDs: learned)
        }.value
        words = ranked
        isLoading = false
    }
}
