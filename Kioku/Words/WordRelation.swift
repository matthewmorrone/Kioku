// How a neighbouring word relates to the word it neighbours: what the neighbour is to it
// (.hyponym means the neighbour is a kind of the word, .hypernym that the word is a kind of it).
nonisolated enum WordRelation: Equatable, Sendable {
    case synonym, opposite, hyponym, hypernym, similar, part, whole, seeAlso, relatedForm, sibling, containsWord

    // The badge shown on a Related Words row.
    var label: String {
        switch self {
        case .synonym: return "Synonym"
        case .opposite: return "Opposite"
        case .hyponym: return "Hyponym"
        case .hypernym: return "Hypernym"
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
        case .synonym, .similar, .hyponym, .hypernym, .seeAlso, .relatedForm, .containsWord: return true
        case .opposite, .sibling, .part, .whole: return false
        }
    }
}
