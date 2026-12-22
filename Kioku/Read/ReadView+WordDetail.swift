import Foundation

extension ReadView {
    // Opens the word's detail page over the note, as a sheet from this tab: no hop to the Words
    // tab (which flashed before the sheet rose and again on the way back). Recorded to history like
    // any other lookup. An inflected or helper-folded surface opens as the entry's lemma
    // (WordPageTarget), so the page is the same whichever form was tapped.
    // `reopening` is set by a page opened from the lookup sheet, which brings the sheet back on close.
    func presentWordDetail(entryID: Int64, surface: String, reading: String?, sublatticePaths: [[String]], reopening: (() -> Void)? = nil) {
        let target = WordPageTarget.resolve(entryID: entryID, openedSurface: surface, openedReading: reading,
                                            store: dictionaryStore, lexicon: lexicon)
        guard let word = wordsStore.detailWord(entryID: entryID, surfaceHint: target.surface) else { return }
        historyStore.record(canonicalEntryID: word.canonicalEntryID, surface: word.surface)
        readSheets.reopenLookupAfterDetail = reopening
        readSheets.wordDetail = ReadWordDetailTarget(word: word, reading: target.reading, sublatticePaths: sublatticePaths)
    }

    // Runs when the word page closes: re-presents the lookup it was opened from, once.
    func reopenLookupAfterWordDetail() {
        let reopen = readSheets.reopenLookupAfterDetail
        readSheets.reopenLookupAfterDetail = nil
        reopen?()
    }
}
