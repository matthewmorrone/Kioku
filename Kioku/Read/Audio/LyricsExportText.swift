import Foundation

// A song's lyrics as plain text to share or print: each sung line with its furigana written after
// each kanji run in brackets (歌詞(かし)), then the line's translation when one has been made, a blank
// line between. Instrumental ♪ cues are left out. Built from the lyrics view's own inputs, so it shows
// the same readings and translations the screen does (translations come from the caller's
// displayedTranslation, never worked out again here).
nonisolated enum LyricsExportText {
    // The export for `cues`, whose places in `noteText` are `cueRanges` (as the lyrics view resolves
    // them); a cue with no place uses its own text without furigana. `furigana` and `furiganaLength`
    // are keyed by note location, the start of each kanji run. `translation` gives a cue's translation by index.
    static func make(
        cues: [SubtitleCue],
        cueRanges: [NSRange?],
        noteText: String,
        furigana: [Int: String],
        furiganaLength: [Int: Int],
        translation: (Int) -> String?
    ) -> String {
        let note = noteText as NSString
        var blocks: [String] = []
        for (index, cue) in cues.enumerated() {
            guard SubtitleParser.isNonSpeechCue(cue.text) == false else { continue }
            let range = index < cueRanges.count ? cueRanges[index] : nil
            let line: String
            if let range, NSMaxRange(range) <= note.length {
                line = annotated(note, range: range, furigana: furigana, furiganaLength: furiganaLength)
            } else {
                line = cue.text
            }
            var block = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let english = translation(index)?.trimmingCharacters(in: .whitespacesAndNewlines), english.isEmpty == false {
                block += "\n" + english
            }
            blocks.append(block)
        }
        return blocks.joined(separator: "\n\n")
    }

    // The note text in `range` with each kanji run's reading added after it in brackets.
    private static func annotated(_ note: NSString, range: NSRange, furigana: [Int: String], furiganaLength: [Int: Int]) -> String {
        let runs = furigana.keys
            .filter { $0 >= range.location && $0 < NSMaxRange(range) }
            .sorted()
        var result = ""
        var cursor = range.location
        for start in runs {
            guard start >= cursor, let reading = furigana[start], reading.isEmpty == false else { continue }
            let length = min(furiganaLength[start] ?? 0, NSMaxRange(range) - start)
            guard length > 0 else { continue }
            result += note.substring(with: NSRange(location: cursor, length: start - cursor))
            result += note.substring(with: NSRange(location: start, length: length)) + "(" + reading + ")"
            cursor = start + length
        }
        result += note.substring(with: NSRange(location: cursor, length: NSMaxRange(range) - cursor))
        return result
    }
}
