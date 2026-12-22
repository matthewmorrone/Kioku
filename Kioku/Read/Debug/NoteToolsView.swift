import SwiftUI

// The Read tab's debug menu sheet: tools that change the open note's text. Layout: a list with one row
// per tool, each pushing its own screen, and Done in the toolbar on every one of them.
struct NoteToolsView: View {
    let text: String
    // nil while the open note hasn't been saved yet.
    let openNoteID: UUID?
    let notes: [Note]
    // Whether the dictionary is loaded, which the furigana search reads words and readings from.
    let canFindFurigana: Bool
    let findFurigana: (String) async -> [ParenthesizedFurigana]
    let applyFurigana: ([ParenthesizedFurigana], String) async -> Bool
    let applyRegex: ([RegexNoteMatches]) -> Int
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            List {
                NavigationLink {
                    RegexReplaceView(text: text, openNoteID: openNoteID, notes: notes, onApply: applyRegex)
                        .toolbar { doneButton }
                } label: {
                    Label("Regex Replace", systemImage: "text.magnifyingglass")
                }
                NavigationLink {
                    ParenthesizedFuriganaView(
                        text: text, isReady: canFindFurigana, find: findFurigana, onApply: applyFurigana
                    )
                    .toolbar { doneButton }
                } label: {
                    Label("Parentheses to Furigana", systemImage: "parentheses")
                }
            }
            .toolbar { doneButton }
        }
        .themedTint()
    }

    // Closes the whole sheet, from the menu or from inside a tool.
    private var doneButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done", action: onDone)
        }
    }
}
