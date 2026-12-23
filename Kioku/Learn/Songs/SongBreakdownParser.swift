import Foundation

// Parses the markdown produced by the song-breakdown prompt into a list of SongLine values.
// Tolerant of whitespace, blank lines, alternate dash characters, and minor formatting drift.
// Splits on markdown horizontal rules (---, ***, ___) and parses each section independently;
// sections without a recognizable "**Line N:**" header are skipped (covers title blocks,
// model preambles, trailing notes, etc.).
//
// `nonisolated` + Sendable: the streaming services re-parse from URLSession's delivery
// context, off the main actor. The parser holds no state, so this is safe by construction.
nonisolated final class SongBreakdownParser: Sendable {

    // Returns the parsed lines or throws when no section yielded a recognizable header.
    // Caller wraps these in a SongBreakdown with hash/date/provider metadata.
    func parse(markdown: String) throws -> [SongLine] {
        let sections = splitSections(markdown)
        var parsed: [SongLine] = []
        for section in sections {
            if let line = parseSection(section) {
                parsed.append(line)
            }
        }
        guard parsed.isEmpty == false else {
            throw SongBreakdownParseError.noLinesParsed
        }
        return parsed
    }

    // Non-throwing variant for a response that is still streaming in. The last section is
    // usually incomplete (a header with no bullets yet, or a bullet cut mid-word); it is
    // returned as-is so the UI can fill the card progressively, and the next call with more
    // text simply replaces it. Empty when no header has arrived yet.
    func parsePartial(markdown: String) -> [SongLine] {
        splitSections(markdown).compactMap { parseSection($0) }
    }

    // Splits the input into one section per line-header so each section can be parsed
    // independently. Two split signals are honoured:
    //   1. Markdown horizontal rules (---, ***, ___) on their own line — these always start
    //      a fresh section.
    //   2. A `**Line N:` header — when we encounter one while the current section already
    //      holds a header, we split there too. This is the load-bearing case: models
    //      frequently omit horizontal rules and just stack `**Line N:**` blocks one after
    //      another, and without this implicit boundary every line after the first would
    //      leak into Line 1's grammar-note tail.
    private func splitSections(_ markdown: String) -> [String] {
        let lines = markdown.components(separatedBy: "\n")
        var sections: [[String]] = [[]]
        var currentHasHeader = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                sections.append([])
                currentHasHeader = false
                continue
            }
            if parseHeader(trimmed) != nil {
                if currentHasHeader {
                    sections.append([])
                }
                currentHasHeader = true
            }
            sections[sections.count - 1].append(line)
        }
        return sections
            .map { $0.joined(separator: "\n") }
            .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    }

    // Parses a section into one SongLine. Returns nil when no header is found in this section.
    // Each non-blank line is classified into header / romaji / bullet / gist / reference /
    // grammar-note; unknown lines accumulate as the grammar note tail.
    private func parseSection(_ section: String) -> SongLine? {
        let rawLines = section.components(separatedBy: "\n")

        var headerIndex: Int? = nil
        var headerOriginal: String? = nil
        var cursor: Int = 0
        for (i, line) in rawLines.enumerated() {
            if let parsed = parseHeader(line) {
                headerIndex = parsed.index
                headerOriginal = parsed.original
                cursor = i + 1
                break
            }
        }
        guard let lineIndex = headerIndex, let original = headerOriginal else {
            return nil
        }
        // A blank line in the source lyrics sometimes comes back as a header with nothing
        // after the colon (`**Line N:**` with no text) rather than being omitted outright —
        // there's nothing to display or narrate for it, and rendering it produces a
        // near-empty SongLineCard (just the "Line N" label over blank space). Drop it here so
        // no consumer downstream (SongLineCard, SongListenScript, the stepper's row list) has
        // to special-case it.
        guard original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            return nil
        }

        var romaji: String? = nil
        var words: [SongWord] = []
        var gist: String? = nil
        var grammarParts: [String] = []
        var reference: LineReference? = nil
        var segmentationNote: String? = nil
        var fixes: [SongLineFix] = []

        for i in cursor..<rawLines.count {
            let raw = rawLines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if let ref = parseReference(trimmed) {
                reference = ref
                continue
            }
            if romaji == nil, let extracted = parseRomajiLine(trimmed) {
                romaji = extracted
                continue
            }
            if let word = parseBullet(trimmed) {
                words.append(word)
                continue
            }
            if let extracted = parseGist(trimmed) {
                gist = extracted
                continue
            }
            if let markup = fixMarkup(trimmed) {
                // A Fix line too malformed to apply is dropped, not shown as grammar text.
                if let fix = SongLineFix(markup: markup), fixes.contains(fix) == false { fixes.append(fix) }
                continue
            }
            if let extracted = parseSegmentationNote(trimmed) {
                segmentationNote = extracted.isEmpty ? nil : SongRomajiMarks.removing(from: extracted)
                continue
            }
            grammarParts.append(trimmed)
        }

        // A vocalization line's gist opens with the `[vocalization]` marker (SongBreakdownPrompt
        // rule 7); lift it into the line's flag so the gist reads clean.
        var isVocalization = false
        if let rawGist = gist, let marked = Self.strippingVocalizationMarker(rawGist) {
            isVocalization = true
            gist = marked.isEmpty ? nil : marked
        }

        let grammarNote: String? = grammarParts.isEmpty
            ? nil
            : grammarParts.joined(separator: " ").trimmingCharacters(in: .whitespaces)

        return SongLine(
            index: lineIndex,
            original: original,
            romaji: romaji,
            words: words,
            gist: gist.map(SongRomajiMarks.removing),
            grammarNote: grammarNote.map(SongRomajiMarks.removing),
            reference: reference,
            isVocalization: isVocalization ? true : nil,
            segmentationNote: segmentationNote,
            fixes: fixes.isEmpty ? nil : fixes,
            spokenGist: gist.flatMap(SongRomajiMarks.spoken),
            spokenGrammarNote: grammarNote.flatMap(SongRomajiMarks.spoken)
        )
    }

    // Returns the gist with a leading `[vocalization]` marker removed, or nil when the gist
    // doesn't open with one. Case-insensitive, tolerant of emphasis around the brackets.
    private static func strippingVocalizationMarker(_ gist: String) -> String? {
        let pattern = #"^\*{0,2}\[\s*vocali[sz]ation\s*\]\*{0,2}\s*[:—–-]?\s*"#
        guard let range = gist.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return String(gist[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    // Parses "**Line N: <original>**" → (N, <original>). Tolerates `**Line N:** <original>` too,
    // surrounding whitespace, and missing trailing markers.
    private func parseHeader(_ raw: String) -> (index: Int, original: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let prefix = "**Line "
        guard trimmed.hasPrefix(prefix) else { return nil }
        let afterPrefix = trimmed.dropFirst(prefix.count)
        guard let colonIdx = afterPrefix.firstIndex(of: ":") else { return nil }
        let numberStr = String(afterPrefix[..<colonIdx]).trimmingCharacters(in: .whitespaces)
        guard let parsedIndex = Int(numberStr) else { return nil }
        var rest = String(afterPrefix[afterPrefix.index(after: colonIdx)...])
            .trimmingCharacters(in: .whitespaces)
        // Some variants close the bold immediately after the colon: `**Line N:** original`
        if rest.hasPrefix("**") {
            rest = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        if rest.hasSuffix("**") {
            rest = String(rest.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        return (parsedIndex, rest)
    }

    // Accepts a single-asterisk italic line like `*kimi no namae wo yonda*`. Rejects bold
    // (`**...**`) so `**Gist:**` lines and the header don't get pulled in.
    private func parseRomajiLine(_ raw: String) -> String? {
        guard raw.count > 2 else { return nil }
        guard raw.hasPrefix("*"), raw.hasSuffix("*") else { return nil }
        guard raw.hasPrefix("**") == false, raw.hasSuffix("**") == false else { return nil }
        let inner = String(raw.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        return inner.isEmpty ? nil : inner
    }

    // Parses one bullet `- **<surface>** (<sungRomaji>) — <definition>`. Tolerates `*` bullet,
    // missing parens or em-dash, and en-dash / double-hyphen alternates.
    private func parseBullet(_ raw: String) -> SongWord? {
        let bulletPrefixes = ["- ", "* ", "• "]
        var content = raw
        var matched = false
        for prefix in bulletPrefixes {
            if content.hasPrefix(prefix) {
                content = String(content.dropFirst(prefix.count))
                matched = true
                break
            }
        }
        guard matched else { return nil }

        guard let split = splitBulletSurface(content) else { return nil }
        let surface = split.surface
        let afterSurface = split.rest

        var sungRomaji = ""
        var remainder = afterSurface
        if remainder.hasPrefix("(") {
            if let endParen = remainder.firstIndex(of: ")") {
                sungRomaji = String(remainder[remainder.index(after: remainder.startIndex)..<endParen])
                    .trimmingCharacters(in: .whitespaces)
                remainder = String(remainder[remainder.index(after: endParen)...])
                    .trimmingCharacters(in: .whitespaces)
            }
        }

        // Optional bracketed tag: `[particle]` / `[vocalization]` (SongBreakdownPrompt rule 7,
        // read by SongWordVisibility), or a form tag like `[past]` that cached breakdowns carry
        // and the model emits now and then; lifting it out keeps it from leaking into the
        // definition.
        // Must come before the dash strip below, since the tag sits between the romaji
        // parenthetical and the separator dash.
        var grammarTag: String? = nil
        if remainder.hasPrefix("[") {
            if let endBracket = remainder.firstIndex(of: "]") {
                let tag = String(remainder[remainder.index(after: remainder.startIndex)..<endBracket])
                    .trimmingCharacters(in: .whitespaces)
                grammarTag = tag.isEmpty ? nil : tag
                remainder = String(remainder[remainder.index(after: endBracket)...])
                    .trimmingCharacters(in: .whitespaces)
            }
        }

        // Strip an optional separator dash between the romaji and the definition.
        // Order matters: longer alternatives must precede their substrings.
        let dashAlternates: [String] = ["—", "–", "--", "-", ":"]
        for dash in dashAlternates {
            if remainder.hasPrefix(dash) {
                remainder = String(remainder.dropFirst(dash.count))
                    .trimmingCharacters(in: .whitespaces)
                break
            }
        }

        let spokenDefinition = SongRomajiMarks.spoken(remainder)
        remainder = SongRomajiMarks.removing(from: remainder)

        // A model that writes `- **ほど** — (hodo)` puts the romaji where the gloss belongs. The
        // romaji is not a meaning, so it fills the romaji slot and the definition stays empty.
        if sungRomaji.isEmpty, remainder.hasPrefix("("), remainder.hasSuffix(")") {
            let inner = String(remainder.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            if inner.isEmpty == false, inner.count <= surface.count * 3, inner.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || $0 == " " || $0 == "-" || $0 == "'") }) {
                return SongWord(surface: surface, sungRomaji: inner, definition: "", grammarTag: grammarTag)
            }
        }

        return SongWord(surface: surface, sungRomaji: sungRomaji, definition: remainder, grammarTag: grammarTag, spokenDefinition: spokenDefinition)
    }

    // Splits a bullet body into its headword and the rest. The prompt asks for `**surface**`,
    // but models sometimes emit `*surface*` or a bare `surface (romaji) — definition`; without
    // accepting those, every word falls through to the grammar-note tail and the whole
    // vocabulary list renders as one run-on "Pattern to Bank" paragraph. A bare surface must
    // contain non-ASCII text (the Japanese word) so English prose bullets in a pattern note
    // are not mistaken for vocabulary.
    private func splitBulletSurface(_ content: String) -> (surface: String, rest: String)? {
        for marker in ["**", "*"] where content.hasPrefix(marker) {
            let afterOpen = content.dropFirst(marker.count)
            guard let closeRange = afterOpen.range(of: marker) else { return nil }
            let surface = String(afterOpen[..<closeRange.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            let rest = String(afterOpen[closeRange.upperBound...])
                .trimmingCharacters(in: .whitespaces)
            return surface.isEmpty ? nil : (surface, rest)
        }
        // Bare surface ends at the first space, romaji paren, grammar tag, or separator dash.
        let stops: Set<Character> = [" ", "(", "（", "[", "—", "–", ":"]
        let end = content.firstIndex(where: { stops.contains($0) }) ?? content.endIndex
        let surface = String(content[..<end])
        guard surface.isEmpty == false, surface.unicodeScalars.contains(where: { $0.isASCII == false }) else {
            return nil
        }
        let rest = String(content[end...]).trimmingCharacters(in: .whitespaces)
        return (surface, rest)
    }

    // Recognizes `**Gist:** text`, `**Gist**: text`, or the plain `Gist: text` form.
    private func parseGist(_ raw: String) -> String? {
        let markers = ["**Gist:**", "**Gist**:", "Gist:"]
        for marker in markers {
            if raw.hasPrefix(marker) {
                return String(raw.dropFirst(marker.count))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // Recognizes `**Segmentation:** text` (or `**Segmentation**:` / plain `Segmentation:`) —
    // the model's disagreement with the app's word split (SongBreakdownPrompt rule 12).
    private func parseSegmentationNote(_ raw: String) -> String? {
        for marker in ["**Segmentation:**", "**Segmentation**:", "Segmentation:"] where raw.hasPrefix(marker) {
            return String(raw.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    // The text after a `**Fix:**` marker (`<kind> <original> → <replacement>`); nil for any other line.
    private func fixMarkup(_ raw: String) -> String? {
        for marker in ["**Fix:**", "**Fix**:", "Fix:"] where raw.hasPrefix(marker) {
            return String(raw.dropFirst(marker.count))
        }
        return nil
    }

    // Recognizes "= line N" and "Parallel to line N with substitution: X → Y".
    // Strips bold/italic markers so emphasized variants still match.
    private func parseReference(_ raw: String) -> LineReference? {
        let stripped = raw.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespaces)
        if let n = parseSameAsLine(stripped) {
            return .sameAsLine(n)
        }
        if let parallel = parseParallelTo(stripped) {
            return parallel
        }
        return nil
    }

    // Matches "= line N" / "=line N" / "Same as line N" and returns the referenced index.
    private func parseSameAsLine(_ stripped: String) -> Int? {
        let lower = stripped.lowercased()
        let prefixes = ["= line ", "=line ", "same as line "]
        for p in prefixes {
            guard lower.hasPrefix(p) else { continue }
            let rest = stripped.dropFirst(p.count)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
            let digits = rest.prefix(while: { $0.isNumber })
            if let n = Int(digits) {
                return n
            }
        }
        return nil
    }

    // Matches "Parallel to line N" with optional "with substitution: X → Y" tail and returns
    // the referenced index plus the substitution clause (empty when omitted).
    private func parseParallelTo(_ stripped: String) -> LineReference? {
        let lower = stripped.lowercased()
        let prefix = "parallel to line "
        guard lower.hasPrefix(prefix) else { return nil }
        let rest = stripped.dropFirst(prefix.count)
        let digits = String(rest.prefix(while: { $0.isNumber }))
        guard let n = Int(digits) else { return nil }
        let afterDigits = String(rest.dropFirst(digits.count))
        if let range = afterDigits.range(of: "substitution:", options: .caseInsensitive) {
            let sub = String(afterDigits[range.upperBound...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
            return .parallelTo(line: n, substitution: sub)
        }
        return .parallelTo(line: n, substitution: "")
    }
}

// Surfaces parser failures distinctly so the UI can decide how to react: a refusal or
// completely-different-shape response throws `noLinesParsed`, which we show alongside the
// raw text in a debug overlay.
enum SongBreakdownParseError: LocalizedError {
    case noLinesParsed
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .noLinesParsed:
            return "No song lines could be parsed from the response."
        case .unexpected(let message):
            return "Unexpected breakdown format: \(message)"
        }
    }
}
