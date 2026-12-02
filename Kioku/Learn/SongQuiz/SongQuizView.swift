import SwiftUI

// Renders a running Song Quiz for one song. Major sections, by phase: a preparing spinner, the
// now-playing line between stops, the question card at a stop, the results at the end, and an
// unavailable state when the song can't be quizzed. A progress label sits in the toolbar.
struct SongQuizView: View {
    let note: Note
    let breakdown: SongBreakdown

    @StateObject private var session = SongQuizSession()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(progressLabel)
                        .font(.headline)
                        .monospacedDigit()
                }
            }
            .task { await session.prepare(note: note, breakdown: breakdown) }
            .onDisappear { session.end() }
            .preference(key: CardsPageDotsHiddenPreferenceKey.self, value: true)
            .preference(key: CardsStudySessionActivePreferenceKey.self, value: true)
    }

    // The screen for the session's current phase.
    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .preparing:
            // Writing the song questions can take a while on a first run, so leaving is one tap away.
            VStack(spacing: 24) {
                ProgressView("Preparing quiz…")
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bordered)
            }
        case .failed(let reason):
            ContentUnavailableView("Can't quiz this song", systemImage: "music.note", description: Text(reason))
        case .playing:
            SongQuizNowPlayingView(player: session.player, session: session)
        case .asking, .answered:
            if let question = session.currentQuestion {
                ScrollView {
                    SongQuizQuestionCard(
                        question: question,
                        record: session.lastRecord,
                        onAnswer: { session.answer($0) },
                        onContinue: { session.proceed() },
                        onFlag: { session.flagCurrentQuestion() }
                    )
                    // A fresh card per question, so a typed answer never carries over.
                    .id("\(session.stopIndex)-\(session.questionIndex)")
                }
            }
        case .finished:
            SongQuizResultsView(
                records: session.records,
                onPlayAgain: { Task { await session.prepare(note: note, breakdown: breakdown) } },
                onDone: { dismiss() }
            )
        }
    }

    // "Question N of M" while running; the song title otherwise.
    private var progressLabel: String {
        switch session.phase {
        case .asking, .answered:
            return "Question \(session.questionNumber) of \(session.questionCount)"
        default:
            return note.resolvedTitle
        }
    }
}
