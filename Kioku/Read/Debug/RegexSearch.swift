import Foundation

// Everything the Regex Replace preview depends on; the search reruns when any of it changes.
nonisolated struct RegexSearch: Equatable, Sendable {
    var pattern: String
    var template: String
    var sources: [RegexSearchSource]

    // Searches every source, off the main thread, and returns the notes with matches. Throws when the
    // pattern is invalid. Cancelling the calling task stops the search.
    @concurrent
    func run() async throws -> [RegexNoteMatches] {
        var result: [RegexNoteMatches] = []
        for source in sources where Task.isCancelled == false {
            let found = try RegexReplacement.find(pattern: pattern, template: template, in: source.text)
            guard found.matchCount > 0 else { continue }
            result.append(RegexNoteMatches(
                noteID: source.noteID,
                isOpenNote: source.isOpenNote,
                title: source.title,
                text: source.text,
                matchCount: found.matchCount,
                changes: found.changes,
                contexts: TextLineContext.contexts(for: found.changes.map(\.range), in: source.text)
            ))
        }
        return result
    }
}

// A note's text to search.
nonisolated struct RegexSearchSource: Equatable, Sendable {
    let noteID: UUID
    let isOpenNote: Bool
    let title: String
    let text: String
}
