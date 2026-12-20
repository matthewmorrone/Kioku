import SwiftUI

// Renders the full-screen word detail screen shown from Words list rows.
// Major sections: title/header (furigana + lemma), definitions (all matching entries), alternate spellings, examples, components.
struct WordDetailView: View {
    let word: SavedWord
    // Reading resolved by the lookup sheet at save time — matches furigana shown there exactly.
    // Nil when opened directly from the words list (not via lookup sheet).
    let reading: String?
    let dictionaryStore: DictionaryStore?
    // Segmenter used for compound word breakdown and fallback sublattice path computation.
    let segmenter: (any TextSegmenting)?
    // Deinflection lexicon, threaded only from the Words tab so the header reading switcher can
    // reuse the Read-tab sheet's reading gathering (ReadingVariants). Nil at call sites that don't
    // have it (Flashcards, Kanji detail) — the switcher simply doesn't appear there.
    var lexicon: Lexicon? = nil
    @Environment(\.sharedLexicon) private var sharedLexicon
    // The lexicon passed in, else the app's.
    var activeLexicon: Lexicon? { lexicon ?? sharedLexicon }
    // Pre-computed sublattice paths from the lookup sheet. When empty, computed from the segmenter.
    var initialSublatticePaths: [[String]] = []
    // Reading data for furigana over example sentences. Defaults to empty maps so call sites
    // that don't have them (Flashcards, segment list) still compile and degrade to plain
    // example text — only the Words tab threads the real Read-tab maps through.
    var surfaceReadingData: SurfaceReadingDataMap = SurfaceReadingDataMap()
    var kanjiReadingFallback: KanjiReadingFallbackMap = KanjiReadingFallbackMap()
    // The note this detail view was opened in the context of, if any — nil at call sites with no
    // note context (Words tab, Kanji detail, Flashcards). When set, a save from the header star
    // attributes the new card to this note (for the Words tab's note filter).
    var noteID: UUID? = nil
    // Set when this page is standing in for a same-spelling word picked on another page: picks made
    // here go back to that page, which swaps what it shows (see openSameSpellingWord).
    var onOpenSameSpelling: ((DictionaryEntry, String?) -> Void)? = nil
    // A stand-in page shares its owner's fold state, so the list stays open across switches.
    var sameSpellingExpandedBinding: Binding<Bool>? = nil
    // Tells the owner a stand-in page has loaded, so it can be shown without a blank frame.
    var onSameSpellingReady: (() -> Void)? = nil

    // Provides per-word review statistics keyed by canonicalEntryID.
    // Non-private (like wordsStore) so the WordDetailView+Helpers extension can read it.
    // Provides the list of all user-created word lists so membership can be displayed.
    // Not private: also read by wordDetailMetadataSections's Saved section.
    @EnvironmentObject var wordListsStore: WordListsStore
    // Provides note titles for resolving sourceNoteIDs to human-readable labels.
    // Not private: read by wordDetailMetadataSections (WordDetailView+Sections.swift) for the
    // Saved section's source notes / list membership.
    @EnvironmentObject var notesStore: NotesStore
    @EnvironmentObject var wordsStore: WordsStore
    // Records lookups so the Related Words / Synonyms tap path matches every other lookup
    // entry point (search results, browse, WOTD deep link) which already record on tap.
    @EnvironmentObject var historyStore: HistoryStore
    // Dismisses this sheet when a source-note name in "Saved" is tapped, so the Read-tab jump
    // (routed through ReadNoteNavigation) is actually visible instead of sitting behind this sheet.
    // Not private: wordDetailMetadataSections calls this from the "Saved" section's note-tap action.
    @Environment(\.dismiss) var dismiss

    // All entries matching the saved surface; saved entry is first.
    @State var allDisplayData: [WordDisplayData] = []
    // True once loadDisplayData has completed a real attempt against a live dictionaryStore
    // (not just bailed early because the store was still nil). Distinguishes "still loading" —
    // where the content sections should stay silent and let the .task retry — from "loaded and
    // genuinely came back empty," where the user needs a visible way out instead of staring at a
    // permanently blank sheet (see the Word-of-the-Day stale-entryID case in WordDetailView+Helpers).
    @State var hasAttemptedLoad = false
    // Readings sharing this word's kanji spelling — both cross-entry heteronyms (抱く → いだく/だく/
    // うだく, distinct entries) and within-entry kana variants (涙 → なみだ/なだ, one entry), each tied
    // to its entry. Populated by loadDisplayData; its other entries make up the Same Spelling
    // section (WordDetailView+SameSpelling). The header arrows read the active entry's own forms.
    @State var readingVariants: [ReadingVariants.Variant] = []
    // Not private: read/written by wordDetailMetadataSections's Note section.
    @State var personalNoteText: String = ""
    // Not private: read/written by wordDetailMetadataSections's Examples section.
    @State var sentencesExpanded: Bool = false
    // Whether each candidate example (by its Japanese text) will show, once checked: a sentence that is
    // another word's example hides itself, so the section counts only those that appear. A sentence not
    // yet checked is absent.
    @State var exampleShown: [String: Bool] = [:]
    // Not private: read/written by wordDetailDefinitionSections's Definition section.
    // Caps senses shown per entry — light verbs like する carry dozens of senses that would
    // otherwise push every other section off the initial screen.
    @State var definitionsExpanded: Bool = false
    // Not private: read/written by wordDetailMetadataSections's Related Words section.
    @State var relatedExpanded: Bool = false
    // The entries nearest this word by word vector, with their relations (Lexicon.relatedNeighbors).
    @State var relatedNeighbors: [RelatedNeighbor] = []
    // True when the word vectors couldn't be reached, so Related Words says so.
    @State var isRelatedUnavailable = false
    // Whether the Names section is open; it starts collapsed.
    @State var namesExpanded: Bool = false
    // Not private: read/written by wordDetailMetadataSections's Kanji section.
    @State var presentedKanjiInfo: KanjiInfo? = nil
    // Tapping a row in Related Words / Synonyms opens a nested WordDetailView for that entry.
    // We build an ephemeral SavedWord (not persisted) so the existing screen — which is
    // SavedWord-shaped — can present a related DictionaryEntry without forking a parallel
    // read-only viewer. iOS stacks sheets, so the user can drill in and back out.
    // Not private: written by wordDetailMetadataSections's Related Words / Synonyms sections.
    @State var presentedRelatedSavedWord: SavedWord? = nil
    @State var wordComponents: [(surface: String, gloss: String?)] = []
    // One example from each word after the first of a multi-word form (続ける, ゆく of 歌い続けてゆく).
    @State var componentSentences: [SentencePair] = []
    // Derivation result shown in place of the plain POS line when the saved word is a
    // recognized derived form. When the result carries `morphemes` (currently only ～がり屋)
    // the header renders a chip strip; otherwise it falls back to the single-sentence
    // `summary`. Computed in loadDisplayData; nil for non-derived words. See DerivationAnalyzer.
    @State var derivation: DerivationAnalyzer.Result? = nil
    // What an inflected or helper-word surface means as a whole (起こりそう → "seems likely to
    // happen"), the same CompositeGlossGuesser answer the lookup sheet shows. nil for a dictionary
    // form, while pending, or when the device can't make a guess.
    @State var compositeGloss: String? = nil
    // The lemma line the AI guess was made for, named in its explanation alert.
    @State var compositeGlossLemmaLine: String? = nil
    // What a multi-word form conjugates as: its own dictionary form (歌い続けてゆく) and the entry of its
    // last word (ゆく), whose class decides the paradigm. Set with the lemma line; nil for any other word.
    @State var multiWordConjugation: (base: String, entry: DictionaryEntry)? = nil
    // The surface a save is stored under, as the lookup sheet's star does: the word's lemma (歌う for
    // 歌い続けてゆく), not the inflected form the page was opened on.
    var savedSurfaceKey: String {
        compositeGlossLemmaLine?.components(separatedBy: " + ").first.flatMap { $0.isEmpty ? nil : $0 } ?? word.surface
    }
    @State var showingCompositeGlossInfo = false
    // Where this word occurs in each source note (starred spot first), found off the main thread by
    // loadSourceOccurrences. Empty until it lands, so the Saved section shows the note title first.
    @State var sourceOccurrences: [UUID: [NoteWordOccurrence]] = [:]
    // Each word the lemma line names (起こる + そう) with its meaning and entry, shown on one line
    // under the whole-form meaning like the lookup sheet's. Empty for a single-word lemma line.
    @State var kanjiInfos: [KanjiInfo] = []
    // JMnedict name readings of the surface (DictionaryStore.lookupNames), for the Names section.
    // Not private: read by wordDetailMetadataSections.
    @State var names: [DictionaryName] = []
    @State var relatedEntries: [DictionaryEntry] = []
    // Words read the same as the one shown but spelled differently, for the Homophones section
    // (WordDetailView+Homophones). Empty until loadHomophones lands.
    @State var homophoneEntries: [DictionaryEntry] = []
    @State var homophonesExpanded = false
    @State var loanwordSources: [LoanwordSource] = []
    @State var senseReferences: [SenseReference] = []
    // How this headword breaks into the pieces it is built from (大人 + に + なる), harvested at
    // build time — see DictionaryStore.fetchDecomposition. Empty for anything but a multi-word
    // expression. Shown under the Definition section's glosses.
    @State var entryDecomposition: [EntryDecompositionPiece] = []
    // Synonyms resolved from the saved entry's JMdict xref cross-references, shown as their own
    // section beneath the structural/kanji-family related words. See loadDisplayData.
    @State var synonymEntries: [DictionaryEntry] = []
    // Not private: written by wordDetailDefinitionSections's Forms section.
    @State var showingConjugations: Bool = false
    @State var sublatticePaths: [[String]] = []

    // Live re-point target. Nil until the user taps a homonym definition card to switch which
    // dictionary entry this card is saved as; once set, it overrides word.canonicalEntryID as the
    // "active" entry everywhere (highlight, selection, review stats, reordering, persistence). The
    // view's `word` is a `let`, so this @State is how the switch survives within the open detail view.
    @State var repointedEntryID: Int64? = nil
    // The entry this card is currently saved as: the live re-point target if one was chosen this
    // session, otherwise the entry the view was opened with. Single source of truth for all
    // "which entry is mine" decisions across the main view and its extension files.
    var activeEntryID: Int64 { repointedEntryID ?? word.canonicalEntryID }
    // Filled-star state: the active entry is saved, whichever note (if any) it came from.
    var isActiveEntrySaved: Bool {
        wordsStore.isSaved(entryID: activeEntryID)
    }
    // The reading the header shows after the switcher flips to a WITHIN-entry reading (涙 なみだ ↔ なだ
    // are one entry, so repointedEntryID can't express the flip). Nil until switched; then it is the
    // authoritative displayed reading. Cross-entry (heteronym) flips also set it. See WordDetailView+ReadingSwitcher.
    @State var displayedReading: String? = nil
    // The reading currently active — the switcher override once flipped, then the reading of the
    // occurrence the view was opened from, then any reading persisted by an earlier flip (so
    // reopening the view resumes cycling from where the user left off rather than from the entry's
    // default), else the opened reading. Deliberately does NOT consult switchableReadings (which
    // reads this) so there is no recursion.
    var activeReading: String? { displayedReading ?? occurrenceReading ?? savedChosenReading ?? openedDictionaryReading }
    // Set by a homonym re-point tap so the List scrolls the now-saved card into view once the
    // async reload settles (the card the user tapped may sit far down the list). Cleared after
    // the scroll fires. See the .onChange(of: allDisplayData.first…) below.
    @State var scrollTargetEntryID: Int64? = nil
    // Whether the Same Spelling list shows every word, or folds to this word's own row (the
    // default, like the lookup sheet's word list). Stand-in pages use their owner's (see
    // sameSpellingExpandedBinding). See WordDetailView+SameSpelling.
    @State var isSameSpellingExpanded = false
    // Same-spelling pages kept alive in place of this word's: the one showing plus any still
    // loading, hidden until ready so switching never flashes an empty page.
    @State var sameSpellingPages: [SavedWord] = []
    // The reading each same-spelling page opens on (the arrow stop that led to it), by entry id.
    @State var sameSpellingPageReadings: [Int64: String] = [:]
    // Which of sameSpellingPages is showing; nil shows this page's own word.
    @State var visibleSameSpellingID: Int64? = nil

    // The saved entry is used for header, examples, alternates, and components.
    // Not private: read by wordDetailDefinitionSections / wordDetailMetadataSections
    // (WordDetailView+Sections.swift).
    var savedDisplayData: WordDisplayData? { allDisplayData.first }

    // The Related Words list: the transitive/intransitive verb counterparts found among the entries
    // sharing the headword's kanji, then the vector neighbours whose relation is known. A row without
    // a label is never listed.
    // Not private: read by wordDetailMetadataSections's Related Words section.
    var relatedItems: [(entry: DictionaryEntry, relationLabel: String)] {
        let structural: [(entry: DictionaryEntry, relationLabel: String)] = savedDisplayData.map { data in
            RelatedWordsOrganizer.partition(saved: data.entry, related: relatedEntries).structural.compactMap { item in
                RelatedWordsOrganizer.label(for: item.relation).map { (item.entry, $0) }
            }
        } ?? []
        let taken = Set(structural.map(\.entry.entryId))
        let neighbors = relatedNeighbors.compactMap { neighbor -> (entry: DictionaryEntry, relationLabel: String)? in
            guard taken.contains(neighbor.entry.entryId) == false, let relation = neighbor.relation else { return nil }
            return (neighbor.entry, relation.label)
        }
        return structural + neighbors.prefix(20)
    }

    // Distinct part-of-speech labels across the saved entry's senses, in first-seen order,
    // expanded to full English and title-cased — e.g. "Transitive Verb · Auxiliary Adjective".
    // Shown as a summary line under the headword, mirroring the reference layout.
    private var entryPOSSummary: String? {
        guard let entry = savedDisplayData?.entry else { return nil }
        // Transitivity (vt/vi) is a per-sense property, not a word-level one — unioning it
        // across every sense reads as a contradictory blanket claim for a word like する, which
        // has some transitive senses ("to place A in B") and some intransitive ones ("to cost").
        // Each sense card already shows its own transitivity correctly; this header line is only
        // meant to summarize what kind of word this is (verb class, suffix, auxiliary), so
        // transitivity is excluded here rather than flattened into something misleading.
        let excludedTags: Set<String> = ["vt", "vi"]
        var seen = Set<String>()
        var labels: [String] = []
        // Only the senses the page lists (see wordDetailDefinitionSections), as the sheet tags only those.
        for sense in entry.senses(forReading: headerReading(entry: entry), kanji: word.surface) {
            guard let pos = sense.pos, pos.isEmpty == false else { continue }
            for tag in pos.components(separatedBy: ",") where tag.isEmpty == false && excludedTags.contains(tag) == false {
                let label = JMdictTagExpander.expand(tag)
                if seen.insert(label).inserted { labels.append(label) }
            }
        }
        guard labels.isEmpty == false else { return nil }
        return labels.map(Self.titleCased).joined(separator: " · ")
    }

    // Title-cases a space/hyphen-delimited POS label while leaving parenthetical detail intact.
    // Non-private so relatedWordRow (WordDetailView+Helpers.swift) can reuse it.
    static func titleCased(_ label: String) -> String {
        label.split(separator: " ").map { word -> String in
            guard let first = word.first else { return String(word) }
            return first.uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    // Speaks arbitrary Japanese text using the system Japanese voice. Used by the header
    // speaker button and the per-example speaker buttons.
    func speak(_ text: String) {
        SpeechSynthesisHelper.shared.speak(text, languageCode: "ja-JP")
    }

    // Surfaces to highlight inside example sentences — the saved surface plus the entry's
    // kanji/kana forms, de-duplicated and longest-first so the fullest form is highlighted
    // rather than a one-character kana substring.
    // The active entry's readings, which an example's highlighted word must be read as.
    var exampleAcceptedReadings: [String] { exampleAcceptedReadings(for: savedDisplayData?.entry) }
    // The readings an example of `entry` must read its highlighted word as (the entry's kana forms).
    func exampleAcceptedReadings(for entry: DictionaryEntry?) -> [String] { entry?.kanaForms.map(\.text) ?? [] }

    var exampleHighlightSurfaces: [String] { exampleHighlightSurfaces(for: savedDisplayData?.entry) }

    // The forms to highlight in an example of `entry`: the page's own surface when the entry is the
    // active one, plus the entry's kanji and kana forms. A homonym card (五日 under いつか) highlights
    // its own forms, not the active entry's.
    func exampleHighlightSurfaces(for entry: DictionaryEntry?) -> [String] {
        var surfaces: [String] = entry == nil || entry?.entryId == activeEntryID ? [word.surface] : []
        if let entry {
            surfaces.append(contentsOf: entry.kanjiForms.map(\.text))
            surfaces.append(contentsOf: entry.kanaForms.map(\.text))
        }
        var seen = Set<String>()
        return surfaces
            .filter { $0.isEmpty == false && seen.insert($0).inserted }
            .sorted { $0.count > $1.count }
    }

    // Frequency tier ("Very Common" … "Very Rare") of the saved/active entry, shown ONCE as a
    // header badge. Frequency is a property of a written surface, not of an individual sense or
    // meaning — every source we have (wordfreq scores a string, the frequency list ranks a written form) is
    // surface-keyed, and homographs that share a surface (その "that" vs 園 "garden") therefore
    // share one frequency. Rendering a tier per sense-card falsely implied each entry had its
    // own; surfacing it once here keeps the claim honest. Nil when no frequency signal exists.
    private var headerFrequencyLabel: String? {
        guard let entry = savedDisplayData?.entry else { return nil }
        return FrequencyData(frequencyRank: entry.frequencyRank, wordfreqZipf: entry.wordfreqZipf).frequencyLabel
    }

    // Returns the verb class detected from the saved entry's POS tags, or nil for non-verbs.
    // Used to decide whether to show the Forms section. Non-private so loadDisplayData
    // (WordDetailView+Helpers.swift) can read it.
    var verbClass: VerbClass? {
        guard let entry = conjugationEntry else { return nil }
        let posTags = entry.senses.compactMap(\.pos).flatMap { $0.components(separatedBy: ",") }
        return VerbConjugator.detectVerbClass(fromJMDictPosTags: posTags)
    }

    // True when the saved entry is an i-adjective — drives the same Forms / "View Conjugations"
    // affordances as verbs, using the adjective paradigm instead of the verb one. Non-private
    // so loadDisplayData (WordDetailView+Helpers.swift) can read it.
    var isIAdjective: Bool {
        guard let entry = conjugationEntry else { return false }
        let posTags = entry.senses.compactMap(\.pos).flatMap { $0.components(separatedBy: ",") }
        return VerbConjugator.isIAdjective(fromJMDictPosTags: posTags)
    }

    // Whether this entry has a conjugation paradigm to show (verb or i-adjective).
    // Not private: read by wordDetailDefinitionSections's Forms section.
    var canConjugate: Bool { verbClass != nil || isIAdjective }

    // The word actually being conjugated — word.surface unless that surface is itself an
    // inflected form, in which case this is its resolved dictionary lemma. Conjugating from an
    // inflected surface directly double-inflects: 見てる (casual contraction of 見ている) fed
    // straight into the ichidan paradigm produced 見てている, a nonsense form. A plain synchronous
    // computed property (not @State set inside the async loadDisplayData) so it can never race
    // with the sheet opening before it's populated, and so the "Forms" preview and the "All
    // conjugations" sheet can never disagree about which word they're conjugating.
    // Not private: read by wordDetailDefinitionSections's Forms section.
    var conjugationBase: String {
        if isMultiWordForm, let multiWordConjugation { return multiWordConjugation.base }
        return activeLexicon?.inflectionInfo(surface: word.surface)?.lemma ?? word.surface
    }

    // The entry whose parts of speech decide how this page conjugates: the saved entry, or for a
    // multi-word form the entry of its last word (歌い続けてゆく conjugates as ゆく).
    var conjugationEntry: DictionaryEntry? {
        if isMultiWordForm, let multiWordConjugation { return multiWordConjugation.entry }
        return savedDisplayData?.entry
    }

    // All conjugation groups for the "All conjugations" sheet — verb or i-adjective paradigm,
    // whichever canConjugate detected. Empty when neither applies.
    private var conjugationGroups: [ConjugationGroup] {
        if let vc = verbClass {
            return VerbConjugator.conjugationGroups(for: conjugationBase, verbClass: vc)
        } else if isIAdjective {
            return VerbConjugator.adjectiveConjugationGroups(for: conjugationBase)
        }
        return []
    }

    // Returns true when a component surface is a grammaticalized auxiliary verb in this compound context.
    // These are ichidan verbs that function as aspect/voice markers when suffixed to a masu-stem.
    // The canonical set lives on DerivationAnalyzer so the component badge and the header
    // derivation description stay in sync.
    // Not private: read by wordDetailDefinitionSections's Definition section.
    func isAuxiliaryComponent(_ surface: String) -> Bool {
        DerivationAnalyzer.auxiliaryVerbs.contains(surface)
    }

    // Shows this page's own word, or in its place a same-spelling word picked from the list at the
    // top — swapped in place rather than stacked as another sheet. Every page stays mounted (the
    // hidden ones invisible and untouchable) so a newly picked one loads behind the current one and
    // only appears once ready. AnyView because the page contains itself.
    var body: some View {
        ZStack {
            ownWordBody
                .opacity(visibleSameSpellingID == nil ? 1 : 0)
                .allowsHitTesting(visibleSameSpellingID == nil)
            ForEach(sameSpellingPages, id: \.canonicalEntryID) { page in
                let isVisible = page.canonicalEntryID == visibleSameSpellingID
                AnyView(
                    WordDetailView(
                        word: page,
                        reading: sameSpellingPageReadings[page.canonicalEntryID],
                        dictionaryStore: dictionaryStore,
                        segmenter: segmenter,
                        lexicon: activeLexicon,
                        surfaceReadingData: surfaceReadingData,
                        kanjiReadingFallback: kanjiReadingFallback,
                        noteID: noteID,
                        onOpenSameSpelling: { openSameSpellingWord($0, reading: $1) },
                        sameSpellingExpandedBinding: $isSameSpellingExpanded,
                        onSameSpellingReady: { showSameSpellingPage(page.canonicalEntryID) }
                    )
                )
                .opacity(isVisible ? 1 : 0)
                .allowsHitTesting(isVisible)
            }
        }
    }

    // The page for this view's own word.
    var ownWordBody: some View {
        VStack(spacing: 0) {
            let entry = savedDisplayData?.entry
            // Reading shown above the headword. Prefers the lookup-sheet reading on first open,
            // then follows the active homograph once the reading switcher flips it. See headerReading.
            let surfaceReading = headerReading(entry: entry)
            // Show lemma only when the surface is an inflected form — i.e. not present in the
            // entry's own kanji or kana forms. Mirrors the lookup sheet's lemma visibility rule.
            let surfaceIsBaseForm = entry?.kanjiForms.contains(where: { $0.text == word.surface }) == true
                || entry?.kanaForms.contains(where: { $0.text == word.surface }) == true
            // When the user's saved surface is pure kana, lemmatize to the entry's kana base
            // form — surfacing a kanji lemma (e.g. 鳴る for the inflected なりたい) attaches
            // script the user never wrote. When the surface contains kanji, prefer the first
            // everyday kanji form (skip rK/oK/iK/sK so we don't show 此処 etc).
            let lemma: String? = {
                // Helper words folded into the form (起こりそう → 起こる + そう), named like the
                // lookup sheet names them, also for a word with its own entry (思い出す → 思う + 出す).
                if let composed = activeLexicon?.lemmaLine(surface: word.surface) { return composed }
                if surfaceIsBaseForm { return nil }
                if ScriptClassifier.containsKanji(word.surface) == false {
                    // The kana form the surface deinflects to (きみ's 黍 entry is きみ, not きび), as the sheet names it.
                    if let found = activeLexicon?.inflectionInfo(surface: word.surface)?.lemma,
                       entry?.kanaForms.contains(where: { $0.text == found }) == true {
                        return found
                    }
                    return entry?.kanaForms.first?.text
                }
                return entry?.firstEverydayKanji?.text
            }()
            // Human-readable grammatical form of the inflected surface (e.g. "potential · negative"),
            // reusing the same deinflection seam (Lexicon.inflectionInfo + InflectionFormNames) that
            // drives the Read-tab lookup header. Nil for base forms or chains with no displayable step.
            // Also nil when a compound-verb derivation is showing: describing 歩いてゆこう's raw
            // deinflection chain ("auxiliary · contraction · te-form") duplicates and reads far
            // muddier than the lemma line under the headword.
            let formDescription: String? = {
                guard derivation?.compoundVerbParts == nil,
                      let lexicon = activeLexicon,
                      let info = lexicon.inflectionInfo(surface: word.surface),
                      info.lemma != word.surface else { return nil }
                let described = InflectionFormNames.describe(info.chain)
                return described.isEmpty ? nil : described
            }()
            let lookupHeader = LookupHeaderView(surface: word.surface, reading: surfaceReading, lemma: lemma)
            // The furigana above (and lemma below) the headword push the row's center off the headword's;
            // the side controls shift by this to sit on the headword itself.
            let headwordShift = lookupHeader.headwordCenterShift
            VStack(spacing: 10) {
                // Headword row: the title hugs its content (.fixedSize) and centers as if it
                // were alone — the speaker rides as a trailing OVERLAY offset past the word's
                // edge, so neither it nor the star (also an overlay, below) shifts the title.
                lookupHeader
                .fixedSize()
                // Long-press copy/share, as the lookup sheet's component headword offers.
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = word.surface
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    if let surfaceReading, surfaceReading != word.surface {
                        Button {
                            UIPasteboard.general.string = surfaceReading
                        } label: {
                            Label("Copy Reading", systemImage: "character.phonetic.ja")
                        }
                    }
                    ShareLink(item: word.surface)
                }
                // Speaker rides past the title's LEADING edge (left of the word); the star rides
                // past the TRAILING edge (right of the word). Both are overlays on the fixedSize
                // title so neither shifts the centered headword.
                .overlay(alignment: .leading) {
                    Button {
                        SpeechSynthesisHelper.shared.speakWord(word.surface, reading: surfaceReading, languageCode: "ja-JP")
                    } label: {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.primary)
                    .offset(x: -34, y: headwordShift)
                }
                .overlay(alignment: .trailing) {
                    // A multi-word form has no dictionary entry of its own to save, so it gets no star.
                    if isMultiWordForm == false {
                    let isSaved = isActiveEntrySaved
                    let learnedState = wordsStore.learnedState(for: activeEntryID)
                    Button {
                        wordsStore.toggle(
                            canonicalEntryID: activeEntryID,
                            storedSurface: savedSurfaceKey,
                            encounteredSurface: savedSurfaceKey,
                            sourceNoteID: noteID,
                            defaultSenseIDs: entry.map { DefaultSenseSelection.defaultSelectedSenseIDs(for: $0) } ?? []
                        )
                    } label: {
                        // Checkmark when learned, question mark when explicitly not-learned, star
                        // otherwise — the mark sits on top of saved status, so the word stays
                        // saved either way. Filled+primary = saved, hollow+secondary = not saved,
                        // mirroring the segment list row star.
                        Image(systemName: detailLearnedIcon(state: learnedState, saved: isSaved))
                            .scaledFont(size: 18, weight: .semibold)
                            .foregroundStyle(LearnedStateStyle.buttonColor(state: learnedState, isSaved: isSaved))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 34, y: headwordShift)
                    .accessibilityLabel(isSaved ? "Unsave Word" : "Save Word")
                    .contextMenu {
                        learnedStateMenuButtons(currentState: learnedState, isSaved: isSaved, setState: learnedStateSetter(
                            entryID: activeEntryID,
                            wordsStore: wordsStore,
                            surface: word.surface,
                            sourceNoteID: noteID,
                            defaultSenseIDs: entry.map { DefaultSenseSelection.defaultSelectedSenseIDs(for: $0) } ?? []
                        ))
                    }
                    }
                }
                .frame(maxWidth: .infinity)
                // Reading switcher — chevrons at the row edges flank the headword (and its speaker/
                // star overlays), shown only for words with more than one reading sharing the spelling.
                .overlay(alignment: .leading) { readingSwitcherChevron(.previous).offset(y: headwordShift) }
                .overlay(alignment: .trailing) { readingSwitcherChevron(.next).offset(y: headwordShift) }

                // Everything the word is, as one wrapping run of chips beneath the headword: each part
                // of speech, the inflected form, the compound-verb badge, frequency tier and JLPT level.
                FlowLayout(spacing: 6, centersVertically: true) {
                    // Derived forms (弱さ, お酒, 食べ始める …) describe their derivation in place
                    // of the bare POS tags. ～がり屋 returns a structured morpheme list and
                    // renders as a chip strip; compound verbs show only their badge here.
                    if let morphemes = derivation?.morphemes {
                        derivationMorphemeChips(morphemes)
                    } else if derivation?.compoundVerbParts == nil, let posSummary = derivation?.summary ?? entryPOSSummary {
                        ForEach(posSummary.components(separatedBy: " · "), id: \.self) { part in
                            metadataChip(part)
                        }
                    }

                    // Grammatical form of the inflected surface (e.g. "potential · negative"), hidden for base forms.
                    if let formDescription {
                        metadataChip(formDescription)
                    }

                    // "Compound verb" category badge: a type label for the whole word, not a piece of it.
                    if derivation?.compoundVerbParts != nil {
                        metadataChip("Compound verb")
                    }

                    // Frequency tier for the word as a whole. Shown once here (not per sense card) because
                    // frequency is a surface-level statistic — see headerFrequencyLabel.
                    // A form built from several words (歌い続けてゆく) has no rank of its own: the base
                    // word's would describe only a part of it, so it shows none.
                    let isMultiWordForm = lemma?.contains(" + ") == true && surfaceIsBaseForm == false
                    if isMultiWordForm == false, let freqLabel = headerFrequencyLabel {
                        metadataChip(freqLabel)
                    }

                    // JLPT level of the word itself (the Kanji section only carries per-kanji levels).
                    // Frequency-estimated levels are guesses, so only list-sourced ones are shown.
                    if isMultiWordForm == false,
                       dictionaryStore?.isJLPTLevelEstimated(for: activeEntryID) == false,
                       let jlpt = dictionaryStore?.jlptLevel(for: activeEntryID) {
                        metadataChip("JLPT \(DictionaryStore.jlptLabel(for: jlpt))")
                    }

                    // Subject of the word, the same tag the saved list filters by.
                    if isMultiWordForm == false, let tag = dictionaryStore?.tag(for: activeEntryID) {
                        metadataChip(tag)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
            }
            .padding(.top, 24)
            .padding(.bottom, 16)
            .task(id: "\(word.surface)|\(lemma ?? "")|\(entry?.entryId ?? 0)") {
                compositeGlossLemmaLine = lemma
                multiWordConjugation = multiWordConjugationTarget()
                compositeGloss = await guessCompositeGloss(lemmaLine: lemma, entry: entry)
            }

            ScrollViewReader { proxy in
            List {
                // Section content lives in WordDetailView+Sections.swift (definition/paths/forms,
                // then everything else) to keep this file under the line-count guardrail.
                if isMultiWordForm {
                    wordPartsSection
                    wordFormsSection
                    wordExamplesSection
                } else {
                    sameSpellingSection
                    wordDetailDefinitionSections
                    homophonesSection
                    wordDetailMetadataSections
                }
            }
            .listStyle(.insetGrouped)
            .sheet(isPresented: $showingConjugations) {
                if canConjugate {
                    ConjugationSheetView(
                        dictionaryForm: conjugationBase,
                        groups: conjugationGroups
                    )
                    .presentationDetents([.large])
                }
            }
            .sheet(item: $presentedKanjiInfo) { info in
                KanjiDetailView(info: info, dictionaryStore: dictionaryStore)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            // Nested WordDetail for a tapped Related Words / Synonyms row. The presented
            // SavedWord is ephemeral (built via ephemeralSavedWord(for:)); save / learned
            // toggles in the nested view still flow through WordsStore against the real
            // canonicalEntryID, so persisting from inside the nested view works the same as
            // saving from a fresh open. The same environment objects ride along so the
            // nested view's review-stats / lists / notes UI lights up identically.
            .sheet(item: $presentedRelatedSavedWord) { relatedWord in
                WordDetailView(
                    word: relatedWord,
                    reading: nil,
                    dictionaryStore: dictionaryStore,
                    segmenter: segmenter,
                    lexicon: activeLexicon,
                    surfaceReadingData: surfaceReadingData,
                    kanjiReadingFallback: kanjiReadingFallback,
                    noteID: noteID
                )
                .environmentObject(wordsStore)
                .environmentObject(wordListsStore)
                .environmentObject(notesStore)
                .environmentObject(historyStore)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            // After a homonym re-point, loadDisplayData reorders the now-saved entry to the front
            // of allDisplayData. Waiting for that first-entry flip (rather than scrolling on the tap
            // itself) means the scroll fires once the reload has settled, so it lands on stable rows
            // instead of fighting the in-flight data swap. Frequency still orders the visible cards,
            // so this brings the tapped card into view wherever it sits.
            .onChange(of: allDisplayData.first?.entry.entryId) { _, firstID in
                guard let target = scrollTargetEntryID, firstID == target else { return }
                withAnimation { proxy.scrollTo("def-\(target)-0", anchor: .center) }
                scrollTargetEntryID = nil
            }
            }
        }
        .onAppear {
            personalNoteText = word.personalNote ?? ""
        }
        // Keyed on store-readiness, not just view lifetime: when this view is opened via the
        // Word of the Day deep link on a COLD LAUNCH, the dictionary SQLite is still loading and
        // dictionaryStore is nil, so loadDisplayData() bails and every content section (Definition/
        // Examples/Kanji/…) stays hidden behind the always-on shell. The store becomes non-nil once
        // it finishes loading (ReadResources re-renders the tree), and keying the task on that flip
        // re-runs the load so the content fills in. Mirrors WordsView's `.task(id: dictionaryStore != nil)`.
        // Also keyed on activeLexicon readiness: the store (Stage 1, fast path) and the lexicon
        // (Stage 2, full segmenter build) finish loading at different times in ContentView's startup,
        // so a cold-launch deep link can hit the window where dictionaryStore is ready but
        // activeLexicon is still nil — loadDisplayData ran once, logged "opened without a lexicon",
        // and never retried because dictionaryStore != nil alone didn't change again.
        // Also keyed on activeEntryID so tapping a homonym definition (which re-points the card to a
        // different entry) re-runs the load: that re-orders the saved entry to the front and refreshes
        // its sense references / loanword / conjugation data for the newly-active entry.
        // Also keyed on word.surface: loadDisplayData's compound-verb derivation (歩いてゆこう →
        // 歩く + ゆく) depends on the exact surface, not just the entry. Without this, reopening the
        // same entry with a different surface (e.g. its plain lemma, then later an inflected compound)
        // reused the first presentation's stale `derivation` instead of recomputing, since the task id
        // hadn't changed.
        .task(id: "\(dictionaryStore != nil)|\(activeLexicon != nil)|\(activeEntryID)|\(word.surface)") {
            await loadDisplayData()
            onSameSpellingReady?()
        }
        .task(id: "\(activeEntryID)|\(savedDisplayData?.entry.entryId ?? 0)|\(currentSavedWord.sourceNoteIDs.count)") {
            await loadSourceOccurrences()
        }
        // Reloads when the reading shown changes (the header arrows) or the entries finish loading.
        .task(id: "\(activeEntryID)|\(homophoneReading ?? "")") {
            await loadHomophones()
        }
    }
}
