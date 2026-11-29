import SwiftUI

// The Sound Words page: every onomatopoeia and mimetic word found in the user's notes
// (SoundWordCollection), most-met first. Layout: a list of rows — the word, what it means and how
// many lines it's in — each opening to show those lines with their note titles. A page of the Learn
// tab's pager, after the Jōyō kanji map.
struct SoundWordsView: View {
    let dictionaryStore: DictionaryStore?
    @EnvironmentObject private var notesStore: NotesStore

    @State private var words: [SoundWord] = []
    @State private var isLoading = true
    @State private var expanded: Set<String> = []

    var body: some View {
        NavigationStack {
            content
                // Room above the Learn pager's page dots.
                .padding(.bottom, 52)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    LearnHomeTitle(title: "Sound Words", systemImage: "waveform")
                }
        }
        // Re-read when notes change, since the page stays mounted in the pager.
        .task(id: notesKey) { await load() }
    }

    // Spinner, an empty state, or the list.
    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if words.isEmpty {
            ContentUnavailableView("No sound words yet", systemImage: "waveform")
        } else {
            List(words) { word in
                row(word)
            }
            .listStyle(.plain)
        }
    }

    // One word: spelling, meaning and line count; tapping shows the lines it came from.
    private func row(_ word: SoundWord) -> some View {
        let isOpen = expanded.contains(word.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if isOpen { expanded.remove(word.id) } else { expanded.insert(word.id) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(word.spelling)
                        .font(.title3.weight(.medium))
                    Text(word.gloss)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(isOpen ? nil : 1)
                    Spacer(minLength: 8)
                    Text("\(word.lines.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Hides the lines" : "Shows the lines it appears in")

            if isOpen {
                ForEach(Array(word.lines.enumerated()), id: \.offset) { _, line in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(line.text)
                            .font(.callout)
                        Text(line.noteTitle)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.leading, 8)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // Changes whenever a note's text or segmentation changes, so the list is collected again then.
    private var notesKey: Int {
        var hasher = Hasher()
        for note in notesStore.notes {
            hasher.combine(note.id)
            hasher.combine(note.content.count)
            hasher.combine(note.segments?.count ?? 0)
        }
        return hasher.finalize()
    }

    // Collects the sound words off the main actor.
    private func load() async {
        guard let store = dictionaryStore else {
            isLoading = false
            return
        }
        let inputs = notesStore.notes.map { note in
            SoundWordNoteInput(title: note.title, content: note.content, surfaces: note.segments?.map(\.surface) ?? [])
        }
        let found = await Task.detached(priority: .utility) { () -> [SoundWord] in
            do {
                return try SoundWordCollection.collect(from: inputs, dictionary: store)
            } catch {
                AppLog.error(.dictionary, "sound words: collection failed — \(error)")
                return []
            }
        }.value
        words = found
        isLoading = false
    }
}
