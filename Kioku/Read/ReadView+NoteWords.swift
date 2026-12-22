import Foundation

// The open note's vocabulary for its Learn page. Every segment goes through displayedDictionaryEntry, the
// choice the lookup sheet and the saved-word colors make, so a word marked on the Learn page is the one
// that changes color in the text.
extension ReadView {
    // The page's segments and readings as they stand, for the sheets that show the note word by word.
    var noteReadingSnapshot: NoteReadingSnapshot {
        NoteReadingSnapshot(
            text: document.text,
            segmentRanges: document.segmentRanges,
            furiganaBySegmentLocation: document.furiganaBySegmentLocation,
            furiganaLengthBySegmentLocation: document.furiganaLengthBySegmentLocation,
            pinnedReadingByLocation: document.pinnedFuriganaReadingByLocation
        )
    }

    // The note's words in the order it introduces them, once each. Leaves out particles, auxiliaries
    // and the copula, text the dictionary doesn't have, and a form that could be several words and
    // hasn't been picked, which is no word yet anywhere in the Read tab. Hands the main thread back
    // between lookups, since a long song has a few hundred.
    func noteWords() async -> [NoteWord] {
        await segmenter.waitUntilLoaded()
        let text = document.text
        let ns = text as NSString
        var orderedIDs: [Int64] = []
        var wordsByID: [Int64: NoteWord] = [:]
        // Where the user set a reading by hand, and the words whose reading comes from one of those.
        let chosenLocations = Set(noteReadingSnapshot.chosenReadings.map(\.range.location))
        var chosenIDs = Set<Int64>()
        // Keyed as savedWord(forSegmentAt:) keys its cache (spelling, displayed reading and pick), plus
        // whether the reading was set by hand.
        var seenKeys = Set<String>()
        for range in document.segmentRanges {
            guard Task.isCancelled == false else { return [] }
            let nsRange = NSRange(range, in: text)
            guard nsRange.location != NSNotFound, nsRange.length > 0 else { continue }
            let surface = ns.substring(with: nsRange).trimmingCharacters(in: .whitespacesAndNewlines)
            guard LearnNextRanking.isWordSurface(surface) else { continue }

            let reading = reconstructedReading(for: surface, at: nsRange.location)
            let picked = document.chosenEntryIDBySegmentLocation[nsRange.location].map(String.init) ?? ""
            let isChosen = chosenLocations.contains { NSLocationInRange($0, nsRange) }
            let key = [surface, reading, picked, isChosen ? "chosen" : ""].joined(separator: "\u{0}")
            // The same form again: it is already in, or was already left out.
            guard seenKeys.insert(key).inserted else { continue }
            await Task.yield()
            guard let entry = displayedDictionaryEntry(forSurface: surface, at: nsRange.location),
                  LearnNextRanking.isVocabulary(entry) else { continue }

            let lemma = dictionaryForm(of: surface, as: entry)
            let noteReading = NoteWordReading.resolve(
                surface: surface, lemma: lemma, reading: reading, isChosen: isChosen, entry: entry
            )
            // Another form of a word the note already introduced (食べた after 食べる). Its reading counts
            // when there is none yet, or when it is the first one the user set by hand.
            if let known = wordsByID[entry.entryId] {
                wordsByID[entry.entryId]?.card.encounteredSurfaces.insert(surface)
                if let noteReading, known.reading == nil || (isChosen && chosenIDs.contains(entry.entryId) == false) {
                    wordsByID[entry.entryId]?.reading = noteReading
                    if isChosen { chosenIDs.insert(entry.entryId) }
                }
                continue
            }
            if isChosen, noteReading != nil { chosenIDs.insert(entry.entryId) }
            let lineRange = ns.lineRange(for: nsRange)
            let line = ns.substring(with: lineRange).trimmingCharacters(in: .newlines)
            orderedIDs.append(entry.entryId)
            wordsByID[entry.entryId] = NoteWord(
                card: SavedWord(
                    canonicalEntryID: entry.entryId,
                    surface: lemma,
                    sourceNoteIDs: document.activeNoteID.map { [$0] } ?? [],
                    selectedSenseIDs: DefaultSenseSelection.defaultSelectedSenseIDs(for: entry),
                    encounteredSurfaces: [lemma, surface],
                    sourceSpots: document.activeNoteID.map {
                        [SourceSpot(noteID: $0, location: nsRange.location, surface: surface)]
                    } ?? []
                ),
                entry: entry,
                reading: noteReading,
                line: line,
                rangeInLine: NSRange(location: nsRange.location - lineRange.location, length: (surface as NSString).length)
            )
        }
        return orderedIDs.compactMap { wordsByID[$0] }
    }

    // The dictionary form a segment's word is saved under, as toggleSegmentSaved picks it: the lemma of
    // the candidate that is this entry (いう for 言う), else the segmenter's lemma, else the text itself.
    private func dictionaryForm(of surface: String, as entry: DictionaryEntry) -> String {
        let candidate = lexicon?.lookupCandidates(surface: surface).first { $0.entry.entryId == entry.entryId }
        let lemma = (candidate?.lemma ?? segmenter.preferredLemma(for: surface))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return lemma?.isEmpty == false ? lemma! : surface
    }
}
