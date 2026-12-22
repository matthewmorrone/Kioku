import Foundation

// Text edits to notes that aren't on screen. The open note is edited through ReadView.replaceNoteText
// instead: its editor holds the text and would write its own copy back over a change made here.
extension NotesStore {
    // Applies `editsByNoteID` to the stored notes in one save, with the same treatment an edit on the
    // Read tab gets: segments reconciled (changed stretches are segmented when the note is next
    // opened) and the attached song's lines edited with their timings kept. A note whose text no
    // longer matches its edits is left alone. Returns how many notes changed.
    @discardableResult
    func applyTextEdits(_ editsByNoteID: [UUID: [TextConversion]], audioStore: NotesAudioStore = .shared) -> Int {
        var updated = notes
        var changedCount = 0
        for index in updated.indices {
            let note = updated[index]
            guard let edits = editsByNoteID[note.id], edits.isEmpty == false,
                  NoteTextEdit.fits(edits, text: note.content) else { continue }
            let (text, segments) = NoteTextEdit.applying(edits, to: note.content, segments: note.segments)
            if let attachmentID = note.audioAttachmentID {
                applyTextEdits(edits, toCuesOf: attachmentID, noteText: note.content, audioStore: audioStore)
            }
            updated[index].content = text
            updated[index].segments = segments
            updated[index].modifiedAt = Date()
            changedCount += 1
        }
        if changedCount > 0 { notes = updated }
        return changedCount
    }

    // Gives a stored song's timed lines the same edits as its note, so the lyrics view doesn't keep
    // showing the old wording. `noteText` is the text the edits were made against.
    private func applyTextEdits(
        _ edits: [TextConversion],
        toCuesOf attachmentID: UUID,
        noteText: String,
        audioStore: NotesAudioStore
    ) {
        let cues = audioStore.loadCues(for: attachmentID)
        guard cues.isEmpty == false, let updated = CueTextReplacement.applying(
            NoteTextEdit.lastFirst(edits),
            to: cues,
            lineRanges: SubtitleParser.resolveHighlightRanges(for: cues, in: noteText)
        ) else { return }
        do {
            try audioStore.saveCues(updated, attachmentID: attachmentID)
        } catch {
            AppLog.error(.storage, "[NotesStore] saving cues after a text edit failed: \(error.localizedDescription)")
        }
    }
}
