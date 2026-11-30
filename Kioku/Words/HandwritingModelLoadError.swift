import Foundation

// Why the bundled handwriting model could not be loaded (HandwritingRecognition.loadRecognizer);
// the message is shown where the candidates or the Check button would be.
enum HandwritingModelLoadError: LocalizedError {
    case modelMissing
    case modelUnreadable(String)

    var errorDescription: String? {
        switch self {
        case .modelMissing:
            return "Handwriting model not found in app bundle. See data-manifest.json for the Tegaki download command."
        case .modelUnreadable(let reason):
            return "Could not load handwriting model: \(reason)"
        }
    }
}
