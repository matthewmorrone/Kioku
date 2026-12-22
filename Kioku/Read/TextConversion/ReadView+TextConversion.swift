import Foundation

// The Read tab's Cleanup: English → katakana (EnglishKatakanaConverter) and width normalization
// (WidthNormalizer), collected into one review sheet, with the accepted proposals written back into
// the note. Started from the edit-mode button's display-options popover.
extension ReadView {
    // Whether Cleanup has anything to propose: Latin letters (ASCII or full-width) or half-width
    // kana / full-width digits. The popover's Cleanup row is dimmed without them.
    var noteNeedsCleanup: Bool {
        let hasLatin = document.text.unicodeScalars.contains { scalar in
            (scalar.isASCII && CharacterSet.letters.contains(scalar))
                || (0xFF21...0xFF3A).contains(scalar.value) || (0xFF41...0xFF5A).contains(scalar.value)
        }
        return hasLatin || WidthNormalizer.proposals(in: document.text).isEmpty == false
    }

    // Cleanup proposals for the current note, in the review sheet: English → katakana, plus width
    // fixes (half-width kana, full-width digits) wherever no katakana proposal already covers the run.
    func startCleanup() {
        guard let dictionaryStore else { return }
        let text = document.text
        let katakana = EnglishKatakanaConverter.proposals(
            in: text,
            lookup: { dictionaryStore.loanwordCandidates(for: $0) },
            isEnglish: { dictionaryStore.appearsInEnglishGloss($0) }
        )
        let width = WidthNormalizer.proposals(in: text).filter { fix in
            katakana.contains { NSIntersectionRange($0.range, fix.range).length > 0 } == false
        }
        presentTextConversion((katakana + width).sorted { $0.range.location < $1.range.location })
    }

    // Opens the review sheet on `proposals`, remembering the text they were computed against.
    private func presentTextConversion(_ proposals: [TextConversion]) {
        readSheets.isShowingDisplayOptions = false
        readSheets.textConversionSourceText = document.text
        readSheets.textConversionProposals = proposals
        readSheets.isShowingTextConversion = proposals.isEmpty == false
    }

    // Splices Cleanup's accepted proposals into the note and closes the review sheet.
    func applyTextConversion() {
        defer {
            readSheets.isShowingTextConversion = false
            readSheets.textConversionProposals = []
        }
        // The note changed under the sheet; its ranges no longer point at the English.
        guard document.text == readSheets.textConversionSourceText else { return }
        let accepted = readSheets.textConversionProposals
            .filter { $0.isAccepted && $0.replacement.isEmpty == false }
        replaceNoteText(accepted)
    }

    // Writes replacements into the note text (Cleanup's proposals, a Breakdown typo fix, the debug
    // tools' edits). Segments are reconciled one replacement at a time (NoteTextEdit), so user splits,
    // merges and readings survive everywhere except the replaced words themselves, and the song's
    // timed lyrics take the same edits.
    func replaceNoteText(_ replacements: [TextConversion]) {
        let accepted = NoteTextEdit.lastFirst(replacements)
        guard accepted.isEmpty == false else { return }

        // The attached song's cues take the same edits; nil when there are none or none changed.
        let updatedCues = CueTextReplacement.applying(
            accepted,
            to: audioPlayback.audioAttachmentCues,
            lineRanges: audioPlayback.audioAttachmentHighlightRanges
        )
        let (text, segments) = NoteTextEdit.applying(accepted, to: document.text, segments: document.segments)

        document.segmentationRefreshTask?.cancel()
        document.segmentationRefreshTask = nil
        document.furiganaComputationTask?.cancel()
        document.furiganaComputationTask = nil
        document.segmentLatticeEdges = []
        document.segmentEdges = []
        document.segmentRanges = []
        segmentSelection.selectedSegmentLocation = nil
        segmentSelection.selectedHighlightRangeOverride = nil
        segmentSelection.selectedBounds = nil
        document.segments = segments
        // Every location after an edit moved, so markers kept from before it would point at other words.
        document.synthesizedFuriganaLocations = []
        restoreReadingMaps(from: segments)
        // The cues get this edit below; the text's change handler must not apply it to them again.
        document.cueSyncedText = text
        document.text = text
        // The song's saved alignment carries its own copy of each line; it gets the same edit, and
        // the cue ranges are re-resolved because the note text just changed length.
        if let updatedCues {
            audioPlayback.audioAttachmentCues = updatedCues
            audioPlayback.audioController.updateCues(updatedCues)
            if let attachmentID = audioPlayback.activeAudioAttachmentID {
                do {
                    try NotesAudioStore.shared.saveCues(updatedCues, attachmentID: attachmentID)
                } catch {
                    AppLog.error(.storage, "[ReadView] saving converted cues failed: \(error.localizedDescription)")
                }
            }
        }
        if audioPlayback.audioAttachmentCues.isEmpty == false {
            audioPlayback.audioAttachmentHighlightRanges = SubtitleParser.resolveHighlightRanges(
                for: audioPlayback.audioAttachmentCues, in: text
            )
        }
    }

    // Rebuilds the furigana, word-pick and pinned-reading maps from `segments`, whose offsets already
    // match the edited text; empty maps when there are none.
    func restoreReadingMaps(from segments: [SegmentRange]?) {
        let restored = segments.map(furiganaFromSegmentRanges) ?? (byLocation: [:], lengthByLocation: [:])
        document.furiganaBySegmentLocation = restored.byLocation
        document.furiganaLengthBySegmentLocation = restored.lengthByLocation
        document.chosenEntryIDBySegmentLocation = segments.map(chosenEntryIDsFromSegmentRanges) ?? [:]
        document.pinnedFuriganaReadingByLocation = segments.map(pinnedFuriganaFromSegmentRanges) ?? [:]
    }
}
