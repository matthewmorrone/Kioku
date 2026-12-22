import Foundation

// What accepting some parenthesised readings does to a note: the text to remove, where each reading
// lands once it is gone, and which segments have to become one word for the reading to sit on it.
// Pure, so the position arithmetic is testable; ReadView.applyParenthesizedFurigana carries it out.
nonisolated struct ParenthesizedFuriganaPlan {
    // Removals of the parentheses, with ranges in the original text.
    let edits: [TextConversion]
    // The readings, at their places in the text after the removals.
    let runs: [ParenthesizedFuriganaRun]
    // Where the parentheses stood, as places in the edited text.
    private let seams: [Int]

    init(accepting finds: [ParenthesizedFurigana], in text: String) {
        let ns = text as NSString
        let removals = finds.flatMap(\.removals).sorted { $0.location < $1.location }
        // A place in the original text, moved back by everything removed before it.
        let shifted = { (location: Int) in
            location - removals.filter { $0.location < location }.reduce(0) { $0 + $1.length }
        }
        edits = removals.map {
            TextConversion(range: $0, original: ns.substring(with: $0), replacement: "", source: .parenthesizedFurigana)
        }
        runs = finds.flatMap(\.runs)
            .map { ParenthesizedFuriganaRun(location: shifted($0.location), length: $0.length, reading: $0.reading) }
            .sorted { $0.location < $1.location }
        seams = removals.map { shifted($0.location) }
    }

    // `segments` (already tiling the edited text) with the pieces a parenthesis had kept apart marked
    // for the segmenter: 食|べる, split by 食(た)べる, becomes the word again. Only where one of
    // `words`, the segmenter's words for the edited text, spans the seam, or where a reading's kanji
    // run lies across segments; every other segment keeps the user's own splits and readings.
    func markingRejoined(_ segments: [SegmentRange], words: [Range<Int>]) -> [SegmentRange] {
        let openSeams = seams.filter { seam in words.contains { $0.lowerBound < seam && seam < $0.upperBound } }
        var result: [SegmentRange] = []
        var start = 0
        for segment in segments {
            let end = start + segment.surface.utf16.count
            let touchesSeam = openSeams.contains { $0 == start || $0 == end }
            let cutsRun = runs.contains { run in
                let runEnd = run.location + run.length
                return run.location < end && start < runEnd && (run.location < start || end < runEnd)
            }
            result.append(touchesSeam || cutsRun ? SegmentRange(surface: segment.surface, needsSegmentation: true) : segment)
            start = end
        }
        return result
    }

    // The readings as entries to write on `segments`, one per kanji run of the segment they fall in.
    // Readings that together fill a run are joined, since a run takes one ruby: 大人達 kept as one
    // segment by the user, with 大人 and 達 read separately, gets おとなたち.
    func entries(on segments: [SegmentRange]) -> [ParenthesizedFuriganaRun] {
        var result: [ParenthesizedFuriganaRun] = []
        var remaining = runs
        var start = 0
        for segment in segments {
            for range in ParenthesizedFuriganaFinder.kanjiRuns(in: segment.surface) {
                let runStart = start + range.location
                let runEnd = runStart + range.length
                let inside = remaining.filter { runStart <= $0.location && $0.location + $0.length <= runEnd }
                guard inside.isEmpty == false else { continue }
                remaining.removeAll { inside.contains($0) }
                if inside.reduce(0, { $0 + $1.length }) == range.length {
                    result.append(ParenthesizedFuriganaRun(
                        location: runStart, length: range.length, reading: inside.map(\.reading).joined()
                    ))
                } else {
                    result += inside
                }
            }
            start += segment.surface.utf16.count
        }
        return result
    }
}
