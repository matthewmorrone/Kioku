import Foundation

// What the Learn page offers next for a note.
nonisolated enum NoteLearnStep: Equatable {
    case sort
    case study
    case done
}

// How far the user is through a note's words: which they know, which they are learning, and which they
// have never said either way about. Counts every word of the note, saved or not, so the total is the
// note's own. Pure, with the stores injected as closures, so the rules are testable on their own.
nonisolated struct NoteLearnProgress {
    // Never marked and never answered: the sorting pass asks about these.
    let unsorted: [NoteWord]
    // Marked Not Learned, or answered in a study session without having reached Learned yet.
    let toLearn: [NoteWord]
    // At the Learned or Mastered stage.
    let known: [NoteWord]

    // How many words one study session takes. Sessions draw the first words still to learn, so the
    // same few come back until they are learned and the next ones move up.
    static let batchSize = 10

    // Splits the note's words by their stage, keeping the note's order in each group.
    init(words: [NoteWord], stage: (Int64) -> MasteryStage, isReviewed: (Int64) -> Bool) {
        var unsorted: [NoteWord] = []
        var toLearn: [NoteWord] = []
        var known: [NoteWord] = []
        for word in words {
            switch stage(word.id) {
            case .learned, .mastered: known.append(word)
            case .learning: toLearn.append(word)
            case .new:
                if isReviewed(word.id) { toLearn.append(word) } else { unsorted.append(word) }
            }
        }
        self.unsorted = unsorted
        self.toLearn = toLearn
        self.known = known
    }

    var total: Int { unsorted.count + toLearn.count + known.count }

    // Sorting comes first, since studying only makes sense once the unknown words are known to be so.
    var nextStep: NoteLearnStep {
        if unsorted.isEmpty == false { return .sort }
        return toLearn.isEmpty ? .done : .study
    }

    // The words the next study session covers.
    var studyBatch: [NoteWord] { Array(toLearn.prefix(Self.batchSize)) }
}
