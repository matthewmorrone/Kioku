import Foundation

// Parses LRC synced-lyrics files ("[01:23.45]歌詞") into the same SubtitleCues an SRT produces, so a
// song imported with an .lrc gets its line timings at once instead of waiting for alignment. LRC gives
// only start times: each line ends where the next timed line starts. A timestamp with no text marks the
// end of the line before it (an instrumental gap). Metadata tags ([ar:], [ti:]) are skipped, [offset:]
// shifts every line, and enhanced-LRC word stamps (<01:23.45>) are dropped from the text.
nonisolated enum LRCParser {
    // How long the last line is held when nothing follows it to end it.
    private static let lastLineMs = 5_000

    // The file's timed lines as cues, in time order and numbered from 1. Empty when the text holds
    // no timed lines (not an LRC file).
    static func parse(_ content: String) -> [SubtitleCue] {
        var offsetMs = 0
        var stamped: [(startMs: Int, text: String)] = []
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        for rawLine in lines {
            let (stamps, rest, tagOffset) = leadingTags(of: rawLine.trimmingCharacters(in: .whitespaces))
            if let tagOffset { offsetMs = tagOffset }
            guard stamps.isEmpty == false else { continue }
            let text = withoutWordStamps(rest).trimmingCharacters(in: .whitespaces)
            // A line can carry several stamps when it repeats ("[00:12.00][01:30.00]サビ").
            for stamp in stamps { stamped.append((stamp, text)) }
        }
        // A positive [offset:] means the lyrics come earlier, per the format's convention. Sorting by
        // time keeps file order for equal stamps.
        let ordered = stamped
            .map { (startMs: max(0, $0.startMs - offsetMs), text: $0.text) }
            .enumerated()
            .sorted { ($0.element.startMs, $0.offset) < ($1.element.startMs, $1.offset) }
            .map(\.element)
        var cues: [SubtitleCue] = []
        for (position, line) in ordered.enumerated() where line.text.isEmpty == false {
            let next = ordered[(position + 1)...].first { $0.startMs > line.startMs }
            let endMs = next?.startMs ?? line.startMs + lastLineMs
            cues.append(SubtitleCue(index: cues.count + 1, startMs: line.startMs, endMs: endMs, text: line.text))
        }
        return cues
    }

    // The bracketed tags at the start of a line: its time stamps in milliseconds, the text after them,
    // and the [offset:] value when the line is that tag. Other metadata tags yield no stamps.
    private static func leadingTags(of line: String) -> (stamps: [Int], rest: Substring, offsetMs: Int?) {
        var stamps: [Int] = []
        var rest = Substring(line)
        var offsetMs: Int?
        while rest.first == "[", let close = rest.firstIndex(of: "]") {
            let tag = rest[rest.index(after: rest.startIndex)..<close]
            if let ms = milliseconds(fromStamp: tag) {
                stamps.append(ms)
            } else if tag.lowercased().hasPrefix("offset:") {
                offsetMs = Int(tag.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces))
            }
            rest = rest[rest.index(after: close)...]
        }
        return (stamps, rest, offsetMs)
    }

    // "mm:ss", "mm:ss.xx" or "mm:ss.xxx" as milliseconds; nil for anything else (a metadata tag).
    private static func milliseconds(fromStamp stamp: Substring) -> Int? {
        let parts = stamp.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0 else { return nil }
        let secondParts = parts[1].split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let seconds = Int(secondParts[0]), (0..<60).contains(seconds) else { return nil }
        var fractionMs = 0
        if secondParts.count == 2 {
            let digits = secondParts[1]
            guard digits.isEmpty == false, digits.count <= 3, let value = Int(digits) else { return nil }
            // ".5" is 500 ms, ".45" 450 ms, ".456" 456 ms.
            fractionMs = value * [100, 10, 1][digits.count - 1]
        }
        return (minutes * 60 + seconds) * 1_000 + fractionMs
    }

    // The text with enhanced-LRC word stamps ("<00:12.34>") removed.
    private static func withoutWordStamps(_ text: Substring) -> String {
        text.replacingOccurrences(of: "<\\d+:\\d{2}(?:\\.\\d{1,3})?>", with: "", options: .regularExpression)
    }
}
