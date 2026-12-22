import SwiftUI

// Data-loading and presentation helpers for WordDetailView: the live saved-word lookup,
// the async display-data/related-words/conjugation loader, reading inflection, and the
// small reusable row/label view builders. Extracted from WordDetailView so the primary
// file stays under the line-count invariant.
extension WordDetailView {
    // Thin shim kept so call sites inside this view extension stay short and readable;
    // the actual factory lives on SavedWord so KanjiDetailView (and any future caller)
    // can share it without duplicating the surface-picking logic.
    func ephemeralSavedWord(for entry: DictionaryEntry) -> SavedWord {
        SavedWord.ephemeral(for: entry)
    }

    // Opens the dictionary entry for a word tapped inside an example sentence: an inflected surface
    // resolves to its lemma first, then the entry is recorded to history and shown in the nested
    // sheet. Silently does nothing when the word has no entry (particles' punctuation, names).
    func openExampleWord(_ surface: String) {
        guard let entry = exampleEntry(for: surface) else { return }
        historyStore.record(canonicalEntryID: entry.entryId, surface: entry.primarySearchSurface)
        presentedRelatedSavedWord = ephemeralSavedWord(for: entry)
    }

    // The dictionary entry a word in an example sentence opens, if any. One resolution shared by the
    // tap and by the underline that marks which words are tappable.
    func exampleEntry(for surface: String) -> DictionaryEntry? {
        guard let dictionaryStore else { return nil }
        let target = activeLexicon?.lemma(surface: surface).first ?? surface
        let mode: LookupMode = ScriptClassifier.containsKanji(target) ? .kanjiAndKana : .kanaOnly
        return (logged({ try dictionaryStore.lookup(surface: target, mode: mode) }))?.first
    }

    // Chip strip for the WordDetail header when the saved word matches a structured-morpheme
    // derivation (currently only ～がり屋). Each chip stacks the form (body) over its role
    // (caption2, secondary) inside a capsule; FlowLayout lets a 4-chip strip wrap to a
    // second line on narrow phones rather than truncate. The whole strip carries a single
    // VoiceOver label built from the morpheme summary so the screen reader doesn't read each
    // chip's form and role as two separate items.
    @ViewBuilder
    func derivationMorphemeChips(_ morphemes: [DerivationAnalyzer.Morpheme]) -> some View {
        FlowLayout(spacing: 6) {
            ForEach(Array(morphemes.enumerated()), id: \.offset) { _, morpheme in
                VStack(spacing: 1) {
                    Text(morpheme.form)
                        .font(.subheadline.weight(.medium))
                    if morpheme.role.isEmpty == false {
                        Text(morpheme.role)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.secondary.opacity(0.12)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(morphemes.map { $0.role.isEmpty ? $0.form : "\($0.form) \($0.role)" }.joined(separator: ", "))
    }

    // One outlined capsule of the header's metadata run (a part of speech, the frequency tier, the JLPT
    // level …), so they all read as the same kind of thing.
    func metadataChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1))
            .fixedSize()
    }

    // SF Symbol for the header's save/learned toggle: a plain checkmark when learned, a plain
    // question mark when explicitly not-learned, else the save star (filled when saved). Mirrors
    // the row's learnedIcon so the same mark reads identically in the list and the detail header.
    func detailLearnedIcon(state: LearnedState, saved: Bool) -> String {
        switch state {
        case .learned:    return "checkmark"
        case .notLearned: return "questionmark"
        case .unmarked:   return saved ? "star.fill" : "star"
        }
    }

    // Reads the live saved word from the store so the picker reflects toggled state immediately.
    // Falls back to the SavedWord the view was opened with for the brief window before the store
    // publish reaches @EnvironmentObject.
    var currentSavedWord: SavedWord {
        wordsStore.word(forEntryID: activeEntryID) ?? word
    }
    // The picked definitions: the saved word's, or for a word that isn't saved the ones kept on its
    // history row.
    var currentSelectedSenseIDs: [Int64] {
        isActiveEntrySaved ? currentSavedWord.selectedSenseIDs : historyStore.selection(for: activeEntryID).senseIDs
    }
    var currentSelectedGlosses: [GlossRef] {
        isActiveEntrySaved ? currentSavedWord.selectedGlosses : historyStore.selection(for: activeEntryID).glosses
    }

    // Delegates to the unit-tested WordVariants helper. Surfaces alternate kanji
    // spellings (same reading, different kanji) for kanji-bearing saved surfaces;
    // returns [] for pure-kana surfaces (see WordVariants for the rationale).
    func alternateSpellings(entry: DictionaryEntry) -> [String] {
        WordVariants.alternateSpellings(savedSurface: word.surface, entry: entry)
    }

    // Delegates to the unit-tested WordVariants helper. Surfaces this entry's other valid
    // readings — different pronunciations of the same kanji, not alternate spellings of the
    // same sound (see WordVariants for the rationale, e.g. 振り子's しんし alongside ふりこ).
    func otherReadings(entry: DictionaryEntry) -> [String] {
        WordVariants.otherReadings(savedSurface: word.surface, entry: entry)
    }

    // Returns true when the entry flags the word as usually written in kana alone.
    func isUsuallyKana(entry: DictionaryEntry) -> Bool {
        entry.senses.contains { ($0.misc ?? "").contains("uk") }
    }

    // Fetches display data for all entries matching the saved surface, placing the saved entry first.
    // This ensures all homophone entries are shown while keeping the saved entry's context primary.
    func loadDisplayData() async {
        guard let dictionaryStore else { return }
        let surface = word.surface
        let savedEntryID = activeEntryID

        let (results, variants) = await Task { @MainActor in
            // Look up all entries matching the surface, choosing mode by script. This is NOT a
            // no-op: the two modes return the same *result set* for a pure-kana surface (kana
            // can't match a kanji column), but they ORDER differently. The demonstrative/particle
            // POS boost in fetchMatchedEntries is gated to `matchKana && !matchKanji`, so only
            // .kanaOnly promotes その (adj-pn "that") above its rare homograph 園 ("garden"). A
            // prior "these are identical, simplify to .kanjiAndKana" edit silently disabled that
            // boost and buried その's primary sense in 3rd place under the archaic garden entry.
            let mode: LookupMode = ScriptClassifier.containsKanji(surface) ? .kanjiAndKana : .kanaOnly
            let entries = (logged({ try dictionaryStore.lookup(surface: surface, mode: mode) })) ?? []

            // Build display data for each entry, saved entry first.
            var ordered: [WordDisplayData] = []
            var rest: [WordDisplayData] = []
            for entry in entries {
                if let data = logged({ try dictionaryStore.fetchWordDisplayData(entryID: entry.entryId, surface: surface) }) {
                    if entry.entryId == savedEntryID {
                        ordered.insert(data, at: 0)
                    } else {
                        rest.append(data)
                    }
                }
            }
            // If saved entry wasn't in the lookup results, fetch it directly.
            if ordered.isEmpty {
                if let data = logged({ try dictionaryStore.fetchWordDisplayData(entryID: savedEntryID, surface: surface) }) {
                    ordered.append(data)
                }
            }
            var combined = ordered + rest

            // Heteronym readings: gather every reading that shares this word's everyday-kanji spelling
            // (抱く → いだく / だく / うだく), each tied to its own JMdict entry, reusing the Read-tab
            // lookup sheet's gathering (ReadingVariants). The inflected-surface lookup above only
            // resolves one of the homographs, so the siblings would otherwise never be listed or
            // navigable. Siblings not already present are appended; archaic/obscure-only ones are
            // dropped unless the user opted in. Skipped entirely for pure-kana words (no shared
            // spelling — kana homophones are different words, not alternate readings).
            // Gather on the everyday kanji spelling that matches the surface. When the saved surface
            // is itself a kanji form (e.g. 様 for a word saved on the 様 spelling) use it directly —
            // otherwise a word whose surface kanji is a *secondary* spelling of its entry (様 is a
            // rare form of ためし, whose primary kanji is 例) would gather readings of the unrelated
            // primary kanji. For inflected surfaces (抱かれ, not a kanji form) fall back to the
            // entry's first everyday kanji (抱く).
            let savedEntry = combined.first?.entry
            let lemmaSurface: String = {
                guard let savedEntry else { return surface }
                if savedEntry.kanjiForms.contains(where: { $0.text == surface }) { return surface }
                return savedEntry.firstEverydayKanji?.text ?? surface
            }()
            var heteronyms: [ReadingVariants.Variant] = []
            if ScriptClassifier.containsKanji(lemmaSurface) {
                // Keep only readings whose entry writes lemmaSurface as an everyday kanji form; this
                // drops entries where the shared spelling is a rare/secondary form (様 as a rare
                // spelling of ためし) that would pollute the switcher with unrelated words. The saved
                // entry is always kept so the current reading never vanishes from its own switcher.
                heteronyms = ReadingVariants.variants(
                    surface: lemmaSurface,
                    lexicon: activeLexicon,
                    store: dictionaryStore,
                    segmenter: segmenter,
                    surfaceReadingData: surfaceReadingData
                ).filter { variant in
                    guard let entry = variant.entry else { return false }
                    if entry.entryId == savedEntryID { return true }
                    return entry.kanjiForms.contains {
                        $0.text == lemmaSurface && DictionaryEntry.kanjiFormIsNonEveryday(info: $0.info) == false
                    }
                }
                let includeArchaic = DictionarySettings.includeArchaicReadings
                var presentIDs = Set(combined.map { $0.entry.entryId })
                for variant in heteronyms {
                    guard let sibling = variant.entry, presentIDs.contains(sibling.entryId) == false else { continue }
                    if includeArchaic == false && DefaultSenseSelection.isEntirelyLowPriority(sibling) { continue }
                    if let data = logged({ try dictionaryStore.fetchWordDisplayData(entryID: sibling.entryId, surface: surface) }) {
                        combined.append(data)
                        presentIDs.insert(sibling.entryId)
                    }
                }
            }
            return (combined, heteronyms)
        }.value

        allDisplayData = results
        readingVariants = variants
        hasAttemptedLoad = true
        do {
            names = try dictionaryStore.lookupNames(surface: surface)
        } catch {
            AppLog.error(.dictionary, "Name lookup failed for \(surface): \(error)")
            names = []
        }

        guard results.isEmpty == false else { return }
        let store = dictionaryStore

        // Analyze the dictionary base form, not the (possibly inflected) saved surface, so the
        // derivation rules match conjugated saves too (生まれた → 生まれる, 生きてゆいた → 生きてゆく).
        // Use the saved surface when it is itself a base form; otherwise fall back to the entry's
        // primary kanji/kana headword.
        let analysisForm: String = {
            guard let entry = results.first?.entry else { return surface }
            let forms = entry.kanjiForms.map(\.text) + entry.kanaForms.map(\.text)
            if forms.contains(surface) { return surface }
            return entry.kanjiForms.first?.text ?? entry.kanaForms.first?.text ?? surface
        }()

        // Fetch components and sublattice paths via segmenter when available.
        if let segmenter {
            // Opened from a notification at launch, the dictionary may not have loaded yet.
            await segmenter.waitUntilLoaded()
            let result = segmenter.longestMatchResult(for: surface)
            // Per-position lemmas of the chosen path, reused for compound-verb derivation
            // detection. edge.lemma is only ever populated by SegmentListView's own display
            // hydration, never by buildLattice itself — it's empty here, so resolve each edge's
            // surface through preferredLemma to get a real dictionary form (食べ → 食べる).
            // preferring: DerivationAnalyzer.auxiliaryVerbs so a tail like 歩いてゆこう's "ゆこう"
            // resolves to the auxiliary ゆく rather than to itself — see preferredLemma(for:preferring:).
            var componentLemmas = result.selectedEdges.map {
                segmenter.preferredLemma(for: $0.surface, preferring: DerivationAnalyzer.auxiliaryVerbs) ?? $0.surface
            }

            // Compound verbs (食べ始める = 食べ-stem + auxiliary 始める) sometimes collapse to a
            // single selected edge via Deinflector's compoundVerbRecoveryForms — correct for the
            // chosen lookup path, but it discards the auxiliary for derivation detection below.
            // The full lattice (not just the winning path) still holds the natural two-token
            // split as its own edges; recover it so DerivationAnalyzer can still name the compound.
            if componentLemmas.count < 2,
               let rawSplit = LatticeEdge.auxiliaryVerbSplit(
                   from: result.latticeEdges,
                   auxiliaries: DerivationAnalyzer.auxiliaryVerbs,
                   lemmaResolver: { segmenter.preferredLemma(for: $0, preferring: DerivationAnalyzer.auxiliaryVerbs) }
               ) {
                componentLemmas = rawSplit.map { segmenter.preferredLemma(for: $0, preferring: DerivationAnalyzer.auxiliaryVerbs) ?? $0 }
            }

            // Derivation description for the header — names the base word + affix for derived
            // forms (弱さ, お酒, 生まれる, 生きてゆく). The resolver hands the analyzer the JMdict POS
            // tags of any candidate lemma so it can confirm and label the base. nil → plain POS line.
            // A lexical compound verb (巡り会う → 巡る + 会う) has no auxiliary for the analyzer to find,
            // so CompoundVerbSplitter names its two verbs when nothing else matched.
            let detected = await Task { @MainActor () -> DerivationAnalyzer.Result? in
                let senseTags: (String) -> [[String]] = { lemma in
                    let entries = (logged({ try store.lookup(surface: lemma, mode: .kanjiAndKana) })) ?? []
                    return entries.flatMap { $0.senses.compactMap(\.pos) }.map { $0.components(separatedBy: ",") }
                }
                let analyzed = DerivationAnalyzer.analyze(
                    surface: analysisForm, components: componentLemmas,
                    baseResolver: { senseTags($0).flatMap { $0 } },
                    glossResolver: { lemma in
                        let entries = (logged({ try store.lookup(surface: lemma, mode: .kanjiAndKana) })) ?? []
                        return entries.first?.senses.first?.glosses.first
                    }
                )
                if let analyzed { return analyzed }
                return CompoundVerbSplitter.lexicalParts(verb: analysisForm, segmenter: segmenter, senseTags: senseTags).map { parts in
                    DerivationAnalyzer.Result(summary: "Compound verb — \(parts.base) + \(parts.auxiliary)", compoundVerbParts: parts)
                }
            }.value
            derivation = detected

            // Components breakdown. Primary path is data-driven affix decomposition (科学 + 的,
            // 子供 + たち), gated on JMdict bound-morpheme tags plus a real base word — see
            // affixBreakdown. Only when that finds nothing do we fall back to the (possibly
            // sublattice-recovered) compound components, and even then only when DerivationAnalyzer
            // recognized a real derivation (compound verb 食べ始める). An atomic word (その) matches
            // neither, so its Components section stays empty instead of showing a spurious kana split.
            let affixBreakdown = await Task { @MainActor in store.affixBreakdown(for: analysisForm) }.value
            if let affixBreakdown {
                wordComponents = affixBreakdown.map { (surface: $0.surface, gloss: $0.gloss) }
            } else if detected != nil, componentLemmas.count > 1 {
                let components = await Task { @MainActor in
                    componentLemmas.compactMap { lemma -> (String, String?)? in
                        let entries = logged({ try store.lookup(surface: lemma, mode: .kanjiAndKana) })
                        let gloss = entries?.first?.senses.first?.glosses.first
                        return (lemma, gloss)
                    }
                }.value
                wordComponents = components
            }

            // A form the lookup sheet names as several words (歌う + 続ける + ゆく) lists every one here,
            // not only the two the lattice's auxiliary split found, unless an affix breakdown applies.
            var lineComponents: [String] = []
            if affixBreakdown == nil,
               let line = activeLexicon?.lemmaLine(surface: word.surface),
               let parts = activeLexicon?.lemmaLineComponents(line), parts.count > 1 {
                wordComponents = parts.map { (surface: $0.lemma, gloss: $0.gloss?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)) }
                lineComponents = parts.map(\.lemma)
            }
            // One example sentence from each of the other words of such a form, so the Examples are
            // not only the first word's (歌う's, for 歌い続けてゆく).
            componentSentences = await Task { @MainActor in
                lineComponents.dropFirst().compactMap { lemma -> SentencePair? in
                    guard let entry = (logged({ try store.lookup(surface: lemma, mode: .kanjiAndKana) }))?.first else { return nil }
                    return (logged({ try store.fetchWordDisplayData(entryID: entry.entryId, surface: lemma) }))?.sentences.first
                }
            }.value

            // Use pre-computed paths from the lookup sheet; fall back to computing from the segmenter.
            let paths = initialSublatticePaths.isEmpty
                ? LatticeEdge.validPaths(from: result.latticeEdges)
                : initialSublatticePaths
            // Most-divided path (most segments) first, coarsest (fewest segments) last — the
            // "Paths" list below the diagram reads finest-grained-first.
            sublatticePaths = paths.sorted { $0.count > $1.count }
        }

        // Fetch kanji breakdown for each unique kanji character in the surface.
        let uniqueKanji = word.surface
            .map(String.init)
            .filter { ScriptClassifier.containsKanji($0) }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let infos = await Task { @MainActor in
            uniqueKanji.compactMap { literal in logged({ try store.fetchKanjiInfo(for: literal) }) }
        }.value
        kanjiInfos = infos

        // Related words — other entries sharing the headword's primary (first) kanji, ranked
        // by frequency. Approximates the reference's kanji-family "Related Words" list.
        // Excludes the saved entry and any entry whose kanji form is exactly the saved surface.
        if let primaryKanji = uniqueKanji.first {
            let savedID = activeEntryID
            let savedSurface = word.surface
            let related = await Task { @MainActor in
                (logged({ try store.searchEntriesContainingKanji(literal: primaryKanji, limit: 40) })) ?? []
            }.value
            relatedEntries = Array(
                related
                    .filter { $0.entryId != savedID }
                    .filter { entry in entry.kanjiForms.contains { $0.text == savedSurface } == false }
                    .prefix(30)
            )
        }

        // Related words by meaning: the entries nearest the word in the dictionary's word vectors,
        // tried under the spelling on screen first and then the entry's other spellings.
        let ownEntry = savedDisplayData?.entry
        let relatedForms = [word.surface] + (ownEntry?.kanjiForms.map(\.text) ?? []) + (ownEntry?.kanaForms.map(\.text) ?? [])
        let relatedOwnID = activeEntryID
        // The vectors load with the segmenter; asking before it is ready would report them missing.
        await segmenter?.waitUntilLoaded()
        let neighbours = await Task { @MainActor in
            activeLexicon?.relatedNeighbors(forms: relatedForms, ownEntryID: relatedOwnID, count: 40)
        }.value
        relatedNeighbors = neighbours ?? []
        isRelatedUnavailable = neighbours == nil
        if activeLexicon == nil { AppLog.error(.dictionary, "Related words unavailable: word page opened without a lexicon") }

        // Fetch cross-references, antonyms, and loanword origins for the saved entry.
        let savedID = activeEntryID
        let sources = await Task { @MainActor in
            (logged({ try store.fetchLoanwordSources(entryID: savedID) })) ?? []
        }.value
        loanwordSources = sources

        let refs = await Task { @MainActor in
            (logged({ try store.fetchSenseReferences(entryID: savedID) })) ?? []
        }.value
        senseReferences = refs

        // Decomposition of the spelling actually on screen, not of the entry's primary headword:
        // the kanji and kana forms are analyzed separately at build time, and a learner reading
        // おとなになる should see おとな + に + なる rather than 大人 + に + なる.
        let decomposition = await Task { @MainActor in
            (logged({ try store.fetchDecomposition(entryID: savedID, surface: analysisForm) })) ?? []
        }.value
        entryDecomposition = decomposition

        // Synonyms — resolve the saved entry's JMdict cross-references (xref "see also" links)
        // to full dictionary entries so they can be shown as their own browsable section. The
        // target may be a bare word or "word・reading・senseNum"; the leading element before the
        // first middle dot is the headword to look up. Entries already shown among the kanji-family
        // related words (and the saved entry itself) are skipped so nothing appears twice.
        let xrefHeads = refs
            .filter { $0.type == .xref }
            .map { String($0.target.split(separator: "・").first ?? "") }
            .filter { $0.isEmpty == false }
        if xrefHeads.isEmpty {
            synonymEntries = []
        } else {
            let excluded = Set(relatedEntries.map(\.entryId)).union([savedID])
            synonymEntries = await Task { @MainActor in
                var seen = excluded
                var resolved: [DictionaryEntry] = []
                for head in xrefHeads {
                    let matches = (logged({ try store.lookup(surface: head, mode: .kanjiAndKana) })) ?? []
                    guard let first = matches.first, seen.insert(first.entryId).inserted else { continue }
                    resolved.append(first)
                    if resolved.count >= 12 { break }
                }
                return resolved
            }.value
        }

    }

    // What a form made of several words conjugates as: the surface with its last word put in dictionary
    // form (歌い続けた → 歌い続ける, 歌い続けてゆく as is), and that last word's entry, which decides the
    // paradigm. Nil when the surface isn't made of several words or the last has no entry.
    func multiWordConjugationTarget() -> (base: String, entry: DictionaryEntry)? {
        guard let lexicon = activeLexicon else { return nil }
        // A plain inflection of a multi-word lemma (眠りについて) conjugates as that lemma (眠りにつく).
        if let inflected = lexicon.constituentsOfInflectedLemma(of: word.surface),
           let lastLemma = lexicon.constituentLemmas(of: inflected.pieces).last,
           let entry = lexicon.lookupEntries(for: lastLemma).first {
            return (inflected.lemma, entry)
        }
        guard let pieces = lexicon.constituentSurfaces(of: word.surface, maxMargin: Lexicon.maxConstituentMargin),
              pieces.count > 1,
              let lastLemma = lexicon.constituentLemmas(of: pieces).last,
              let entry = lexicon.lookupEntries(for: lastLemma).first else { return nil }
        return (pieces.dropLast().joined() + lastLemma, entry)
    }

    // The whole-form meaning for the header (CompositeGlossGuesser), asked with the lemma line the
    // header shows, the inflection it names and the entry's primary sense. nil when the surface is
    // its own dictionary form or a word the entry spells, and until the entry has loaded so the
    // request carries its sense.
    func guessCompositeGloss(lemmaLine: String?, entry: DictionaryEntry?) async -> String? {
        guard let lemmaLine, lemmaLine != word.surface, let entry else { return nil }
        // A word the dictionary defines as a whole (思い出す) needs no guess.
        if entry.kanjiForms.contains(where: { $0.text == word.surface }) || entry.kanaForms.contains(where: { $0.text == word.surface }) {
            return nil
        }
        let form = InflectionFormNames.describe(activeLexicon?.inflectionInfo(surface: word.surface)?.chain ?? [])
        let baseGloss = entry.senses.first?.glosses.prefix(2).joined(separator: "; ")
        return await CompositeGlossGuesser.guess(
            surface: word.surface,
            lemmaLine: lemmaLine,
            formDescription: form.isEmpty ? nil : form,
            baseGloss: baseGloss?.isEmpty == false ? baseGloss : nil
        )
    }

    // Maps ISO 639-2/B language codes to display names for common loanword source languages.
    func languageName(for code: String) -> String {
        let map: [String: String] = [
            "eng": "English", "fre": "French", "ger": "German",
            "por": "Portuguese", "dut": "Dutch", "ita": "Italian",
            "spa": "Spanish", "rus": "Russian", "chi": "Chinese",
            "kor": "Korean", "san": "Sanskrit", "ara": "Arabic",
        ]
        return map[code] ?? code.uppercased()
    }

    // Derives the inflected reading for the surface from the entry's base forms.
    // When the surface is an inflected form (e.g. 流れた) and the entry stores the base form
    // (流れる / ながれる), the base-form reading can't project onto the inflected surface because
    // the okurigana differ (た vs る). This function finds the common prefix between the base
    // kanji form and the surface, then replaces the base suffix in the reading with the surface's suffix.
    // Returns the base reading unchanged when prefix matching fails or the entry is nil.
    func inflectedReading(surface: String, entry: DictionaryEntry?) -> String? {
        guard let entry, let baseReading = entry.kanaForms.first?.text else { return nil }
        return projectedReading(surface: surface, baseReading: baseReading, kanjiForms: entry.kanjiForms, kanaForms: entry.kanaForms)
    }

    // Projects an explicit base reading onto a (possibly inflected) surface using the given forms —
    // the shared core of inflectedReading. The reading switcher calls this directly with a chosen
    // homograph's base reading so the furigana follows the active reading (いだく→いだかれ, だく→だかれ).
    // Returns the base reading unchanged when the surface is itself a base form or no prefix aligns.
    func projectedReading(surface: String, baseReading: String, kanjiForms: [KanjiForm], kanaForms: [KanaForm]) -> String? {
        // If the surface matches a kanji or kana form exactly, no inflection adjustment needed.
        let isBaseForm = kanjiForms.contains { $0.text == surface } || kanaForms.contains { $0.text == surface }
        if isBaseForm { return baseReading }

        // A reading that is not one of the entry's kana forms is already projected onto the surface
        // (a stored or kept こわくない for 怖くない). Projecting it again swaps the base suffix a second
        // time (こわくな + くない = こわくなくない), whose ruby then overflows the kanji and gaps the headword.
        if kanaForms.contains(where: { $0.text == baseReading }) == false { return baseReading }

        // Try each kanji form to find one that shares a prefix with the surface.
        for kanjiForm in kanjiForms {
            let base = Array(kanjiForm.text)
            let surf = Array(surface)
            let prefixLen = zip(base, surf).prefix(while: { $0 == $1 }).count
            guard prefixLen > 0, prefixLen < base.count, prefixLen < surf.count else { continue }

            let baseSuffix = String(base[prefixLen...])
            let surfaceSuffix = String(surf[prefixLen...])

            // The reading should end with the base form's kana suffix.
            if baseReading.hasSuffix(baseSuffix) {
                return String(baseReading.dropLast(baseSuffix.count)) + surfaceSuffix
            }
        }

        // Fallback: return the base reading and let the header do its best.
        return baseReading
    }

    // Renders a small pill-shaped metadata chip used across multiple sections.
    @ViewBuilder
    func metadataLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 4))
    }

    // One related-word row: an optional structural-relationship badge, the POS label, the
    // surface + reading, and the leading glosses — the same at-a-glance information the
    // reference shows for each related entry. `relationLabel` is non-nil for the structural
    // entries ordered first in the Related Words list, where it names the trans/intrans pair
    // or same-stem form.
    @ViewBuilder
    func relatedWordRow(_ entry: DictionaryEntry, relationLabel: String? = nil) -> some View {
        let surface = entry.firstEverydayKanji?.text ?? entry.kanjiForms.first?.text ?? entry.kanaForms.first?.text ?? ""
        let firstSense = entry.senses.first
        // Only the leading part-of-speech tags: a full list (Noun · Suru Verb · Transitive Verb · …)
        // crowds out the meaning, which is what the row is for.
        let posLabel: String? = {
            guard let pos = firstSense?.pos, pos.isEmpty == false else { return nil }
            return pos.components(separatedBy: ",")
                .filter { $0.isEmpty == false }
                .prefix(2)
                .map { Self.titleCased(JMdictTagExpander.expand($0)) }
                .joined(separator: " · ")
        }()
        let glossText = (firstSense?.glosses ?? []).prefix(3).joined(separator: ", ")

        // The headword with furigana (and the relationship badge) on top, the meaning under it, the part
        // of speech last and quiet; the chevron sits centred against the block.
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                // The renderer pads its text (4 pt left, 8 pt below); pulling that back lines the
                // headword up with the lines under it and closes the gap. It sizes itself from the width
                // it is offered, so it must not be given a fixed size.
                RelatedWordRubyText(
                    surface: surface,
                    segmenter: segmenter,
                    surfaceReadingData: surfaceReadingData,
                    kanjiReadingFallback: kanjiReadingFallback
                )
                .padding(.leading, -4)
                .padding(.bottom, -6)
                if glossText.isEmpty == false {
                    Text(glossText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if posLabel != nil || relationLabel != nil {
                    HStack(spacing: 6) {
                        if let relationLabel {
                            Text(relationLabel)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                        if let posLabel {
                            Text(posLabel)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            // Chevron signals the row is tappable (call sites wrap in a Button that opens
            // a nested WordDetailView for the related entry). Tertiary tone matches the
            // kanji-row chevron in kanjiRowContent above.
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        // Make the full row hit-testable, not just the rendered text — without this, taps in
        // the empty area between the surface and the chevron miss the Button.
        .contentShape(Rectangle())
    }

    // Compact tappable row content for one kanji character — extracted so the Kanji section
    // can wrap it in a Button without duplicating the layout.
    @ViewBuilder
    func kanjiRowContent(_ info: KanjiInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // Center the large glyph against the meanings + metadata block (the first two
            // rows) rather than baseline-aligning it to the meanings row alone.
            HStack(alignment: .center, spacing: 10) {
                Text(info.literal)
                    .font(.system(size: 28, weight: .medium))

                VStack(alignment: .leading, spacing: 2) {
                    Text(info.meanings.prefix(3).joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.primary)

                    HStack(spacing: 8) {
                        if let grade = info.grade {
                            metadataLabel(grade == 8 ? "Secondary" : "Grade \(grade)")
                        }
                        if let jlpt = info.jlptLevel {
                            metadataLabel("JLPT N\(jlpt)")
                        }
                        if let strokes = info.strokeCount {
                            metadataLabel("\(strokes) strokes")
                        }
                    }
                }

                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if info.onReadings.isEmpty == false {
                // Hiragana, hyphens merged: the same list KanjiDetailView shows.
                readingChipRow(label: "ON", readings: info.displayOnReadings)
            }
            if info.kunReadings.isEmpty == false {
                readingChipRow(label: "KUN", readings: info.displayKunReadings)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    // One labeled row of reading chips (On'yomi or Kun'yomi) for the compact per-kanji row.
    // Smaller and lighter than KanjiDetailView's full-sheet chips since a word can show several
    // of these rows at once. Wraps via FlowLayout when a kanji has many readings.
    @ViewBuilder
    func readingChipRow(label: String, readings: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            FlowLayout(spacing: 4) {
                ForEach(Array(readings.enumerated()), id: \.offset) { _, reading in
                    readingChip(reading)
                }
            }
        }
    }

    // A single reading chip. Kun'yomi readings mark the boundary between the kanji's core
    // reading and its okurigana (the inflecting kana suffix) with a "." (e.g. う.まれる) — rather
    // than print that dot, the stem is orange and the okurigana plain so the split reads
    // at a glance without the visual noise of a literal period.
    @ViewBuilder
    private func readingChip(_ reading: String) -> some View {
        let parts = reading.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let text: Text = parts.count == 2
            ? Text(String(parts[0])).foregroundStyle(.orange) + Text(String(parts[1])).foregroundStyle(.primary)
            : Text(reading).foregroundStyle(.primary)
        text
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.15), in: Capsule())
    }

    // The spellings to look for in a source note: the entry's own kanji and kana forms plus every
    // surface this card was saved or met under.
    private var sourceNoteSearchForms: Set<String> {
        var forms = Set([word.surface, currentSavedWord.surface]).union(currentSavedWord.encounteredSurfaces)
        if let entry = savedDisplayData?.entry {
            forms.formUnion(entry.kanjiForms.map(\.text))
            forms.formUnion(entry.kanaForms.map(\.text))
        }
        return forms
    }

    // Finds the word in each source note (the spot it was starred from, then every other occurrence)
    // off the main thread, since the segmenter resolves every segment of a long song.
    func loadSourceOccurrences() async {
        let saved = currentSavedWord
        let notes = saved.sourceNoteIDs.compactMap { notesStore.note(withID: $0) }
        let forms = sourceNoteSearchForms
        let entryID = activeEntryID
        let segmenter = segmenter
        sourceOccurrences = await Task.detached(priority: .userInitiated) {
            var found: [UUID: [NoteWordOccurrence]] = [:]
            for note in notes {
                found[note.id] = NoteWordLocator.occurrences(
                    ofEntry: entryID,
                    forms: forms,
                    pointed: saved.sourceSpots.first { $0.noteID == note.id },
                    in: note,
                    segmenter: segmenter
                )
            }
            return found
        }.value
    }

    // The note's lines this word occurs in, the starred one first, with the word highlighted, so the
    // Saved section shows where in the note it came from. One row per line; a repeated identical
    // line (a chorus) shows once.
    func originLines(in note: Note) -> [(text: AttributedString, isPointed: Bool)] {
        let content = note.content as NSString
        var lines: [(range: NSRange, hits: [NSRange], isPointed: Bool)] = []
        for occurrence in sourceOccurrences[note.id] ?? [] {
            let lineRange = content.lineRange(for: occurrence.range)
            if let index = lines.firstIndex(where: { $0.range == lineRange }) {
                lines[index].hits.append(occurrence.range)
                lines[index].isPointed = lines[index].isPointed || occurrence.isPointed
            } else {
                lines.append((lineRange, [occurrence.range], occurrence.isPointed))
            }
        }
        var seenText = Set<String>()
        return lines.compactMap { line in
            let raw = content.substring(with: line.range).trimmingCharacters(in: .newlines)
            guard line.isPointed || seenText.insert(raw).inserted else { return nil }
            var attributed = AttributedString(raw)
            for hit in line.hits {
                let relative = NSRange(location: hit.location - line.range.location, length: hit.length)
                if let stringRange = Range(relative, in: raw),
                   let range = Range(stringRange, in: attributed) {
                    attributed[range].swiftUI.foregroundColor = Color.accentColor
                    attributed[range].swiftUI.font = Font.footnote.weight(.semibold)
                }
            }
            return (attributed, line.isPointed)
        }
    }

    // Opens a source note on this word — the Read text, the lyrics view or the breakdown — and
    // closes the detail. Lands on the spot the word was starred from, else its first occurrence.
    func openSourceNote(_ note: Note, in destination: ReadNoteDestination) {
        ReadNoteNavigation.shared.pendingTarget = ReadNoteTarget(
            noteID: note.id,
            surface: currentSavedWord.surface,
            noteLocation: sourceOccurrences[note.id]?.first?.range.location,
            destination: destination
        )
        dismiss()
    }

    // Adds the word to a list, or takes it out if it's already there. Membership only exists on
    // saved words, so an unsaved word is saved first, the same way the star saves it.
    func toggleListMembership(listID: UUID) {
        if isActiveEntrySaved == false {
            wordsStore.toggle(
                canonicalEntryID: activeEntryID,
                storedSurface: savedSurfaceKey,
                encounteredSurface: savedSurfaceKey,
                sourceNoteID: noteID,
                defaultSenseIDs: savedDisplayData.map { DefaultSenseSelection.defaultSelectedSenseIDs(for: $0.entry) } ?? []
            )
        }
        wordsStore.toggleListMembership(wordID: activeEntryID, listID: listID)
    }
}
