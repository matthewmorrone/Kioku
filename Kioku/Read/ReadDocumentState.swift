import Foundation
import Observation

// Owns the note ReadView is currently displaying: its text, which stored note it came from, the
// segmentation derived from it (persisted overrides, lattice, edges, ranges), the per-location
// furigana maps, the recompute tasks that keep those in sync, and the render caches derived from
// them. Extracted from ReadView's own @State so it reads as one unit.
@Observable
final class ReadDocumentState {
    var text = ""
    var activeNoteID: UUID?
    var isLoadingSelectedNote = false
    // Records the value that loadSelectedNoteIfNeeded just wrote into `text` so the deferred
    // SwiftUI .onChange(of: text) handler can recognize the load-assignment and skip its
    // recompute/persist work. Without this guard every note open triggers a redundant second
    // refreshSegmentationRanges right after the explicit one in the load path.
    var lastLoadedTextSnapshot: String?

    // The text replaceNoteText just wrote, whose edits the song's cues already have. The text's change
    // handler skips its own cue edit for it: applied twice, a second copy of the edited text on the
    // same line would be edited in the cue but not in the note.
    var cueSyncedText: String?

    var segments: [SegmentRange]?
    var segmentLatticeEdges: [LatticeEdge] = []
    var segmentEdges: [LatticeEdge] = []
    var segmentRanges: [Range<String.Index>] = []
    var unknownSegmentLocations: Set<Int> = []
    // True once the user has manually changed this note's segmentation (merge/split) or its
    // readings (pin/unpin furigana). Drives the reset button's
    // enabled state. `segments != nil` can't stand in for this: import precompute persists the
    // *computed* segmentation to disk, so a freshly-loaded, never-edited note still has non-nil
    // segments. This flag is set only at genuine user-mutation funnels and cleared on note load
    // and reset, so it stays false for precomputed-but-unedited notes.
    var hasManualSegmentationEdits = false
    // True when the note's segmentation or readings differ from what the segmenter and reading
    // resolver produce for it now — e.g. after a segmenter change, with no edit to the note. The
    // same comparison as "Changes from Default" (ReadView.changesFromDefault), recomputed in the
    // background whenever the text, segments, readings or segmenter change. Also enables reset.
    var differsFromDefault = false
    var segmentationRefreshTask: Task<Void, Never>?

    var furiganaBySegmentLocation: [Int: String] = [:]
    var furiganaLengthBySegmentLocation: [Int: Int] = [:]
    // The dictionary entry the user picked for an ambiguous segment (いった → 言う), keyed by the
    // segment's UTF-16 start. Persisted on SegmentRange.chosenEntryID.
    var chosenEntryIDBySegmentLocation: [Int: Int64] = [:]
    // Locations whose wide furigana entries came from the synthesis pass (per-character
    // concatenation, e.g. ものご for 物語 when the dict reading isn't yet loaded). Tracked
    // in-memory so a later recompute with a real dict-derived compound reading can replace
    // them. On note load this set is reconstructed by `performScheduleFuriganaGeneration`'s
    // pre-apply classifier, which marks any wide entry whose value matches a naive per-
    // character dict concat — precise enough to spare LLM pins (whose value diverges from
    // the concat) but aggressive enough to recover disk state poisoned by pre-gate code.
    var synthesizedFuriganaLocations: Set<Int> = []
    // Readings the user pinned with the lookup sheet, keyed by the entry's UTF-16 location. A pin
    // only counts while the furigana map still holds that same reading at that location, so a
    // cleared, replaced or text-shifted entry stops counting without every reset having to prune
    // this. A merge consults it so the dictionary's reading for the merged word doesn't overwrite
    // a pin on one of its pieces (止まぬ pinned やまぬ, then merged into 鳴り止まぬ). Persisted as
    // SegmentRange.readingPinned and rebuilt from the saved segments when a note loads.
    var pinnedFuriganaReadingByLocation: [Int: String] = [:]
    var furiganaComputationTask: Task<Void, Never>?

    // Cache for the saved-highlight set so it isn't recomputed (dictionary-lookup sweep) on
    // every body eval.
    var savedHighlightMemo = SavedHighlightMemo()
    // Cache for the "hide furigana for known words" segment set — same memoization rationale
    // as savedHighlightMemo above.
    var knownWordFuriganaMemo = KnownWordFuriganaMemo()
    // Cache for the extract-words list's context-chosen lemmas (ReadView+ContextLemmas).
    var contextLemmaMemo = ContextLemmaMemo()
}
