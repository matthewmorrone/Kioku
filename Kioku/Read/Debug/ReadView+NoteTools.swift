import SwiftUI

// The Read tab's debug menu: tools that rewrite the open note's text. Opened from its own button at
// the start of the bottom row, in debug builds.
extension ReadView {
    // The debug menu's sheet, handed the note's live text and the ways to search and change it.
    var noteToolsSheet: some View {
        NoteToolsView(
            text: document.text,
            openNoteID: document.activeNoteID,
            notes: notesStore.notes,
            canFindFurigana: readResourcesReady,
            findFurigana: { await findParenthesizedFurigana(in: $0) },
            applyFurigana: { await applyParenthesizedFurigana($0, foundIn: $1) },
            applyRegex: { applyRegexReplacements($0) },
            onDone: { readSheets.isShowingNoteTools = false }
        )
    }

    // Opens the debug menu. Styled as the bottom row's other buttons; off while the note is empty.
    var noteToolsButton: some View {
        let isEnabled = document.text.isEmpty == false
        return Button {
            readSheets.isShowingNoteTools = true
        } label: {
            Image(systemName: "ladybug")
                .scaledFont(size: titleButtonIconSize, weight: .semibold)
                .foregroundStyle(ReadToggleAppearance.foreground(isOn: isEnabled))
                .frame(width: titleButtonSide, height: titleButtonSide)
                .background(Circle().fill(ReadToggleAppearance.background))
        }
        .buttonStyle(.plain)
        .disabled(isEnabled == false)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityLabel("Debug")
    }

    // Writes the accepted regex replacements: the open note through the same edit Cleanup makes, the
    // other notes in the store. Returns how many replacements were made; a note whose text changed
    // since the search is skipped.
    func applyRegexReplacements(_ matches: [RegexNoteMatches]) -> Int {
        var storedEdits: [UUID: [TextConversion]] = [:]
        var count = 0
        for match in matches where match.changes.isEmpty == false {
            if match.isOpenNote {
                guard document.text == match.text else { continue }
                replaceNoteText(match.changes)
                count += match.changes.count
            } else if notesStore.note(withID: match.noteID)?.content == match.text {
                storedEdits[match.noteID] = match.changes
                count += match.changes.count
            }
        }
        if storedEdits.isEmpty == false { notesStore.applyTextEdits(storedEdits) }
        return count
    }

    // The readings written in parentheses in `text`. Word boundaries come from the app's segmenter and
    // readings from the list the lookup sheet's arrows offer. Runs off the main thread.
    func findParenthesizedFurigana(in text: String) async -> [ParenthesizedFurigana] {
        await segmenter.waitUntilLoaded()
        let segmenter = self.segmenter
        let surfaceReadingData = self.surfaceReadingData
        // Lexicon only reads immutable dictionary data, so sharing it with the detached search is safe.
        let lexicon = UncheckedSendableBox(value: self.lexicon)
        return await Task.detached(priority: .userInitiated) {
            ParenthesizedFuriganaFinder(
                words: { segmenter.longestMatchEdges(for: $0).map(\.surface) },
                readings: {
                    ReadingVariants.orderedReadings(
                        surface: $0, lexicon: lexicon.value, segmenter: segmenter, surfaceReadingData: surfaceReadingData
                    )
                }
            ).finds(in: text)
        }.value
    }

    // Takes the accepted readings' parentheses out of the note and pins each reading on its word, the
    // way a reading chosen on the lookup sheet is pinned, so it shows as furigana and is saved with
    // the note. The removal itself is an ordinary note edit (replaceNoteText); a word the parentheses
    // had cut in two is put back together from the segmenter's pass over the new text. Returns false,
    // changing nothing, when the note is no longer the text the readings were found in.
    func applyParenthesizedFurigana(_ accepted: [ParenthesizedFurigana], foundIn sourceText: String) async -> Bool {
        guard accepted.isEmpty == false, document.text == sourceText else { return false }
        let noteID = document.activeNoteID
        // Furigana only shows, and segments are only filled in, outside edit mode.
        editModeScroll.isEditMode = false

        let plan = ParenthesizedFuriganaPlan(accepting: accepted, in: sourceText)
        let newText = NoteTextEdit.applying(plan.edits, to: sourceText, segments: nil).text
        let computedEdges = await Task.detached(priority: .userInitiated) { [segmenter] in
            segmenter.longestMatchResult(for: newText).selectedEdges
        }.value
        guard document.text == sourceText, document.activeNoteID == noteID else { return false }

        replaceNoteText(plan.edits)
        let wordRanges = segmentNSRangesAndSurfaces(for: computedEdges, in: newText)
            .map { $0.range.location..<NSMaxRange($0.range) }
        let segments = document.segments
            .map { plan.markingRejoined($0, words: wordRanges) }
            .flatMap { segmentsAfterEdit($0, computedEdges: computedEdges, in: newText) }
            ?? computedEdges.map { SegmentRange(surface: $0.surface) }
        guard let edges = edgesFromSegmentRanges(segments, in: document.text) else {
            // The parentheses are gone and the note is still consistent; only the readings are missing.
            AppLog.error(.furigana, "Parenthesised furigana: segments don't tile the edited text; readings not pinned")
            return false
        }
        document.segments = segments
        restoreReadingMaps(from: segments)
        document.segmentEdges = edges
        document.segmentRanges = edges.map { $0.start..<$0.end }
        document.unknownSegmentLocations = unknownSegmentLocations(for: edges)

        for entry in plan.entries(on: segments) {
            let range = NSRange(location: entry.location, length: entry.length)
            let surface = (document.text as NSString).substring(with: range)
            applyPerRunFurigana(surface: surface, reading: entry.reading, at: entry.location)
            recordPinnedFurigana(inside: range)
        }
        document.hasManualSegmentationEdits = true
        rebuildAndPersistSegments(recordRuntime: true)
        // Fills in the other kanji of a rejoined word; existing readings and the pins stay.
        scheduleFuriganaGeneration(for: document.text, edges: edges)
        return true
    }
}
