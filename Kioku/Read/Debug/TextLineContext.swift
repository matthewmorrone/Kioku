import Foundation

// Where an edit sits in a text, for listing it in a preview: its 1-based line number and what is on
// the line(s) around it.
nonisolated struct TextLineContext: Equatable, Sendable {
    let lineNumber: Int
    let before: String
    let after: String

    // The context of each of `ranges` (UTF-16, in ascending order) in `text`. Walks the text once, so
    // listing a few thousand matches in a long note stays quick.
    static func contexts(for ranges: [NSRange], in text: String) -> [TextLineContext] {
        let ns = text as NSString
        var lineNumber = 1
        var lineStart = 0
        return ranges.map { range in
            var nextLine = NSMaxRange(ns.lineRange(for: NSRange(location: lineStart, length: 0)))
            while nextLine <= range.location, nextLine > lineStart, endsWithBreak(ns, at: nextLine) {
                lineNumber += 1
                lineStart = nextLine
                nextLine = NSMaxRange(ns.lineRange(for: NSRange(location: lineStart, length: 0)))
            }
            let lastLine = ns.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
            let before = NSRange(location: lineStart, length: range.location - lineStart)
            let after = NSRange(location: NSMaxRange(range), length: NSMaxRange(lastLine) - NSMaxRange(range))
            return TextLineContext(
                lineNumber: lineNumber,
                before: ns.substring(with: before),
                after: ns.substring(with: after).trimmingCharacters(in: .newlines)
            )
        }
    }

    // Whether the line ending at `offset` ends in a line break, so the next line starts there. False at
    // the end of a text whose last line has none.
    private static func endsWithBreak(_ text: NSString, at offset: Int) -> Bool {
        guard offset > 0, let scalar = Unicode.Scalar(text.character(at: offset - 1)) else { return false }
        return CharacterSet.newlines.contains(scalar)
    }
}
