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
    // Answered their way to Learned, so what is left is recalling them from the English.
    let toMaster: [NoteWord]
    // Learned because the user said so, by sorting or by hand. Taken at their word and never quizzed.
    let known: [NoteWord]
    let mastered: [NoteWord]

    // How many words one study session takes. Sessions draw the first words still to learn, so the
    // same few come back until they are learned and the next ones move up; words to master fill in
    // once those run out.
    static let batchSize = 10

    // Splits the note's words by their stage, keeping the note's order in each group.
    // `hasEarnedLearned` tells a word answered to Learned from one the user marked so.
    init(
        words: [NoteWord],
        stage: (Int64) -> MasteryStage,
        isReviewed: (Int64) -> Bool,
        hasEarnedLearned: (Int64) -> Bool
    ) {
        var unsorted: [NoteWord] = []
        var toLearn: [NoteWord] = []
        var toMaster: [NoteWord] = []
        var known: [NoteWord] = []
        var mastered: [NoteWord] = []
        for word in words {
            switch stage(word.id) {
            case .mastered: mastered.append(word)
            case .learned:
                if hasEarnedLearned(word.id) { toMaster.append(word) } else { known.append(word) }
            case .learning: toLearn.append(word)
            case .new:
                if isReviewed(word.id) { toLearn.append(word) } else { unsorted.append(word) }
            }
        }
        self.unsorted = unsorted
        self.toLearn = toLearn
        self.toMaster = toMaster
        self.known = known
        self.mastered = mastered
    }

    // Every word at Learned or beyond, however it got there.
    var knownCount: Int { toMaster.count + known.count + mastered.count }

    var total: Int { unsorted.count + toLearn.count + knownCount }

    // Sorting comes first, since studying only makes sense once the unknown words are known to be so.
    var nextStep: NoteLearnStep {
        if unsorted.isEmpty == false { return .sort }
        return studyBatch.isEmpty ? .done : .study
    }

    // The words the next study session covers.
    var studyBatch: [NoteWord] { Array((toLearn + toMaster).prefix(Self.batchSize)) }
}
