import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Displays the notes list and supports selection, editing, and creation actions.
//
// OCR import is fully owned by this tab — button, picker, Vision recognition, and note
// creation all live here. When OCR finishes a recognized note is forwarded via
// `onOCRImportedNote` so ContentView can add it to the store, mark it the active Read
// note, switch to the Read tab, and arm edit mode (mirroring the previous Read-side
// flow's end state).
struct NotesView: View {
    var onSelectNote: ((Note) -> Void)? = nil
    var onCreateNote: (() -> Void)? = nil
    var onUpdateSelectedNote: ((Note?) -> Void)? = nil
    var onOCRImportedNote: ((Note) -> Void)? = nil
    // Several notes from one multi-photo import; the Notes tab stays put so the batch is visible.
    var onOCRImportedNotes: (([Note]) -> Void)? = nil
    // Import Audio's picked file, handed to ContentView to transcribe into a new note on Read.
    var onAudioImported: ((URL) -> Void)? = nil
    // Called with the id of the YouTube video picked in the search sheet, to start a note around it.
    var onYouTubeVideoPicked: ((String) -> Void)? = nil

    @EnvironmentObject var store: NotesStore
    @EnvironmentObject private var wordsStore: WordsStore
    @EnvironmentObject private var savedKanjiStore: SavedKanjiStore
    @EnvironmentObject private var songBreakdownStore: SongBreakdownStore
    @State private var editMode: EditMode = .inactive
    @State var selectedNoteIDs = Set<UUID>()
    // The folder being browsed (nil = top level), and the pending create/rename alert for folders.
    @State var openFolderID: UUID?
    @State var folderEditor: NoteFolderEditor?
    @State var folderNameDraft = ""
    @State private var notePendingRename: Note?
    // Notes awaiting delete confirmation (single, swipe, or bulk). `title` is set only for a
    // single-note delete so the dialog can name it; nil for a multi-note delete.
    @State private var pendingDeletion: PendingNoteDeletion?
    @State private var renameDraft = ""
    @State var isShowingBulkImportSheet = false
    // Sort selection, persisted so the tab reopens the way the user left it. Stored as the raw
    // field string (unknown values from a future build fall back to manual) plus a direction flag.
    @AppStorage("notes.sortField") private var sortFieldRaw = NotesSortField.manual.rawValue
    @AppStorage("notes.sortAscending") private var sortAscending = true

    // OCR state owned by NotesView. Declared here (not in the extension) because Swift
    // extensions on structs cannot add stored properties — only the helpers and the
    // toolbar button view go in NotesView+OCR.swift.
    @State var isShowingPhotoLibraryPicker = false
    @State var isShowingCameraPicker = false
    @State var isShowingMultiPhotoPicker = false
    @State var selectedBulkPhotoItems: [PhotosPickerItem] = []
    @State var bulkOCRSummary = ""
    @State var selectedOCRImageItem: PhotosPickerItem?
    @State var isPerformingOCRImport = false
    @State var ocrImportErrorMessage = ""
    @State var isShowingURLImportSheet = false
    @State var isShowingYouTubeSearch = false
    @State var isShowingAudioImporter = false

    var body: some View {
        NavigationStack {
            // Displays the selectable/reorderable list of notes.
            List(selection: $selectedNoteIDs) {
                folderHeaderRows
                ForEach(displayedNotes) { note in
                    // Renders a single note row with title and content preview.
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : note.title)
                                .font(.headline)
                                .lineLimit(1)
                            Text(note.content)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 0)

                        noteAttachmentIndicators(for: note)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    // Only the top row is the tour's example of a note.
                    .tourTarget(note.id == displayedNotes.first?.id ? .notesList : nil)
                    .contextMenu {
                        noteContextMenu(for: note)
                    }
                    .onTapGesture {
                        if editMode == .active {
                            if selectedNoteIDs.contains(note.id) {
                                selectedNoteIDs.remove(note.id)
                            } else {
                                selectedNoteIDs.insert(note.id)
                            }
                        } else {
                            onSelectNote?(note)
                        }
                    }
                    .tag(note.id)
                    .deleteDisabled(editMode == .active)
                    // Drag-reordering only means something while the list *is* the manual order —
                    // under any derived sort a move would be discarded on the next render.
                    .moveDisabled(isManuallyOrdered == false)
                }
                .onMove { source, destination in
                    store.moveNotes(inFolder: openFolderID, from: source, to: destination)
                }
                .onDelete { offsets in
                    // Route swipe-to-delete through the same confirmation so the associated-word
                    // offer applies here too. Deferred assignment matches the context-menu path so
                    // swipe dismissal doesn't collide with the dialog presentation either. Offsets
                    // index the *displayed* list, which may be sorted — resolve through it rather
                    // than through store.notes so a swipe never deletes the wrong note.
                    let displayed = displayedNotes
                    let notes = offsets.compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
                    queuePendingDeletion(PendingNoteDeletion(
                        noteIDs: Set(notes.map(\.id)),
                        title: notes.count == 1 ? notes[0].resolvedTitle : nil
                    ))
                }
            }
            // The screen has no title, so the inset-grouped list's default top margin and
            // first-section header height only leave an empty band under the toolbar.
            .contentMargins(.top, 8, for: .scrollContent)
            .environment(\.defaultMinListHeaderHeight, 0)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: editMode) { _, newValue in
                if newValue == .inactive {
                    selectedNoteIDs.removeAll()
                }
            }
            .onChange(of: store.folders) { _, _ in
                // A folder deleted while open sends the list back to the top level.
                if openFolderID != nil, store.hasFolder(openFolderID) == false { openFolderID = nil }
            }
            .modifier(NoteFolderNameAlert(editor: $folderEditor, draft: $folderNameDraft, onCommit: commitFolderEdit))
            .sheet(isPresented: renameAlertPresented) {
                NoteTitleEditSheet(
                    title: $renameDraft,
                    onSave: { commitRename() },
                    onCancel: { notePendingRename = nil }
                )
            }
            // Single source-of-truth confirmation for both single-note and multi-note deletes. An
            // .alert, not a .confirmationDialog: a dialog needs a popover anchor, and a per-row or
            // List-level anchor can go stale as rows change; an alert is a centered modal card with
            // no anchor at all, at the cost of the action-sheet look. `presenting:` keeps the
            // title, buttons, and action bound to the pending deletion so the content can't go
            // stale either.
            .alert(
                deleteDialogTitle,
                isPresented: deletePresented,
                presenting: pendingDeletion
            ) { deletion in
                Button("Cancel", role: .cancel) {
                    pendingDeletion = nil
                }
                Button("Delete Note\(countSuffix(for: deletion))", role: .destructive) {
                    performDelete(deletion, alsoRemoveOrphanedWords: false)
                }
                // Only offered when something would actually be orphaned — a note with no
                // note-only vocabulary just gets the one Delete button above.
                let orphanCount = orphanedWordCount(for: deletion)
                if orphanCount > 0 {
                    Button(
                        "Delete Note\(countSuffix(for: deletion)) and \(orphanCount) Word\(orphanCount == 1 ? "" : "s")",
                        role: .destructive
                    ) {
                        performDelete(deletion, alsoRemoveOrphanedWords: true)
                    }
                }
            } message: { deletion in
                Text(deleteDialogMessage(for: deletion))
            }
            .sheet(isPresented: $isShowingBulkImportSheet) {
                BulkImportSheet(store: store)
                    .environmentObject(store)
            }
            .washiBackground()
            .toolbar {
                // Leading: one Import menu (files, audio, text from images / URLs), so the toolbar
                // reads "import" → "selection/editing" → "new" from left to right.
                ToolbarItemGroup(placement: .topBarLeading) {
                    importMenu
                        .tourTarget(.notesImport)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    sortMenu
                        .tourTarget(.notesSort)

                    // New folder (top level) or, while selecting, move the selection into a folder.
                    if editMode == .active {
                        moveToFolderMenu(for: selectedNoteIDs)
                            .labelStyle(.iconOnly)
                            .disabled(selectedNoteIDs.isEmpty)
                    } else if openFolderID == nil {
                        Button {
                            folderNameDraft = ""
                            folderEditor = .create(moveNoteIDs: [])
                        } label: {
                            Image(systemName: "folder.badge.plus")
                                .scaledFont(size: 16)
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("New Folder")
                    }

                    // Shows bulk-delete action while edit mode is active.
                    if editMode == .active {
                        Button {
                            queuePendingDeletion(PendingNoteDeletion(noteIDs: selectedNoteIDs, title: nil))
                        } label: {
                            Image(systemName: "trash")
                                .scaledFont(size: 16)
                                .frame(width: 32, height: 32)
                        }
                        .accessibilityLabel("Delete Selected Notes")
                        .disabled(selectedNoteIDs.isEmpty)
                    }

                    // Toggles multi-select editing mode for list operations.
                    Button {
                        editMode = editMode == .active ? .inactive : .active
                    } label: {
                        Image(systemName: editMode == .active ? "checkmark.circle" : "pencil")
                            .scaledFont(size: 16)
                            .frame(width: 32, height: 32)
                    }
                    .accessibilityLabel(editMode == .active ? "Done Editing" : "Edit All")

                    // Creates a new note using callback override or store default behavior.
                    Button {
                        if let onCreateNote {
                            onCreateNote()
                        } else {
                            store.addNote()
                        }
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .scaledFont(size: 16)
                            .frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("New Note")
                    .tourTarget(.notesNew)
                }
            }
            // OCR plumbing. The error alert, camera sheet, photos picker, and the
            // .onChange observer that reacts to the user picking an image — all anchored
            // on the NavigationStack rather than inside the toolbar so the toolbar items
            // don't need to host them.
            .alert("OCR Import Failed", isPresented: ocrImportErrorPresented) {
                Button("OK", role: .cancel) {
                    ocrImportErrorMessage = ""
                }
            } message: {
                Text(ocrImportErrorMessage)
            }
            .sheet(isPresented: $isShowingCameraPicker) {
                CameraImagePicker(onImagePicked: { imageData in
                    Task {
                        await importTextFromOCRImageData(imageData)
                    }
                })
            }
            .sheet(isPresented: $isShowingYouTubeSearch) {
                YouTubeSearchSheet(
                    query: "",
                    onSelect: { videoID in
                        isShowingYouTubeSearch = false
                        onYouTubeVideoPicked?(videoID)
                    },
                    onCancel: { isShowingYouTubeSearch = false }
                )
            }
            .sheet(isPresented: $isShowingURLImportSheet) {
                URLImportSheet { note in
                    onOCRImportedNote?(note)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .fileImporter(
                isPresented: $isShowingAudioImporter,
                allowedContentTypes: [.audio, .mpeg4Audio, .mp3],
                allowsMultipleSelection: false
            ) { result in
                handleAudioImporterResult(result)
            }
            .photosPicker(
                isPresented: $isShowingPhotoLibraryPicker,
                selection: $selectedOCRImageItem,
                matching: .images,
                preferredItemEncoding: .automatic
            )
            .onChange(of: selectedOCRImageItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    await importTextFromSelectedOCRImage(newItem)
                }
            }
            .modifier(BulkPhotoPickerModifier(
                isPickerPresented: $isShowingMultiPhotoPicker,
                selection: $selectedBulkPhotoItems,
                summary: $bulkOCRSummary,
                onPicked: importTextFromSelectedOCRImages
            ))
            .environment(\.editMode, $editMode)
        }
        .toolbar(.visible, for: .tabBar)
    }

    // MARK: - Sorting

    // The active sort field; an unrecognized persisted value (older/newer build) falls back to
    // the manual order the store already holds.
    private var sortField: NotesSortField {
        NotesSortField(rawValue: sortFieldRaw) ?? .manual
    }

    // True only when the list on screen is exactly the store's persisted order, which is what
    // makes drag-to-reorder meaningful.
    private var isManuallyOrdered: Bool {
        sortField == .manual && sortAscending
    }

    // The notes as shown, with the active sort applied. Words-left-to-learn is resolved through a
    // single pass over the saved words (built once per render) instead of re-filtering the whole
    // word list for every comparison the sort performs.
    var displayedNotes: [Note] {
        let scoped = store.notes(inFolder: openFolderID)
        guard isManuallyOrdered == false else { return scoped }

        var remaining: [UUID: Int] = [:]
        if sortField == .wordsToLearn {
            for word in wordsStore.words {
                // Reads the word's own mark rather than calling masteryStage(for:), which re-scans
                // `words` linearly for each id — that would make this counting pass quadratic in
                // the size of the saved-word collection on every render. Every Learned or
                // Mastered stage requires the Learned mark, so the mark alone decides.
                guard word.learnedMark != .learned else { continue }
                for noteID in Set(word.sourceNoteIDs) {
                    remaining[noteID, default: 0] += 1
                }
            }
        }

        return NotesSorter.sorted(
            scoped,
            field: sortField,
            ascending: sortAscending,
            metrics: NoteSortMetrics(wordsToLearn: { remaining[$0.id] ?? 0 })
        )
    }

    // Sort picker. Tapping the field that's already active flips its direction (the Files-app
    // idiom); picking a different field adopts that field's natural starting direction.
    @ViewBuilder
    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: Binding(
                get: { sortField },
                set: { newValue in
                    if newValue == sortField {
                        sortAscending.toggle()
                    } else {
                        sortFieldRaw = newValue.rawValue
                        sortAscending = newValue.defaultsToAscending
                    }
                }
            )) {
                ForEach(NotesSortField.allCases) { field in
                    Label(field.title, systemImage: field.systemImage).tag(field)
                }
            }

            Section {
                Button {
                    sortAscending.toggle()
                } label: {
                    Label(
                        sortField.directionLabel(ascending: sortAscending),
                        systemImage: sortAscending ? "arrow.up" : "arrow.down"
                    )
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .scaledFont(size: 16)
                .frame(width: 32, height: 32)
        }
        .accessibilityLabel("Sort Notes")
    }

    // Shows whether a note currently has stored audio/subtitle files attached and/or a
    // generated breakdown.
    @ViewBuilder
    private func noteAttachmentIndicators(for note: Note) -> some View {
        let attachmentState = attachmentState(for: note)
        let hasBreakdown = songBreakdownStore.breakdown(forNoteID: note.id) != nil

        if attachmentState.hasAudio || attachmentState.hasSubtitles || hasBreakdown {
            HStack(spacing: 8) {
                if attachmentState.hasAudio {
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Has audio")
                }

                if attachmentState.hasSubtitles {
                    Image(systemName: "captions.bubble")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Has subtitles")
                }

                if hasBreakdown {
                    Image(systemName: "sparkles.rectangle.stack")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Has a generated breakdown")
                }
            }
            .scaledFont(size: 14, weight: .medium)
        }
    }

    // Resolves attachment state from the note's stored attachment identifier and on-disk files.
    private func attachmentState(for note: Note) -> (hasAudio: Bool, hasSubtitles: Bool) {
        guard let attachmentID = note.audioAttachmentID else {
            return (false, false)
        }

        return (
            hasAudio: NotesAudioStore.shared.audioURL(for: attachmentID) != nil,
            hasSubtitles: NotesAudioStore.shared.hasCues(for: attachmentID)
        )
    }

    // Binds rename-alert presentation directly to the currently pending note.
    private var renameAlertPresented: Binding<Bool> {
        Binding(
            get: { notePendingRename != nil },
            set: { isPresented in
                if isPresented == false {
                    notePendingRename = nil
                }
            }
        )
    }

    // Describes a pending note deletion for the unified confirmation dialog.
    private struct PendingNoteDeletion {
        let noteIDs: Set<UUID>
        let title: String?
    }

    // Drives the single List-level delete alert. True whenever any deletion is pending
    // (single OR multi), so one alert instance handles both. Clearing the binding
    // (Cancel button, system dismiss) nils the pending deletion so the alert re-presents
    // cleanly next time.
    private var deletePresented: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { isPresented in
                if isPresented == false {
                    pendingDeletion = nil
                }
            }
        )
    }

    // Defers assigning pendingDeletion to the next runloop tick. Setting it synchronously
    // from a context-menu or swipe action animates poorly: the menu/swipe is still
    // dismissing, the alert wants to mount, and on iOS 27 the two phases interleave in a
    // way that occasionally drops the alert one frame after present. One main-thread hop
    // lets the source affordance finish dismissing before the alert binding flips.
    private func queuePendingDeletion(_ deletion: PendingNoteDeletion) {
        DispatchQueue.main.async {
            self.pendingDeletion = deletion
        }
    }

    // Title for the delete dialog: names a single note, or counts multiple.
    private var deleteDialogTitle: String {
        guard let pendingDeletion else { return "Delete Note?" }
        if let title = pendingDeletion.title { return "Delete “\(title)”?" }
        return "Delete \(pendingDeletion.noteIDs.count) Notes?"
    }

    // "" for one pending note, "s" for several — pluralizes the dialog copy.
    private func countSuffix(for deletion: PendingNoteDeletion) -> String {
        deletion.noteIDs.count == 1 ? "" : "s"
    }

    // Explains what note deletion does to attachments and, when relevant, to vocabulary that
    // has nothing else backing it once this note is gone.
    private func deleteDialogMessage(for deletion: PendingNoteDeletion) -> String {
        let base = "This permanently removes the note\(countSuffix(for: deletion)) and its attachments."
        let orphanCount = orphanedWordCount(for: deletion)
        guard orphanCount > 0 else {
            return base + " Saved words are kept."
        }
        let notePhrase = deletion.noteIDs.count == 1 ? "this note" : "these notes"
        return base + " \(orphanCount) saved word\(orphanCount == 1 ? "" : "s") only attributed to \(notePhrase) would otherwise be orphaned — choose whether to keep or delete \(orphanCount == 1 ? "it" : "them") too."
    }

    // Saved words attributed ONLY to the note(s) about to be deleted — every other attribution
    // has already been ruled out, so once this note is gone they'd have nothing left backing
    // them. Excludes words with no note attribution at all (global saves), which aren't
    // affected by this deletion either way. Must run BEFORE detachNoteReferences, which clears
    // sourceNoteIDs and would make this test trivially empty afterward.
    private func orphanedWords(for deletion: PendingNoteDeletion) -> [SavedWord] {
        wordsStore.words.filter {
            $0.sourceNoteIDs.isEmpty == false && Set($0.sourceNoteIDs).subtracting(deletion.noteIDs).isEmpty
        }
    }

    // Saved kanji counterpart to orphanedWords(for:), same rationale.
    private func orphanedKanji(for deletion: PendingNoteDeletion) -> [SavedKanji] {
        savedKanjiStore.kanji.filter {
            $0.sourceNoteIDs.isEmpty == false && Set($0.sourceNoteIDs).subtracting(deletion.noteIDs).isEmpty
        }
    }

    // Combined count driving the dialog's copy and its conditional second delete button.
    private func orphanedWordCount(for deletion: PendingNoteDeletion) -> Int {
        orphanedWords(for: deletion).count + orphanedKanji(for: deletion).count
    }

    // Builds the per-note context menu shown from the notes list.
    @ViewBuilder
    private func noteContextMenu(for note: Note) -> some View {
        Button {
            notePendingRename = note
            renameDraft = note.resolvedTitle
        } label: {
            Label("Rename", systemImage: "pencil")
        }

        Button {
            duplicate(note)
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }

        moveToFolderMenu(for: [note.id])

        ShareLink(
            item: shareText(for: note),
            subject: Text(note.resolvedTitle)
        ) {
            Label("Share", systemImage: "square.and.arrow.up")
        }

        ShareLink(
            item: pipeSegmentedText(for: note),
            subject: Text(note.resolvedTitle)
        ) {
            Label("Share Segmented", systemImage: "square.and.arrow.up.on.square")
        }

        if let attachmentID = note.audioAttachmentID {
            // The files are written when a button is tapped, not while the menu is built: building
            // the menu writes them for every note with subtitles on every render of the list.
            if NotesAudioStore.shared.hasCues(for: attachmentID) {
                Button {
                    shareTimingExport(for: note, attachmentID: attachmentID, json: false)
                } label: {
                    Label("Export SRT", systemImage: "doc.text")
                }
                Button {
                    shareTimingExport(for: note, attachmentID: attachmentID, json: true)
                } label: {
                    Label("Export JSON", systemImage: "curlybraces")
                }
            }

            Button(role: .destructive) {
                resetSubtitleAttachment(for: note)
            } label: {
                Label("Reset Subtitles", systemImage: "captions.bubble.fill")
            }
        }

        Button {
            store.resetNote(id: note.id)
            onUpdateSelectedNote?(store.note(withID: note.id))
        } label: {
            Label("Reset", systemImage: "arrow.counterclockwise")
        }

        Button(role: .destructive) {
            queuePendingDeletion(PendingNoteDeletion(noteIDs: [note.id], title: note.resolvedTitle))
        } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // Writes the note's timed cues to tmp as SRT + JSON for ShareLink, named after the note's
    // first line (matching the karaoke view's former export naming). nil when there are no cues.
    private func timingExportURLs(for note: Note, attachmentID: UUID) -> (srt: URL, json: URL)? {
        let firstLine = note.content.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.isEmpty == false } ?? "lyrics"
        return NotesAudioStore.shared.timingExportURLs(for: attachmentID, baseName: firstLine)
    }

    // Writes the note's timing files and opens the share sheet on the SRT or the cues JSON.
    private func shareTimingExport(for note: Note, attachmentID: UUID, json: Bool) {
        guard let urls = timingExportURLs(for: note, attachmentID: attachmentID),
              let root = UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController })
                .first else { return }
        // The sheet goes on whatever is showing on top.
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let activity = UIActivityViewController(activityItems: [json ? urls.json : urls.srt], applicationActivities: nil)
        // iPad shows the sheet as a popover, which needs an anchor.
        activity.popoverPresentationController?.sourceView = top.view
        activity.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: 60, width: 1, height: 1)
        top.present(activity, animated: true)
    }

    // Detaches the audio + subtitles from a note: deletes the on-disk attachment files and clears
    // the audioAttachmentID. Selected-note state is refreshed via the onUpdateSelectedNote callback.
    private func resetSubtitleAttachment(for note: Note) {
        guard let attachmentID = note.audioAttachmentID else { return }
        NotesAudioStore.shared.deleteAttachment(attachmentID)
        store.updateAudioAttachment(id: note.id, attachmentID: nil)
        onUpdateSelectedNote?(store.note(withID: note.id))
    }

    // Commits the rename request for the pending note and updates any active read selection.
    private func commitRename() {
        guard let notePendingRename else {
            return
        }

        store.renameNote(id: notePendingRename.id, title: renameDraft)
        onUpdateSelectedNote?(store.note(withID: notePendingRename.id))
        self.notePendingRename = nil
    }

    // Deletes the pending notes, detaches saved-word provenance, and clears the active selection.
    // Takes the deletion the dialog was presenting so we act on exactly that note set, never a
    // value that may have been replaced between presentation and confirmation. When
    // alsoRemoveOrphanedWords is true, words/kanji attributed only to these notes are hard-
    // removed instead of just detached — captured before detachNoteReferences runs, since that
    // clears sourceNoteIDs and would make the "only this note" test always empty afterward.
    private func performDelete(_ deletion: PendingNoteDeletion, alsoRemoveOrphanedWords: Bool) {
        let noteIDs = deletion.noteIDs
        let wordIDsToRemove = alsoRemoveOrphanedWords ? Set(orphanedWords(for: deletion).map(\.canonicalEntryID)) : []
        let kanjiLiteralsToRemove = alsoRemoveOrphanedWords ? orphanedKanji(for: deletion).map(\.literal) : []

        wordsStore.detachNoteReferences(noteIDs: noteIDs)
        savedKanjiStore.detachNoteReferences(noteIDs: noteIDs)
        if wordIDsToRemove.isEmpty == false {
            wordsStore.remove(ids: wordIDsToRemove)
        }
        for literal in kanjiLiteralsToRemove {
            savedKanjiStore.remove(literal: literal)
        }
        store.deleteNotes(ids: noteIDs)
        selectedNoteIDs.subtract(noteIDs)
        onUpdateSelectedNote?(nil)
        self.pendingDeletion = nil
    }

    // Inserts a duplicated note at the top of the list and keeps the active note in sync when appropriate.
    private func duplicate(_ note: Note) {
        guard let duplicatedNote = store.duplicateNote(id: note.id) else {
            return
        }

        onUpdateSelectedNote?(store.note(withID: duplicatedNote.id))
    }

    // Builds the shared plain-text representation for a single note export.
    private func shareText(for note: Note) -> String {
        let title = note.resolvedTitle
        let trimmedContent = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedContent.isEmpty {
            return title
        }

        return "\(title)\n\n\(note.content)"
    }

    // Builds a pipe-delimited view of the note's segmentation for sharing/export, in
    // NoteSegmentationExport's "(kanji)[reading]" / "|" format. Falls back to shareText when the
    // note has no persisted segmentation yet.
    //
    // Whitespace-only segments (a bare space before a parenthetical aside, say) are dropped
    // before formatting — they're semantically empty in Japanese and just noise as their own
    // "| |" token in a display meant for reviewing word boundaries. "\n" entries are kept —
    // the formatter relies on them to know where note lines break.
    private func pipeSegmentedText(for note: Note) -> String {
        guard let segments = note.segments, segments.isEmpty == false else {
            return shareText(for: note)
        }

        let entries = segments
            .filter { $0.surface == "\n" || $0.surface.trimmingCharacters(in: .whitespaces).isEmpty == false }
            .map { segment in
                NoteSegmentationExportEntry(surface: segment.surface, reading: segment.reconstructedReading)
            }
        let compact = NoteSegmentationExport.compactText(from: entries)

        return "\(note.resolvedTitle)\n\n\(compact)"
    }
}

#Preview {
    ContentView(selectedTab: .notes)
}
