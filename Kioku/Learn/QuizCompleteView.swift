import SwiftUI

// Renders the end of a Multiple Choice or Fill in the Blank session: the score, the words missed, and
// what to do next. While anything was missed, going over just those words is the main action, so
// repeating it ends with every word answered right.
// Major sections: result header, missed words, action buttons.
struct QuizCompleteView: View {
    let correct: Int
    let wrong: Int
    // The words answered wrong or given up on, in session order.
    let missed: [SavedWord]
    // True for a session opened over a set of words from elsewhere, which closes rather than going back
    // to the activity's start screen.
    let isPreset: Bool
    let onPracticeMissed: () -> Void
    let onRestart: () -> Void
    let onDone: () -> Void
    // How many words the next round would take, for a session opened as one round of many: it moves on
    // instead of restarting. Nil for any other session; 0 when no words are left.
    var nextCount: Int? = nil
    var onNext: () -> Void = {}

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill").font(.largeTitle)
            Text("Quiz complete").font(.headline)

            HStack(spacing: 16) {
                Label("\(correct) correct", systemImage: "checkmark.circle.fill")
                Label("\(wrong) wrong", systemImage: "xmark.circle")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if correct + wrong > 0 {
                Text("This quiz: \(Int((Double(correct) / Double(correct + wrong) * 100).rounded()))%")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            if missed.isEmpty {
                againButton.buttonStyle(.borderedProminent)
            } else {
                missedWords
                Button { onPracticeMissed() } label: {
                    Label("Practice \(missed.count) Missed", systemImage: "arrow.uturn.left.circle")
                }
                .buttonStyle(.borderedProminent)
                againButton.buttonStyle(.bordered)
            }

            Button { onDone() } label: {
                Label(isPreset ? "Done" : "Choose Different Cards",
                      systemImage: isPreset ? "checkmark.circle" : "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // Another round: the next words when there is a next round to go to, else the same words again.
    @ViewBuilder
    private var againButton: some View {
        if let nextCount {
            if nextCount > 0 {
                Button { onNext() } label: {
                    Label(nextCount == 1 ? "Next Word" : "Next \(nextCount) Words", systemImage: "arrow.right.circle")
                }
            }
        } else {
            Button { onRestart() } label: {
                Label("Restart", systemImage: "arrow.clockwise")
            }
        }
    }

    // The missed words as chips, scrolling only when a long quiz missed more than fit.
    private var missedWords: some View {
        ViewThatFits(in: .vertical) {
            missedChips
            ScrollView { missedChips }
        }
        .frame(maxHeight: 200)
        .padding(.vertical, 4)
    }

    private var missedChips: some View {
        FlowLayout(spacing: 6) {
            ForEach(missed) { word in
                Text(word.surface)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
        }
    }
}
