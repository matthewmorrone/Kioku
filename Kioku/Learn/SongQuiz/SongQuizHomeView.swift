import SwiftUI

// Renders the Song Quiz page in the Learn tab: the songs that can be quizzed, and the running quiz
// pushed on a pick. A song qualifies when its note has audio and a breakdown of its current lyrics.
// Major sections: principal toolbar branding, shuffle button, song list, empty state.
struct SongQuizHomeView: View {
    @EnvironmentObject private var notesStore: NotesStore
    @EnvironmentObject private var songBreakdownStore: SongBreakdownStore
    @State private var activeNote: Note?

    var body: some View {
        NavigationStack {
            listContent
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    LearnHomeTitle(title: "Song Quiz", systemImage: "music.quarternote.3")
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            activeNote = quizzableNotes.randomElement()
                        } label: {
                            Image(systemName: "shuffle")
                        }
                        .disabled(quizzableNotes.isEmpty)
                        .accessibilityLabel("Random Song")
                    }
                }
                .navigationDestination(item: $activeNote) { note in
                    if let breakdown = songBreakdownStore.breakdown(forNoteID: note.id) {
                        SongQuizView(note: note, breakdown: breakdown)
                    }
                }
        }
    }

    // Notes with audio and a breakdown matching their current lyrics, in the Notes tab's order.
    private var quizzableNotes: [Note] {
        notesStore.notes.filter { note in
            guard note.audioAttachmentID != nil,
                  let breakdown = songBreakdownStore.breakdown(forNoteID: note.id),
                  breakdown.lines.isEmpty == false else { return false }
            return breakdown.sourceTextHash == SongBreakdownService.sha256(note.content)
        }
    }

    // The song list, or an empty state pointing at what a song needs.
    @ViewBuilder
    private var listContent: some View {
        let notes = quizzableNotes
        if notes.isEmpty {
            ContentUnavailableView(
                "No songs to quiz",
                systemImage: "music.quarternote.3",
                description: Text("A song needs audio and a breakdown.")
            )
        } else {
            List(notes) { note in
                Button {
                    activeNote = note
                } label: {
                    HStack {
                        Text(note.resolvedTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
