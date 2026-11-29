import SwiftUI
import UniformTypeIdentifiers

// Renders the bulk-import sheet shown from NotesView. The screen has three vertically
// stacked sections: a file picker that accumulates txt/srt/audio URLs, a plan list that
// shows how the picker contents will become notes, and an optional transcription-options
// section (vocal isolation) shown only when at least one item needs transcription (iOS 26+;
// below that audio-only items are skipped). Tapping Import runs the plan sequentially via
// BulkImportRunner; row status updates in place as items complete.
struct BulkImportSheet: View {
    @EnvironmentObject private var store: NotesStore
    @Environment(\.dismiss) private var dismiss

    @State private var pickedURLs: [URL] = []

    @State private var activePicker: BulkImportPickerTarget? = nil
    @State private var isPickerPresented = false

    @State private var pickerError = ""

    // Speech-vs-singing verdict for each audio-only item (keyed by plan item id), filled in as
    // soon as files are picked; nil while that item's check is still running.
    @State private var audioKindByItemID: [String: AudioContentKind] = [:]
    // Sung items the user chose to transcribe anyway; every other sung item is left out of the run.
    @State private var transcribeAnywayItemIDs: Set<String> = []
    // The user's pick of which note a companion-only item attaches to (nil = new note), overriding
    // the planner's filename match — a song's note is usually titled by its first lyric line, so
    // its mp3's filename matches nothing.
    @State private var noteChoiceByItemID: [String: UUID?] = [:]

    @StateObject private var runner: BulkImportRunner

    // Captures the store at construction so the runner can mutate notes directly without
    // re-entering the environment chain from inside background-actor tasks.
    init(store: NotesStore) {
        _runner = StateObject(wrappedValue: BulkImportRunner(store: store))
    }

    // Computes the plan on the fly from the current picker state and store contents.
    // Done as a computed property rather than @State so adding/removing files immediately
    // updates the plan and the model-required indicator.
    //
    // The audio-basename map lets the planner match incoming files against notes whose titles
    // differ from the original audio filename (single-import flow titles notes by first cue line).
    private var plan: [BulkImportPlanItem] {
        var audioBaseNames: [UUID: String] = [:]
        for note in store.notes {
            guard let attachmentID = note.audioAttachmentID else { continue }
            guard let base = NotesAudioStore.shared.audioBaseName(for: attachmentID) else { continue }
            audioBaseNames[note.id] = base
        }
        return BulkImportPlanner.plan(
            urls: pickedURLs,
            existingNotes: store.notes,
            existingAudioBaseNamesByNoteID: audioBaseNames
        ).map { item in
            guard let choice = noteChoiceByItemID[item.id] else { return item }
            var chosen = item
            chosen.matchedExistingNoteID = choice
            return chosen
        }
    }

    // Audio-only items (they'd be transcribed), which are the ones the speech check runs on.
    private var transcriptionItems: [BulkImportPlanItem] {
        plan.filter { BulkImportPlanner.requiresTranscription($0) }
    }

    // Transcription is Apple's SpeechTranscriber, which only exists on iOS 26+.
    private var canTranscribe: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    // An audio-only item is skipped when it can't be transcribed here; a sung one is skipped
    // unless the user opted to transcribe it anyway.
    private func isSkipped(_ item: BulkImportPlanItem) -> Bool {
        if canTranscribe == false, BulkImportPlanner.requiresTranscription(item) { return true }
        return audioKindByItemID[item.id] == .singing && transcribeAnywayItemIDs.contains(item.id) == false
    }

    // Import waits for every audio-only item's check, and needs at least one item left to run.
    private var canImport: Bool {
        guard runner.isRunning == false, runner.hasFinished == false else { return false }
        guard canTranscribe == false || transcriptionItems.allSatisfy({ audioKindByItemID[$0.id] != nil }) else { return false }
        return plan.contains { isSkipped($0) == false }
    }

    var body: some View {
        NavigationStack {
            Form {
                pickerSection
                if plan.isEmpty == false {
                    planSection
                }
            }
            // Checks each newly picked audio-only file for speech vs singing (about a second each).
            .task(id: transcriptionItems.map(\.id)) {
                await classifyTranscriptionItems()
            }
            .navigationTitle("Bulk Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(runner.isRunning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    confirmationButton
                }
            }
            .fileImporter(
                isPresented: $isPickerPresented,
                allowedContentTypes: allowedContentTypesForActivePicker,
                allowsMultipleSelection: activePicker == .files
            ) { result in
                let target = activePicker
                activePicker = nil
                handlePickerResult(result, target: target)
            }
        }
    }

    // Top section: lets the user pick more files and clear the current selection.
    // Picker errors render in the section footer so they appear inline with the trigger.
    @ViewBuilder
    private var pickerSection: some View {
        Section {
            Button {
                activePicker = .files
                isPickerPresented = true
            } label: {
                Label(pickedURLs.isEmpty ? "Choose Files…" : "Add More Files…", systemImage: "plus.rectangle.on.folder")
            }
            .disabled(runner.isRunning || runner.hasFinished)

            if pickedURLs.isEmpty == false, runner.hasFinished == false {
                Button("Clear Selection", role: .destructive) {
                    pickedURLs.removeAll()
                }
                .disabled(runner.isRunning)
            }

            NavigationLink {
                FileImportHelpView()
            } label: {
                Label("How Importing Works", systemImage: "questionmark.circle")
            }
        } header: {
            Text("Files")
        } footer: {
            if pickerError.isEmpty == false {
                Text(pickerError).foregroundStyle(.red)
            } else {
                Text("Select .txt, .srt, .mp3 or .wav files. Files with the same name are paired into a single note.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // Middle section: one row per plan item with action description and status indicator.
    @ViewBuilder
    private var planSection: some View {
        Section {
            ForEach(plan) { item in
                planRow(for: item)
            }
        } header: {
            Text("Plan (\(plan.count))")
        }
    }

    // Renders one plan-item row including the action description and live status.
    @ViewBuilder
    private func planRow(for item: BulkImportPlanItem) -> some View {
        let progress = runner.progressByItem[item.id]
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                fileTypeChips(for: item)
                Text(item.baseName.isEmpty ? "Untitled" : item.baseName)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                statusIndicator(for: progress)
            }

            Text(BulkImportPlanner.actionDescription(item))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if item.textURL == nil, progress == nil, runner.isRunning == false, runner.hasFinished == false {
                notePicker(for: item)
            }

            if BulkImportPlanner.requiresTranscription(item), progress == nil {
                audioCheckLine(for: item)
            }

            if case .running = progress?.status, BulkImportPlanner.requiresTranscription(item) {
                // Stage + percentage above the bar (e.g. "Isolating…   42%"), matching the
                // alignment progress UI, so the user always sees what's happening and how far along.
                let label = progress?.statusLabel ?? ""
                let pct = Int(((progress?.transcriptionProgress ?? 0) * 100).rounded())
                HStack(spacing: 6) {
                    Text(label.isEmpty ? "Transcribing…" : label)
                    Spacer(minLength: 4)
                    Text("\(pct)%").monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ProgressView(value: progress?.transcriptionProgress ?? 0)
            }

            if case .failed(let message) = progress?.status {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if runner.isRunning == false, runner.hasFinished == false {
                Button(role: .destructive) {
                    removePlanItem(item)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    // Compact icons for each file kind included in an item so users can see at a glance
    // which inputs make up the row.
    @ViewBuilder
    private func fileTypeChips(for item: BulkImportPlanItem) -> some View {
        HStack(spacing: 4) {
            if item.textURL != nil {
                Image(systemName: "doc.text").foregroundStyle(.secondary)
            }
            if item.subtitleURL != nil {
                Image(systemName: "captions.bubble").foregroundStyle(.secondary)
            }
            if item.audioURL != nil {
                Image(systemName: "waveform").foregroundStyle(.secondary)
            }
        }
        .scaledFont(size: 12, weight: .medium)
    }

    // Renders a per-row status badge: queued (clock), running (spinner), done (check),
    // failed (warning). Nil progress maps to queued so newly-added items display correctly.
    @ViewBuilder
    private func statusIndicator(for progress: BulkImportItemProgress?) -> some View {
        switch progress?.status ?? .queued {
        case .queued:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .running:
            ProgressView().controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    // Builds the confirmation-action button. Switches between Import, an in-flight
    // spinner, and Done so the user knows when the run has completed.
    @ViewBuilder
    private var confirmationButton: some View {
        if runner.hasFinished {
            Button("Done") { dismiss() }
        } else if runner.isRunning {
            ProgressView()
        } else {
            Button("Import") {
                Task { await startImport() }
            }
            .disabled(canImport == false)
        }
    }

    // Launches the runner with the current plan minus skipped sung items. Speech transcribes the
    // raw audio; sung items transcribed anyway isolate the vocals first.
    private func startImport() async {
        let items = plan.filter { isSkipped($0) == false }
        var isolate: [String: Bool] = [:]
        for item in items where BulkImportPlanner.requiresTranscription(item) {
            isolate[item.id] = audioKindByItemID[item.id] == .singing
        }
        await runner.run(plan: items, isolateVocalsByItemID: isolate)
    }

    // Which note a companion-only item (no .txt body) attaches to: the planner's filename match by
    // default, any existing note, or a new note.
    private func notePicker(for item: BulkImportPlanItem) -> some View {
        Picker("Note", selection: Binding(
            get: { item.matchedExistingNoteID },
            set: { noteChoiceByItemID[item.id] = .some($0) }
        )) {
            Text("New Note").tag(UUID?.none)
            ForEach(store.notes.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) { note in
                Text(note.title.isEmpty ? "Untitled" : note.title).tag(UUID?.some(note.id))
            }
        }
        .pickerStyle(.menu)
        .font(.caption)
    }

    // The row's speech-check line: checking, will be transcribed, or (sung) the recommendation to
    // add lyrics with a Transcribe Anyway toggle.
    @ViewBuilder
    private func audioCheckLine(for item: BulkImportPlanItem) -> some View {
        if canTranscribe == false {
            Text("Skipped — transcription needs iOS 26")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            audioKindLine(for: item)
        }
    }

    // The speech-vs-singing half of audioCheckLine, once transcription is available.
    @ViewBuilder
    private func audioKindLine(for item: BulkImportPlanItem) -> some View {
        switch audioKindByItemID[item.id] {
        case nil:
            Text("Checking audio…")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .speech?, .unclear?:
            Text("Speech — will be transcribed")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .singing?:
            Text("Sounds sung — we recommend adding the song's lyrics")
                .font(.caption)
                .foregroundStyle(.orange)
            Toggle("Transcribe Anyway", isOn: Binding(
                get: { transcribeAnywayItemIDs.contains(item.id) },
                set: { on in
                    if on { transcribeAnywayItemIDs.insert(item.id) } else { transcribeAnywayItemIDs.remove(item.id) }
                }
            ))
            .font(.caption)
        }
    }

    // Classifies every audio-only item that hasn't been checked yet, one at a time.
    private func classifyTranscriptionItems() async {
        guard canTranscribe else { return }
        for item in transcriptionItems where audioKindByItemID[item.id] == nil {
            guard let url = item.audioURL else { continue }
            let didStart = url.startAccessingSecurityScopedResource()
            let kind = await AudioContentClassifier.classify(url)
            if didStart { url.stopAccessingSecurityScopedResource() }
            audioKindByItemID[item.id] = kind
        }
    }

    // Dedupes selected files by standardized path so repeat selections do not produce duplicate rows.
    private func handlePickerResult(_ result: Result<[URL], Error>, target: BulkImportPickerTarget?) {
        guard target == .files else { return }
        switch result {
        case .success(let urls):
            var seen = Set(pickedURLs.map { $0.standardizedFileURL.path })
            for url in urls {
                let key = url.standardizedFileURL.path
                if seen.insert(key).inserted {
                    pickedURLs.append(url)
                }
            }
            pickerError = ""
        case .failure(let error):
            pickerError = error.localizedDescription
        }
    }

    // Removes every URL that contributed to one plan item so the row disappears from the list.
    private func removePlanItem(_ item: BulkImportPlanItem) {
        let urlsToRemove = [item.textURL, item.subtitleURL, item.audioURL].compactMap { $0 }
        let pathsToRemove = Set(urlsToRemove.map { $0.standardizedFileURL.path })
        pickedURLs.removeAll { pathsToRemove.contains($0.standardizedFileURL.path) }
    }

    // Resolves the allowed content types for the currently pending picker request.
    private var allowedContentTypesForActivePicker: [UTType] {
        guard activePicker == .files else { return [.item] }
        // NOTE: don't add `.text` here — it's the parent UTI of `public.text`, which
        // also covers `.json`, `.html`, `.swift`, etc. Users importing alongside the
        // `.json` artifacts produced by the alignment service would see them appear in
        // the picker (then get silently dropped by BulkImportPlanner because the
        // extension isn't in any of its lists). `.plainText` is the txt-specific UTI.
        var types: [UTType] = [.plainText, .audio, .mp3, .mpeg4Audio]
        if let srt = UTType(filenameExtension: "srt") {
            types.append(srt)
        }
        types.append(.lrcLyrics)
        if let wav = UTType(filenameExtension: "wav") {
            types.append(wav)
        }
        if let textGridLower = UTType(filenameExtension: "textgrid") {
            types.append(textGridLower)
        }
        if let textGridMixed = UTType(filenameExtension: "TextGrid") {
            types.append(textGridMixed)
        }
        return types
    }
}

// Identifies which picker is currently active in BulkImportSheet so the .fileImporter
// modifier knows whether a result is actually meant for it.
enum BulkImportPickerTarget {
    case files
}
