import Foundation

// Renders the Read tab's segmentation of a note as the breakdown request's "Segmentation"
// section (SongBreakdownPrompt rule 12), so the model's word bullets follow the app's word
// boundaries and readings instead of its own — the breakdown's word list then lines up with
// the words the user taps on the page. One row per non-blank note line, numbered the way the
// prompt numbers lines: `Line 3: 夢[ゆめ] | を | 見[み]た`, a reading in brackets right after the
// kanji run it covers. Words whose reading the user set by hand are listed again at the end.
enum SongBreakdownSegmentation {

    // The section body, or "" when the snapshot carries no segmentation for its text — the
    // request then goes out without a Segmentation section and the model segments on its own.
    static func section(from snapshot: NoteReadingSnapshot) -> String {
        guard snapshot.isUsable(for: snapshot.text) else { return "" }
        var rows: [String] = []
        var lineNumber = 0
        var lineStart = 0
        // Any newline character ends a line (U+2028 included), matching the lyrics the prompt
        // sends (LyricLineBreaks); each is one UTF-16 unit, so lineStart stays exact.
        for line in snapshot.text.components(separatedBy: .newlines) {
            let lineRange = NSRange(location: lineStart, length: line.utf16.count)
            lineStart += line.utf16.count + 1
            guard line.trimmingCharacters(in: .whitespaces).isEmpty == false else { continue }
            lineNumber += 1
            rows.append("Line \(lineNumber): " + segments(in: lineRange, of: snapshot).joined(separator: " | "))
        }
        let chosen = chosenReadings(in: snapshot)
        if chosen.isEmpty == false { rows.append("Chosen readings: " + chosen.joined(separator: ", ")) }
        return rows.joined(separator: "\n")
    }

    // The words whose reading the user set by hand, once each in the rows' own markup, so rule 12 can
    // tell the model they are meant (運命[さだめ]).
    private static func chosenReadings(in snapshot: NoteReadingSnapshot) -> [String] {
        let text = snapshot.text as NSString
        var seen: Set<String> = []
        return snapshot.chosenReadings.map { chosen in
            let segment = snapshot.segmentRanges.lazy.map { NSRange($0, in: snapshot.text) }
                .first { NSLocationInRange(chosen.range.location, $0) }
            return annotated(segment ?? chosen.range, in: text, snapshot: snapshot)
        }
        .filter { seen.insert($0).inserted }
    }

    // The line's segments in order, each with its readings inlined; segments without a letter
    // (whitespace, punctuation like "（") are left out since they aren't words — rule 12 would
    // otherwise make the model gloss them ("open parenthesis").
    private static func segments(in lineRange: NSRange, of snapshot: NoteReadingSnapshot) -> [String] {
        let text = snapshot.text as NSString
        let lineEnd = lineRange.location + lineRange.length
        var words: [String] = []
        for segment in snapshot.segmentRanges {
            let ns = NSRange(segment, in: snapshot.text)
            let start = max(ns.location, lineRange.location)
            let end = min(ns.location + ns.length, lineEnd)
            guard end > start else { continue }
            let word = annotated(NSRange(location: start, length: end - start), in: text, snapshot: snapshot)
            if word.contains(where: \.isLetter) {
                words.append(word.trimmingCharacters(in: .whitespaces))
            }
        }
        return words
    }

    // The segment's surface with each reading inside it written in brackets after its run.
    private static func annotated(_ range: NSRange, in text: NSString, snapshot: NoteReadingSnapshot) -> String {
        let end = range.location + range.length
        let readings = snapshot.furiganaBySegmentLocation
            .filter { $0.key >= range.location && $0.key < end }
            .sorted { $0.key < $1.key }
        var result = ""
        var cursor = range.location
        for (location, reading) in readings {
            let length = snapshot.furiganaLengthBySegmentLocation[location] ?? 0
            let runEnd = min(location + length, end)
            guard location >= cursor, runEnd > location else { continue }
            result += text.substring(with: NSRange(location: cursor, length: runEnd - cursor)) + "[\(reading)]"
            cursor = runEnd
        }
        result += text.substring(with: NSRange(location: cursor, length: end - cursor))
        return result
    }
}
