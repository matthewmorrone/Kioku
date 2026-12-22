import SwiftUI
import UniformTypeIdentifiers

// Lifecycle and presentation composition for ReadView: layers the alert/sheet/dialog
// modifiers, the scenePhase + selection-change observers, and the NavigationStack-wrapped
// body that the top-level `body` ultimately renders.
extension ReadView {
    var alertingReadView: some View {
        lifecycleReadView
            .alert("Audio Transcription Failed", isPresented: audioTranscriptionErrorPresented) {
                Button("OK", role: .cancel) {
                    subtitleImport.audioTranscriptionErrorMessage = ""
                }
            } message: {
                Text(subtitleImport.audioTranscriptionErrorMessage)
            }
            .sheet(isPresented: $audioPlayback.isShowingLowConfidenceNotice, onDismiss: {
                // Swipe-down counts as OK: the checkbox is honoured however the sheet closes.
                if audioPlayback.dontShowLowConfidenceAgain { AlignmentConfidence.dismiss(noteID: document.activeNoteID) }
            }) {
                LowConfidenceNoticeView(
                    weakLines: audioPlayback.lowConfidenceWeakLines,
                    scoredLines: audioPlayback.lowConfidenceScoredLines,
                    dontShowAgain: $audioPlayback.dontShowLowConfidenceAgain,
                    onOK: { audioPlayback.isShowingLowConfidenceNotice = false }
                )
            }
            .alert("Alignment Failed", isPresented: alignmentErrorPresented) {
                Button("OK", role: .cancel) {
                    lyricAlignment.errorMessage = ""
                }
            } message: {
                Text(lyricAlignment.errorMessage)
            }
            .confirmationDialog("Add Audio", isPresented: $subtitleImport.isShowingLyricSourceChoice, titleVisibility: .visible) {
                Button("Audio File…") { subtitleImport.isShowingLyricMediaPicker = true }
                if ReleaseFlags.youTubeAudio {
                    Button("YouTube Link…") { subtitleImport.isShowingYouTubePrompt = true }
                    if ReleaseFlags.youTubeSearch {
                        Button("Search YouTube…") { subtitleImport.isShowingYouTubeSearch = true }
                    }
                }
            }
            .sheet(isPresented: $subtitleImport.isShowingYouTubeSearch) {
                YouTubeSearchSheet(
                    query: titleEdit.customTitle.isEmpty ? titleEdit.fallbackTitle : titleEdit.customTitle,
                    referenceSeconds: audioPlayback.activeAudioAttachmentID == nil ? nil : audioPlayback.audioController.duration,
                    onSelect: { videoID in
                        subtitleImport.isShowingYouTubeSearch = false
                        Task { await addYouTubeVideo(from: videoID) }
                    },
                    onCancel: { subtitleImport.isShowingYouTubeSearch = false }
                )
            }
            .alert("YouTube Link", isPresented: $subtitleImport.isShowingYouTubePrompt) {
                TextField("youtube.com/watch?v=…", text: $subtitleImport.youTubeLinkText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                Button("Add") {
                    let link = subtitleImport.youTubeLinkText
                    subtitleImport.youTubeLinkText = ""
                    Task { await addYouTubeVideo(from: link) }
                }
                Button("Cancel", role: .cancel) { subtitleImport.youTubeLinkText = "" }
            } message: {
                Text(audioPlayback.activeAudioAttachmentID == nil
                    ? "Kioku fetches the video's audio to line up the lyrics, and plays the video along."
                    : "The video plays beside the lyrics, following this note's audio.")
            }
            .alert("Replace the Audio?", isPresented: $subtitleImport.isShowingYouTubeReplaceChoice) {
                Button("Replace Audio") {
                    let link = subtitleImport.youTubeReplaceLink
                    Task { await addYouTubeVideo(from: link, replaceAudio: true) }
                }
                Button("Keep Audio") {
                    let link = subtitleImport.youTubeReplaceLink
                    Task { await addYouTubeVideo(from: link, replaceAudio: false) }
                }
                Button("Cancel", role: .cancel) { }
            } message: {
                Text("Replacing downloads the video's audio and re-aligns the lyrics to it, so the video stays in step. Keeping plays the video along with this note's current audio.")
            }
            .alert("Use YouTube's Lyrics?", isPresented: $subtitleImport.isShowingYouTubeCaptionOffer) {
                Button("Use Text") {
                    let link = subtitleImport.youTubeCaptionLink
                    Task { await addYouTubeVideo(from: link, useCaptions: true) }
                }
                Button("Skip Text") {
                    let link = subtitleImport.youTubeCaptionLink
                    Task { await addYouTubeVideo(from: link, useCaptions: false) }
                }
                Button("Cancel", role: .cancel) { subtitleImport.youTubeCaptionOffer = nil }
            } message: {
                Text("This video has Japanese captions written by its uploader. Use them as this note's text? Skip Text transcribes the audio instead.")
            }
            .alert("This Sounds Like Singing", isPresented: $subtitleImport.isShowingSungAudioRecommendation) {
                Button("Transcribe Anyway") { transcribePendingSungAudio() }
                Button("Cancel", role: .cancel) { discardPendingSungAudio() }
            } message: {
                Text("We recommend finding the song's lyrics online.")
            }
            // The reset button opens this; Reset here is what restores Kioku's own segmentation. A card, not
            // a system alert, so a tap outside it closes it.
            .overlay {
                if readSheets.isShowingChangesFromDefault {
                    ChangesFromDefaultCard(
                        changes: readSheets.changesFromDefault,
                        onReset: { resetSegmentationToComputed() },
                        onClose: { readSheets.isShowingChangesFromDefault = false }
                    )
                }
            }
    }

    var lifecycleReadView: some View {
        selectionLifecycleReadView
            .onDisappear {
                // Flushes any pending edit persistence before leaving the read screen.
                document.segmentationRefreshTask?.cancel()
                document.segmentationRefreshTask = nil
                flushPendingNotePersistenceIfNeeded()
            }
            .onChange(of: scenePhase) { _, newPhase in
                // Flushes pending edits when the app moves to background so in-flight debounce tasks
                // are not lost when the process is killed (e.g. during a Xcode rebuild).
                if newPhase == .background {
                    flushPendingNotePersistenceIfNeeded()
                }
            }
    }

    var selectionLifecycleReadView: some View {
        presentedReadView
            .onAppear {
                // Syncs editor state when this screen first appears.
                loadSelectedNoteIfNeeded()
            }
            .onChange(of: selectedNote?.id) { _, _ in
                // Syncs editor state when Notes tab selects a different note.
                loadSelectedNoteIfNeeded()
            }
            .onChange(of: document.text) { oldText, newText in
                // Suppress this handler when the change was the load-handler's own assignment.
                // SwiftUI runs onChange after isLoadingSelectedNote has already been cleared, so
                // a flag isn't enough — match the actual value the loader wrote.
                if let snapshot = document.lastLoadedTextSnapshot, snapshot == newText {
                    document.lastLoadedTextSnapshot = nil
                    return
                }
                // The saved alignment's copy of the edited line follows the edit, unless replaceNoteText
                // made the edit and already gave it to the cues.
                if document.cueSyncedText != newText { syncCueText(from: oldText, to: newText) }
                document.cueSyncedText = nil
                // Re-resolves cue highlight ranges only when the line count changes, since cue-to-line
                // mapping is stable for in-line edits but shifts whenever lines are added or removed.
                if audioPlayback.audioAttachmentCues.isEmpty == false {
                    let oldLineCount = oldText.components(separatedBy: .newlines).count
                    let newLineCount = newText.components(separatedBy: .newlines).count
                    if oldLineCount != newLineCount {
                        audioPlayback.audioAttachmentHighlightRanges = SubtitleParser.resolveHighlightRanges(
                            for: audioPlayback.audioAttachmentCues,
                            in: newText
                        )
                    }
                }
                if editModeScroll.isEditMode {
                    // Preserve user customizations (splits/merges/furigana) in segments whose
                    // surfaces still match a prefix/suffix of the edited content. Only the
                    // diverging middle becomes an unsegmented stub — a string comparison, no
                    // segmenter — which the segmenter fills in when edit mode exits.
                    let reconciled: [SegmentRange]?
                    if let existing = document.segments {
                        reconciled = reconcileSegments(existing, to: newText)
                    } else {
                        reconciled = nil
                    }
                    document.segments = reconciled
                    clearTransientSegmentationState()
                    // Rebuild the runtime furigana map from the reconciled segments so annotations
                    // in surviving regions are not dropped and their absolute offsets reflect any
                    // shift caused by length changes in the edited region.
                    if let reconciled {
                        let restored = furiganaFromSegmentRanges(reconciled)
                        document.furiganaBySegmentLocation = restored.byLocation
                        document.furiganaLengthBySegmentLocation = restored.lengthByLocation
                        document.chosenEntryIDBySegmentLocation = chosenEntryIDsFromSegmentRanges(reconciled)
                        document.pinnedFuriganaReadingByLocation = pinnedFuriganaFromSegmentRanges(reconciled)
                    } else {
                        document.furiganaBySegmentLocation = [:]
                        document.furiganaLengthBySegmentLocation = [:]
                        document.chosenEntryIDBySegmentLocation = [:]
                        document.pinnedFuriganaReadingByLocation = [:]
                    }
                    scheduleCurrentNotePersistenceIfNeeded()
                    return
                }
                // Persists edits as content changes.
                scheduleCurrentNotePersistenceIfNeeded()
                // Recomputes segments only after full read resources are ready.
                if readResourcesReady {
                    refreshSegmentationRanges()
                }
            }
            .onChange(of: pendingScrollTarget) { _, _ in
                jumpToPendingScrollSurfaceIfReady()
            }
            .onChange(of: pendingAudioImportURL) { _, url in
                guard let url else { return }
                pendingAudioImportURL = nil
                Task { await prepareAudioImport(at: url) }
            }
            .onChange(of: pendingYouTubeVideoID) { _, videoID in
                guard let videoID else { return }
                pendingYouTubeVideoID = nil
                guard ReleaseFlags.youTubeNewNote else { return }
                // Yield once so the freshly selected note is loaded before the video attaches to it.
                Task {
                    await Task.yield()
                    await addYouTubeVideo(from: videoID)
                }
            }
            // Keeps the reset button's differsFromDefault current; a newer key cancels the older run.
            .task(id: defaultComparisonKey) {
                await refreshDiffersFromDefault()
            }
            .onChange(of: document.activeNoteID) { _, _ in
                // activeNoteID and text update together (loadSelectedNoteIfNeeded), but that load
                // can finish either before or after pendingScrollTarget arrives from ContentView —
                // whichever onChange fires last is the one that actually has both pieces ready.
                jumpToPendingScrollSurfaceIfReady()
                startPendingAutoplayIfReady()
            }
            .onChange(of: pendingAutoplayNoteID) { _, _ in
                startPendingAutoplayIfReady()
            }
            .onChange(of: editModeScroll.isEditMode) { _, editing in
                if editing {
                    // Hand the CT read view's live scroll position to the editor. The CT
                    // renderer reports into the reference-type memo (not @State) while the
                    // user scrolls in view mode; this is the one moment the shared offset
                    // needs to catch up so RichTextEditor's applyExternalScrollIfNeeded
                    // restores the same position. Without this, the editor opened at a stale
                    // offset (last edit position or last sheet adjustment).
                    editModeScroll.sharedScrollOffsetY = editModeScroll.readScrollOffsetMemo.value
                    // Suspends in-progress furigana / segmentation work and clears transient
                    // selection state. Note: we deliberately do NOT clear furiganaBySegmentLocation
                    // here. The renderer is gated by `isActive: editModeScroll.isEditMode == false`, so it
                    // doesn't read the map during editing, and keeping the user's chosen
                    // readings in memory means we never have to "restore" them on exit.
                    // onChange(of: text) handles real text edits via reconcileSegments.
                    clearTransientSegmentationState()
                } else {
                    // Always flush pending edits when leaving edit mode so no changes are lost.
                    flushPendingNotePersistenceIfNeeded()
                    // Recomputes once when returning to view mode so furigana matches latest text.
                    if readResourcesReady {
                        refreshSegmentationRanges()
                    }
                }
            }
            .onChange(of: audioPlayback.isShowingLyricsView) { _, isShowing in
                if isShowing { autoAlignIfNeeded() }
            }
            .onChange(of: segmenterRevision) { _, _ in
                if document.text.isEmpty == false, debugStartupSegmentationDiffs {
                    StartupTimer.measure("SegmentationDiffPrinter.printDiffs") {
                        SegmentationDiffPrinter.printDiffs(for: document.text, trieSegmenter: segmenter)
                    }
                }

                // When segments are persisted, schedule furigana generation unconditionally
                // so the now-loaded surfaceReadingData has a chance to upgrade per-character
                // fragments to the compound reading (e.g. もの+ご at 物+語 → ものがたり covering
                // both kanji). The previous "skip when already populated" guard let stale
                // per-character entries from disk persist forever once resources loaded
                // post-note-open. The recompute uses replace-on-overlap semantics — exact-
                // range entries survive (user pins, prior-correct annotations) while
                // fragmented narrow entries get superseded by wider compound spans.
                // Otherwise (no persisted segments) recompute full segmentation.
                if let segments = document.segments, SegmentRange.isFullySegmented(segments) {
                    StartupTimer.mark("scheduling furigana now that surfaceReadingData is ready")
                    scheduleFuriganaGeneration(for: document.text, edges: document.segmentEdges)
                } else {
                    StartupTimer.mark("no persisted segments, running full segmentation")
                    refreshSegmentationRanges()
                }

                // Lyrics opened on an unaligned song before the dictionary loaded can align now.
                autoAlignIfNeeded()

                // Resources just became ready. A split editor opened while they were still loading has
                // no costs; re-install the provider with the now-loaded segmenter so it fills in.
                SegmentLookupSheet.shared.refreshOpenSheetSplitCostsProvider { candidates in
                    splitCostsForCurrentSelectedSegment(candidates)
                }

                // Replays a tap that arrived before resources were ready (see
                // handleReadModeSegmentTap's readResourcesReady guard) — a conjugated word tapped
                // in the first moment after launch otherwise looked like it silently did nothing.
                // Goes straight to the lookup half (selectedSegmentLocation is already set from
                // the original tap) rather than re-entering handleReadModeSegmentTap, which would
                // see it as already-selected and toggle it off instead of looking it up.
                if let pending = segmentSelection.pendingSegmentTapAfterResourcesReady, let location = pending.location {
                    segmentSelection.pendingSegmentTapAfterResourcesReady = nil
                    presentLookupForSegmentTap(
                        tappedSegmentLocation: location,
                        tappedSegmentRect: pending.rect,
                        sourceView: pending.sourceView
                    )
                }
            }
    }

    // Cancels in-flight segmentation/furigana work and clears transient selection state —
    // shared by the two moments that invalidate it: a text edit while already in edit mode,
    // and the transition into edit mode itself.
    private func clearTransientSegmentationState() {
        segmentSelection.illegalMergeBoundaryLocation = nil
        segmentSelection.illegalMergeFlashTask?.cancel()
        document.segmentationRefreshTask?.cancel()
        document.segmentationRefreshTask = nil
        document.furiganaComputationTask?.cancel()
        document.furiganaComputationTask = nil
        document.segmentLatticeEdges = []
        document.segmentEdges = []
        document.segmentRanges = []
        segmentSelection.selectedSegmentLocation = nil
        segmentSelection.selectedHighlightRangeOverride = nil
        segmentSelection.selectedBounds = nil
        SegmentLookupSheet.shared.dismissPopover()
    }

    var presentedReadView: some View {
        NavigationStack {
            titleView
                .opacity(readContentOpacity)
                .containerBackground(for: .navigation) { Color.clear }
            VStack(spacing: 10) {
                editorView
                    .tourTarget(.readText)
                toolbarButtons
            }
            .opacity(readContentOpacity)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        // Drawn outside the padding so the video reaches the screen's edges rather than stopping at the margins.
        .background { readBackdrop }
        // The word view is see-through over a video, so the tab bar would show through under its transport bar.
        .toolbar(hasVideoBackdrop && audioPlayback.isShowingWordFocus ? .hidden : .visible, for: .tabBar)
        .background {
            AudioCueHighlightObserver(
                controller: audioPlayback.audioController,
                cues: audioPlayback.audioAttachmentCues,
                highlightRanges: audioPlayback.audioAttachmentHighlightRanges,
                granularity: lyricsHighlightGranularity,
                segmentationRanges: document.segmentRanges,
                noteText: document.text,
                playbackHighlightRangeOverride: $audioPlayback.playbackHighlightRangeOverride,
                activePlaybackCueIndex: $audioPlayback.activePlaybackCueIndex,
                hasPlaybackProgress: $audioPlayback.hasPlaybackProgress
            )
        }
        .overlay(alignment: .topLeading) {
            // Pixel ruler is non-interactive and only drawn when its debug toggle is active.
            if debugPixelRuler {
                PixelRulerOverlayView()
            }
        }
        .overlay {
            if audioPlayback.activeAudioAttachmentID != nil {
                LyricsView(
                    controller: audioPlayback.audioController,
                    cues: audioPlayback.audioAttachmentCues,
                    highlightRanges: audioPlayback.audioAttachmentHighlightRanges,
                    furiganaBySegmentLocation: document.furiganaBySegmentLocation,
                    furiganaLengthBySegmentLocation: document.furiganaLengthBySegmentLocation,
                    segmentationRanges: document.segmentRanges,
                    noteText: document.text,
                    attachmentID: audioPlayback.activeAudioAttachmentID,
                    noteID: document.activeNoteID,
                    playbackHighlightRangeOverride: lyricsHighlightGranularity == .sentence
                        ? nil
                        : audioPlayback.playbackHighlightRangeOverride,
                    granularity: lyricsHighlightGranularity,
                    isSavedHighlightEnabled: isSavedHighlightEnabled,
                    savedSegmentLocations: savedSegmentLocations,
                    savedLearnedSegmentLocations: savedLearnedSegmentLocations,
                    savedNotLearnedSegmentLocations: savedNotLearnedSegmentLocations,
                    onSegmentTapped: { location, rect, sourceView in
                        handleReadModeSegmentTap(location, tappedSegmentRect: rect, sourceView: sourceView)
                    },
                    onDismiss: {
                        audioPlayback.isShowingLyricsView = false
                    },
                    onReAlign: { Task { await realignWholeNote() } },
                    onReAlignWithoutStem: { Task { await realignWholeNote(usesMixEmissions: true) } },
                    onReplaceAudio: { subtitleImport.isShowingLyricMediaPicker = true },
                    youTubeVideoID: audioPlayback.youTubeVideoID,
                    onAddYouTube: { subtitleImport.isShowingYouTubePrompt = true },
                    onSearchYouTube: { subtitleImport.isShowingYouTubeSearch = true },
                    onRemoveYouTube: { removeYouTubeVideo() },
                    isVideoMode: audioPlayback.isVideoMode,
                    onToggleVideoMode: { audioPlayback.isVideoMode.toggle() },
                    onRemoveAudio: { resetCurrentSubtitleAttachment() },
                    isReAligning: lyricAlignment.isAligning,
                    reAlignMessage: lyricAlignment.progressMessage,
                    onCancelReAlign: { cancelAlignment() },
                    isCancellingReAlign: subtitleImport.isCancellingAlignment,
                    audioSource: audioPlayback.audioSource,
                    isSwitchingAudioSource: audioPlayback.isSwitchingAudioSource,
                    onCycleAudioSource: { cycleLyricAudioSource() },
                    onSetAudioSource: { setLyricAudioSource($0) },
                    onOpenBreakdown: { openNoteDestination(.breakdown, atNoteLocation: activeLyricNoteLocation()) },
                    onOpenWordFocus: { audioPlayback.isShowingWordFocus = true },
                    singRomanize: lyricRomanizer.spans(for:),
                    singSession: singSession,
                    dictionaryGloss: { location, surface in lyricWordGloss(at: location, surface: surface) },
                    glossRevision: lyricGlossRevision,
                    isParticle: { location, surface in isLyricParticle(at: location, surface: surface) },
                    isLoanword: { isLyricLoanword($0) }
                )
                .opacity(lyricsViewOpacity)
                .allowsHitTesting(audioPlayback.isShowingLyricsView)
                .animation(.easeInOut(duration: 0.2), value: audioPlayback.isShowingLyricsView)
            }
        }
        .fullScreenCover(isPresented: $audioPlayback.isShowingWordFocus) {
            WordFocusView(
                controller: audioPlayback.audioController,
                cues: audioPlayback.audioAttachmentCues,
                highlightRanges: audioPlayback.audioAttachmentHighlightRanges,
                noteText: document.text,
                segmentationRanges: document.segmentRanges,
                furiganaBySegmentLocation: document.furiganaBySegmentLocation,
                furiganaLengthBySegmentLocation: document.furiganaLengthBySegmentLocation,
                dictionaryGloss: { location, surface in lyricWordGloss(at: location, surface: surface) },
                isParticle: { location, surface in isLyricParticle(at: location, surface: surface) },
                isLoanword: { isLyricLoanword($0) },
                noteID: document.activeNoteID,
                onPlayRandom: { ReadNoteNavigation.shared.isRandomPlaybackRequested = true },
                onOpenLyrics: { openLyricsFromWordFocus() },
                onOpenBreakdown: { openBreakdownFromWordFocus(atNoteLocation: $0) },
                onOpenWordDetail: { openWordDetailFromWordFocus(atNoteLocation: $0, surface: $1) },
                onDismiss: { audioPlayback.isShowingWordFocus = false },
                showsVideoBehind: hasVideoBackdrop
            )
            // See-through, so the note's video (the Read backdrop) plays behind the words.
            .presentationBackground(hasVideoBackdrop ? Color.clear : Color(.systemBackground))
        }
        .sheet(isPresented: $readSheets.isShowingSegmentList) {
            // Spellings that are several words get the one the note's context names (see ReadView+ContextLemmas).
            let contextLemmas = contextLemmaBySurface()
            SegmentListView(
                text: document.text,
                edges: document.segmentEdges,
                latticeEdges: document.segmentLatticeEdges,
                dictionaryStore: dictionaryStore,
                segmenter: segmenter,
                lexicon: lexicon,
                sourceNoteID: document.activeNoteID,
                lemmaForSurface: { contextLemmas[$0] ?? segmenter.preferredLemma(for: $0) },
                lemmaCandidatesForSurface: { segmenter.lemmaCandidates(for: $0) },
                onMergeLeft: { edgeIndex in
                    mergeSegmentFromSegmentList(at: edgeIndex, isMergingLeft: true)
                },
                onMergeRight: { edgeIndex in
                    mergeSegmentFromSegmentList(at: edgeIndex, isMergingLeft: false)
                },
                onSplit: { edgeIndex, splitOffset in
                    splitSegmentFromSegmentList(at: edgeIndex, offsetUTF16: splitOffset)
                },
                onReset: {
                    resetSegmentationToComputed()
                }
            )
        }
        .sheet(isPresented: $readSheets.isShowingLearnPage) {
            if let note = currentDisplayedNote {
                NoteLearnView(
                    note: note,
                    dictionaryStore: dictionaryStore,
                    segmentationRevision: document.segmentRanges.count,
                    loadWords: { await noteWords() }
                )
            }
        }
        // Lyric-button quick-load picker: one shot for audio + subtitle/textgrid. Multi-select so
        // the user can grab "song.mp3" and "song.srt" (or "song.TextGrid") together; the handler
        // sorts them by kind and imports in one pass.
        .fileImporter(
            isPresented: $subtitleImport.isShowingLyricMediaPicker,
            allowedContentTypes: [.audio, .mpeg4Audio, .mp3, .subripText, .lrcLyrics, .praatTextGrid],
            allowsMultipleSelection: true
        ) { result in
            handleLyricMediaSelection(result)
        }
        // Sheet entry point for the LLM breakdown — moved off the Learn tab. SongStepperView
        // expects to live in a NavigationStack for its principal/trailing toolbar items, so
        // we wrap it here at presentation time rather than at the call site.
        //
        // We resolve the displayed note via `activeNoteID + notesStore` rather than via the
        // `selectedNote` binding: ReadView's load handler consumes `selectedNote` (sets it
        // to nil) once the note has been loaded into `text` / `activeNoteID`, so reading
        // the binding here would always see nil and render an empty sheet.
        .sheet(isPresented: $readSheets.isShowingLearnSpelling) {
            CustomWordEditorView(
                existing: nil,
                spelling: readSheets.learnSpellingSurface,
                dictionaryStore: dictionaryStore,
                lexicon: lexicon,
                onFinish: { readSheets.isShowingLearnSpelling = false }
            )
        }
        .sheet(isPresented: $readSheets.isShowingLineExplanation) {
            LineExplanationView(line: readSheets.lineExplanationText, noteID: document.activeNoteID)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $readSheets.isShowingTextConversion) {
            TextConversionSheet(
                proposals: $readSheets.textConversionProposals,
                onApply: { applyTextConversion() },
                onCancel: { readSheets.isShowingTextConversion = false }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $readSheets.isShowingNoteTools) {
            noteToolsSheet
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $readSheets.wordDetail, onDismiss: reopenLookupAfterWordDetail) { target in
            WordDetailView(
                word: target.word,
                reading: target.reading,
                dictionaryStore: dictionaryStore,
                segmenter: segmenter,
                lexicon: lexicon,
                initialSublatticePaths: target.sublatticePaths,
                surfaceReadingData: surfaceReadingData,
                kanjiReadingFallback: kanjiReadingFallback,
                noteID: document.activeNoteID
            )
            .presentationDetents([.large])
        }
        .sheet(isPresented: $readSheets.isShowingBreakdownSheet) {
            if let note = currentDisplayedNote {
                NavigationStack {
                    // noteReadings hands the breakdown this page's own segments and readings,
                    // so each line shows exactly what the user sees here; the segmenter and
                    // reading data cover lines it can't place in the note.
                    SongStepperView(
                        note: note,
                        segmenter: segmenter,
                        surfaceReadingData: surfaceReadingData,
                        kanjiReadingFallback: kanjiReadingFallback,
                        noteReadings: NoteReadingSnapshot(
                            text: document.text,
                            segmentRanges: document.segmentRanges,
                            furiganaBySegmentLocation: document.furiganaBySegmentLocation,
                            furiganaLengthBySegmentLocation: document.furiganaLengthBySegmentLocation,
                            pinnedReadingByLocation: document.pinnedFuriganaReadingByLocation
                        ),
                        dictionaryStore: dictionaryStore,
                        lexicon: lexicon,
                        segmenterRevision: segmenterRevision,
                        focusNoteLocation: readSheets.breakdownFocusLocation,
                        autoplay: readSheets.breakdownAutoplay,
                        onShuffle: { ReadNoteNavigation.shared.isRandomBreakdownRequested = true },
                        onApplyFix: { fix, lineRange in applyBreakdownFix(fix, inLine: lineRange) }
                    )
                        // A shuffle swaps the note under the open sheet; rebuild so no line state
                        // (expansion, playback step, cues) carries over from the previous song.
                        .id(note.id)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Done") { readSheets.isShowingBreakdownSheet = false }
                            }
                        }
                }
            }
        }
    }

    // Starts the "Sing with Kioku" note from the top with the lyrics view open, once that note is the
    // one loaded (its audio attachment is loaded in the same pass as activeNoteID). Waits on
    // activeNoteID for the same ordering reason as jumpToPendingScrollSurfaceIfReady.
    func startPendingAutoplayIfReady() {
        guard let noteID = pendingAutoplayNoteID, document.activeNoteID == noteID else { return }
        pendingAutoplayNoteID = nil
        guard audioPlayback.activeAudioAttachmentID != nil else { return }
        audioPlayback.isShowingLyricsView = true
        audioPlayback.audioController.playFromStart()
    }

    // Consumes pendingScrollTarget once the note it names is actually the one loaded into `text`
    // — guards on activeNoteID rather than acting the instant the target arrives, since ContentView
    // sets selectedReadNote and pendingScrollTarget together but loadSelectedNoteIfNeeded's text/
    // activeNoteID update can land on either side of that in the update cycle. Finds the surface's
    // first occurrence, selects it (the same highlight the lookup sheet's star context menu shows)
    // and borrows audioPlayback.playbackHighlightRangeOverride to scroll it into view — the one existing
    // scroll-to-range mechanism in this renderer, normally driven by audio cue playback (see
    // KiokuCoreTextRendererView's scrollRangeIntoView call). Safe to reuse outside playback: the
    // "unplayed" dimming it also drives requires real cue data (cueHasReliableDimCoverage), which
    // isn't present here, so only the scroll + a plain highlight tint apply. A lyrics or breakdown
    // target skips all that and opens that view on the line instead (ReadView+NoteDestinations).
    func jumpToPendingScrollSurfaceIfReady() {
        guard let target = pendingScrollTarget, document.activeNoteID == target.noteID else { return }
        pendingScrollTarget = nil
        // A lyrics/breakdown target opens that view on the spot instead of highlighting the page.
        if target.destination != .text {
            openNoteDestination(target.destination, atNoteLocation: noteLocation(for: target), autoplay: target.autoplay)
            return
        }
        guard let range = document.text.range(of: target.surface) else { return }
        let nsRange = NSRange(range, in: document.text)
        guard nsRange.length > 0 else { return }
        segmentSelection.selectedSegmentLocation = nsRange.location
        segmentSelection.selectedHighlightRangeOverride = nsRange
        audioPlayback.playbackHighlightRangeOverride = nsRange

        audioPlayback.pendingScrollHighlightClearTask?.cancel()
        audioPlayback.pendingScrollHighlightClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if Task.isCancelled { return }
            if audioPlayback.playbackHighlightRangeOverride == nsRange {
                audioPlayback.playbackHighlightRangeOverride = nil
            }
        }
    }
}
