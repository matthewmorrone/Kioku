import Foundation

// One question of a card: what is on screen, what is asked for, and which kinds of question a right
// answer counts for.
nonisolated struct StudyCardStep: Equatable {
    let prompt: StudyField
    // A second field already on screen beside the prompt: the reading, once it has been asked or when
    // knowing the answer from it counts too.
    let shown: StudyField?
    let answer: StudyField
    let credits: [QuestionDirection]
}

// Groups the six kinds of question into two cards, so a word takes two cards to master rather than six
// separate questions:
//   reading card: 漢字, asked for its reading, then its meaning (the three recognition kinds)
//   recall card: the English, asked for the reading, then the 漢字 (the three production kinds)
// Both have the same shape: from the prompt to the reading, then from both to the far side. That last
// answer counts from the prompt and from the reading, since both are on screen.
nonisolated enum StudyCardPlan {
    // The next card for a word: the steps it still needs, so a half already answered right isn't asked
    // again. Empty when the session's directions can't ask the word anything. `seed` (the entry id)
    // picks the card for a word with nothing left to clear.
    static func steps(
        seed: Int64,
        selection: DirectionSelection,
        hasKanjiForm: Bool,
        directionStats: [String: DirectionStats] = [:],
        learnedBar: DirectionSelection = LearnedSettings.learnedDirections()
    ) -> [StudyCardStep] {
        let pending = selection.pendingDirections(
            hasKanjiForm: hasKanjiForm, directionStats: directionStats, learnedBar: learnedBar
        )
        let recognition = pending.filter { QuestionDirection.tier1.contains($0) }
        let production = pending.filter { QuestionDirection.tier2.contains($0) }
        let isReview = pending.allSatisfy { (directionStats[$0.rawValue]?.correct ?? 0) > 0 }
        let prefersRecall = isReview && seed.isMultiple(of: 2) == false
        if recognition.isEmpty || (prefersRecall && production.isEmpty == false) {
            return steps(from: .meaning, to: .kanji, covering: production)
        }
        return steps(from: .kanji, to: .meaning, covering: recognition)
    }

    // One card's steps, limited to the directions it has to cover.
    private static func steps(
        from prompt: StudyField, to far: StudyField, covering directions: [QuestionDirection]
    ) -> [StudyCardStep] {
        var steps: [StudyCardStep] = []
        if let toReading = QuestionDirection(prompt: prompt, answer: .kana), directions.contains(toReading) {
            steps.append(StudyCardStep(prompt: prompt, shown: nil, answer: .kana, credits: [toReading]))
        }
        let credits = [
            QuestionDirection(prompt: prompt, answer: far),
            QuestionDirection(prompt: .kana, answer: far),
        ].compactMap { $0 }.filter(directions.contains)
        guard let first = credits.first else { return steps }
        if steps.isEmpty, credits.count == 1 {
            // A single kind left: ask it exactly as it is, with nothing else given away.
            steps.append(StudyCardStep(prompt: first.fields.prompt, shown: nil, answer: far, credits: credits))
        } else {
            steps.append(StudyCardStep(prompt: prompt, shown: .kana, answer: far, credits: credits))
        }
        return steps
    }
}
