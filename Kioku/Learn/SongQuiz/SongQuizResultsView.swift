import SwiftUI

// Renders the end of a Song Quiz. Major sections: the score, the list of missed questions with
// their right answers, and Play Again / Done buttons.
struct SongQuizResultsView: View {
    let records: [SongQuizAnswerRecord]
    let onPlayAgain: () -> Void
    let onDone: () -> Void

    var body: some View {
        List {
            Section {
                let correct = records.filter(\.isCorrect).count
                Text("\(correct) of \(records.count) correct")
                    .font(.title2.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            let missed = records.filter { $0.isCorrect == false }
            if missed.isEmpty == false {
                Section("Missed") {
                    ForEach(Array(missed.enumerated()), id: \.offset) { _, record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Self.summary(of: record.question))
                            Text("Answer: \(SongQuizSession.correctAnswer(for: record.question))")
                                .font(.footnote)
                                .foregroundStyle(.green)
                            Text("You said: \(record.given)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                Button("Play Again", action: onPlayAgain)
                Button("Done", action: onDone)
            }
        }
    }

    // One line naming what a question asked, for the missed list.
    static func summary(of question: SongQuizQuestion) -> String {
        switch question {
        case .fillChoice(let blankedLine, _, _), .fillTyped(let blankedLine, _, _):
            return blankedLine
        case .meaning(let surface, _, _, _):
            return "What 「\(surface)」 means"
        case .lineMeaning(let line, _, _):
            return line
        case .song(let songQuestion):
            return songQuestion.question
        }
    }
}
