import SwiftUI

// The Explain Line sheet: one line of any note explained by the configured model, through the same
// prompt and parser as the song breakdown (SongBreakdownService), so a line reads the same here as
// in a breakdown. Nothing is saved; closing the sheet drops the answer. Layout: the line, then while
// the model writes, each word with its reading and meaning, the line's meaning, and its grammar note.
struct LineExplanationView: View {
    let line: String
    let noteID: UUID?

    @State private var explanation: SongLine?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(line)
                        .font(.title3)
                        .textSelection(.enabled)
                }
                if let explanation {
                    if explanation.words.isEmpty == false {
                        Section("Words") {
                            ForEach(Array(explanation.words.enumerated()), id: \.offset) { _, word in
                                wordRow(word)
                            }
                        }
                    }
                    if let gist = explanation.gist, gist.isEmpty == false {
                        Section("Meaning") { Text(gist) }
                    }
                    if let grammar = explanation.grammarNote, grammar.isEmpty == false {
                        Section("Grammar") { Text(grammar) }
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.secondary)
                    }
                } else if isLoading {
                    Section {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await explain() }
    }

    // One word: its surface and romaji, then its meaning and the model's grammar tag.
    private func wordRow(_ word: SongWord) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(word.surface)
                    .font(.headline)
                if word.sungRomaji.isEmpty == false {
                    Text(word.sungRomaji)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let tag = word.grammarTag, tag.isEmpty == false {
                    Text(tag)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color(.tertiarySystemFill)))
                }
            }
            Text(word.definition)
                .font(.subheadline)
        }
    }

    // Asks the model about the line, showing each part as it streams in. A missing or unsupported
    // provider shows the service's own message.
    private func explain() async {
        guard explanation == nil else { return }
        do {
            let breakdown = try await SongBreakdownService().generate(
                noteID: noteID ?? UUID(),
                lyrics: line,
                onPartialLines: { lines in
                    Task { @MainActor in
                        if let first = lines.first { explanation = first }
                    }
                }
            )
            explanation = breakdown.lines.first ?? explanation
            if explanation == nil { errorMessage = "The model returned no explanation for this line." }
        } catch is CancellationError {
            return
        } catch {
            AppLog.error(.ai, "explain line failed — \(error.localizedDescription)")
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
