import Foundation

// Chooses the helper verb a kana form is after a te-form: してきた is 来る "to come to be / to
// continue", not 北 "north", which is spelled きた too; 見ていた is 居る, not 板. JMdict marks those
// senses itself ("after the -te form of a verb", sense notes), so nothing here knows which verbs.
nonisolated enum TeFormAuxiliaryChoice {
    // The one candidate with a helper sense when the previous segment ends in て or で; nil when the
    // previous segment isn't a te-form or the candidates hold no single such word.
    static func preferred(among candidates: [LookupCandidate], previousSurface: String?) -> LookupCandidate? {
        guard follows(previousSurface) else { return nil }
        let auxiliaries = candidates.filter { $0.entry.senses.contains(where: isTeFormAuxiliary) }
        return auxiliaries.count == 1 ? auxiliaries[0] : nil
    }

    // The sense a word has after a te-form (来る "to come back / to do ___ and come back"), for a
    // meaning that speaks for the helper rather than the verb's first sense. Nil when the previous
    // segment isn't a te-form or the entry has no helper sense.
    static func auxiliarySense(of entry: DictionaryEntry, previousSurface: String?) -> DictionaryEntrySense? {
        guard follows(previousSurface) else { return nil }
        return entry.senses.first { isTeFormAuxiliary($0) && $0.glosses.isEmpty == false }
    }

    // Whether the previous segment ends a te-form (して, 見て, 読んで, or a bare て).
    private static func follows(_ previousSurface: String?) -> Bool {
        guard let last = previousSurface?.last else { return false }
        return last == "て" || last == "で"
    }

    // Whether a sense is the word used after a te-form: JMdict notes it "after the -te form", where a
    // note naming a te-form without "after" (飛んで "-te form of 飛ぶ") describes the word itself.
    private static func isTeFormAuxiliary(_ sense: DictionaryEntrySense) -> Bool {
        guard let info = sense.info?.lowercased(),
              let teForm = info.range(of: "-te form"),
              let after = info.range(of: "after") else { return false }
        return after.lowerBound < teForm.lowerBound
    }
}
