import Foundation

// Applies a set of replacements to a note's text and its segments together, so word splits, readings
// and word picks survive everywhere except in the replaced words themselves. The one implementation
// behind edits to the open note (ReadView.replaceNoteText) and to notes not on screen
// (NotesStore.applyTextEdits).
nonisolated enum NoteTextEdit {
    // `text` and `segments` after `edits`, whose ranges refer to `text` and must not overlap. Runs last
    // first so earlier ranges stay valid, reconciling the segments one edit at a time: a single pass
    // over all of them would turn everything between the first and last edit into one stub.
    static func applying(
        _ edits: [TextConversion],
        to text: String,
        segments: [SegmentRange]?
    ) -> (text: String, segments: [SegmentRange]?) {
        var text = text
        var segments = segments
        for edit in lastFirst(edits) {
            text = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            if let current = segments { segments = SegmentRangeRestoration.reconcileSegments(current, to: text) }
        }
        return (text, segments)
    }

    // The edits ordered from the end of the text to its start.
    static func lastFirst(_ edits: [TextConversion]) -> [TextConversion] {
        edits.sorted { $0.range.location > $1.range.location }
    }

    // Whether every edit still finds its original text at its range, i.e. the text hasn't changed since
    // the edits were computed.
    static func fits(_ edits: [TextConversion], text: String) -> Bool {
        let ns = text as NSString
        return edits.allSatisfy { NSMaxRange($0.range) <= ns.length && ns.substring(with: $0.range) == $0.original }
    }
}
