import Foundation

// Which sense of the tapped word its sentence uses, for the lookup sheet to list first
// (ReadingContextTable.preferredSense).
extension ReadView {
    // The sense of `entryID` the words around the segment at `location` point to, or nil to keep the
    // dictionary's order. The context is built as furigana builds it (FuriganaResolver+ContextualReadings).
    func contextualSenseID(entryID: Int64, at location: Int) -> Int64? {
        guard let segmenter = segmenter as? Segmenter, let models = segmenter.readingContexts,
              let table = segmenter.transitionTable else { return nil }
        let edges = document.segmentEdges
        let target = String.Index(utf16Offset: location, in: document.text)
        guard let index = edges.firstIndex(where: { $0.start == target }) else { return nil }
        // The word at `position`, nil past the text or for text the dictionary doesn't cover.
        func word(at position: Int) -> String? {
            guard edges.indices.contains(position), edges[position].isDictionaryMatch else { return nil }
            let edge = edges[position]
            let name = TransitionClass.name(surface: edge.surface, partOfSpeech: edge.partOfSpeech, lexical: table.lexical)
            return ReadingNeighbour(surface: edge.surface, className: name, segmenter: segmenter).word
        }
        var nearby: [String] = []
        for direction in [-1, 1] {
            var position = index + direction
            var taken = 0
            while edges.indices.contains(position), taken < ReadingContext.window {
                if let found = word(at: position) {
                    nearby.append(found)
                    taken += 1
                }
                position += direction
            }
        }
        let context = ReadingContext(previous: word(at: index - 1), next: word(at: index + 1), nearby: nearby, vectors: models.vectors)
        return models.preferredSense(entryID: entryID, context: context)
    }
}
