import Foundation

// What a word page opens on: the lemma's spelling and reading, whatever form the user tapped.
// Resolving here, once, is what keeps every route into the page (Read lookup sheet, segment list,
// Words tab deep links) showing the same word the same way; the lookup sheet is where the tapped
// form is explained.
struct WordPageTarget {
    let surface: String
    let reading: String?

    // The routes into the page know an entry id, not the entry: this loads it and resolves. A failed
    // load is logged and the page opens on the form as given, since a missing entry must not block it.
    static func resolve(entryID: Int64, openedSurface: String, openedReading: String?, store: DictionaryStore?, lexicon: Lexicon?) -> WordPageTarget {
        let passthrough = WordPageTarget(surface: openedSurface, reading: openedReading)
        guard let store else { return passthrough }
        do {
            guard let entry = try store.lookupEntry(entryID: entryID) else { return passthrough }
            return resolve(entry: entry, openedSurface: openedSurface, openedReading: openedReading, lexicon: lexicon)
        } catch {
            AppLog.error(.dictionary, "word page target lookup failed for entry \(entryID): \(error)")
            return passthrough
        }
    }

    // Maps an opened surface and reading onto the entry's own spelling. A surface that is one of the
    // entry's forms (切なく, ありがとう, a kana-only word) is already the word and passes through. An
    // inflected form (怖くない) or a content word with helpers (起こりそう) opens as the lemma, and its
    // reading is turned back into the lemma's (こわくない → こわい) so the header ruby fits the
    // headword. A reading that can't be traced back to one of the entry's kana forms is dropped, so
    // the page opens on the entry's own reading rather than a reading of some other spelling.
    static func resolve(entry: DictionaryEntry, openedSurface: String, openedReading: String?, lexicon: Lexicon?) -> WordPageTarget {
        let isOwnForm = entry.kanjiForms.contains { $0.text == openedSurface }
            || entry.kanaForms.contains { $0.text == openedSurface }
        if isOwnForm { return WordPageTarget(surface: openedSurface, reading: openedReading) }

        let surface = lemmaSurface(entry: entry, openedSurface: openedSurface, lexicon: lexicon)
        let reading = openedReading.flatMap { baseReading(of: $0, openedSurface: openedSurface, entry: entry) }
        return WordPageTarget(surface: surface, reading: reading)
    }

    // The entry's spelling for a form that isn't one of its own. Kana the user wrote stays kana (the
    // form the surface deinflects to when the lexicon names one, so きみ's 黍 entry is きみ, not きび);
    // a surface with kanji takes the entry's everyday spelling.
    private static func lemmaSurface(entry: DictionaryEntry, openedSurface: String, lexicon: Lexicon?) -> String {
        guard ScriptClassifier.containsKanji(openedSurface) == false else { return entry.primarySearchSurface }
        if let found = lexicon?.inflectionInfo(surface: openedSurface)?.lemma,
           entry.kanaForms.contains(where: { $0.text == found }) {
            return found
        }
        return entry.kanaForms.first?.text ?? entry.primarySearchSurface
    }

    // Inverts WordDetailView.projectedReading: swaps the inflected surface's okurigana for the base
    // form's in the reading (こわくない → こわい) and keeps it only when it lands on one of the
    // entry's kana forms.
    static func baseReading(of reading: String, openedSurface: String, entry: DictionaryEntry) -> String? {
        if entry.kanaForms.contains(where: { $0.text == reading }) { return reading }
        for kanjiForm in entry.kanjiForms {
            guard let candidate = swappingEnding(of: reading, from: openedSurface, to: kanjiForm.text) else { continue }
            if entry.kanaForms.contains(where: { $0.text == candidate }) { return candidate }
        }
        return nil
    }

    // Turns the reading of an inflected `surface` into that of its dictionary form `base` by swapping
    // the ending the two don't share (怖くない → 怖い turns こわくない into こわい). Nil when they share no
    // start, nothing of one is left past it, or the reading doesn't end the way the surface does.
    static func swappingEnding(of reading: String, from surface: String, to base: String) -> String? {
        let surf = Array(surface)
        let base = Array(base)
        let prefixLength = zip(base, surf).prefix(while: { $0 == $1 }).count
        guard prefixLength > 0, prefixLength < base.count, prefixLength < surf.count else { return nil }
        let surfaceSuffix = String(surf[prefixLength...])
        guard reading.hasSuffix(surfaceSuffix) else { return nil }
        return String(reading.dropLast(surfaceSuffix.count)) + String(base[prefixLength...])
    }
}
