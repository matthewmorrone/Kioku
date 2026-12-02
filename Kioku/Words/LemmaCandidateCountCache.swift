import Foundation

// Remembers how many lemma candidates each surface has, so a Words row's context menu doesn't ask the
// segmenter again on every render of the list. Cleared when the segmenter instance changes (a
// dictionary or Custom Word rebuild makes a new one), so a count never outlives the data it came from.
final class LemmaCandidateCountCache {
    private var counts: [String: Int] = [:]
    private var owner: ObjectIdentifier?

    // The candidate count for `surface` under `segmenter`, computed once per segmenter instance.
    func count(for surface: String, segmenter: (any TextSegmenting)?) -> Int {
        guard let segmenter else { return 0 }
        let id = ObjectIdentifier(segmenter as AnyObject)
        if owner != id {
            owner = id
            counts.removeAll()
        }
        if let cached = counts[surface] { return cached }
        let count = segmenter.lemmaCandidates(for: surface).count
        counts[surface] = count
        return count
    }
}
