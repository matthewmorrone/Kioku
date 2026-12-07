// How a neighbouring word relates to the word it neighbours: what the neighbour is to it
// (.narrower means the neighbour is a kind of the word).
nonisolated enum WordRelation: Equatable, Sendable {
    case synonym, opposite, narrower, broader, similar, part, whole, seeAlso, relatedForm, sibling, containsWord

    // The badge shown on a Related Words row.
    var label: String {
        switch self {
        case .synonym: return "Synonym"
        case .opposite: return "Opposite"
        case .narrower: return "Narrower"
        case .broader: return "Broader"
        case .similar: return "Similar"
        case .part: return "Part"
        case .whole: return "Whole"
        case .seeAlso: return "See also"
        case .relatedForm: return "Related form"
        case .sibling: return "Sibling"
        case .containsWord: return "Contains this word"
        }
    }

    // Whether the neighbour could pass for a right answer when the word is asked for, which rules it
    // out as a wrong answer in a quiz. Opposites, siblings and parts are tempting and plainly wrong.
    var couldAnswerForTheWord: Bool {
        switch self {
        case .synonym, .similar, .narrower, .broader, .seeAlso, .relatedForm, .containsWord: return true
        case .opposite, .sibling, .part, .whole: return false
        }
    }
}
