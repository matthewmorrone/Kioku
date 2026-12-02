import SwiftUI

// Attaches the two reactions to the saved-word and Custom Word lists as one modifier, observing the
// stores here instead of in ContentView so a change re-evaluates only this modifier, not every tab.
struct ContentWordHooks: ViewModifier {
    @ObservedObject var wordsStore: WordsStore
    @ObservedObject var customWordStore: CustomWordStore
    // Called with the new Custom Word list after any change to it.
    let onCustomWordsChanged: ([CustomWord]) -> Void
    // Called after any change to the saved words.
    let onSavedWordsChanged: () -> Void

    // Wraps the content with the two change observers.
    func body(content: Content) -> some View {
        content
            .onChange(of: customWordStore.words) { _, words in onCustomWordsChanged(words) }
            .onChange(of: wordsStore.words) { _, _ in onSavedWordsChanged() }
    }
}
