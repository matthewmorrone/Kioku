import Foundation

// One reading written in parentheses after a word (刃(やいば)), found by ParenthesizedFuriganaFinder
// and awaiting the user's choice in ParenthesizedFuriganaView. All offsets are UTF-16 in the note text
// it was found in.
nonisolated struct ParenthesizedFurigana: Identifiable, Equatable, Sendable {
    // Location of the opening parenthesis, unique in the note.
    let id: Int
    // The parenthesised stretches to remove. More than one when each kanji of a word carries its own
    // reading (漢(かん)字(じ)).
    let removals: [NSRange]
    // The kanji runs the reading belongs to, each with its part of it: 食べる(たべる) gives 食 → た.
    let runs: [ParenthesizedFuriganaRun]
    // The words the reading covers, in the breakdown's reading markup (食[た]べる), for display.
    let markup: String
    // Whether the dictionary lists this reading for the word. One it doesn't list may be the writer's
    // own (運命(さだめ)) or a backing vocal, so it isn't accepted until the user says so.
    let isListed: Bool
}

// A kanji run and the reading that goes over it. `length` is the run's own length, without any
// parentheses inside it; `location` is where it starts.
nonisolated struct ParenthesizedFuriganaRun: Equatable, Sendable {
    var location: Int
    var length: Int
    var reading: String
}
