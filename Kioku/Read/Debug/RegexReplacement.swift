import Foundation

// The matching half of the debug menu's Regex Replace: finds a pattern in a note's text and works out
// each match's replacement, without changing anything. ^ and $ match at every line, since a note is
// read line by line.
nonisolated enum RegexReplacement {
    // Every match of `pattern` in `text`, with `template` filled in per match ($1 is the first capture
    // group, $0 the whole match, \n a line break). Throws when the pattern is invalid. Stops early,
    // with whatever it has, when the calling task is cancelled, so a slow pattern doesn't outlive the
    // keystroke that replaced it.
    static func find(pattern: String, template: String, in text: String) throws -> RegexReplacementResult {
        guard pattern.isEmpty == false else { return RegexReplacementResult() }
        let expression = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        let template = expandingEscapes(in: template)
        let ns = text as NSString
        var result = RegexReplacementResult()
        let whole = NSRange(location: 0, length: ns.length)
        expression.enumerateMatches(in: text, options: [.reportProgress], range: whole) { match, _, stop in
            if Task.isCancelled {
                stop.pointee = true
                return
            }
            // Progress callbacks carry no match.
            guard let match, match.range.location != NSNotFound else { return }
            result.matchCount += 1
            let original = ns.substring(with: match.range)
            let replacement = expression.replacementString(for: match, in: text, offset: 0, template: template)
            guard replacement != original else { return }
            result.changes.append(TextConversion(
                range: match.range, original: original, replacement: replacement, source: .regex
            ))
        }
        return result
    }

    // Turns \n and \t in a typed replacement into the characters they name. NSRegularExpression's
    // template would drop the backslash and insert the letter. Other escapes (\$, \\) are its own and
    // pass through.
    static func expandingEscapes(in template: String) -> String {
        var result = ""
        var isEscaped = false
        for character in template {
            if isEscaped {
                switch character {
                case "n": result.append("\n")
                case "t": result.append("\t")
                default: result.append("\\"); result.append(character)
                }
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else {
                result.append(character)
            }
        }
        if isEscaped { result.append("\\\\") }
        return result
    }
}
