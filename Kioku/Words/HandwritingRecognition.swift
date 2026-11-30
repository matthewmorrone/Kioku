import Foundation
import PencilKit
import Zinnia_Swift

// The one path from a PencilKit drawing to Zinnia's ranked candidates, shared by the search pad
// (HandwritingInputView) and kanji writing practice (KanjiWritingPracticeView) so both read a
// drawing the same way.
enum HandwritingRecognition {
    // Loads the bundled Tegaki Japanese model for a canvas of `canvasSize`.
    static func loadRecognizer(canvasSize: CGSize) throws -> Recognizer {
        guard let url = Bundle.main.url(forResource: "handwriting-ja", withExtension: "model") else {
            throw HandwritingModelLoadError.modelMissing
        }
        do {
            return try Recognizer(modelURL: url, canvasSize: Recognizer.Size(cgSize: canvasSize))
        } catch {
            throw HandwritingModelLoadError.modelUnreadable(error.localizedDescription)
        }
    }

    // Ranks the characters `drawing` could be, best first. Each stroke is down-sampled to at most
    // 30 points: Zinnia reads the shape, not PencilKit's fine bezier detail.
    static func classify(
        _ drawing: PKDrawing,
        with recognizer: Recognizer,
        canvasSize: CGSize,
        maxResults: Int = 20
    ) -> [Recognizer.Result] {
        recognizer.canvasSize = Recognizer.Size(cgSize: canvasSize)
        var strokes: [Stroke] = []
        for pkStroke in drawing.strokes {
            let path = pkStroke.path
            let count = path.count
            guard count > 0 else { continue }
            var stroke = Stroke()
            let sampleCount = min(max(count, 4), 30)
            for i in 0..<sampleCount {
                let t = Double(i) / Double(max(sampleCount - 1, 1))
                let index = Int(Double(count - 1) * t)
                stroke.add(point: path.interpolatedLocation(at: CGFloat(index)))
            }
            strokes.append(stroke)
        }
        return recognizer.classify(strokes: strokes, maxResults: maxResults)
    }
}
