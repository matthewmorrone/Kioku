import Foundation

// Which activity a scoped session from the Learn page opens into. Cloze is intentionally absent: it is
// sentence-based and has no word-set selection model.
enum CoverageStudyMode: String, CaseIterable, Identifiable {
    case multipleChoice
    case flashcards
    case fillInBlank

    var id: String { rawValue }

    var title: String {
        switch self {
        case .multipleChoice: return "Multiple Choice"
        case .flashcards: return "Flashcards"
        case .fillInBlank: return "Fill in the Blank"
        }
    }

    var systemImage: String {
        switch self {
        case .multipleChoice: return "checklist"
        case .flashcards: return "rectangle.on.rectangle.angled"
        case .fillInBlank: return "square.and.pencil"
        }
    }
}

// A pending scoped-study launch: the exact words to study, the activity to study them in, and the cap
// on the session's length.
struct CoverageLaunch: Identifiable {
    let id = UUID()
    let words: [SavedWord]
    let count: Int
    let mode: CoverageStudyMode
    // True when this is one round of the page's next step, which has another round after it.
    var isRound = false
}

// A resolved set of words awaiting a mode + count choice — either one stage chip's cell, or every
// word for the note regardless of level or stage ("Study All Words").
struct CoverageStudySelection: Identifiable {
    let id = UUID()
    let title: String
    let words: [SavedWord]
}
