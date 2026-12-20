import Foundation

// Puts the readings the dictionary's token index gives an example sentence over the ones the resolver
// produced for it. The index tokenized the sentence into dictionary words with their readings, so where
// it has a reading it is the right one; the resolver (the Read tab's segmenter) guesses, and cuts
// compounds like 兵士 into 兵|士 with a reading for each half. Words the index gave no reading for keep
// the resolver's. This is the one place the word page's example sentences read a source other than the
// Read tab's resolver, on purpose: correct readings matter more here than matching Read.
nonisolated enum IndexedRubyApplier {
    // Replaces the resolver's ruby with the indexed runs that overlap it, and joins the segments an
    // indexed run crosses into one, so a compound the resolver cut shows one ruby over one tappable
    // segment. The indexed runs must cover all of a resolver ruby to replace it: when they cover only
    // part (the index read 奈良 of 奈良県 but not 県), replacing it would leave the rest without ruby,
    // so that resolver ruby stays and the runs touching it are not applied. A run no resolver ruby
    // overlaps is added as is. Segments are UTF-16 ranges in sentence order.
    static func apply(
        _ indexed: [IndexedRuby],
        byLocation: [Int: String],
        lengthByLocation: [Int: Int],
        segments: [NSRange]
    ) -> (byLocation: [Int: String], lengthByLocation: [Int: Int], segments: [NSRange]) {
        var runs = indexed.filter { $0.length > 0 }
        guard runs.isEmpty == false else { return (byLocation, lengthByLocation, segments) }

        // Resolver ruby the indexed runs cannot fully replace. Dropping a run can leave another
        // resolver ruby only partly covered, so this repeats until nothing more is kept.
        var kept = Set<Int>()
        var changed = true
        while changed {
            changed = false
            for (location, _) in byLocation where kept.contains(location) == false {
                let range = NSRange(location: location, length: lengthByLocation[location] ?? 0)
                let overlapping = runs.filter { NSIntersectionRange(span(of: $0), range).length > 0 }
                guard overlapping.isEmpty == false else { continue }
                let covered = (range.location..<range.location + range.length).filter { position in
                    overlapping.contains { NSLocationInRange(position, span(of: $0)) }
                }.count
                if covered < range.length {
                    kept.insert(location)
                    runs.removeAll { NSIntersectionRange(span(of: $0), range).length > 0 }
                    changed = true
                }
            }
        }

        var newByLocation = byLocation
        var newLengthByLocation = lengthByLocation
        var newSegments = segments
        for run in runs {
            let runRange = span(of: run)
            for location in Array(newByLocation.keys) where kept.contains(location) == false {
                let length = newLengthByLocation[location] ?? 0
                if NSIntersectionRange(NSRange(location: location, length: length), runRange).length > 0 {
                    newByLocation[location] = nil
                    newLengthByLocation[location] = nil
                }
            }
            newByLocation[run.location] = run.reading
            newLengthByLocation[run.location] = run.length
            newSegments = joinSegments(crossing: runRange, in: newSegments)
        }
        return (newByLocation, newLengthByLocation, newSegments)
    }

    // An indexed run as the UTF-16 range it covers in the sentence.
    private static func span(of run: IndexedRuby) -> NSRange {
        NSRange(location: run.location, length: run.length)
    }

    // Merges the segments that overlap `run` into a single segment covering all of them; segments
    // that do not overlap it, or a run inside one segment, are left alone.
    private static func joinSegments(crossing run: NSRange, in segments: [NSRange]) -> [NSRange] {
        let touched = segments.indices.filter { NSIntersectionRange(segments[$0], run).length > 0 }
        guard let first = touched.first, let last = touched.last, first != last else { return segments }
        var joined = segments
        let union = NSUnionRange(segments[first], segments[last])
        joined.replaceSubrange(first...last, with: [union])
        return joined
    }
}
