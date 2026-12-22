import SwiftUI
@preconcurrency import Translation

// Tabs available in the Words screen.
enum WordsTab { case saved, history }

// Sort options for both saved words and history.
enum WordsSortOrder: String, CaseIterable, Identifiable {
    case newestFirst
    case oldestFirst
    case aToZ
    case zToA
    case mostWrong
    case worstAccuracy
    case mostReviewed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newestFirst: "Newest First"
        case .oldestFirst: "Oldest First"
        case .aToZ: "A to Z"
        case .zToA: "Z to A"
        case .mostWrong: "Most Wrong"
        case .worstAccuracy: "Worst Accuracy"
        case .mostReviewed: "Most Reviewed"
        }
    }
}

// Stat-based scope applied on top of the note/list filter in the saved-words view.
enum WordsStatScope: String {
    case none
    case markedWrong
    case dueForReview
    case neverReviewed
    case mastered
}

// The star's mark as a filter on the saved list: Saved (no mark), Not Learned, or Learned.
// Independent of WordsStatScope, so a mark and a review-history filter combine.
enum WordsMarkScope: String {
    case none
    case saved
    case notLearned
    case learned
}

// Cross-tab routing for the Words screen.
enum WordsRoute: Equatable {
    case detail(entryID: Int64, surface: String?, reading: String? = nil, sublatticePaths: [[String]] = [])
    case search(String)
}

// Renders the saved-word list screen for the Words tab.
// Major sections: search bar, saved/history tab picker, word rows, toolbar.
struct WordsView: View {
    let dictionaryStore: DictionaryStore?
    let segmenter: (any TextSegmenting)?
    // Deinflection lexicon, forwarded to WordDetailView so its header reading switcher can reuse
    // the Read-tab sheet's reading gathering. Optional so previews / tests can omit it.
    var lexicon: Lexicon? = nil
    // Read-tab reading maps, forwarded to WordDetailView so example sentences get furigana.
    var surfaceReadingData: SurfaceReadingDataMap = SurfaceReadingDataMap()
    var kanjiReadingFallback: KanjiReadingFallbackMap = KanjiReadingFallbackMap()
    // Receives cross-tab routing requests from ContentView.
    var pendingRoute: Binding<WordsRoute?> = .constant(nil)

    @EnvironmentObject var wordsStore: WordsStore
    @EnvironmentObject var savedKanjiStore: SavedKanjiStore
    @EnvironmentObject var wordListsStore: WordListsStore
    @EnvironmentObject var notesStore: NotesStore
    @EnvironmentObject var historyStore: HistoryStore
    // Supplies the clipboard's Japanese text for the search bar's paste button.
    @EnvironmentObject var clipboardCoordinator: ClipboardLookupCoordinator
    // Translations shown under Japanese phrase rows in history (WordsView+PhraseTranslation).
    @StateObject var phraseTranslations = PhraseTranslationCache()
    // Lemma candidate counts for the row menus, so a list render does not re-ask the segmenter per row.
    @State var lemmaCounts = LemmaCandidateCountCache()
    // Drives .translationTask for those translations; nil until there is something to translate.
    @State var phraseTranslationTrigger: TranslationSession.Configuration? = nil

    @State var selectedDetailWord: SavedWord?
    // Reading that was active in the lookup sheet when this word detail was opened, if available.
    @State var selectedDetailReading: String?
    // Which entry `selectedDetailReading` was captured for. Only one route (WordsRoute.detail) ever
    // supplies a reading, while several paths open the sheet without touching it, so without this
    // the last route's reading would leak onto the next, unrelated word opened from a row.
    @State var selectedDetailReadingEntryID: Int64?
    @State var selectedDetailSublatticePaths: [[String]] = []
    @State var activeFilterNoteIDs: Set<UUID> = []
    @State var activeFilterListIDs: Set<UUID> = []
    @State var statScope: WordsStatScope = .none
    @State var markScope: WordsMarkScope = .none
    // Active JLPT-level scope (the N-number, 5…1), or nil for no level filter. Single-value like
    // the other "Show" scopes — selecting a level clears note/list/stat. Levels come from the
    // dictionary's entry_jlpt_level map via dictionaryStore.jlptLevel(for:).
    @State var jlptLevel: Int? = nil
    // Active subject-tag filter, or nil.
    @State var tagFilter: String? = nil
    @State var isFilterSheetPresented = false
    // Drives the "Choose Lemma…" disambiguation sheet for saved-word and history rows.
    @State var lemmaPickerContext: WordsLemmaPickerContext?
    @State var editMode: EditMode = .inactive
    @State var selectedWordIDs: Set<Int64> = []
    // Parallel selection for saved kanji in edit mode. SwiftUI's List(selection:) is keyed to
    // one Hashable type (Int64 word ids here), so kanji — identified by their String literal —
    // can't ride the native selection and need this manual set. The batch "Remove from Saved"
    // deletes from BOTH sets so kanji are removable via the same CRUD flow as words.
    @State var selectedKanjiLiterals: Set<String> = []
    @State var isBatchRemoveConfirmPresented = false
    @State var isBatchRemoveHistoryConfirmPresented = false
    @State var isBatchListSheetPresented = false
    @State var isCSVImportPresented = false
    @State var isSubtitleImportPresented = false
    @State var isSubtitleSearchPresented = false
    @State var isBrowseFrequencyPresented = false
    @State var isBrowseKanjiPresented = false
    @State var isBrowseProficiencyPresented = false
    @State var isSentenceSearchPresented = false
    @State var activeTab: WordsTab = .history
    @AppStorage("savedWordsSortOrder") var savedSortOrder: String = WordsSortOrder.newestFirst.rawValue
    @AppStorage("historySortOrder") var historySortOrderRaw: String = WordsSortOrder.newestFirst.rawValue
    // Whether kanji-containing words show in the saved list at all — off by default (pure-kana
    // only). Composes with whatever "Show" scope is active (e.g. Saved + hide kanji).
    @AppStorage("savedWordsShowKanji") var showKanjiInSavedWords = false
    // Opt-in Japanese theme; when on, the row's audio + save icons render white (see wordRow).
    @AppStorage(Theme.storageKey) var japaneseTheme = false
    @State var searchText = ""
    @State var searchMode: DictionarySearchMode = .japanese
    @State var searchSortMode: DictionarySearchSortMode = .relevance
    @State var searchCommonWordsOnly = false
    // Usage-frequency cutoff (frequency rank); `.any` = no cutoff. See DictionaryFrequencyTier.
    @State var searchFrequencyTier: DictionaryFrequencyTier = .any
    @State var searchSelectedPartsOfSpeech: Set<String> = []
    // Whether the "Kanji" section appears in search results. Persisted (survives launches);
    // toggled from the search filter menu. Default on to preserve existing behavior.
    @AppStorage("searchShowKanji") var searchShowKanji = true

    var savedSort: WordsSortOrder { WordsSortOrder(rawValue: savedSortOrder) ?? .newestFirst }
    var historySort: WordsSortOrder { WordsSortOrder(rawValue: historySortOrderRaw) ?? .newestFirst }
    // Sort writes to whichever list is currently visible — saved vs history have separate
    // persisted AppStorage keys but the user only sees one sort menu at a time, so the binding
    // delegates based on activeTab.
    var sortOrderBinding: Binding<WordsSortOrder> {
        Binding(
            get: { activeTab == .saved ? savedSort : historySort },
            set: { newValue in
                if activeTab == .saved {
                    savedSortOrder = newValue.rawValue
                } else {
                    historySortOrderRaw = newValue.rawValue
                }
            }
        )
    }

    // The Filter/Sort sheet, extracted from the body ViewBuilder so the long .sheet chain stays
    // within the Swift type-checker's budget (a single inline parameter tipped it over).
    @ViewBuilder
    var filterSheet: some View {
        WordsFilterView(
            activeFilterNoteIDs: $activeFilterNoteIDs,
            activeFilterListIDs: $activeFilterListIDs,
            statScope: $statScope,
            markScope: $markScope,
            jlptLevel: $jlptLevel,
            tag: $tagFilter,
            tagForEntry: { dictionaryStore?.tag(for: $0) },
            showSavedWords: Binding(
                get: { activeTab == .saved },
                set: { activeTab = $0 ? .saved : .history }
            ),
            sortOrder: sortOrderBinding,
            showKanji: $showKanjiInSavedWords
        )
        .environmentObject(wordListsStore)
        .environmentObject(wordsStore)
        .environmentObject(notesStore)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    @State var searchResults: [DictionaryEntry] = []
    // Kanji matched by the query — rendered as a distinct section at the TOP of the
    // results list (above word entries) so a search like 火 or "rain" leads with the
    // kanji itself rather than burying it in compound words. Populated by
    // DictionaryStore.searchKanji(...) alongside the entry search; cleared whenever
    // searchResults clears.
    @State var kanjiSearchResults: [KanjiInfo] = []
    // KanjiDetailView presentation target — set when the user taps a kanji result row.
    @State var presentedKanjiInfo: KanjiInfo? = nil
    // Populated when the query segments into multiple tokens — switches the search results
    // view from entry-list mode to one-row-per-segment mode (Pleco-style sentence parse).
    @State var parsedSegments: [ParsedSegment] = []
    // Tatoeba example sentences matching the current query, surfaced inline below entry
    // results. Folds the old standalone "Search Example Sentences" tool into the one search
    // box — shown only when sentences add value (phrase query or sparse entry matches), so
    // a plain single-word lookup (whose examples already live in the word detail) stays clean.
    @State var sentenceResults: [SentencePair] = []
    @State var searchTask: Task<Void, Never>?
    // Surfaced as a red banner over the results list when either dictionary search mode
    // throws. Defaults to nil; populated only after a failed search task.
    @State var searchError: String?
    // True while a search task is running (debounce sleep + SQL fan-out). Drives the
    // spinner in searchEmptyOverlay so "results pending" can't be mistaken for "no hits."
    @State var isSearching = false
    // Controls keyboard focus on the custom search field. Toggled programmatically by
    // the background tap-to-dismiss handler so we don't depend on .searchable's auto-
    // injected Cancel button. Plain @State (not @FocusState) because JapaneseInputTextField
    // is a UIViewRepresentable that drives first-responder via Binding<Bool>.
    @State var isSearchFieldFocused: Bool = false
    // Materialized dictionary entries keyed by canonical entry id, populated on view
    // appear and whenever the history list grows. Lets historyContent reuse the
    // wordRow layout (kanji+reading+gloss+star) without per-row SQL.
    @ObservedObject private var entryCache = WordEntryCache.shared
    @State var materializedHistory: [Int64: DictionaryEntry] = [:]

    // The materialized entry for a row: this view's own, else the one preloaded at launch. The view is
    // built before that preload finishes, so seeding its state from the cache at init would stay empty;
    // reading through to the cache when a row renders is what lets the tab open filled in.
    func materializedEntry(_ id: Int64) -> DictionaryEntry? {
        materializedHistory[id] ?? WordEntryCache.shared.entries[id]
    }
    // Saved kanji rows in the Saved tab need full KanjiInfo (meanings, grade, JLPT)
    // to render the kanji-tile row. We hydrate them off-main into this cache keyed
    // by literal — same lazy pattern as materializedHistory. Without the cache, the
    // SwiftUI body would re-run synchronous SQL on every scroll tick.
    @State var materializedSavedKanji: [String: KanjiInfo] = [:]

    // Builds the word model used by WordDetailView, reusing a saved word when available and
    // otherwise synthesizing a temporary detail target from the route payload or dictionary entry.
    func detailWord(entryID: Int64, surfaceHint: String?) -> SavedWord? {
        let inStore = wordsStore.isSaved(entryID: entryID)
        WOTDDiag.log("detailWord entryID=\(entryID) hint=\(surfaceHint?.isEmpty == false) inStore=\(inStore) dictReady=\(dictionaryStore != nil)")
        if let word = wordsStore.detailWord(entryID: entryID, surfaceHint: surfaceHint) { return word }

        guard let entry = try? dictionaryStore?.lookupEntry(entryID: entryID) else {
            return nil
        }

        // matchedSurface reflects how the entry was reached, so prefer it over kanjiForms.first
        // which would otherwise promote kana-routed lookups to kanji.
        let surface = entry.matchedSurface.isEmpty == false
            ? entry.matchedSurface
            : (entry.kanaForms.first?.text ?? entry.kanjiForms.first?.text ?? "")

        guard surface.isEmpty == false else { return nil }
        return SavedWord(canonicalEntryID: entryID, surface: surface)
    }

    // The reading the detail sheet should open its header on. A route-supplied reading (the Word of
    // the Day deep link, the Read-tab lookup sheet) describes one specific occurrence — possibly an
    // inflected surface — so it applies only to the presentation it arrived with; every other open
    // uses the saved card's own pinned reading, so the reading switcher's choice survives closing
    // and reopening the sheet. Nil for an unsaved, un-routed word — the header falls back to the
    // entry. The entry-id guard is belt to clearRouteDetailContext's braces: the route data is
    // cleared on dismiss, so it can't outlive its presentation even for a re-tap of the same entry.
    private func detailReading(for word: SavedWord) -> String? {
        if let selectedDetailReading, selectedDetailReadingEntryID == word.canonicalEntryID {
            return selectedDetailReading
        }
        return wordsStore.word(forEntryID: word.canonicalEntryID)?.selectedReading
            ?? historyStore.reading(for: word.canonicalEntryID)
    }

    // Drops the route-supplied detail context when the sheet closes, scoping it to exactly one
    // presentation. Without this, tapping the same entry later from the list (a path that sets only
    // selectedDetailWord) would reopen on the earlier route's reading — showing an inflected reading
    // over the lemma and seeding the switcher's activeReading from it — and would reuse that route's
    // sublattice paths instead of recomputing from the segmenter. Both default cleanly when empty.
    private func clearRouteDetailContext() {
        selectedDetailReading = nil
        selectedDetailReadingEntryID = nil
        selectedDetailSublatticePaths = []
    }

    // Applies a cross-tab route, either by opening a word detail or populating the search query.
    private func consumePendingRoute(_ route: WordsRoute?) {
        guard let route else { return }

        switch route {
        case let .detail(entryID, surface, reading, sublatticePaths):
            // A route with no surface (a bare entry id) has no form to resolve and opens as saved.
            let target = (surface?.isEmpty == false)
                ? WordPageTarget.resolve(entryID: entryID, openedSurface: surface ?? "", openedReading: reading,
                                         store: dictionaryStore, lexicon: lexicon)
                : WordPageTarget(surface: "", reading: reading)
            let word = detailWord(entryID: entryID, surfaceHint: target.surface.isEmpty ? surface : target.surface)
            WOTDDiag.log("consume .detail entryID=\(entryID) resolved=\(word != nil)")
            if let word {
                activeTab = .history
                selectedDetailWord = word
                selectedDetailReading = target.reading
                selectedDetailReadingEntryID = word.canonicalEntryID
                selectedDetailSublatticePaths = sublatticePaths
                // Opening a word via a deep link (e.g. the Word of the Day notification) is a
                // lookup like any other, so record it to history — the search-result and browse
                // paths already do this alongside their own `selectedDetailWord =` assignments.
                historyStore.record(canonicalEntryID: word.canonicalEntryID, surface: word.surface)
            }

        case let .search(query):
            activeTab = .history
            selectedDetailWord = nil
            editMode = .inactive
            selectedWordIDs.removeAll()
            selectedKanjiLiterals.removeAll()
            searchText = query
        }

        pendingRoute.wrappedValue = nil
    }

    // Covers the tab until the launch preload has loaded its rows' definitions, so it appears
    // complete rather than filling in. Lifts after three seconds regardless, in case the preload
    // never finishes.
    @ViewBuilder
    private var loadingCover: some View {
        if entryCache.isReady == false {
            Color(.systemBackground)
                .overlay { ProgressView() }
                .task {
                    try? await Task.sleep(for: .seconds(3))
                    entryCache.markReady()
                }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                customSearchBar
                resultsList
            }
            .overlay { loadingCover }
            #if DEBUG
            .task { await runWordPageTourIfRequested() }
            #endif
            .sheet(item: $selectedDetailWord, onDismiss: clearRouteDetailContext) { word in
                let _ = WOTDDiag.log("sheet PRESENTING entryID=\(word.canonicalEntryID)")
                WordDetailView(
                    word: word,
                    reading: detailReading(for: word),
                    dictionaryStore: dictionaryStore,
                    segmenter: segmenter,
                    lexicon: lexicon,
                    initialSublatticePaths: selectedDetailSublatticePaths,
                    surfaceReadingData: surfaceReadingData,
                    kanjiReadingFallback: kanjiReadingFallback,
                    noteID: singleActiveNoteID
                )
                .environmentObject(wordsStore)
                .environmentObject(wordListsStore)
                .presentationDetents([.large])
            }
            .sheet(item: $presentedKanjiInfo) { info in
                KanjiDetailView(info: info, dictionaryStore: dictionaryStore)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isBatchListSheetPresented) {
                // Pass the active list filter as the Move source only when exactly one list
                // is filtered — that's the single unambiguous "list you're viewing".
                WordsBatchListView(
                    selectedWordIDs: selectedWordIDs,
                    sourceListID: activeFilterListIDs.count == 1 ? activeFilterListIDs.first : nil,
                    surfaces: selectionSurfaces
                )
                    .environmentObject(wordsStore)
                    .environmentObject(wordListsStore)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .confirmationDialog(
                batchRemoveTitle,
                isPresented: $isBatchRemoveConfirmPresented,
                titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    wordsStore.remove(ids: selectedWordIDs)
                    for literal in selectedKanjiLiterals { savedKanjiStore.remove(literal: literal) }
                    selectedWordIDs.removeAll()
                    selectedKanjiLiterals.removeAll()
                    editMode = .inactive
                }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $isCSVImportPresented) {
                CSVImportView(dictionaryStore: dictionaryStore)
                    .environmentObject(wordsStore)
                    .environmentObject(wordListsStore)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled()
            }
            .sheet(isPresented: $isSubtitleImportPresented) {
                SubtitleImportView(
                    dictionaryStore: dictionaryStore,
                    segmenter: segmenter,
                    surfaceReadingData: surfaceReadingData,
                    kanjiReadingFallback: kanjiReadingFallback
                )
                    .environmentObject(wordsStore)
                    .environmentObject(wordListsStore)
                    .environmentObject(notesStore)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isSubtitleSearchPresented) {
                SubtitleSearchView(
                    dictionaryStore: dictionaryStore,
                    segmenter: segmenter,
                    surfaceReadingData: surfaceReadingData,
                    kanjiReadingFallback: kanjiReadingFallback
                )
                    .environmentObject(wordsStore)
                    .environmentObject(wordListsStore)
                    .environmentObject(notesStore)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isBrowseFrequencyPresented) {
                BrowseFrequencyView(
                    dictionaryStore: dictionaryStore,
                    isSaved: { entryID in wordsStore.isSaved(entryID: entryID) },
                    onToggleSave: handleBrowseToggleSave,
                    onSelectEntry: handleBrowseSelectEntry
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isBrowseKanjiPresented) {
                BrowseKanjiFrequencyView(
                    dictionaryStore: dictionaryStore,
                    isSaved: { literal in savedKanjiStore.contains(literal: literal) },
                    onToggleSave: { info in savedKanjiStore.toggle(literal: info.literal) }
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isBrowseProficiencyPresented) {
                BrowseProficiencyView(
                    dictionaryStore: dictionaryStore,
                    isSaved: { entryID in wordsStore.isSaved(entryID: entryID) },
                    onToggleSave: handleBrowseToggleSave,
                    onSelectEntry: handleBrowseSelectEntry
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isSentenceSearchPresented) {
                SentenceSearchView(dictionaryStore: dictionaryStore)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isFilterSheetPresented) {
                filterSheet
            }
            .sheet(item: $lemmaPickerContext) { context in
                LemmaPickerSheet(
                    surface: context.surface,
                    candidates: context.candidates,
                    dictionaryStore: dictionaryStore,
                    onChoose: { lemma, canonicalEntryID in
                        context.onChoose(lemma, canonicalEntryID)
                        lemmaPickerContext = nil
                    },
                    onCancel: { lemmaPickerContext = nil }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .onChange(of: searchText) { _, newValue in
                runDictionarySearch(query: newValue)
            }
            .task(id: dictionaryStore != nil) {
                if dictionaryStore != nil, searchText.isEmpty == false {
                    runDictionarySearch(query: searchText)
                }
                refreshMaterializedHistory()
                refreshMaterializedSavedKanji()
            }
            .onChange(of: historyStore.entries.map(\.id)) { _, _ in
                refreshMaterializedHistory()
            }
            .onChange(of: wordsStore.words.map(\.canonicalEntryID)) { _, _ in
                refreshMaterializedHistory()
            }
            .onChange(of: savedKanjiStore.kanji.map(\.literal)) { _, _ in
                refreshMaterializedSavedKanji()
            }
            // Consume cross-tab routes from ContentView (e.g. the lookup sheet's magnifying-glass
            // "open in Words" action). onAppear catches a route set before this tab appeared;
            // onChange catches one set while it's already on screen. Without both,
            // consumePendingRoute never runs and the magnifying glass switches tabs without opening
            // the detail view.
            .onAppear {
                consumePendingRoute(pendingRoute.wrappedValue)
                clipboardCoordinator.refreshJapaneseClipboardText()
            }
            // A copy made inside the app (a row's Copy) changes the clipboard without a focus change.
            .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in
                clipboardCoordinator.refreshJapaneseClipboardText()
            }
            .onChange(of: pendingRoute.wrappedValue) { _, route in
                consumePendingRoute(route)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // customSearchBar moved to WordsView+SearchBar.swift (the overflow menu, search
    // field, and trailing filter control) to keep this file under the line-count invariant.

    private var resultsList: some View {
        // ONE selection model for every word row, whichever tab it lives on: a word is
        // identified by its canonical entry id (Int64), so Saved, History, and search-result
        // rows all select into the same selectedWordIDs set. That's what lets the batch menu
        // be a single shared interface instead of per-tab silos. History `.query` rows (free-
        // text searches with no word behind them) carry no Int64 tag, so they're simply not
        // selectable — which is correct, you can't add a search phrase to a list.
        List(selection: $selectedWordIDs) {
            if searchText.isEmpty && activeTab == .saved {
                // Saved tab: kanji rows (their own Section at the top), then saved words.
                // Both are filtered by the active note/list scope via visibleSavedKanji /
                // visibleWords, so a list filter narrows BOTH lists in lockstep.
                savedKanjiContent
                // filteredSavedContent uses visibleWords which already applies the filter,
                // so this same view works for both the unfiltered "show all" and narrowed cases.
                filteredSavedContent
            } else if searchText.isEmpty && activeTab == .history {
                // History tab: lookup log, newest first.
                historyContent
            } else if parsedSegments.isEmpty == false {
                // Kanji that match the query land in their own section ABOVE the
                // sentence-parse results, so the query 火曜日 leads with 火 + 曜 + 日 as
                // tappable kanji rows before falling through to the per-token entries.
                kanjiResultsSection
                // Sentence-parse mode: query produced ≥2 tokens via the segmenter, so render
                // one row per token rather than chasing a literal dictionary lookup.
                parsedSegmentsResultsSection
            } else {
                // Kanji-first ordering: a query like 火 or "rain" should surface the
                // KANJIDIC2 record at the top — kanji rows are visually distinct from
                // word rows (large tinted tile + meanings + grade pills) so the user can
                // see at a glance that tapping opens the kanji page, not a word detail.
                kanjiResultsSection
                // filteredSearchResults applies the live sort + common-only + POS controls
                // (WordsView+Search.swift) on top of the raw `searchResults` the fan-out search
                // populates. With no controls active it returns the set unchanged, so the default
                // experience is identical to rendering `searchResults` directly.
                ForEach(filteredSearchResults, id: \.entryId) { entry in
                    let matched = matchingSense(for: entry, query: searchText)
                    wordRow(
                        entryID: entry.entryId,
                        surface: entry.primarySearchSurface,
                        entry: entry,
                        gloss: matched?.gloss ?? entry.senses.first?.glosses.first,
                        matchedSenseID: matched?.senseID,
                        onTap: {
                            isSearchFieldFocused = false
                            openSearchResult(entry)
                        }
                    )
                }
            }

            // Inline example sentences from the Tatoeba corpus. Replaces the old standalone
            // "Search Example Sentences" tool: it appears in the same results list, beneath the
            // entries, but only for phrase/sparse queries (see shouldShowSentenceResults).
            if shouldShowSentenceResults {
                Section("Example Sentences") {
                    ForEach(Array(sentenceResults.enumerated()), id: \.offset) { _, pair in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(pair.japanese)
                                .font(.body)
                            Text(pair.english)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .textSelection(.enabled)
                    }
                }
            }
        }
        .listStyle(.plain)
        .washiBackground()
        // Edit-mode binding so List(selection:) shows the selection circles on every tab.
        .environment(\.editMode, $editMode)
        // Dismiss the keyboard the moment the user scrolls (system iOS behaviour)
        // and on any tap landing on empty space (via the background overlay below).
        .scrollDismissesKeyboard(.immediately)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    isSearchFieldFocused = false
                }
        }
        .overlay { searchEmptyOverlay }
        .translationTask(phraseTranslationTrigger) { session in
            await translatePhrases(session: session)
        }
        .onAppear { requestPhraseTranslations() }
        .onChange(of: historyStore.entries.count) { _, _ in requestPhraseTranslations() }
        .overlay(alignment: .top) {
            if let searchError {
                Text("Search failed: \(searchError)")
                    .font(.footnote.monospaced())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.red, in: RoundedRectangle(cornerRadius: 8))
                    .padding()
            }
        }
    }

    // Placeholder when no query (or the query produced nothing), or a spinner if the
    // dictionary store hasn't published yet so the user knows we're not ignoring them.
    @ViewBuilder
    private var searchEmptyOverlay: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if dictionaryStore == nil {
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text("Loading dictionary…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if trimmed.isEmpty {
            // The list shows history when the query is empty — let it render through;
            // historyContent draws its own "No lookup history yet" placeholder for the
            // truly-empty case so we don't need a wrapper here.
            EmptyView()
        } else if isSearching {
            ProgressView().controlSize(.large)
        } else if searchResults.isEmpty && parsedSegments.isEmpty {
            ContentUnavailableView.search(text: trimmed)
        }
    }

    // Batch-materializes all .entry-kind history rows AND saved-words rows so the
    // unified wordRow can render them with the same kanji+reading+gloss+star layout
    // as search results. One SQL roundtrip total — re-runs whenever the history set
    // or the saved-words set changes.
    func refreshMaterializedHistory() {
        guard let store = dictionaryStore else { return }
        let historyIDs = historyStore.entries
            .filter { $0.kind == .entry }
            .map(\.canonicalEntryID)
        let savedIDs = wordsStore.words.map(\.canonicalEntryID)
        let neededIDs = Array(Set(historyIDs + savedIDs))
        let missing = neededIDs.filter { materializedEntry($0) == nil }
        guard missing.isEmpty == false else { return }
        Task.detached(priority: .userInitiated) {
            let entries = (try? store.lookupEntries(entryIDs: missing)) ?? []
            await MainActor.run {
                WordEntryCache.shared.merge(entries)
                for entry in entries {
                    materializedHistory[entry.entryId] = entry
                }
            }
        }
    }

    // Saved-kanji counterpart to refreshMaterializedHistory — hydrates KanjiInfo for
    // every saved literal that isn't already cached, off-main, so the Saved-tab kanji
    // section can render without doing SQL on every body re-run. Re-invoked whenever
    // savedKanjiStore.kanji changes (a save/unsave/list-toggle).
    func refreshMaterializedSavedKanji() {
        guard let store = dictionaryStore else { return }
        let literals = savedKanjiStore.kanji.map(\.literal)
        let missing = literals.filter { materializedSavedKanji[$0] == nil && WordEntryCache.shared.kanji[$0] == nil }
        guard missing.isEmpty == false else { return }
        Task.detached(priority: .userInitiated) {
            var loaded: [String: KanjiInfo] = [:]
            for literal in missing {
                if let info = try? store.fetchKanjiInfo(for: literal) {
                    loaded[literal] = info
                }
            }
            await MainActor.run {
                WordEntryCache.shared.mergeKanji(loaded)
                for (literal, info) in loaded {
                    materializedSavedKanji[literal] = info
                }
            }
        }
    }

    // matchingGloss / runDictionarySearch moved to WordsView+Search.swift alongside the other
    // search-ranking helpers (isPrimarySenseMatch / isExactSurfaceMatch) — this file sits at
    // the 1000-line invariant cap.

    // MARK: - Helpers
    //
    // The data-derivation helpers and row actions (visibleWords, sortedHistory, the
    // shared selection model, save/unsave, lemma re-pointing, and the kanji-discovery
    // sheet callbacks) live in WordsView+Actions.swift to keep this file under the
    // line-count invariant.
}

// Carries everything the "Choose Lemma…" sheet needs for one row. The `onChoose` closure
// captures the row identity and store call (re-point saved card vs history row), keeping the
// shared LemmaPickerSheet presentation generic across both row types.
struct WordsLemmaPickerContext: Identifiable {
    let id = UUID()
    let surface: String
    let candidates: [String]
    let onChoose: (_ lemma: String, _ canonicalEntryID: Int64) -> Void
}

#Preview {
    ContentView(selectedTab: .words)
}
