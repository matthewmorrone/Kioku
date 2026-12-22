import Foundation

// The Learn page's writes: marking a note's word while sorting, taking that back, and saving a word
// the moment a study session first records an answer for it.
extension WordsStore {
    // Marks a note's word Learned or Not Learned, saving it first when it isn't. A word already saved
    // from elsewhere also gains this note and the forms seen in it, as saving it here would have done.
    // Returns the card as it was, nil when it wasn't saved, for undoMarkSorted.
    @discardableResult
    func markSorted(_ card: SavedWord, as state: LearnedState) -> SavedWord? {
        guard let previous = word(forEntryID: card.canonicalEntryID) else {
            var new = card
            new.learnedMark = state
            add(new)
            return nil
        }
        var updated = previous
        updated.applyLearnedMark(state)
        updated.encounteredSurfaces.formUnion(card.encounteredSurfaces)
        let newNotes = card.sourceNoteIDs.filter { updated.sourceNoteIDs.contains($0) == false }
        updated.sourceNoteIDs += newNotes
        updated.sourceSpots += card.sourceSpots.filter { newNotes.contains($0.noteID) }
        replace(updated)
        return previous
    }

    // Puts a sorted word back as it was: the earlier card, or no card when sorting created it.
    func undoMarkSorted(entryID: Int64, previous: SavedWord?) {
        guard let previous else {
            remove(id: entryID)
            return
        }
        replace(previous)
    }

    // Saves a word a study session is about to record an answer for, since an answer has nowhere to go
    // without a card. Does nothing when it is saved already. The reading a note-scoped session lends
    // the card is dropped: only a reading the user picked is kept.
    func saveForReview(_ card: SavedWord) {
        guard isSaved(entryID: card.canonicalEntryID) == false else { return }
        var new = card
        new.selectedReading = nil
        add(new)
    }

    // Swaps in a new version of a saved card, leaving its place in the list alone.
    private func replace(_ word: SavedWord) {
        replaceAll(with: words.map { $0.canonicalEntryID == word.canonicalEntryID ? word : $0 })
    }
}
