import SwiftUI

// The app's lexicon, set once at the root so word pages and quizzes opened from any screen can
// reach word neighbours without each screen passing it down.
extension EnvironmentValues {
    @Entry var sharedLexicon: Lexicon? = nil
}
