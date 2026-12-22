import Foundation

// One assembled question: a prompt, the shuffled options (including the correct one), and which
// option is correct. Options are plain strings so comparison and feedback colouring are trivial.
// A card's questions follow one another in the quiz and share its word.
struct MultipleChoiceQuestion {
    // The word's entry id, shared by both questions of a card.
    let entryID: Int64
    let prompt: String
    // What is shown with the prompt: the reading, once the card has asked for it.
    let shown: String?
    var options: [String]
    let correct: String
    // Which kinds of question a right answer counts for, so answering feeds each one's own evidence
    // in WordsStore (see StudyCardPlan).
    let credits: [QuestionDirection]
    // Carried from the source item so answering can tell WordsStore which promotion bar applies.
    let hasKanjiForm: Bool
    // Which side of the word the options are written on, and every answer that would have been
    // accepted — both needed by the on-device refinement pass, which has to know what kind of
    // option it's writing and must never offer a second correct one.
    let answerField: StudyField
    let acceptedAnswers: [String]
    // The wider set of pool options this question's distractors were drawn from, kept so the
    // model can re-pick from the same shortlist rather than being handed only the heuristic's
    // three. Capped: the on-device context window is small and a long list degrades its answer.
    let candidatePool: [String]

    // The wrong answers currently on offer — what a refinement pass replaces, and what it falls
    // back to when the model returns too few usable options.
    var distractors: [String] { options.filter { $0 != correct } }
}
