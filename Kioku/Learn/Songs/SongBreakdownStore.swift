import Foundation
import Combine
import SwiftUI

// Caches generated SongBreakdowns keyed by Note ID. Derived data per AGENTS.md — never
// written into Note. On disk as one JSON file per note under Application Support so an
// individual breakdown can be dropped without touching others.
//
// Two in-memory tiers:
//   1. `breakdownsByNoteID` — @Published, owned by user-driven set/clear operations.
//   2. `diskMemoCache` — non-published memo populated by lazy disk reads on access.
//
// The split exists so the read accessor can fault a disk-backed breakdown into memory
// during SwiftUI body evaluation (SongsHomeView rows do this on relaunch) without
// triggering `objectWillChange` mid-render, which produces SwiftUI's "Publishing changes
// from within view updates" runtime warning and can destabilise row diffing.
//
// Cache is hash-aware but not auto-invalidating: when the note's current text hash
// disagrees with the stored breakdown's sourceTextHash, callers see `isStale == true`
// and decide whether to surface a Regenerate banner. The old breakdown remains usable
// so a typo edit doesn't silently destroy work.
@MainActor
final class SongBreakdownStore: ObservableObject {

    // Publishes only entries written via set/clear — i.e. user-initiated changes since
    // launch. Views observe this to react to generations and regenerations. May be sparse
    // (a disk-backed entry isn't published until/unless something writes to it).
    @Published private(set) var breakdownsByNoteID: [UUID: SongBreakdown] = [:]

    // In-flight / failed generation state, keyed by Note ID. Lives here (not in the view)
    // so dismissing the breakdown sheet doesn't tear down the running URLSession task;
    // re-entering the sheet picks the same state back up and the user sees a still-running
    // spinner or the last error verbatim. See `startGeneration(forNoteID:lyrics:)`.
    @Published private(set) var generationStateByNoteID: [UUID: SongBreakdownGenerationState] = [:]

    // Non-published memo for lazy disk reads. Mutated by `breakdown(forNoteID:)` so the
    // accessor stays safe to call during SwiftUI body evaluation — the field is not
    // observed, so the mutation doesn't invalidate views.
    private var diskMemoCache: [UUID: SongBreakdown] = [:]
    // The last placement built per note (placement(forNoteID:noteText:)), with the breakdown's
    // generation time and the note text it was built against. Not published: a cache, safe to
    // fill from a view body.
    private var placementCache: [UUID: (generatedAt: Date, noteText: String, placement: SongBreakdownPlacement)] = [:]

    // Hold strong refs to running Tasks. Erasing the entry on completion is enough — the
    // Task type wraps a structured-concurrency handle, not a cancellation channel, so the
    // task continues until either it finishes naturally or `cancelGeneration` calls cancel.
    private var generationTasksByNoteID: [UUID: Task<Void, Never>] = [:]

    // One URLSession (inside the service) is reused across notes so we don't open a fresh
    // long-timeout session per generate call. Injectable for tests.
    private let service: SongBreakdownService

    private let directoryURL: URL
    private let fileManager: FileManager
    private var knownNoteIDsOnDisk: Set<UUID> = []

    // `service` is optional/injected rather than a default arg so the default construction
    // runs inside this @MainActor init body — the SongBreakdownService initializer is
    // (transitively) main-actor-isolated and evaluating it as a default argument at the
    // caller's nonisolated context produces a strict-concurrency warning.
    init(fileManager: FileManager = .default, service: SongBreakdownService? = nil) {
        self.fileManager = fileManager
        self.service = service ?? SongBreakdownService()
        let base = SongBreakdownStore.applicationSupportDirectory(fileManager: fileManager)
        self.directoryURL = base.appendingPathComponent("SongBreakdowns", isDirectory: true)
        ensureDirectoryExists()
        self.knownNoteIDsOnDisk = scanDirectoryForNoteIDs()
    }

    // Returns the cached breakdown for the note. Looks in the @Published cache first, then
    // the non-published memo, then disk (faulting into memo on hit). Never mutates the
    // @Published cache so it can be called from SwiftUI view bodies without producing the
    // "publishing changes from within view updates" warning.
    func breakdown(forNoteID id: UUID) -> SongBreakdown? {
        if let published = breakdownsByNoteID[id] {
            return published
        }
        if let memo = diskMemoCache[id] {
            return memo
        }
        guard knownNoteIDsOnDisk.contains(id) else { return nil }
        guard let loaded = readFromDisk(noteID: id) else {
            knownNoteIDsOnDisk.remove(id)
            return nil
        }
        diskMemoCache[id] = loaded
        return loaded
    }

    // The note's breakdown placed on its text (SongBreakdownPlacement), built once per breakdown
    // and text so the lyrics card can ask per frame. Nil when the note has no breakdown.
    func placement(forNoteID id: UUID, noteText: String) -> SongBreakdownPlacement? {
        guard let breakdown = breakdown(forNoteID: id) else { return nil }
        if let cached = placementCache[id], cached.generatedAt == breakdown.generatedAt, cached.noteText == noteText {
            return cached.placement
        }
        let placement = SongBreakdownPlacement(breakdownLines: breakdown.lines, noteText: noteText)
        placementCache[id] = (breakdown.generatedAt, noteText, placement)
        return placement
    }

    // Whether the note has a breakdown with at least one line, so a saved file with no lines counts
    // as none, as the Breakdown sheet treats it. Reads the file at most once (breakdown(forNoteID:)
    // memoizes it), so it stays cheap enough for a view body (the Read tab's breakdown button
    // colours itself by it).
    func hasBreakdown(forNoteID id: UUID) -> Bool {
        breakdown(forNoteID: id)?.lines.isEmpty == false
    }

    // Returns true when a breakdown exists (in cache or on disk) and its sourceTextHash
    // disagrees with `currentTextHash` — i.e. the note text changed since generation.
    // Used to drive the "lyrics changed since generation" banner.
    func isStale(forNoteID id: UUID, currentTextHash: String) -> Bool {
        guard let existing = breakdown(forNoteID: id) else { return false }
        return existing.sourceTextHash != currentTextHash
    }

    // Returns true when a fresh breakdown exists matching the current text hash.
    func hasFreshBreakdown(forNoteID id: UUID, currentTextHash: String) -> Bool {
        guard let existing = breakdown(forNoteID: id) else { return false }
        return existing.sourceTextHash == currentTextHash
    }

    // Replaces (or installs) the breakdown for a note. Writes synchronously: a regenerate
    // flow calls clearBreakdown then immediately setBreakdown, so any background-scheduled
    // delete would race with the new write and could wipe fresh JSON before relaunch.
    // JSON for a typical breakdown is well under 100 KB; the main-thread cost is negligible.
    func setBreakdown(_ breakdown: SongBreakdown) {
        diskMemoCache.removeValue(forKey: breakdown.noteID)
        breakdownsByNoteID[breakdown.noteID] = breakdown
        knownNoteIDsOnDisk.insert(breakdown.noteID)
        writeToDisk(breakdown)
    }

    // Quietly persists a breakdown to disk without touching `breakdownsByNoteID`. Used by
    // the recovery writeback so a self-heal during a SwiftUI body evaluation doesn't trip
    // the "publishing changes from within view updates" runtime warning. setBreakdown
    // mutates the published cache itself, then calls this to flush.
    private func writeToDisk(_ breakdown: SongBreakdown) {
        let url = fileURL(for: breakdown.noteID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(breakdown)
            if fileManager.fileExists(atPath: directoryURL.path) == false {
                try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            }
            try data.write(to: url, options: .atomic)
        } catch {
            AppLog.error(.storage, "[SongBreakdownStore] write failed for \(breakdown.noteID): \(error)")
        }
    }

    // Removes the breakdown for a note. Synchronous on disk so a follow-up setBreakdown
    // (Regenerate flow) cannot race a still-pending delete and have its fresh JSON wiped.
    func clearBreakdown(forNoteID id: UUID) {
        breakdownsByNoteID.removeValue(forKey: id)
        diskMemoCache.removeValue(forKey: id)
        placementCache.removeValue(forKey: id)
        knownNoteIDsOnDisk.remove(id)

        let url = fileURL(for: id)
        if fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                AppLog.error(.storage, "[SongBreakdownStore] delete failed for \(id): \(error)")
            }
        }
    }

    // Removes every cached breakdown from memory and disk. Supports "Reset All Data":
    // breakdowns are derived from note text, so a full reset must not leave them behind.
    // Running generations are cancelled first so a late completion cannot re-persist
    // a breakdown for a note that no longer exists.
    func clearAll() {
        for (noteID, task) in generationTasksByNoteID {
            task.cancel()
            generationTasksByNoteID.removeValue(forKey: noteID)
        }
        generationStateByNoteID = [:]
        breakdownsByNoteID = [:]
        diskMemoCache = [:]
        placementCache = [:]
        knownNoteIDsOnDisk = []

        for url in OptionalFileRead.contents(of: directoryURL, logAs: .storage) {
            try? fileManager.removeItem(at: url)
        }
    }

    // Every breakdown on disk, for the full-app backup. Reads each file once; a file that no
    // longer decodes is logged by readFromDisk and left out.
    func allBreakdowns() -> [SongBreakdown] {
        knownNoteIDsOnDisk
            .sorted { $0.uuidString < $1.uuidString }
            .compactMap { breakdown(forNoteID: $0) }
    }

    // Replaces every breakdown with a restored backup's, so an import leaves exactly the backup's set.
    func replaceAll(with breakdowns: [SongBreakdown]) {
        clearAll()
        for breakdown in breakdowns {
            setBreakdown(breakdown)
        }
    }

    // MARK: - Background generation

    // Returns true while there's an in-flight (running) generation Task for the note.
    // Distinct from "is `failed`" — a failure remains in `generationStateByNoteID` until
    // explicitly cleared (Retry or sheet dismiss), but no Task is associated with it.
    func isGenerating(forNoteID id: UUID) -> Bool {
        if case .running = generationStateByNoteID[id] { return true }
        return false
    }

    // Kicks off a background generation. Idempotent on the noteID: if a Task is already
    // running for this note, returns without scheduling another so two simultaneous taps
    // (or a re-mount of the sheet) don't double-bill the user. The Task is owned by the
    // store, not by the calling view — dismissing the sheet does not cancel it.
    //
    // `providerLabel` is supplied by the caller so the loading view can show "via Claude"
    // / "via OpenAI" / "stub mode" using the same lookup it would have used inline. It is
    // a UI-only label and has no effect on dispatch.
    func startGeneration(forNoteID id: UUID, lyrics: String, noteTitle: String = "", userNote: String = "", segmentation: String = "", repairing plan: SongBreakdownRepairPlan? = nil, providerLabel: String) {
        if generationTasksByNoteID[id] != nil { return }
        generationStateByNoteID[id] = .running(startedAt: Date(), providerLabel: providerLabel, partialLines: [])
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let breakdown = try await self.service.generate(
                    noteID: id,
                    lyrics: lyrics,
                    noteTitle: noteTitle,
                    userNote: userNote,
                    segmentation: segmentation,
                    // A repair writes only a few lines, so streaming them would replace the whole
                    // breakdown on screen with just those; the existing one stays up until it lands.
                    onPartialLines: plan == nil ? self.makePartialLinesHandler(forNoteID: id) : nil
                )
                try Task.checkCancellation()
                self.setBreakdown(plan.map { SongBreakdownRepair.merge(plan: $0, generated: breakdown) } ?? breakdown)
                self.generationStateByNoteID.removeValue(forKey: id)
            } catch is CancellationError {
                self.generationStateByNoteID.removeValue(forKey: id)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                self.generationStateByNoteID[id] = .failed(message: message)
            }
            self.generationTasksByNoteID.removeValue(forKey: id)
        }
        generationTasksByNoteID[id] = task
    }

    // Generates a note's breakdown. The user's saved per-song note (SongBreakdownUserNote)
    // travels with the request, and so does the Read tab's segmentation of the note when the
    // caller has one, so the model's word list follows the page's words (prompt rule 12).
    func startBreakdown(forNote note: Note, noteReadings: NoteReadingSnapshot? = nil, providerLabel: String) {
        let segmentation = noteReadings.flatMap { $0.isUsable(for: note.content) ? SongBreakdownSegmentation.section(from: $0) : nil } ?? ""
        startGeneration(
            forNoteID: note.id,
            lyrics: note.content,
            noteTitle: note.title,
            userNote: SongBreakdownUserNote.note(forNoteID: note.id),
            segmentation: segmentation,
            providerLabel: providerLabel
        )
    }

    // Brings a stale breakdown up to date: lines whose text is unchanged are kept, and only the
    // new or edited ones are generated (SongBreakdownRepair). Does nothing without a breakdown.
    func startRepair(forNote note: Note, noteReadings: NoteReadingSnapshot? = nil, providerLabel: String) {
        guard let existing = breakdown(forNoteID: note.id) else { return }
        let plan = SongBreakdownRepair.plan(for: existing, noteText: note.content)
        let segmentation = noteReadings.flatMap { $0.isUsable(for: note.content) ? SongBreakdownSegmentation.section(from: $0) : nil } ?? ""
        let saved = SongBreakdownUserNote.note(forNoteID: note.id)
        let instruction = plan.changedIndices.isEmpty ? "" : SongBreakdownRepair.instruction(for: plan)
        if plan.changedIndices.isEmpty {
            // Only deletions or reordering: nothing to write, the reused lines are the breakdown.
            let current = SongBreakdown(noteID: note.id, sourceTextHash: SongBreakdownService.sha256(note.content), generatedAt: Date(), provider: existing.provider, lines: [])
            setBreakdown(SongBreakdownRepair.merge(plan: plan, generated: current))
            return
        }
        startGeneration(
            forNoteID: note.id,
            lyrics: note.content,
            noteTitle: note.title,
            userNote: [saved, instruction].filter { $0.isEmpty == false }.joined(separator: "\n\n"),
            segmentation: segmentation,
            repairing: plan,
            providerLabel: providerLabel
        )
    }

    // Lines parsed so far from an in-flight stream, or empty when the note isn't generating.
    // SongStepperView renders these as progressively-filled cards while the call runs.
    func partialLines(forNoteID id: UUID) -> [SongLine] {
        if case .running(_, _, let partialLines) = generationStateByNoteID[id] {
            return partialLines
        }
        return []
    }

    // Builds the callback a service invokes (off the main actor) with each partial parse.
    // Hops to the main actor and only writes while the note is still `.running` — a late
    // fragment after cancel/complete must not resurrect a running state. `startedAt` and the
    // provider label are preserved so the running state's identity doesn't change per update.
    private func makePartialLinesHandler(forNoteID id: UUID) -> @Sendable ([SongLine]) -> Void {
        return { [weak self] lines in
            Task { @MainActor in
                guard let self,
                      case .running(let startedAt, let providerLabel, _) = self.generationStateByNoteID[id] else { return }
                self.generationStateByNoteID[id] = .running(
                    startedAt: startedAt,
                    providerLabel: providerLabel,
                    partialLines: lines
                )
            }
        }
    }

    // Cancels the in-flight Task for the note (no-op if there isn't one) and clears any
    // running/failed state. Used by the explicit Cancel button in the loading view. Note:
    // dismissing the sheet does NOT invoke this — that's the whole point of moving the
    // Task here.
    func cancelGeneration(forNoteID id: UUID) {
        generationTasksByNoteID[id]?.cancel()
        generationTasksByNoteID.removeValue(forKey: id)
        generationStateByNoteID.removeValue(forKey: id)
    }

    // Clears a `.failed` entry without affecting any running task. Lets the Retry button
    // transition the view back to the prompt/loading screen before re-firing the call.
    func clearGenerationError(forNoteID id: UUID) {
        if case .failed = generationStateByNoteID[id] {
            generationStateByNoteID.removeValue(forKey: id)
        }
    }

    // UI-only label resolution. Lives on the store so views and tests share one lookup
    // instead of each surface re-deriving the same UserDefaults read. Reflects the same
    // useLLM / breakdownProvider decision the service will make at dispatch time.
    static func loadingProviderLabel() -> String {
        let useLLM = LLMSettings.isEnabled()
        if useLLM == false { return "stub mode" }
        switch LLMSettings.breakdownProvider() {
        case .none: return ""
        case .appleIntelligence, .appleIntelligenceCloud: return "Apple Intelligence (Cloud)"
        case .appleIntelligenceCloudPro: return "Apple Intelligence (Cloud Pro)"
        case .openAI: return "OpenAI"
        case .claude: return "Claude"
        }
    }

    // MARK: - Disk

    // Constructs the per-note JSON file URL so the cache layout stays predictable and
    // inspectable when debugging which notes have generated breakdowns.
    private func fileURL(for noteID: UUID) -> URL {
        directoryURL.appendingPathComponent("\(noteID.uuidString).json", isDirectory: false)
    }

    // Creates the cache directory on first use. Tolerant of failure: missing-dir errors are
    // surfaced to the console and the store falls back to read-miss / write-retry behaviour.
    private func ensureDirectoryExists() {
        guard fileManager.fileExists(atPath: directoryURL.path) == false else { return }
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            // Directory creation failure is recoverable — reads will fall through to nil and
            // writes will retry. Surface to console; do not crash the app.
            AppLog.error(.storage, "[SongBreakdownStore] could not create directory: \(error)")
        }
    }

    // Lists existing files in the directory and parses their basenames as UUIDs so the store
    // knows which notes have on-disk breakdowns without paying for full JSON decoding.
    private func scanDirectoryForNoteIDs() -> Set<UUID> {
        let contents = OptionalFileRead.contents(of: directoryURL, logAs: .storage)
        var ids: Set<UUID> = []
        for url in contents where url.pathExtension == "json" {
            let basename = url.deletingPathExtension().lastPathComponent
            if let id = UUID(uuidString: basename) {
                ids.insert(id)
            }
        }
        return ids
    }

    // Loads a breakdown from disk on first access. Returns nil on missing file or decode
    // failure so the caller can fall through to "never generated" without crashing.
    private func readFromDisk(noteID: UUID) -> SongBreakdown? {
        let url = fileURL(for: noteID)
        guard let data = OptionalFileRead.data(at: url, logAs: .storage) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(SongBreakdown.self, from: data)
        } catch {
            AppLog.error(.storage, "breakdown for \(noteID) did not decode — \(error.localizedDescription)")
            return nil
        }
    }

    // Builds the per-app Application Support root. SwiftUI's @StateObject and the existing
    // stores rely on the same conventional location, so this keeps the breakdown cache near
    // other derived data (audio attachments, lyric translations).

    nonisolated private static func applicationSupportDirectory(fileManager: FileManager) -> URL {
        do {
            return try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
        } catch {
            // Degrades to the temp directory so the app keeps running, but loudly: anything
            // written there is purgeable.
            AppLog.error(.storage, "[SongBreakdownStore] Application Support unavailable, using temp directory: \(error)")
            return fileManager.temporaryDirectory
        }
    }
}

// Pure UI state for the breakdown generation pipeline. Owned by SongBreakdownStore so the
// task lifetime decouples from any one screen; the stepper / future surfaces simply read
// the current state for the note and render accordingly. Absence (no entry) = idle.
// `.running` carries the lines parsed so far from the streamed response (see
// SongBreakdownService.generate(onPartialLines:)) so the stepper can fill cards in as the
// model writes them; it is empty until the first header arrives.
enum SongBreakdownGenerationState: Equatable {
    case running(startedAt: Date, providerLabel: String, partialLines: [SongLine])
    case failed(message: String)
}
