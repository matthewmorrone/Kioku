import Combine
import Foundation
import SwiftUI

// Owns saved-word persistence for the Words tab. Replaces direct UserDefaults access in WordsView.
@MainActor
final class WordsStore: ObservableObject {
    @Published private(set) var words: [SavedWord] = [] {
        didSet { wordsByEntryID = Dictionary(words.map { ($0.canonicalEntryID, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    // `words` keyed by canonical entry id, rebuilt on every change, so a list row's saved-state,
    // gloss and mark lookups are O(1) instead of a scan of the whole saved list per row per render.
    private var wordsByEntryID: [Int64: SavedWord] = [:]

    // The saved word for an entry id, nil when it isn't saved.
    func word(forEntryID id: Int64) -> SavedWord? { wordsByEntryID[id] }

    // Whether an entry id is saved.
    func isSaved(entryID id: Int64) -> Bool { wordsByEntryID[id] != nil }

    // nonisolated(unsafe) on userDefaults because UserDefaults isn't formally Sendable
    // in the SDK but Apple documents it as thread-safe — the persist() background
    // dispatch needs to capture it without the @MainActor isolation of WordsStore
    // making sending it a race per Swift 6 strict checking.
    nonisolated(unsafe) private let userDefaults: UserDefaults
    nonisolated private let storageKey: String

    // Both the UserDefaults instance and the storage key are parameterized so tests can scope
    // each case to a per-suite UserDefaults without leaking into .standard. Production callers
    // get the defaults and keep using the v1 key.
    init(userDefaults: UserDefaults = .standard, storageKey: String = "kioku.words.v1") {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        let key = storageKey
        let defaults = userDefaults
        let loaded = StartupTimer.measure("WordsStore.init") {
            SavedWordStorage.loadSavedWords(storageKey: key, userDefaults: defaults)
        }
        let migrated = WordsStore.mergingLegacyReviewStoreData(into: loaded, userDefaults: defaults)
        words = migrated
        // A property observer does not fire for an assignment made in init, so the index is built here too.
        wordsByEntryID = Dictionary(migrated.map { ($0.canonicalEntryID, $0) }, uniquingKeysWith: { first, _ in first })
        lifetimeCorrect = defaults.integer(forKey: WordsStore.lifetimeCorrectKey)
        lifetimeAgain = defaults.integer(forKey: WordsStore.lifetimeAgainKey)
        refreshReviewCaches()
        // The migration reads from (and clears) the legacy kioku.review.* keys — if it actually
        // changed anything, write the merged data into kioku.words.v1 immediately so it isn't
        // re-derived from those now-cleared keys again, and isn't lost if the app is killed
        // before anything else triggers a save.
        if migrated.map(\.canonicalEntryID) != loaded.map(\.canonicalEntryID) || zip(
            migrated,
            loaded
        ).contains(where: { $0.learnedMark != $1.learnedMark || $0.mastered != $1.mastered || $0.markedWrong != $1.markedWrong || $0.reviewStats != $1.reviewStats }) {
            persist(migrated)
        }
    }

    // Closures over the dictionary's ent_seq maps, installed once the dictionary is ready. While
    // nil (before the dictionary loads), saves persist with entSeq unresolved and get reconciled
    // when migration is enabled. nonisolated(unsafe) for the same reason as userDefaults: the
    // captured DictionaryStore is documented thread-safe (nonisolated, read-only after populate).
    private var stableKeyResolver: (entSeqForEntryID: (Int64) -> Int64?, entryIDForEntSeq: (Int64) -> Int64?)?

    // MARK: - Review
    //
    // A SavedWord's Learned mark, mastery, and SRS stats are fields on the one row that word
    // already has here — deleting a word deletes its whole row, review history included, with no
    // separate store or setting to keep in sync.
    //
    // The four collections below are DERIVED from `words` (recomputed in refreshReviewCaches(),
    // called from init and persist()) rather than stored independently — `words` stays the single
    // source of truth for what gets encoded to disk. They exist purely so call sites that need O(1)
    // membership checks (list filtering, row rendering) don't have to linear-scan `words`
    // themselves.
    @Published private(set) var learned: Set<Int64> = []
    @Published private(set) var notLearned: Set<Int64> = []
    @Published private(set) var mastered: Set<Int64> = []
    @Published private(set) var markedWrong: Set<Int64> = []
    @Published private(set) var stats: [Int64: ReviewWordStats] = [:]

    // Lifetime correct/again counts are the one piece of review data that ISN'T per-word — they're
    // a running total across every review ever done, including for words later deleted (removing
    // a card shouldn't erase how many reviews you've ever done). Kept as their own UserDefaults
    // values under the same keys ReviewStore used, so they survive the merge untouched.
    @Published private(set) var lifetimeCorrect: Int = 0
    @Published private(set) var lifetimeAgain: Int = 0
    private static let lifetimeCorrectKey = "kioku.review.lifetimeCorrect.v1"
    private static let lifetimeAgainKey = "kioku.review.lifetimeAgain.v1"

    // Writes the two lifetime counters to UserDefaults.
    private func persistLifetime() {
        userDefaults.set(lifetimeCorrect, forKey: WordsStore.lifetimeCorrectKey)
        userDefaults.set(lifetimeAgain, forKey: WordsStore.lifetimeAgainKey)
    }

    // Zeroes the lifetime counters — used by Settings' "Reset All Data", alongside
    // replaceAll(with: []) clearing every word's per-word review fields.
    func resetLifetimeCounts() {
        lifetimeCorrect = 0
        lifetimeAgain = 0
        persistLifetime()
    }

    // Overall correct / (correct + again) ratio across all sessions; nil when no reviews recorded.
    var lifetimeAccuracy: Double? {
        let total = lifetimeCorrect + lifetimeAgain
        guard total > 0 else { return nil }
        return Double(lifetimeCorrect) / Double(total)
    }

    // Rebuilds the derived caches above from `words`. Called whenever `words` changes (persist())
    // so the caches never have a chance to disagree with the array they're derived from.
    private func refreshReviewCaches() {
        var learnedSet = Set<Int64>()
        var notLearnedSet = Set<Int64>()
        var masteredSet = Set<Int64>()
        var wrongSet = Set<Int64>()
        var statsDict: [Int64: ReviewWordStats] = [:]
        for word in words {
            switch word.learnedMark {
            case .learned: learnedSet.insert(word.canonicalEntryID)
            case .notLearned: notLearnedSet.insert(word.canonicalEntryID)
            case .unmarked: break
            }
            if word.mastered { masteredSet.insert(word.canonicalEntryID) }
            if word.markedWrong { wrongSet.insert(word.canonicalEntryID) }
            if let reviewStats = word.reviewStats { statsDict[word.canonicalEntryID] = reviewStats }
        }
        learned = learnedSet
        notLearned = notLearnedSet
        mastered = masteredSet
        markedWrong = wrongSet
        stats = statsDict
    }

    // The current tri-state mark for a word, derived from the two mutually-exclusive sets above
    // (or read straight off the card, equivalently).
    func learnedState(for id: Int64) -> LearnedState {
        wordsByEntryID[id]?.learnedMark ?? .unmarked
    }

    // Sets the tri-state mark. Learned/Not-Learned (and Save, i.e. cleared back to
    // .unmarked) mean saved by definition — there's no "marked but not saved" state — so on an
    // unsaved entry this creates the card first, matching toggle()'s brand-new-card shape.
    // `ensureSavedWithSurface` is nil for the auto-learn promotion in recordCorrect, which only
    // ever marks a card that's already saved by construction, so the no-surface fallback there
    // is still a safe no-op rather than creating a surfaceless card.
    func setLearnedState(
        _ state: LearnedState,
        for id: Int64,
        ensureSavedWithSurface surface: String? = nil,
        sourceNoteID: UUID? = nil,
        defaultSenseIDs: [Int64] = []
    ) {
        var updated = words
        if let idx = updated.firstIndex(where: { $0.canonicalEntryID == id }) {
            updated[idx].applyLearnedMark(state)
            persist(updated)
            return
        }
        guard let surface else { return }
        let noteIDs: [UUID] = sourceNoteID.map { [$0] } ?? []
        updated.append(
            SavedWord(
                canonicalEntryID: id,
                surface: surface,
                sourceNoteIDs: noteIDs,
                selectedSenseIDs: defaultSenseIDs,
                encounteredSurfaces: [surface],
                learnedMark: state
            )
        )
        persist(updated)
    }

    // Sets one mark on every saved word in `ids` in a single write — the batch counterpart of
    // setLearnedState. Ids with no saved card are skipped: a batch only converts what is saved.
    func setLearnedState(_ state: LearnedState, forAll ids: Set<Int64>) {
        var updated = words
        var changed = false
        for idx in updated.indices where ids.contains(updated[idx].canonicalEntryID) && updated[idx].learnedMark != state {
            updated[idx].applyLearnedMark(state)
            changed = true
        }
        if changed { persist(updated) }
    }

    // True when the word has been marked learned (manually or automatically).
    func isLearned(id: Int64) -> Bool { learned.contains(id) }

    // True when the word has been explicitly marked not-learned.
    func isNotLearned(id: Int64) -> Bool { notLearned.contains(id) }

    // What's on file about the word having a kanji form, or nil when no study mode has yet recorded
    // an answer for it with dictionary data in hand.
    func hasKanjiForm(for id: Int64) -> Bool? { stats[id]?.hasKanjiForm }

    // The canonical mastery stage for a word, driven by its Learned / Not Learned flag so the
    // categories always agree with the star and the Words filter: unmarked → New, Not Learned →
    // Learning, Learned → Learned, and Learned plus the mastered review flag → Mastered. Review
    // history alone never moves a word between stages; the flag is what auto-learn promotes.
    func masteryStage(for id: Int64) -> MasteryStage {
        guard let word = wordsByEntryID[id] else { return .new }
        return masteryStage(of: word)
    }

    // Same derivation straight off a card, for callers already iterating `words` (filters, counts)
    // that would otherwise pay a linear lookup per word.
    func masteryStage(of word: SavedWord) -> MasteryStage {
        switch word.learnedMark {
        case .unmarked:   return .new
        case .notLearned: return .learning
        case .learned:    return word.mastered ? .mastered : .learned
        }
    }

    // True when the word is due — never reviewed (no stats) or its `dueDate` has elapsed.
    func isDue(id: Int64, at date: Date = Date()) -> Bool {
        guard let st = stats[id] else { return true }
        guard let due = st.dueDate else { return true }
        return due <= date
    }

    // True only when the word has been reviewed before AND its scheduled interval has lapsed.
    func isDueForReview(id: Int64, at date: Date = Date()) -> Bool {
        guard let st = stats[id], let due = st.dueDate else { return false }
        return due <= date
    }

    // Number of saved words currently due for review.
    func dueCount(among wordsList: [SavedWord], at date: Date = Date()) -> Int {
        wordsList.reduce(0) { $0 + (isDue(id: $1.canonicalEntryID, at: date) ? 1 : 0) }
    }

    // Records a correct answer: increments counters, clears the wrong flag, and reschedules the
    // card via SRSScheduler so it reappears at the next interval up the ladder. A no-op on an
    // unsaved entry. One answer can count for several directions (a card's second question) and is
    // still one answer to the word's own counters and schedule.
    func recordCorrect(for id: Int64, directions: [QuestionDirection], hasKanjiForm: Bool? = nil) {
        guard let idx = words.firstIndex(where: { $0.canonicalEntryID == id }) else { return }
        var updated = words
        var word = updated[idx]
        let prior = word.reviewStats
        var st = prior ?? ReviewWordStats(correct: 0, again: 0)
        if let hasKanjiForm { st.hasKanjiForm = hasKanjiForm }
        st.correct += 1
        let now = Date()
        st.lastReviewedAt = now
        let schedule = SRSScheduler.schedule(previous: prior, answer: .correct, now: now)
        st.dueDate = schedule.dueDate
        st.consecutiveCorrect = schedule.consecutiveCorrect
        for direction in directions { st.recordDirectionAnswer(direction, correct: true) }
        word.reviewStats = st
        word.markedWrong = false
        lifetimeCorrect += 1
        // Auto-promote to "learned" once every recognition direction has been answered right at
        // least once (when Auto-mark as Learned is on in Settings). A word marked Not Learned earns it
        // the same way: marking it cleared its earlier answers (SavedWord.applyLearnedMark), so what
        // counts here was answered since.
        if word.learnedMark != .learned,
           AutoLearnPolicy.shouldMarkLearned(directionStats: st.directionStats, hasKanjiForm: st.hasKanjiForm ?? true) {
            word.learnedMark = .learned
        }
        // Auto-promote to "mastered" once every direction — recognition AND production — has been
        // answered right at least once. Doesn't require `.unmarked`: mastery normally follows an already-Learned
        // word, so it only excludes an explicit "not learned" mark.
        if word.learnedMark != .notLearned, word.mastered == false,
           AutoLearnPolicy.shouldMarkMastered(directionStats: st.directionStats, hasKanjiForm: st.hasKanjiForm ?? true) {
            word.mastered = true
        }
        updated[idx] = word
        persistLifetime()
        persist(updated)
    }

    // Records an "again" answer: increments counters, sets the wrong flag, resets the SRS streak,
    // and reschedules the card to reappear after the short relearn step. A no-op on an unsaved entry.
    func recordAgain(for id: Int64, directions: [QuestionDirection], hasKanjiForm: Bool? = nil) {
        guard let idx = words.firstIndex(where: { $0.canonicalEntryID == id }) else { return }
        var updated = words
        var word = updated[idx]
        let prior = word.reviewStats
        var st = prior ?? ReviewWordStats(correct: 0, again: 0)
        if let hasKanjiForm { st.hasKanjiForm = hasKanjiForm }
        st.again += 1
        let now = Date()
        st.lastReviewedAt = now
        let schedule = SRSScheduler.schedule(previous: prior, answer: .again, now: now)
        st.dueDate = schedule.dueDate
        st.consecutiveCorrect = schedule.consecutiveCorrect
        for direction in directions { st.recordDirectionAnswer(direction, correct: false) }
        word.reviewStats = st
        word.markedWrong = true
        lifetimeAgain += 1
        updated[idx] = word
        persistLifetime()
        persist(updated)
    }

    // Replaces the review side of every card in one pass — used only by app-backup restore, which
    // ships review data as a separate legacy payload section (pre-dating the merge) keyed by
    // canonicalEntryID. Words with no matching entry in any of the sets/dict are left at their
    // (already-merged, from the words array itself) defaults.
    func applyLegacyReviewBackup(
        stats reviewStats: [Int64: ReviewWordStats],
        markedWrong wrongIDs: Set<Int64>,
        learned learnedIDs: Set<Int64>,
        notLearned notLearnedIDs: Set<Int64>,
        mastered masteredIDs: Set<Int64>,
        lifetimeCorrect: Int,
        lifetimeAgain: Int
    ) {
        let updated = words.map { word -> SavedWord in
            var word = word
            if let s = reviewStats[word.canonicalEntryID] { word.reviewStats = s }
            if learnedIDs.contains(word.canonicalEntryID) { word.learnedMark = .learned }
            else if notLearnedIDs.contains(word.canonicalEntryID) { word.learnedMark = .notLearned }
            word.mastered = masteredIDs.contains(word.canonicalEntryID)
            word.markedWrong = wrongIDs.contains(word.canonicalEntryID)
            return word
        }
        self.lifetimeCorrect = lifetimeCorrect
        self.lifetimeAgain = lifetimeAgain
        persistLifetime()
        persist(updated)
    }

    // One-time migration off the pre-merge ReviewStore's separate UserDefaults keys, run from
    // init before `words` is ever published. Reads (and, on a real match, clears) the legacy
    // kioku.review.* keys and folds their data into the matching SavedWord rows by
    // canonicalEntryID. A no-op — cheap, since the guard bails before touching UserDefaults
    // further — for new installs and for anyone who's already been through this once (the keys
    // are gone by then). `static` so it can run before `self` is fully initialized.
    private static func mergingLegacyReviewStoreData(into words: [SavedWord], userDefaults: UserDefaults) -> [SavedWord] {
        guard userDefaults.object(forKey: "kioku.review.stats.v1") != nil else { return words }
        let legacyStats: [Int64: ReviewWordStats] = UserDefaultsJSON.load([String: ReviewWordStats].self, forKey: "kioku.review.stats.v1", from: userDefaults, logAs: .storage)
            .map { decoded in
                decoded.reduce(into: [Int64: ReviewWordStats]()) { result, pair in
                    if let id = Int64(pair.key) { result[id] = pair.value }
                }
            } ?? [:]
        let legacyLearned = Set((userDefaults.array(forKey: "kioku.review.learned.v1") as? [String] ?? []).compactMap { Int64($0) })
        let legacyNotLearned = Set((userDefaults.array(forKey: "kioku.review.notLearned.v1") as? [String] ?? []).compactMap { Int64($0) })
        let legacyMastered = Set((userDefaults.array(forKey: "kioku.review.mastered.v1") as? [String] ?? []).compactMap { Int64($0) })
        let legacyWrong = Set((userDefaults.array(forKey: "kioku.review.wrong.v1") as? [String] ?? []).compactMap { Int64($0) })

        let migrated = words.map { word -> SavedWord in
            var word = word
            if let s = legacyStats[word.canonicalEntryID] { word.reviewStats = s }
            if legacyLearned.contains(word.canonicalEntryID) { word.learnedMark = .learned }
            else if legacyNotLearned.contains(word.canonicalEntryID) { word.learnedMark = .notLearned }
            if legacyMastered.contains(word.canonicalEntryID) { word.mastered = true }
            if legacyWrong.contains(word.canonicalEntryID) { word.markedWrong = true }
            return word
        }
        // Cleared so this migration can't re-run (and clobber later manual edits) on a future
        // launch. Lifetime counters are left alone — WordsStore reads them directly under the
        // same keys ReviewStore used, no migration needed for those.
        userDefaults.removeObject(forKey: "kioku.review.stats.v1")
        userDefaults.removeObject(forKey: "kioku.review.wrong.v1")
        userDefaults.removeObject(forKey: "kioku.review.learned.v1")
        userDefaults.removeObject(forKey: "kioku.review.notLearned.v1")
        userDefaults.removeObject(forKey: "kioku.review.mastered.v1")
        return migrated
    }

    // Installs the stable-key resolver and reconciles existing saved words against the live
    // dictionary: legacy cards get their ent_seq backfilled from the current row id, and cards with
    // a known ent_seq get canonicalEntryID re-resolved so a dictionary rebuild can't leave them
    // pointing at a drifted row. Idempotent — safe to call again if the dictionary reloads. Call
    // once the dictionary is ready (ContentView's readResources.ready hook).
    func enableStableKeyMigration(using store: DictionaryStore) {
        let resolver = (
            entSeqForEntryID: { store.entSeq(forEntryID: $0) },
            entryIDForEntSeq: { store.entryID(forEntSeq: $0) }
        )
        stableKeyResolver = resolver
        let reconciled = words.map {
            $0.reconcilingStableKey(entSeqForEntryID: resolver.entSeqForEntryID, entryIDForEntSeq: resolver.entryIDForEntSeq)
        }
        // SavedWord's == ignores entSeq (identity is the entry), so compare the stable-key fields
        // explicitly to avoid a spurious write+publish when nothing actually changed.
        let changed = reconciled.count != words.count || zip(words, reconciled).contains {
            $0.canonicalEntryID != $1.canonicalEntryID || $0.entSeq != $1.entSeq
        }
        if changed { persist(reconciled) }
    }

    // Adds a word or merges it with an existing entry if already saved.
    func add(_ word: SavedWord) {
        var updated = words
        updated.append(word)
        persist(updated)
    }

    // Adds many words in one persist cycle. Bulk callers (CSV import, batch saves) must use this
    // instead of looping over add(_:) so they trigger one normalize + encode + UserDefaults write
    // instead of N — a per-item loop blocks the main thread for hundreds of milliseconds on large
    // imports because each iteration round-trips through JSON and UserDefaults.
    func add(_ newWords: [SavedWord]) {
        guard !newWords.isEmpty else { return }
        persist(words + newWords)
    }

    // Removes a word by canonical entry id. Its review history (learned mark, mastery, SRS stats)
    // goes with it — they're fields on this same row now, not a separate store, so there's no
    // second step to keep in sync.
    func remove(id: Int64) {
        persist(words.filter { $0.canonicalEntryID != id })
    }

    // Removes many words in one persist cycle. Bulk callers (multi-select delete in WordsView)
    // must use this instead of looping over remove(id:) so the persist work is paid once, not N
    // times — the per-item loop is the source of the UI freeze when deleting many words.
    func remove(ids: Set<Int64>) {
        guard !ids.isEmpty else { return }
        persist(words.filter { !ids.contains($0.canonicalEntryID) })
    }

    // Detaches deleted-note provenance without deleting saved vocabulary.
    func detachNoteReferences(noteIDs: Set<UUID>) {
        guard noteIDs.isEmpty == false else { return }
        let updated = words.map { word in
            var detached = word
            detached.sourceNoteIDs.removeAll { noteIDs.contains($0) }
            detached.sourceSpots.removeAll { noteIDs.contains($0.noteID) }
            // Explicitly preserved rather than deleted (see the comment above), so if that
            // leaves it with zero attribution it's now a genuine orphan going forward.
            if detached.sourceNoteIDs.isEmpty {
                detached.hasBeenOrphaned = true
            }
            return detached
        }
        persist(updated)
    }

    // Re-points a saved card to a different dictionary entry — the fix for a card that
    // resolved to the wrong lemma (e.g. した saved as 下 when the user meant the verb する).
    // List membership, personal note, source notes, and save date carry over; the old surface
    // folds into encounteredSurfaces; sense/gloss selections reset because they reference the
    // OLD entry's senses. If the target entry is already saved, the two cards merge onto it
    // (union of lists/notes/surfaces) so identity (keyed by canonicalEntryID) stays unique.
    // The OLD card's `selectedReading` is dropped for the same reason as the selections: it named a
    // kana form of the OLD entry. The TARGET's own reading is kept, though — it names a kana form of
    // newID and is still valid, so merging a card onto an entry the user had already pinned a
    // reading on must not reset that entry to its dictionary default. The reading switcher, whose
    // heteronym flips route through here, then overwrites with setReading; the lemma-picker and
    // sense-card re-points don't, which is exactly why the target's value has to survive on its own.
    func repoint(fromEntryID oldID: Int64, toEntryID newID: Int64, lemma: String) {
        guard oldID != newID,
              let old = words.first(where: { $0.canonicalEntryID == oldID }) else { return }

        let existing = words.first(where: { $0.canonicalEntryID == newID })

        var encountered = old.encounteredSurfaces
        encountered.insert(old.surface)
        if let existing { encountered.formUnion(existing.encounteredSurfaces) }

        let mergedLists = Array(Set(old.wordListIDs).union(existing?.wordListIDs ?? []))
        let mergedNotes = Array(Set(old.sourceNoteIDs).union(existing?.sourceNoteIDs ?? []))

        let repointed = SavedWord(
            canonicalEntryID: newID,
            surface: lemma,
            sourceNoteIDs: mergedNotes,
            wordListIDs: mergedLists,
            personalNote: old.personalNote ?? existing?.personalNote,
            savedAt: old.savedAt,
            selectedSenseIDs: [],
            selectedGlosses: [],
            encounteredSurfaces: encountered,
            hasBeenOrphaned: old.hasBeenOrphaned || (existing?.hasBeenOrphaned ?? false),
            selectedReading: existing?.selectedReading,
            // Review history follows the correction like everything else here — prefer the
            // target entry's own accumulated history if it already had any (that's the TRUE
            // record for the entry the user is actually being corrected onto), else carry over
            // what had built up under the mispointed old entry rather than discarding it.
            learnedMark: existing?.learnedMark ?? old.learnedMark,
            mastered: existing?.mastered ?? old.mastered,
            markedWrong: existing?.markedWrong ?? old.markedWrong,
            reviewStats: existing?.reviewStats ?? old.reviewStats,
            sourceSpots: old.sourceSpots + (existing?.sourceSpots ?? []).filter { spot in
                old.sourceSpots.contains { $0.noteID == spot.noteID } == false
            }
        )

        // Keep the card roughly where the old one sat; drop both old and any target collision first.
        let insertIndex = words.firstIndex(where: { $0.canonicalEntryID == oldID }) ?? words.count
        var updated = words.filter { $0.canonicalEntryID != oldID && $0.canonicalEntryID != newID }
        updated.insert(repointed, at: min(insertIndex, updated.count))
        persist(updated)
    }

    // Toggles membership of a word in a word list; adds if absent, removes if present.
    func toggleListMembership(wordID: Int64, listID: UUID) {
        persist(words.map { word in
            guard word.canonicalEntryID == wordID else { return word }
            var updated = word
            if updated.wordListIDs.contains(listID) {
                updated.wordListIDs.removeAll { $0 == listID }
            } else {
                updated.wordListIDs.append(listID)
            }
            return updated
        })
    }

    // Detaches one word from one note (e.g. "Remove from <note>" on a row viewed under a
    // note filter). The word stays saved — note attribution is just one of its attributes —
    // it simply drops out of that note's filtered view.
    func removeNoteMembership(wordID: Int64, noteID: UUID) {
        persist(words.map { word in
            guard word.canonicalEntryID == wordID, word.sourceNoteIDs.contains(noteID) else { return word }
            var updated = word
            updated.sourceNoteIDs.removeAll { $0 == noteID }
            updated.sourceSpots.removeAll { $0.noteID == noteID }
            // Never deleted here, so a drop to zero attribution is a real orphan going forward.
            if updated.sourceNoteIDs.isEmpty {
                updated.hasBeenOrphaned = true
            }
            return updated
        })
    }

    // Strips a deleted list id from all saved words so no orphan memberships remain.
    func removeListMembership(listID: UUID) {
        persist(words.map { word in
            guard word.wordListIDs.contains(listID) else { return word }
            var updated = word
            updated.wordListIDs.removeAll { $0 == listID }
            return updated
        })
    }

    // Adds all specified word ids to a list. Words already in the list are unchanged.
    func addToList(wordIDs: Set<Int64>, listID: UUID) {
        persist(words.map { word in
            guard wordIDs.contains(word.canonicalEntryID), !word.wordListIDs.contains(listID) else { return word }
            var updated = word
            updated.wordListIDs.append(listID)
            return updated
        })
    }

    // Removes all specified word ids from a list. Words not in the list are unchanged.
    func removeFromList(wordIDs: Set<Int64>, listID: UUID) {
        persist(words.map { word in
            guard wordIDs.contains(word.canonicalEntryID), word.wordListIDs.contains(listID) else { return word }
            var updated = word
            updated.wordListIDs.removeAll { $0 == listID }
            return updated
        })
    }

    // Updates the personal note on a saved word.
    func updatePersonalNote(id: Int64, note: String?) {
        persist(words.map { word in
            guard word.canonicalEntryID == id else { return word }
            var updated = word
            updated.personalNote = note
            return updated
        })
    }

    // Replaces both selection arrays for one saved word in a single persist pass.
    // Callers (the WordDetailView picker) compute the post-toggle state including any
    // mutual-exclusion fold (whole sense vs. its glosses) before calling.
    func setSelection(id: Int64, senseIDs: [Int64], glosses: [GlossRef]) {
        persist(words.map { word in
            guard word.canonicalEntryID == id else { return word }
            var updated = word
            updated.selectedSenseIDs = senseIDs
            updated.selectedGlosses = glosses
            return updated
        })
    }

    // Records (or clears, with nil) the kana reading the user picked for one saved word via the
    // detail view's reading switcher. Separate from setSelection because the reading axis is
    // independent of the sense/gloss axis — flipping 涙 to なだ must not disturb which definitions
    // are pinned, and vice versa. A no-op on an unsaved entry: there's no card to record it on.
    func setReading(id: Int64, reading: String?) {
        guard words.contains(where: { $0.canonicalEntryID == id }) else { return }
        persist(words.map { word in
            guard word.canonicalEntryID == id else { return word }
            var updated = word
            updated.selectedReading = reading
            return updated
        })
    }

    // Reorders words in response to a drag-and-drop move gesture from the list.
    func move(fromOffsets: IndexSet, toOffset: Int) {
        var updated = words
        updated.move(fromOffsets: fromOffsets, toOffset: toOffset)
        persist(updated)
    }

    // Reloads the published words array from persistent storage. Called by external writers (e.g. SegmentListView) to keep the store in sync after a direct persist.
    func reload() {
        words = SavedWordStorage.loadSavedWords(storageKey: storageKey, userDefaults: userDefaults)
        refreshReviewCaches()
    }

    // Replaces the saved-word store with one canonical snapshot.
    func replaceAll(with words: [SavedWord]) {
        persist(words)
    }

    // Canonical save/unsave entry point. All UI surfaces (Words tab search, history rows,
    // browse-frequency sheet, segment-list star, in-text lookup-sheet star, nested-lookup
    // star) go through this method so the bookkeeping stays in one place.
    //
    // A word is saved or it isn't — there is no per-note "saved elsewhere" state. So an
    // existing card is removed outright, whichever note (if any) the tap came from, and a
    // missing card is created. On create, the stored surface is the lemma form callers pass as
    // `storedSurface`, the clicked form is recorded as `encounteredSurface` (defaulting to the
    // stored surface), and `sourceNoteID`, when given, attributes the card to that note for the
    // Words tab's note filter.
    func toggle(
        canonicalEntryID: Int64,
        storedSurface: String,
        encounteredSurface: String? = nil,
        sourceNoteID: UUID? = nil,
        sourceSpot: SourceSpot? = nil,
        defaultSenseIDs: [Int64] = []
    ) {
        var entries = words
        if let existingIndex = entries.firstIndex(where: { $0.canonicalEntryID == canonicalEntryID }) {
            entries.remove(at: existingIndex)
        } else {
            entries.append(
                SavedWord(
                    canonicalEntryID: canonicalEntryID,
                    surface: storedSurface,
                    sourceNoteIDs: sourceNoteID.map { [$0] } ?? [],
                    selectedSenseIDs: defaultSenseIDs,
                    // Both forms: the lemma it is stored under and the form actually met in the text,
                    // since the source note's line preview and jump-to-word search by these.
                    encounteredSurfaces: [storedSurface, encounteredSurface ?? storedSurface],
                    sourceSpots: sourceSpot.map { [$0] } ?? []
                )
            )
        }
        replaceAll(with: entries)
    }

    // Normalizes on main (cheap, hashmap merge), publishes the new array immediately so
    // SwiftUI repaints on the same runloop tick, then dispatches the JSON encode +
    // UserDefaults write off-main on a SERIAL queue. The serial queue preserves write
    // ordering (so a rapid sequence of toggles can't land out-of-order on disk) and
    // avoids the snapshot-replace race: we never read back from the background path
    // into @Published `words`, so a newer main-thread mutation can't be clobbered by
    // a stale background write completing later.
    //
    // Durability tradeoff: a hard kill in the millisecond window between publish and
    // disk write loses the latest toggle. Acceptable for this use case — the user can
    // re-tap, and the alternative (sync write on main) was the bottleneck on the
    // star-tap path.
    private func persist(_ entries: [SavedWord]) {
        // Reconcile against the live dictionary so newly-added cards get their stable ent_seq
        // backfilled and any drifted row id is corrected before the write. No-op until the
        // dictionary is ready (resolver installed by enableStableKeyMigration).
        let reconciled = stableKeyResolver.map { resolver in
            entries.map {
                $0.reconcilingStableKey(entSeqForEntryID: resolver.entSeqForEntryID, entryIDForEntSeq: resolver.entryIDForEntSeq)
            }
        } ?? entries
        let normalized = SavedWordStorage.normalizedEntries(reconciled)
        words = normalized
        refreshReviewCaches()
        let storageKey = self.storageKey
        // UserDefaults isn't formally Sendable in the SDK but Apple documents it as
        // thread-safe — wrap in an @unchecked Sendable box so the persistQueue capture
        // satisfies Swift 6 strict-concurrency without spraying nonisolated(unsafe)
        // through every call-site.
        let userDefaults = UncheckedSendableBox(value: self.userDefaults)
        WordsStore.persistQueue.async {
            SavedWordStorage.writeNormalized(normalized, storageKey: storageKey, userDefaults: userDefaults.value)
        }
    }

    // Serial queue ensures writes land in the order they were dispatched, so rapid
    // toggles can't race each other into UserDefaults. Static so all WordsStore
    // instances share one queue (in practice there's one per app, plus per-test).
    private static let persistQueue = DispatchQueue(
        label: "matthewmorrone.Kioku.WordsStore.persist",
        qos: .utility
    )

    // Blocks until every previously dispatched persist write has completed. Used
    // by tests that construct a fresh WordsStore to verify on-disk state — without
    // this, the reader can race past an in-flight background write. Production code
    // never calls this: the next app launch always observes the latest write because
    // the queue drains long before then.
    static func flushPendingWritesForTesting() {
        persistQueue.sync {}
    }
}
