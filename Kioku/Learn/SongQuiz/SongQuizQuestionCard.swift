import SwiftUI

// Renders the question the Song Quiz stopped for. Major sections: the prompt (the upcoming line with
// a blank, the word to define, the line just sung, or the song question), the answer area (four choice buttons or a
// text field), and after answering, the verdict with the right answer and a Continue button that
// plays the song on. Song questions (written by a model) carry a "Wrong question" button that
// drops them for good.
struct SongQuizQuestionCard: View {
    let question: SongQuizQuestion
    let record: SongQuizAnswerRecord?
    let onAnswer: (String) -> Void
    let onContinue: () -> Void
    let onFlag: () -> Void

    @State private var typed = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            promptSection
            answerSection
            if let record {
                verdict(record)
                Button(action: onContinue) {
                    Label("Continue", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            if case .song = question {
                Button(role: .destructive, action: onFlag) {
                    Label("Wrong question", systemImage: "flag")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // The heading and the text the question is about.
    @ViewBuilder
    private var promptSection: some View {
        switch question {
        case .fillChoice(let blankedLine, _, _), .fillTyped(let blankedLine, _, _):
            Text("Which word comes next?")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(blankedLine)
                .font(.title2)
        case .meaning(let surface, let line, _, _):
            Text("What does 「\(surface)」 mean here?")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(line)
                .font(.title2)
        case .lineMeaning(let line, _, _):
            Text("What did that line say?")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(line)
                .font(.title2)
        case .song(let songQuestion):
            Text("About the song")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(songQuestion.question)
                .font(.title3)
        }
    }

    // Choice buttons, or the text field for a typed word.
    @ViewBuilder
    private var answerSection: some View {
        switch question {
        case .fillChoice(_, _, let choices), .meaning(_, _, _, let choices), .lineMeaning(_, _, let choices):
            choiceButtons(choices)
        case .song(let songQuestion):
            choiceButtons(songQuestion.choices)
        case .fillTyped:
            HStack {
                TextField("Kana or romaji", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($fieldFocused)
                    .disabled(record != nil)
                    .onSubmit(submitTyped)
                Button("Check", action: submitTyped)
                    .buttonStyle(.bordered)
                    .disabled(record != nil || typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .onAppear { fieldFocused = true }
        }
    }

    // One full-width button per choice, coloured once answered: the right one green, a wrong pick red.
    private func choiceButtons(_ choices: [String]) -> some View {
        let correct = SongQuizSession.correctAnswer(for: question)
        return VStack(spacing: 10) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                Button {
                    onAnswer(choice)
                } label: {
                    Text(choice)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 14)
                        .background(choiceBackground(choice, correct: correct), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(record != nil)
            }
        }
    }

    // The fill behind a choice: neutral before answering, then green/red for right/picked-wrong.
    private func choiceBackground(_ choice: String, correct: String) -> Color {
        guard let record else { return Color(.secondarySystemBackground) }
        if choice == correct { return Color.green.opacity(0.3) }
        if choice == record.given { return Color.red.opacity(0.3) }
        return Color(.secondarySystemBackground)
    }

    // "Correct" or "Not quite" with the right answer.
    private func verdict(_ record: SongQuizAnswerRecord) -> some View {
        HStack(spacing: 8) {
            Image(systemName: record.isCorrect ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(record.isCorrect ? .green : .red)
            if record.isCorrect {
                Text("Correct")
            } else {
                Text("Answer: \(SongQuizSession.correctAnswer(for: question))")
            }
        }
        .font(.headline)
    }

    // Sends the typed answer, ignoring a blank field.
    private func submitTyped() {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false, record == nil else { return }
        onAnswer(trimmed)
    }
}
