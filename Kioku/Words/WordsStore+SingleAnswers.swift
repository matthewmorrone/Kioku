import Foundation

// Recording an answer from the activities that ask one kind of question at a time, or don't say which.
extension WordsStore {
    // Records a correct answer for at most one direction.
    func recordCorrect(for id: Int64, direction: QuestionDirection? = nil, hasKanjiForm: Bool? = nil) {
        recordCorrect(for: id, directions: direction.map { [$0] } ?? [], hasKanjiForm: hasKanjiForm)
    }

    // Records an "again" answer for at most one direction.
    func recordAgain(for id: Int64, direction: QuestionDirection? = nil, hasKanjiForm: Bool? = nil) {
        recordAgain(for: id, directions: direction.map { [$0] } ?? [], hasKanjiForm: hasKanjiForm)
    }
}
