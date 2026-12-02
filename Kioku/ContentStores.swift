import Combine
import SwiftUI

// The shared stores ContentView creates once and injects into every tab. Held in one ObservableObject
// that never publishes, so ContentView owns the stores without observing them: a save to notes, words,
// history or kanji re-renders only the views that read that store, not the root that would rebuild all
// five tabs. Anything at the root that must react to a store change observes it in its own modifier
// (SpotlightHooks, CustomWordHooks).
final class ContentStores: ObservableObject {
    let notes = NotesStore()
    let words = WordsStore()
    let savedKanji = SavedKanjiStore()
    let wordLists = WordListsStore()
    let history = HistoryStore()
    let songBreakdowns = SongBreakdownStore()
    let customWords = CustomWordStore()
}
