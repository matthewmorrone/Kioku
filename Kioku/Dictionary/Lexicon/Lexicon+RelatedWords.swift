import Foundation

// One word-vector neighbour: its dictionary entry, the spelling the vectors know it by, and how it
// relates to the word asked about (nil when neither WordNet nor the dictionary can say).
nonisolated struct RelatedNeighbor: Equatable, Sendable {
    let entry: DictionaryEntry
    let word: String
    var relation: WordRelation?
}

// Words close in meaning or use to a word, for the word page's Related Words: its neighbours among the
// fastText vectors the dictionary carries (word_vectors), the same ones furigana reads context from.
extension Lexicon {
    // The least cosine a neighbour may have to be offered; below it the list fills with words that only
    // share a topic with a stray piece of the query.
    static let relatedMinimumSimilarity: Float = 0.45

    // Up to `count` dictionary entries nearest to the word, most similar first, each with its relation. The query is the vector
    // of the first of `forms` that has one (the surface on screen, then the entry's other spellings);
    // a word with none, usually a compound the vocabulary lacks (水道料金), is the sum of the vectors
    // of the words it is made of (水道 + 料金). The forms and pieces themselves, and `ownEntryID`'s
    // entry, are left out. Empty when the dictionary has no vectors or nothing in the word has one.
    func relatedNeighbors(forms: [String], ownEntryID: Int64, count: Int) -> [RelatedNeighbor]? {
        guard let vectors = (segmenter as? Segmenter)?.readingContexts?.vectors else {
            AppLog.error(.dictionary, "Related words unavailable: no word vectors loaded")
            return nil
        }
        var excluded = Set(forms)
        var query: [Float]?
        for form in forms {
            if let vector = vectors.vector(of: form) { query = vector; break }
        }
        if query == nil {
            var sum = [Float](repeating: 0, count: WordVectorTable.dimensions)
            var found = false
            for form in forms {
                guard let pieces = constituentSurfaces(of: form, maxMargin: Lexicon.maxConstituentMargin) else { continue }
                excluded.formUnion(pieces)
                for piece in pieces {
                    guard let vector = vectors.vector(of: piece) else { continue }
                    for index in sum.indices { sum[index] += vector[index] }
                    found = true
                }
                if found { break }
            }
            if found { query = sum }
        }
        // Nothing in the word has a vector: a real "no neighbours", not a failure.
        guard let query else { return [] }
        var seen: Set<Int64> = [ownEntryID]
        var found: [RelatedNeighbor] = []
        // More candidates than needed: some neighbours have no dictionary entry or repeat one.
        for neighbour in vectors.nearest(to: query, count: count * 4, excluding: excluded)
        where neighbour.similarity >= Self.relatedMinimumSimilarity && found.count < count {
            guard let entry = lookupEntries(for: neighbour.word).first, seen.insert(entry.entryId).inserted else { continue }
            found.append(RelatedNeighbor(entry: entry, word: neighbour.word, relation: nil))
        }
        return classified(found, forms: forms, ownEntryID: ownEntryID)
    }

    // Names each neighbour's relation to the word: WordNet's, else what the two entries show
    // (RelatedWordsOrganizer.semanticLabel). A WordNet failure is logged and leaves the second.
    private func classified(_ neighbors: [RelatedNeighbor], forms: [String], ownEntryID: Int64) -> [RelatedNeighbor] {
        guard let surface = forms.first, neighbors.isEmpty == false else { return neighbors }
        let own = lookupEntries(for: surface).first { $0.entryId == ownEntryID }
        // Kana spellings are shared by unrelated words (あめ: 雨, 飴), so kanji spellings are tried first.
        let ordered = forms.filter { ScriptClassifier.isPureKana($0) == false } + forms.filter(ScriptClassifier.isPureKana)
        var wordNet: [Int: WordRelation] = [:]
        if let store = dictionaryStore {
            do {
                let synsets = try store.fetchWordNetSynsets(words: ordered + neighbors.map(\.word))
                if let wordSynsets = ordered.lazy.compactMap({ synsets[$0] }).first {
                    var all = neighbors.compactMap { synsets[$0.word] }.reduce(into: wordSynsets) { $0.formUnion($1) }
                    var links = try store.fetchWordNetLinks(synsets: all)
                    // The broader meanings' own links, for the two-step cases.
                    all = WordNetClassifier.hypernyms(of: all, links: links).subtracting(all)
                    links.merge(try store.fetchWordNetLinks(synsets: all)) { first, _ in first }
                    for (index, neighbor) in neighbors.enumerated() {
                        wordNet[index] = WordNetClassifier.relation(word: wordSynsets, neighbor: synsets[neighbor.word] ?? [], links: links)
                    }
                }
            } catch {
                AppLog.error(.dictionary, "WordNet lookup failed for \(surface): \(error)")
            }
        }
        return neighbors.enumerated().map { index, neighbor in
            var neighbor = neighbor
            neighbor.relation = wordNet[index]
                ?? own.flatMap { RelatedWordsOrganizer.semanticLabel(for: neighbor.entry, saved: $0, surface: surface) }
            return neighbor
        }
    }
}

// Wrong answers that tempt, for Cloze and Multiple Choice.
extension Lexicon {
    // Up to `count` words close to this one that are not another right answer: its vector neighbours
    // minus those that could answer for it (WordRelation.couldAnswerForTheWord) or whose English shares
    // a content word with its own (MeaningWords), so 刃 is offered 牙 and 鋸 but not 刃物 or 剣. The first of
    // `forms` names the word; `ownEntryID` picks its entry among homographs. Empty when the word has no
    // entry or no neighbours (and, logged by relatedNeighbors, when the vectors can't be reached), and
    // the activity then draws its wrong answers from the dictionary pool as before.
    func nearMissEntries(forms: [String], ownEntryID: Int64? = nil, count: Int) -> [DictionaryEntry] {
        guard let surface = forms.first, count > 0 else { return [] }
        let entries = lookupEntries(for: surface)
        guard let own = entries.first(where: { $0.entryId == ownEntryID }) ?? entries.first else { return [] }
        let neighbours = relatedNeighbors(forms: forms, ownEntryID: own.entryId, count: count * 4) ?? []
        let ownMeaning = MeaningWords.stems(of: own.senses.flatMap(\.glosses))
        return Array(
            neighbours
                .filter { $0.relation?.couldAnswerForTheWord != true }
                .map(\.entry)
                .filter { MeaningWords.stems(of: $0.senses.flatMap(\.glosses)).isDisjoint(with: ownMeaning) }
                .prefix(count)
        )
    }
}
