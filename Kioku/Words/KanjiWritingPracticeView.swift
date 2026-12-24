import SwiftUI
import PencilKit
import Zinnia_Swift

// Where a writing attempt stands: being written, or answered (correct or not, and what the
// recognizer took a wrong drawing for).
enum KanjiWritingPhase: Equatable {
    case writing
    case answered(correct: Bool, misreading: String?)
}

// Writing practice for one kanji, presented as a sheet from its KanjiDetailView. The user sees the
// kanji's meanings, readings and stroke count (not the kanji), writes it on the canvas and taps
// Check; the handwriting recognizer judges the drawing (KanjiWritingJudge). After Check or Show
// Answer the canvas gives way to the stroke order, with Try Again. Layout: prompt, square canvas
// (or the answer with its verdict), button row.
struct KanjiWritingPracticeView: View {
    let info: KanjiInfo
    let strokes: [DictionaryStore.KanjiStrokeRecord]

    @State private var phase: KanjiWritingPhase = .writing
    @State private var drawing = PKDrawing()
    @State private var canvasSize = CGSize(width: 256, height: 256)
    @State private var recognizer: Recognizer?
    @State private var recognizerError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                prompt
                board
                buttons
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task { loadRecognizer() }
        }
    }

    // What to write: the meanings large, then readings and stroke count small.
    private var prompt: some View {
        VStack(spacing: 6) {
            Text(info.meanings.prefix(3).joined(separator: ", "))
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Text((info.displayOnReadings + info.displayKunReadings).prefix(6).map(\.kana).joined(separator: "・"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let strokeCount = info.strokeCount {
                Text(strokeCount == 1 ? "1 stroke" : "\(strokeCount) strokes")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // The square: the drawing canvas while writing, the verdict and stroke order once answered.
    private var board: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(Color(.secondarySystemBackground))
            switch phase {
            case .writing:
                guideCross
                PencilKitCanvas(drawing: $drawing, canvasSize: $canvasSize)
            case .answered:
                answerView
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .top) { verdict.padding(.top, 10) }
    }

    // Faint centre lines, like the guides on practice paper.
    private var guideCross: some View {
        GeometryReader { proxy in
            Path { path in
                path.move(to: CGPoint(x: proxy.size.width / 2, y: 0))
                path.addLine(to: CGPoint(x: proxy.size.width / 2, y: proxy.size.height))
                path.move(to: CGPoint(x: 0, y: proxy.size.height / 2))
                path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height / 2))
            }
            .stroke(Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [6, 6]))
        }
    }

    // The kanji, drawn stroke by stroke when KanjiVG has it, as a large glyph otherwise.
    @ViewBuilder
    private var answerView: some View {
        if strokes.isEmpty {
            Text(info.literal)
                .font(.system(size: 160))
        } else {
            StrokeOrderAnimationView(strokes: strokes)
                .padding(28)
        }
    }

    // Correct / not quite over the answer, or why Check is unavailable over the canvas.
    @ViewBuilder
    private var verdict: some View {
        if case .answered(let correct, let misreading) = phase {
            Label(
                correct ? "Correct" : (misreading.map { "Looked like \($0)" } ?? "Not quite"),
                systemImage: correct ? "checkmark.circle.fill" : "xmark.circle.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(correct ? .green : .orange)
        } else if let recognizerError {
            Text(recognizerError)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
        }
    }

    // Undo, clear, show answer and check while writing; Try Again once answered.
    @ViewBuilder
    private var buttons: some View {
        switch phase {
        case .writing:
            HStack(spacing: 12) {
                Button {
                    var remaining = drawing.strokes
                    _ = remaining.popLast()
                    drawing = PKDrawing(strokes: remaining)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .accessibilityLabel("Undo Stroke")
                .disabled(drawing.strokes.isEmpty)
                Button {
                    drawing = PKDrawing()
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Clear")
                .disabled(drawing.strokes.isEmpty)
                Button {
                    phase = .answered(correct: false, misreading: nil)
                } label: {
                    Image(systemName: "eye")
                }
                .accessibilityLabel("Show Answer")
                Spacer()
                Button(action: check) {
                    Label("Check", systemImage: "checkmark")
                }
                .buttonStyle(.borderedProminent)
                .disabled(drawing.strokes.isEmpty || recognizer == nil)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        case .answered:
            Button {
                drawing = PKDrawing()
                phase = .writing
            } label: {
                Label("Try Again", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    // Loads the handwriting model once; without it Check stays disabled and the reason shows on the board.
    private func loadRecognizer() {
        guard recognizer == nil else { return }
        do {
            recognizer = try HandwritingRecognition.loadRecognizer(canvasSize: canvasSize)
        } catch {
            AppLog.error(.dictionary, "kanji writing: handwriting model unavailable — \(error.localizedDescription)")
            recognizerError = error.localizedDescription
        }
    }

    // Judges the drawing against this kanji and shows the stroke order with the verdict.
    private func check() {
        guard let recognizer else { return }
        let guesses = HandwritingRecognition.classify(drawing, with: recognizer, canvasSize: canvasSize, maxResults: 10)
            .map(\.character)
        let correct = KanjiWritingJudge.accepts(info.literal, rankedGuesses: guesses)
        phase = .answered(
            correct: correct,
            misreading: correct ? nil : KanjiWritingJudge.misreading(of: info.literal, rankedGuesses: guesses)
        )
    }
}
