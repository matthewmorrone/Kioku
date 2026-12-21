import SwiftUI

// The List content inside WordDetailView's body, split out of the main file to keep it under the
// line-count guardrail. `body` still owns the List/ScrollViewReader wrapper and its sheet
// modifiers; these two computed properties are just its section content, in display order. Split
// into two halves (definition-adjacent vs. everything else) rather than one per section so this
// doesn't turn into a dozen tiny files for one screen.
extension WordDetailView {
    // The whole form's meaning (言いたくない → to not want to say), with an ⓘ that explains it's an
    // AI guess, like the lookup sheet's. The first row of the Definition section.
    @ViewBuilder
    var compositeGlossRow: some View {
        if let compositeGloss {
            HStack(spacing: 6) {
                Text(compositeGloss)
                    .font(.subheadline)
                Button {
                    showingCompositeGlossInfo = true
                } label: {
                    Image(systemName: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Where this meaning comes from")
                Spacer(minLength: 0)
            }
            .alert("AI Guess", isPresented: $showingCompositeGlossInfo) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(CompositeGlossGuesser.explanation(surface: word.surface, lemmaLine: compositeGlossLemmaLine ?? word.surface))
            }
        }
    }

    // True for a surface made of several dictionary words that is not a word of its own (歌い続けてゆく):
    // its page links to those words instead of posing as the first one's.
    var isMultiWordForm: Bool {
        guard compositeGlossLemmaLine?.contains(" + ") == true, let entry = savedDisplayData?.entry else { return false }
        return entry.kanjiForms.contains { $0.text == word.surface } == false
            && entry.kanaForms.contains { $0.text == word.surface } == false
    }

    // The page body of a multi-word form: its meaning as a whole (the AI line), then a row for each
    // dictionary entry it is made of, each opening that word's own page. No definition, forms or other
    // sections of the first word, which would pass for the whole form's.
    @ViewBuilder
    var wordPartsSection: some View {
        if let line = compositeGlossLemmaLine, let parts = activeLexicon?.lemmaLineComponents(line) {
            Section("Components") {
                compositeGlossRow
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    if let entry = part.entry {
                        Button {
                            historyStore.record(canonicalEntryID: entry.entryId, surface: entry.primarySearchSurface)
                            presentedRelatedSavedWord = ephemeralSavedWord(for: entry)
                        } label: {
                            relatedWordRow(entry)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(part.lemma)
                    }
                }
            }
        }
    }

    // The word's own example sentences (those not routed to a sense card), plus one from each further word
    // of a multi-word form when the word has examples of its own.
    @ViewBuilder
    var wordExamplesSection: some View {
        // Examples — only the sentences that didn't route to a specific sense.
        // Per-sense examples render inside each sense card via senseCard(sentences:).
        // The word's own first example, then one from each further word of a multi-word form, then the rest.
        // A multi-word form has no sense cards to hold routed examples, so its sentences are all those that
        // contain the form itself (not ones found by its first word's spellings).
        let own = isMultiWordForm
            ? (savedDisplayData?.sentences ?? []).filter { $0.japanese.contains(word.surface) }
            : savedDisplayData?.unroutedSentences ?? []
        // A word with none of its own shows no Examples: a sentence about only one of its parts would
        // read as an example of the word. A word that is itself a dictionary entry (生まれ変わる) takes
        // no part sentences either; only a multi-word form borrows one from each of its parts.
        let extras = own.isEmpty || isMultiWordForm == false ? [] : componentSentences.filter { extra in own.contains { $0.japanese == extra.japanese } == false }
        let candidates = Array(own.prefix(1)) + extras + Array(own.dropFirst())
        // Only sentences that will appear count: those found to hide are dropped before the first three
        // are taken and before "Show N more" is counted, so the label never promises more than it reveals.
        let unrouted = candidates.filter { exampleShown[exampleKey($0)] != false }
        // The label waits until every candidate has been checked, or its count could still change.
        let allChecked = candidates.allSatisfy { exampleShown[exampleKey($0)] != nil }
        if unrouted.isEmpty == false {
            // Up to three examples show before the button; a multi-word form always shows its one per part.
            let collapsedCount = max(3, 1 + extras.count)
            let shown = sentencesExpanded ? unrouted : Array(unrouted.prefix(collapsedCount))
            Section("Examples") {
                ForEach(shown, id: \.japanese) { pair in
                    exampleRow(pair)
                }
                if allChecked && unrouted.count > collapsedCount {
                    Button(sentencesExpanded ? "Show fewer" : "Show \(unrouted.count - collapsedCount) more…") {
                        sentencesExpanded.toggle()
                    }
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                }
            }
            .task(id: candidates.map(exampleKey)) { await checkExamples(candidates) }
        } else if candidates.isEmpty == false && allChecked == false {
            Color.clear.frame(height: 0).task(id: candidates.map(exampleKey)) { await checkExamples(candidates) }
        }
    }

    // One example sentence row of the Examples section.
    func exampleRow(_ pair: SentencePair) -> ExampleSentenceView {
        ExampleSentenceView(
            japanese: pair.japanese,
            english: pair.english,
            highlightSurfaces: (pair.highlight.map { [$0] } ?? []) + exampleHighlightSurfaces,
            acceptedReadings: exampleAcceptedReadings,
            isHighlightVerified: pair.highlight != nil,
            indexedRuby: pair.ruby,
            segmenter: segmenter,
            surfaceReadingData: surfaceReadingData,
            kanjiReadingFallback: kanjiReadingFallback,
            textSize: 17,
            onSpeak: { speak($0) },
            onOpenWord: { openExampleWord($0) },
            hasEntry: { exampleEntry(for: $0) != nil }
        )
    }

    // What a candidate's check is stored under: its text plus the readings the page accepts for the word,
    // since the same sentence can show for one reading of a word and hide for another.
    func exampleKey(_ pair: SentencePair) -> String {
        pair.japanese + "|" + exampleAcceptedReadings.joined(separator: ",")
    }

    // Asks each candidate example whether it will show, recording the answers so the Examples section
    // can fill its first three and count its remainder from sentences that appear.
    func checkExamples(_ candidates: [SentencePair]) async {
        for pair in candidates where exampleShown[exampleKey(pair)] == nil {
            let shows = await exampleRow(pair).isShown()
            if Task.isCancelled { return }
            exampleShown[exampleKey(pair)] = shows
        }
    }

    // Definition, sublattice Paths, and Forms — the sections most directly about "what does this
    // word mean and how does it inflect," ahead of the more peripheral metadata in
    // wordDetailMetadataSections below.
    @ViewBuilder
    var wordDetailDefinitionSections: some View {
        // Single Definition section with all matching entries sorted most- to least-common.
        // Each entry's senses are preceded by an entry label + frequency tier. Non-saved
        // entries that have no everyday kanji AND whose senses are all `uk` are dropped
        // — these are kana-natural homonyms whose archive-only kanji forms add noise
        // without helping the learner. The user's saved entry is always kept so they
        // can manage selection on it.
        let savedEntryID = activeEntryID
        // Words sharing this spelling (抱く いだく / だく) are listed in the Same Spelling
        // section instead, each opening its own page, so they're left out here.
        let sameSpellingIDs = Set(sameSpellingEntries.map(\.entryId))
        // A particle written in kana (よ, は) is not the kanji words that happen to be read the same
        // (夜, 歯): its page lists only other particles, not those homophones.
        let isParticle: (DictionaryEntry) -> Bool = { entry in
            entry.senses.contains { ($0.pos ?? "").components(separatedBy: ",").contains("prt") }
        }
        let leadIsKanaParticle = ScriptClassifier.isPureKana(word.surface)
            && allDisplayData.first { $0.entry.entryId == savedEntryID }.map { isParticle($0.entry) } == true
        let filteredData = allDisplayData.filter { data in
            if sameSpellingIDs.contains(data.entry.entryId) { return false }
            if data.entry.entryId == savedEntryID { return true }
            if leadIsKanaParticle && isParticle(data.entry) == false { return false }
            let kanjiHopeless = data.entry.hasNoEverydayKanji
            let allUK = data.entry.allSensesUsuallyKana
            return !(kanjiHopeless && allUK)
        }
        // The saved word's own entry leads (朝's "morning" is first on the page of the word saved as 朝,
        // not under 麻 for sharing its reading); the homophones follow by frequency.
        // A kana spelling leads with the words normally written in kana (いつか: 何時か "sometime", not
        // 五日 "the 5th") when no other word reading that way is common: measured over the dictionary,
        // a kanji homophone ranked in the top 3000 (書く for かく, 帰る for かえる) is what the kana
        // means, and beyond that the usually-kana word is. Both stay listed; this only orders them.
        let isKanaSpelling = ScriptClassifier.isPureKana(word.surface)
        let usuallyKanaEntryIDs = Set(filteredData.map(\.entry).filter { entry in
            entry.kanaForms.first?.text == word.surface
                && entry.senses.contains { ($0.misc ?? "").split(separator: ",").contains("uk") }
        }.map(\.entryId))
        let kanaLeads = isKanaSpelling && usuallyKanaEntryIDs.isEmpty == false
            && filteredData.map(\.entry).filter { usuallyKanaEntryIDs.contains($0.entryId) == false }
                .allSatisfy { ($0.frequencyRank ?? Int.max) >= 3000 }
        // The opened entry leads, except when it is only the default (not saved) and the kana-written
        // word is to lead.
        let leadEntryID: Int64? = kanaLeads && isActiveEntrySaved == false ? nil : savedEntryID
        let sortedData = filteredData.sorted {
            if ($0.entry.entryId == leadEntryID) != ($1.entry.entryId == leadEntryID) { return $0.entry.entryId == leadEntryID }
            if kanaLeads, usuallyKanaEntryIDs.contains($0.entry.entryId) != usuallyKanaEntryIDs.contains($1.entry.entryId) {
                return usuallyKanaEntryIDs.contains($0.entry.entryId)
            }
            let a = FrequencyData(frequencyRank: $0.entry.frequencyRank, wordfreqZipf: $0.entry.wordfreqZipf).normalizedScore ?? -1
            let b = FrequencyData(frequencyRank: $1.entry.frequencyRank, wordfreqZipf: $1.entry.wordfreqZipf).normalizedScore ?? -1
            // A kana spelling's wordfreq count is shared by every homophone (あさ for 朝 and 麻), so
            // equal scores fall back to each entry's own rank.
            if a == b { return ($0.entry.frequencyRank ?? Int.max) < ($1.entry.frequencyRank ?? Int.max) }
            return a > b
        }
        if sortedData.isEmpty == false {
            Section("Definition") {
                compositeGlossRow
                // What this expression is built from, above its glosses — おとなになる reads as
                // おとな + に + なる rather than as an opaque unit. Only ever populated for
                // multi-word expressions (see DictionaryStore.fetchDecomposition), so a plain
                // word's Definition section is unchanged.
                if entryDecomposition.count > 1 {
                    decompositionRow
                        .listRowSeparator(.hidden)
                }
                // Prefer the word's own definition when it has one; fall back to the
                // component decomposition only when no entry has senses. The breakdown
                // still appears in the separate Components section regardless.
                let hasDefinition = sortedData.contains { $0.entry.senses.isEmpty == false }
                if wordComponents.isEmpty == false && hasDefinition == false {
                    // No definition for the whole word — show its component breakdown.
                    ForEach(wordComponents, id: \.surface) { component in
                        VStack(alignment: .leading, spacing: 0) {
                            // Component label row with optional auxiliary badge.
                            HStack(spacing: 6) {
                                Text(component.surface)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                if isAuxiliaryComponent(component.surface) {
                                    Text("auxiliary")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(Color.purple)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.purple.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                }
                            }
                            .padding(.bottom, 4)

                            if let gloss = component.gloss {
                                Text(gloss)
                                    .font(.subheadline)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                } else {
                    // Hierarchical layout — entry > sense > gloss.
                    // Each sense renders as its own bordered card. The header strip at
                    // the top of the card aggregates POS, frequency tier, and any misc
                    // tags (uk/arch/etc.) so all entry- and sense-level metadata sits
                    // together. Tapping the header toggles the whole-sense selection.
                    // Each gloss renders as a smaller bordered sub-card; tapping one
                    // toggles a gloss-level selection. Mutual exclusion is enforced in
                    // the toggle handlers (see toggleSenseSelection / toggleGlossSelection).
                    //
                    // Flattened across entries (rather than nested ForEach per entry) so one
                    // cap/expand toggle covers the whole section — light verbs like する carry
                    // dozens of senses on a single entry that would otherwise push every other
                    // section off the initial screen.
                    let allRows = sortedData.flatMap { data -> [(entryID: Int64, entry: DictionaryEntry, isSavedEntry: Bool, idx: Int, sense: DictionaryEntrySense, refs: [SenseReference], sentences: [SentencePair])] in
                        let isSavedEntry = data.entry.entryId == activeEntryID
                        // The senses the lookup sheet would list for this form: those whose reading and
                        // spelling restrictions fit it (様 read よう is "appearance", not "Mr"), the
                        // usually-kana senses first for a kana spelling. `idx` stays the sense's own
                        // position in the entry, which the selection state and cross-references key on.
                        let applicable = DictionaryEntry.sensesLeadingWithKanaUsage(
                            data.entry.senses(forReading: headerReading(entry: savedDisplayData?.entry), kanji: word.surface),
                            surface: word.surface
                        ).map(\.senseID)
                        let shownSenses = data.entry.senses.enumerated()
                            .filter { applicable.contains($0.element.senseID) }
                            .sorted { applicable.firstIndex(of: $0.element.senseID)! < applicable.firstIndex(of: $1.element.senseID)! }
                        return shownSenses.map { idx, sense in
                            let senseRefs = isSavedEntry
                                ? senseReferences.filter { $0.senseOrderIndex == idx }
                                : []
                            let senseSentences = data.sentencesBySenseID[sense.senseID] ?? []
                            return (data.entry.entryId, data.entry, isSavedEntry, idx, sense, senseRefs, senseSentences)
                        }
                    }
                    let senseCap = 5
                    let shownRows = definitionsExpanded ? allRows : Array(allRows.prefix(senseCap))
                    ForEach(Array(shownRows.enumerated()), id: \.offset) { _, row in
                        senseCard(
                            sense: row.sense,
                            entryID: row.entryID,
                            entry: row.entry,
                            isSavedEntry: row.isSavedEntry,
                            refs: row.refs,
                            sentences: row.sentences
                        )
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        // Scroll anchor so a homonym re-point can bring this card into view.
                        .id("def-\(row.entryID)-\(row.idx)")
                    }
                    if allRows.count > senseCap {
                        Button(definitionsExpanded ? "Show fewer" : "Show \(allRows.count - senseCap) more…") {
                            definitionsExpanded.toggle()
                        }
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
        } else if hasAttemptedLoad {
            // A real lookup ran against a live dictionaryStore and came back with nothing —
            // most commonly a Word-of-the-Day notification whose entryID/surface no longer
            // resolves because the dictionary was rebuilt after the notification was baked
            // (see loadDisplayData in WordDetailView+Helpers.swift). Without this, the sheet
            // would stay silently blank below the header forever.
            ContentUnavailableView(
                "Couldn't load this word",
                systemImage: "exclamationmark.triangle",
                description: Text("It may have changed in a dictionary update. Search for it again from the Words tab.")
            )
            Button("Retry") {
                Task { await loadDisplayData() }
            }
        }

        // Sublattice paths — all valid segmentation paths through the surface, as a node/edge
        // diagram. Skipped when the compound-verb header (base + auxiliary, with glosses)
        // already answers the same "how does this decompose" question more clearly — showing
        // both duplicated the same insight in two places, one clean (header) and one raw (this).
        // Switched off (see WordDetailView+SublatticeDiagram.swift for how to re-enable).
        #if DEBUG && SUBLATTICE_DIAGRAM
        if sublatticePaths.count > 1, derivation?.compoundVerbParts == nil {
            Section("Paths") {
                sublatticeDiagram
            }
        }
        #endif

        wordFormsSection
    }

    // The key conjugations of a verb or i-adjective, with an "All conjugations" row; for a multi-word
    // form, those of the form itself (see conjugationBase), not of its first word.
    @ViewBuilder
    var wordFormsSection: some View {
        // Forms section — shown for verbs and i-adjectives. Displays te-form / negative /
        // past inline, with an "All conjugations" row that opens ConjugationSheetView.
        if canConjugate {
            let keyForms = verbClass.map { VerbConjugator.keyForms(for: conjugationBase, verbClass: $0) }
                ?? VerbConjugator.adjectiveKeyForms(for: conjugationBase)
            if keyForms.isEmpty == false {
                Section("Forms") {
                    ForEach(keyForms, id: \.label) { form in
                        HStack {
                            Text(form.surface)
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                            Text(form.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            speak(form.surface)
                        }
                    }
                    Button {
                        showingConjugations = true
                    } label: {
                        HStack {
                            Text("All conjugations")
                                .foregroundStyle(Color.accentColor)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }

    // Everything past Forms: alternate spellings, examples, word/kanji components, related
    // words, synonyms, loanword origin, pitch accent, review stats, source notes/lists, and the
    // personal note field.
    @ViewBuilder
    var wordDetailMetadataSections: some View {
        // Alternate spellings and other readings — driven by saved entry only. Kept as separate
        // sections (not merged into one list) since they answer different questions: alternate
        // kanji spellings are the same word, same reading, different kanji, while other kana
        // forms are different PRONUNCIATIONS of the same kanji, not alternate spellings of the
        // same sound (see WordVariants).
        if let entry = savedDisplayData?.entry {
            let alternates = alternateSpellings(entry: entry)
            if alternates.isEmpty == false {
                Section("Also Written As") {
                    ForEach(alternates, id: \.self) { spelling in
                        HStack {
                            Text(spelling)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if isUsuallyKana(entry: entry) {
                                Text("usually kana")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }

            let readings = otherReadings(entry: entry)
            if readings.isEmpty == false {
                Section("Other Readings") {
                    ForEach(readings, id: \.self) { reading in
                        Text(reading)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }

        wordExamplesSection

        // Components
        if wordComponents.isEmpty == false {
            Section("Components") {
                ForEach(wordComponents, id: \.surface) { component in
                    HStack {
                        Text(component.surface)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if let gloss = component.gloss {
                            Text(gloss)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }

        // Kanji breakdown — one row per unique kanji character found in the surface.
        // Tapping a row presents the full KanjiDetailView sheet.
        if kanjiInfos.isEmpty == false {
            Section("Kanji") {
                ForEach(kanjiInfos, id: \.literal) { info in
                    Button {
                        presentedKanjiInfo = info
                    } label: {
                        kanjiRowContent(info)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        // Related words in a single "Related Words" list (relatedItems), each tagged with its
        // relationship, capped with a "Show # more…" button. Synonyms (JMdict xref "see also"
        // cross-references) stay in their own section below.
        let relatedItems = relatedItems

        if isRelatedUnavailable {
            Section("Related Words") {
                Label("Related words unavailable (see the log)", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        if relatedItems.isEmpty == false {
            let shownRelated = relatedExpanded ? relatedItems : Array(relatedItems.prefix(5))
            Section("Related Words") {
                ForEach(shownRelated, id: \.entry.entryId) { item in
                    Button {
                        // Treat the tap as a lookup — record before presenting so the
                        // word lands in the History tab the same way a top-level search
                        // result would (see WordsView+Search line 205).
                        historyStore.record(canonicalEntryID: item.entry.entryId, surface: item.entry.primarySearchSurface)
                        presentedRelatedSavedWord = ephemeralSavedWord(for: item.entry)
                    } label: {
                        relatedWordRow(item.entry, relationLabel: item.relationLabel)
                    }
                    .buttonStyle(.plain)
                }
                if relatedItems.count > 5 {
                    Button(relatedExpanded ? "Show fewer" : "Show \(relatedItems.count - 5) more…") {
                        relatedExpanded.toggle()
                    }
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                }
            }
        }

        if synonymEntries.isEmpty == false {
            Section("Synonyms") {
                ForEach(synonymEntries, id: \.entryId) { entry in
                    Button {
                        historyStore.record(canonicalEntryID: entry.entryId, surface: entry.primarySearchSurface)
                        presentedRelatedSavedWord = ephemeralSavedWord(for: entry)
                    } label: {
                        relatedWordRow(entry)
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        // Loanword origin section — shown only when the entry has JMdict lsource data.
        if loanwordSources.isEmpty == false {
            Section("Origin") {
                ForEach(Array(loanwordSources.enumerated()), id: \.offset) { _, source in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            if let sourceWord = source.content, sourceWord.isEmpty == false {
                                Text(sourceWord)
                                    .font(.subheadline.weight(.medium))
                            }
                            Text(languageName(for: source.lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if source.wasei {
                            metadataLabel("wasei")
                        }
                        if source.lsType == .part {
                            metadataLabel("partial")
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }

        // Pitch Accent section — uses data already present in WordDisplayData.
        // Uses offset as the id because multiple entries can share the same kana value.
        if let pitchAccents = savedDisplayData?.pitchAccents, pitchAccents.isEmpty == false {
            Section("Pitch Accent") {
                ForEach(Array(pitchAccents.enumerated()), id: \.offset) { _, pa in
                    PitchAccentView(accent: pa)
                }
            }
        }

        // Homophones sit right under Pitch Accent: both are about how the word sounds.
        homophonesSection

        // Names — JMnedict's readings of the surface as a proper name, usual reading first. Collapsed
        // until opened, below the word's own sections: a common word's name readings are a long aside.
        if names.isEmpty == false {
            Section("Names") {
                DisclosureGroup(names.count == 1 ? "1 name" : "\(names.count) names", isExpanded: $namesExpanded) {
                    ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(name.reading)
                                Spacer()
                                Text(name.types.map(DictionaryStore.nameTypeLabel).joined(separator: ", "))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            if name.gloss.isEmpty == false {
                                Text(name.gloss)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }

        // Review statistics section — always shown; "Not yet reviewed" for words never studied.
        Section("Review") {
            if let stats = wordsStore.stats[activeEntryID] {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Correct")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(stats.correct)")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    VStack(alignment: .center, spacing: 2) {
                        Text("Again")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(stats.again)")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Accuracy")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let acc = stats.accuracy {
                            Text("\(Int(acc * 100))%")
                                .font(.title3.weight(.semibold))
                        } else {
                            Text("—")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)

                if let lastReviewed = stats.lastReviewedAt {
                    HStack {
                        Text("Last reviewed")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(lastReviewed, format: .relative(presentation: .named))
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                }
            } else {
                Text("Not yet reviewed")
                    .foregroundStyle(.secondary)
            }
        }

        // Source notes (songs) this word was saved from — many-to-many relationship.
        // Sits ABOVE the personal-note section so membership context comes first.
        // Read from the live saved word (currentSavedWord) rather than the immutable `word`
        // so a re-point's carried-over notes/lists are reflected without reopening the view.
        let sourceNotes = currentSavedWord.sourceNoteIDs.compactMap { notesStore.note(withID: $0) }
            .sorted { $0.title < $1.title }
        // Resolve list objects from IDs so the user sees human-readable labels keyed by stable UUID.
        let memberLists = wordListsStore.lists
            .filter { currentSavedWord.wordListIDs.contains($0.id) }
            .sorted { $0.name < $1.name }
        // Shown when the word belongs to a source note or a list, or when there's a list it could be
        // added to — otherwise the header reads "Saved" over nothing.
        if sourceNotes.isEmpty == false || wordListsStore.lists.isEmpty == false {
            Section("Saved") {
                ForEach(sourceNotes, id: \.id) { note in
                    Button {
                        openSourceNote(note, in: .text)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(note.title, systemImage: "doc.text")
                                .font(.subheadline)
                            // The note's lines the word occurs in (the starred one first), so the source shows its context.
                            ForEach(Array(originLines(in: note).enumerated()), id: \.offset) { _, line in
                                Text(line.text)
                                    .font(.footnote)
                                    .foregroundStyle(line.isPointed ? .primary : .secondary)
                                    .padding(.leading, 28)
                            }
                        }
                    }
                    // Same spot, other views of it: the lyrics view seeked to the word's line, or the
                    // breakdown scrolled to it.
                    .contextMenu {
                        Button("Open in Read", systemImage: "doc.text") {
                            openSourceNote(note, in: .text)
                        }
                        if note.audioAttachmentID != nil {
                            Button("Open Line in Lyrics", systemImage: "music.mic") {
                                openSourceNote(note, in: .lyrics)
                            }
                        }
                        Button("Open Line in Breakdown", systemImage: "list.bullet.rectangle") {
                            openSourceNote(note, in: .breakdown)
                        }
                    }
                }
                ForEach(memberLists, id: \.id) { list in
                    Label(list.name, systemImage: "list.bullet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                // Every list with a checkmark on the ones holding this word; tapping toggles
                // membership, saving the word first when it isn't saved yet.
                if wordListsStore.lists.isEmpty == false {
                    Menu {
                        ForEach(wordListsStore.lists) { list in
                            Button {
                                toggleListMembership(listID: list.id)
                            } label: {
                                if currentSavedWord.wordListIDs.contains(list.id) {
                                    Label(list.name, systemImage: "checkmark")
                                } else {
                                    Text(list.name)
                                }
                            }
                        }
                    } label: {
                        Label("Add to List", systemImage: "folder.badge.plus")
                            .font(.subheadline)
                    }
                }
            }
        }

        // Personal note — editable free-form text for mnemonics, context, etc.
        Section("Note") {
            TextField("Add a personal note…", text: $personalNoteText, axis: .vertical)
                .lineLimit(1...6)
                .onChange(of: personalNoteText) {
                    let trimmed = personalNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
                    wordsStore.updatePersonalNote(
                        id: activeEntryID,
                        note: trimmed.isEmpty ? nil : trimmed
                    )
                }
        }
    }
}
