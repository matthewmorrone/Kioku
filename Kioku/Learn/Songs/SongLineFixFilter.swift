import Foundation

// Holds back suggested fixes that would undo a reading the user chose by hand. Songs often give a word a
// reading of their own (運命 sung さだめ), and a model takes one for a wrong reading, or for a typo of the
// word usually read that way.
enum SongLineFixFilter {
    // Whether `fix`, for the note line at `lineRange`, would replace a word the user gave its reading, or
    // that reading. A fix that leaves the word as it is and changes something beside it doesn't count.
    // A typo fix is let through when the word isn't one the dictionary has (`isWord`): 弧独 given the
    // reading こどく is still a typo.
    static func contradictsChosenReading(
        _ fix: SongLineFix, inLine lineRange: NSRange, of snapshot: NoteReadingSnapshot, isWord: (String) -> Bool
    ) -> Bool {
        guard fix.kind != .split else { return false }
        let text = snapshot.text as NSString
        guard lineRange.location != NSNotFound, NSMaxRange(lineRange) <= text.length else { return false }
        // The occurrence the fix would change (ReadView.applyBreakdownFix).
        let found = text.range(of: fix.originalSurface, range: lineRange)
        guard found.location != NSNotFound else { return false }
        return snapshot.chosenReadings.contains { chosen in
            guard NSIntersectionRange(chosen.range, found).length > 0 else { return false }
            let written = text.substring(with: chosen.range)
            switch fix.kind {
            case .reading: return fix.replacement.contains("\(written)[\(chosen.reading)]") == false
            case .typo: return fix.replacement.contains(written) == false && isWord(chosen.word)
            case .split: return false
            }
        }
    }
}
