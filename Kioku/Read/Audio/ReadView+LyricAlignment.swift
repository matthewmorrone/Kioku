import SwiftUI
import UniformTypeIdentifiers
import LyricAlignment

// Hosts the note-level lyric-alignment flow: force-aligns the note's lines to its audio on-device
// (WholeSongAlignment) and saves the resulting cues.
extension ReadView {
    // Romanizes lyric lines with the reader's own segmenter and readings, for the aligner.
    var lyricRomanizer: LyricRomanizer {
        LyricRomanizer(segmenter: segmenter, surfaceReadingData: surfaceReadingData, kanjiReadingFallback: kanjiReadingFallback)
    }

    // Aligns the note's lyrics to a newly picked audio file and persists the resulting cues.
    // Progress rides on the shared `lyricAlignment` state, which the karaoke bar's chip renders,
    // so the lyric view is the one place an alignment reports from, first run and re-align alike.
    @MainActor
    func generateAlignedSRT(fromPreparedAudioURL sourceURL: URL, originalAudioFilename: String) async {
        guard lyricAlignment.isAligning == false else {
            return
        }

        let trimmedLyrics = lyricsForAlignment
        guard trimmedLyrics.isEmpty == false else {
            lyricAlignment.errorMessage = "Add lyrics to the note before generating subtitles."
            return
        }

        let totalLines = trimmedLyrics
            .components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
            .count

        flushPendingNotePersistenceIfNeeded()

        guard let noteID = document.activeNoteID else {
            lyricAlignment.errorMessage = "Save or enter note text before generating subtitles."
            return
        }

        // The romanizer reads lyrics through the segmenter; unloaded, it would misread every kanji.
        await segmenter.waitUntilLoaded()
        lyricAlignment.isAligning = true
        subtitleImport.isCancellingAlignment = false
        subtitleImport.alignmentCancellationToken.reset()
        lyricAlignment.progressMessage = "Preparing \(totalLines) lines..."
        let foregroundGuard = AlignmentForegroundGuard()
        defer {
            foregroundGuard.end()
            lyricAlignment.isAligning = false
            subtitleImport.isCancellingAlignment = false
            lyricAlignment.progressMessage = ""
        }

        do {
            lyricAlignment.progressMessage = "Aligning..."
            let cues = try await WholeSongAlignment.cues(
                audioURL: sourceURL,
                lyrics: trimmedLyrics,
                romanize: lyricRomanizer.spans(for:),
                cancellationCheck: { [token = subtitleImport.alignmentCancellationToken] in token.isCancelled },
                onStage: { [self] stage in
                    Task { @MainActor in lyricAlignment.progressMessage = stage }
                }
            )
            lyricAlignment.progressMessage = "Saving subtitles..."
            try saveAlignedSubtitles(
                cues: cues,
                audioURL: sourceURL,
                originalAudioFilename: originalAudioFilename,
                noteID: noteID
            )
        } catch is CancellationError {
            // User cancelled from the bar's chip; nothing to surface.
        } catch {
            lyricAlignment.errorMessage = foregroundGuard.message(for: error)
        }
    }

    // Drives the single alignment-failure alert from the message string — every alignment
    // failure, whichever entry point started the run, lands here.
    var alignmentErrorPresented: Binding<Bool> {
        Binding(
            get: { lyricAlignment.errorMessage.isEmpty == false },
            set: { presented in
                if presented == false { lyricAlignment.errorMessage = "" }
            }
        )
    }

    // Cancels the in-progress alignment. The aligner's cancellationCheck polls this flag.
    @MainActor
    func cancelAlignment() {
        subtitleImport.isCancellingAlignment = true
        subtitleImport.alignmentCancellationToken.cancel()
    }

    // Starts alignment by itself when the lyrics view opens on a note that has audio but no timing
    // yet, so opening the lyrics is enough. Waits for the reader's dictionary, which the romanizer
    // needs; the segmenter-revision hook calls this again once the dictionary lands.
    @MainActor
    func autoAlignIfNeeded() {
        guard audioPlayback.isShowingLyricsView,
              readResourcesReady,
              lyricAlignment.isAligning == false,
              audioPlayback.activeAudioAttachmentID != nil,
              audioPlayback.audioAttachmentCues.isEmpty,
              lyricsForAlignment.isEmpty == false else { return }
        Task { await realignWholeNote() }
    }

    // Re-runs the whole-song alignment over the note's lyrics against the already-attached
    // audio, then swaps the cue list in place — no wipe / re-import. Backs the karaoke bar's
    // "Re-align" action. Progress + spinner ride on `lyricAlignment.isAligning`;
    // cancellation reuses the shared alignment token. `usesMixEmissions` aligns against the raw
    // mix instead of the vocal stem, for songs whose isolation damaged the vocals.
    @MainActor
    func realignWholeNote(usesMixEmissions: Bool = false) async {
        guard lyricAlignment.isAligning == false else { return }
        guard let attachmentID = audioPlayback.activeAudioAttachmentID,
              let audioURL = NotesAudioStore.shared.audioURL(for: attachmentID) else { return }

        // The romanizer reads lyrics through the segmenter; unloaded, it would misread every kanji.
        await segmenter.waitUntilLoaded()
        let lyrics = lyricsForAlignment
        guard lyrics.isEmpty == false else {
            lyricAlignment.errorMessage = "Add lyrics to the note before re-aligning."
            return
        }
        let totalLines = lyrics
            .components(separatedBy: "\n")
            .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
            .count

        lyricAlignment.isAligning = true
        let verb = audioPlayback.audioAttachmentCues.isEmpty ? "Aligning" : "Re-aligning"
        lyricAlignment.progressMessage = "\(verb) \(totalLines) lines…"
        subtitleImport.alignmentCancellationToken.reset()
        subtitleImport.isCancellingAlignment = false
        let foregroundGuard = AlignmentForegroundGuard()
        defer {
            foregroundGuard.end()
            lyricAlignment.isAligning = false
            lyricAlignment.progressMessage = ""
            subtitleImport.isCancellingAlignment = false
        }

        do {
            let durationMs = audioPlayback.audioController.duration > 0 ? Int(audioPlayback.audioController.duration * 1000) : nil
            let cuesWithMarkers = try await WholeSongAlignment.cues(
                audioURL: audioURL,
                lyrics: lyrics,
                romanize: lyricRomanizer.spans(for:),
                durationMs: durationMs,
                usesMixEmissions: usesMixEmissions,
                cancellationCheck: { [token = subtitleImport.alignmentCancellationToken] in token.isCancelled },
                // The stage string already carries its own per-phase percent
                // ("Isolating… 73%", "Aligning… 45%"), so each phase shows
                // a true 0–100% of itself rather than a fudged combined bar.
                onStage: { [self] stage in
                    Task { @MainActor in lyricAlignment.progressMessage = stage }
                }
            )

            // Persist in place on the SAME attachment (the audio is unchanged), then swap cues
            // live so the karaoke highlight picks up the new timing without a playback reset.
            // cues.json is the single source of truth — the editor projects its SRT text from
            // these cues (♪ markers and all), so no .srt sidecar is written. Per-word checkpoints
            // ride inline on each cue.
            try NotesAudioStore.shared.saveCues(cuesWithMarkers, attachmentID: attachmentID)
            audioPlayback.audioAttachmentCues = cuesWithMarkers
            // Recompute the cue→note-line ranges against the NEW cue list. They map 1:1 with the
            // cues by position, so they must be regenerated whenever the cue list changes shape —
            // inserting ♪ markers shifts every index, and a stale array desyncs the active card,
            // the rows above it, and the mismatch flag (the karaoke view indexes both by the same
            // position).
            audioPlayback.audioAttachmentHighlightRanges = SubtitleParser.resolveHighlightRanges(for: cuesWithMarkers, in: document.text)
            audioPlayback.audioController.updateCues(cuesWithMarkers)
            // An alignment whose lines don't sound like their lyrics gets a heads-up with how many, unless the user turned it off for this song.
            if let warning = AlignmentConfidence.warning(for: cuesWithMarkers),
               AlignmentConfidence.isDismissed(noteID: document.activeNoteID) == false {
                audioPlayback.lowConfidenceWeakLines = warning.weakLines
                audioPlayback.lowConfidenceScoredLines = warning.scoredLines
                audioPlayback.dontShowLowConfidenceAgain = false
                audioPlayback.isShowingLowConfidenceNotice = true
            }
        } catch is CancellationError {
            // User navigated away / cancelled mid-run; nothing to surface.
        } catch {
            lyricAlignment.errorMessage = foregroundGuard.message(for: error)
        }
    }

    // Writes the on-device alignment SRT and paired audio file to disk and links them to the note.
    @MainActor
    func saveAlignedSubtitles(
        cues: [SubtitleCue],
        audioURL: URL,
        originalAudioFilename: String,
        noteID: UUID,
        textGridURL: URL? = nil
    ) throws {
        guard cues.isEmpty == false else {
            throw NSError(
                domain: "Kioku.LyricAlignment",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Alignment produced no cues."]
            )
        }

        let previousAttachmentID = notesStore.note(withID: noteID)?.audioAttachmentID
        let newAttachmentID = UUID()

        do {
            _ = try NotesAudioStore.shared.saveAudio(from: audioURL, attachmentID: newAttachmentID)
            // Optional karaoke checkpoints from a paired TextGrid, folded into the cues before saving.
            // Best-effort: a TextGrid that doesn't bind (wrong format, no matching intervals) just
            // means no per-character timing, never a failed import — so it's gated on a non-empty
            // result, and read/parse failures are logged rather than thrown.
            var cuesToSave = cues
            if let textGridURL,
               let content = Self.readOptionalSubtitleSource(textGridURL),
               let timings = SubtitleSourceLoader.bindCheckpoints(textGridContent: content, cues: cues),
               timings.isEmpty == false {
                cuesToSave = cues.applyingCheckpoints(timings)
            }
            try NotesAudioStore.shared.saveCues(cuesToSave, attachmentID: newAttachmentID)
        } catch {
            NotesAudioStore.shared.deleteAttachment(newAttachmentID)
            throw error
        }

        notesStore.updateAudioAttachment(id: noteID, attachmentID: newAttachmentID)

        if let previousAttachmentID, previousAttachmentID != newAttachmentID {
            NotesAudioStore.shared.deleteAttachment(previousAttachmentID)
        }

        if document.activeNoteID == noteID {
            loadAudioAttachmentIfNeeded(attachmentID: newAttachmentID)
            // loadAudioAttachmentIfNeeded resets audioPlayback.isShowingLyricsView to false (correct on
            // note-open, where the overlay should stay hidden). But this is an *explicit*
            // import/align completion — the user just asked for these cues — so reveal the
            // lyric overlay. Without this the cues load but sit at opacity 0 until the user
            // manually taps the ♪ button, which reads as "the import did nothing."
            audioPlayback.isShowingLyricsView = true
        }
    }

    // Drops a duplicated title line from the alignment payload when the note starts with the title.
    // This keeps alignment tolerant of notes shaped like "Title\n\nlyrics...".
    private var lyricsForAlignment: String {
        let normalizedText = LyricLineBreaks.normalized(document.text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedText.isEmpty == false else {
            return ""
        }

        let trimmedTitle = resolvedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedTitle.isEmpty == false else {
            return normalizedText
        }

        let lines = normalizedText.components(separatedBy: "\n")
        guard let firstNonEmptyLineIndex = lines.firstIndex(where: {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }) else {
            return normalizedText
        }

        let firstLine = lines[firstNonEmptyLineIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        guard firstLine == trimmedTitle else {
            return normalizedText
        }

        let remainingLines = Array(lines.dropFirst(firstNonEmptyLineIndex + 1))
        let remainingText = remainingLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return remainingText.isEmpty ? normalizedText : remainingText
    }

    // Copies the selected audio file to a temporary location so security-scoped access can be released.
    @MainActor
    private func preparePendingSubtitleAudioSelection(from sourceURL: URL) {
        do {
            clearPendingSubtitleAudioSelection()
            subtitleImport.pendingSubtitleAudioURL = try AudioTranscriptionHelpers.copyImportedAudioToTemporaryLocation(sourceURL)
            subtitleImport.pendingSubtitleAudioFilename = sourceURL.lastPathComponent
        } catch {
            lyricAlignment.errorMessage = error.localizedDescription
        }
    }

    // Clears staged audio selection state, optionally cleaning up the temporary copy.
    @MainActor
    func clearPendingSubtitleAudioSelection(removeTemporaryFile: Bool = true) {
        let temporaryURL = subtitleImport.pendingSubtitleAudioURL
        subtitleImport.pendingSubtitleAudioURL = nil
        subtitleImport.pendingSubtitleAudioFilename = ""
        if removeTemporaryFile, let temporaryURL {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
    }

    // Distinguishes user-initiated cancellation from real errors so the UI does not show a spurious error message.
    nonisolated static func isUserCancelledFileSelection(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    // Deletes the note's current subtitle attachment and stops audio so the user can start fresh.
    @MainActor
    func resetCurrentSubtitleAttachment() {
        clearPendingSubtitleAudioSelection()
        lyricAlignment.errorMessage = ""

        guard let noteID = document.activeNoteID,
              let attachmentID = notesStore.note(withID: noteID)?.audioAttachmentID else {
            return
        }

        audioPlayback.audioController.stop()
        NotesAudioStore.shared.deleteAttachment(attachmentID)
        notesStore.updateAudioAttachment(id: noteID, attachmentID: nil)
        notesStore.updateYouTubeVideoID(id: noteID, videoID: nil)
        audioPlayback.youTubeVideoID = nil
        loadAudioAttachmentIfNeeded(attachmentID: nil)
    }

    // Receives the lyric-button quick-load picker result: a mixed bag of audio / srt / textgrid.
    // Sorts by kind (first of each wins), then stages and imports in one pass. Audio is required —
    // the lyric view needs something to play — while srt/textgrid are optional companions.
    @MainActor
    func handleLyricMediaSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var audioURL: URL?
            var srtURL: URL?
            var textGridURL: URL?
            for url in urls {
                switch SubtitleSourceLoader.classify(url) {
                case .audio: if audioURL == nil { audioURL = url }
                case .srt: if srtURL == nil { srtURL = url }
                case .textGrid: if textGridURL == nil { textGridURL = url }
                case .unknown: break
                }
            }

            guard let audioURL else {
                lyricAlignment.errorMessage = "Pick an audio file (mp3 / m4a) — the lyric view needs something to play."
                return
            }

            clearPendingSubtitleAudioSelection()
            clearPendingSubtitleFileSelection()
            clearPendingSubtitleTextGridSelection()

            preparePendingSubtitleAudioSelection(from: audioURL)
            guard subtitleImport.pendingSubtitleAudioURL != nil else { return } // staging error already surfaced

            if let srtURL { stagePendingSidecar(srtURL, as: .srt) }
            if let textGridURL { stagePendingSidecar(textGridURL, as: .textGrid) }

            Task { await submitPendingSubtitleSelection() }

        case .failure(let error):
            if Self.isUserCancelledFileSelection(error) == false {
                lyricAlignment.errorMessage = error.localizedDescription
            }
        }
    }

    // Copies a security-scoped subtitle/textgrid file to a temporary location and records it as the
    // pending sidecar of the given kind. Shared by the quick-load picker for both companion types.
    @MainActor
    private func stagePendingSidecar(_ sourceURL: URL, as kind: SubtitleSourceLoader.Kind) {
        do {
            let didAccess = sourceURL.startAccessingSecurityScopedResource()
            defer { if didAccess { sourceURL.stopAccessingSecurityScopedResource() } }
            let tempDir = FileManager.default.temporaryDirectory
            let isLRC = sourceURL.pathExtension.lowercased() == "lrc"
            // An .lrc is staged as the SRT it converts to, so everything after reads one format.
            let stagedName = isLRC ? sourceURL.deletingPathExtension().lastPathComponent + ".srt" : sourceURL.lastPathComponent
            let dest = tempDir.appendingPathComponent(UUID().uuidString + "_" + stagedName)
            if isLRC {
                let srt = SubtitleSourceLoader.srtText(try SubtitleSourceLoader.readText(from: sourceURL), fileExtension: "lrc")
                try srt.write(to: dest, atomically: true, encoding: .utf8)
            } else {
                try FileManager.default.copyItem(at: sourceURL, to: dest)
            }
            switch kind {
            case .srt:
                subtitleImport.pendingSubtitleFileURL = dest
                subtitleImport.pendingSubtitleFilename = sourceURL.lastPathComponent
            case .textGrid:
                subtitleImport.pendingSubtitleTextGridURL = dest
                subtitleImport.pendingSubtitleTextGridFilename = sourceURL.lastPathComponent
            default:
                break
            }
        } catch {
            lyricAlignment.errorMessage = error.localizedDescription
        }
    }

    // Clears any staged TextGrid file selection.
    @MainActor
    func clearPendingSubtitleTextGridSelection() {
        if let url = subtitleImport.pendingSubtitleTextGridURL {
            try? FileManager.default.removeItem(at: url)
        }
        subtitleImport.pendingSubtitleTextGridURL = nil
        subtitleImport.pendingSubtitleTextGridFilename = ""
    }

    // Clears staged subtitle file selection.
    @MainActor
    func clearPendingSubtitleFileSelection() {
        if let url = subtitleImport.pendingSubtitleFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        subtitleImport.pendingSubtitleFileURL = nil
        subtitleImport.pendingSubtitleFilename = ""
    }

    // Validates the staged audio and either imports the provided subtitle file
    // or triggers on-device alignment using the note text as lyrics.
    @MainActor
    func submitPendingSubtitleSelection() async {
        // An alignment already in flight is still writing toward its own saveAlignedSubtitles call;
        // running this one alongside it would race that write (see generateAlignedSRT's own guard).
        guard lyricAlignment.isAligning == false else { return }

        lyricAlignment.errorMessage = ""

        guard let audioURL = subtitleImport.pendingSubtitleAudioURL else {
            lyricAlignment.errorMessage = "Select an audio file before submitting."
            return
        }

        // Resolve the SRT to import, in priority order:
        //   1. An explicit subtitle file (.srt) — authoritative cue text.
        //   2. A TextGrid's coarsest interval tier, formatted as SRT — lets a `.TextGrid`-only
        //      pick produce a playable note (its finer tiers still bind karaoke checkpoints below).
        //   3. Neither → fall through to on-device forced alignment using the note text as lyrics.
        let resolvedSRT: String?
        if let subtitleURL = subtitleImport.pendingSubtitleFileURL {
            // The picked subtitle file is authoritative: if it can't be read, say so rather than
            // quietly aligning against the note text instead.
            do {
                resolvedSRT = try SubtitleSourceLoader.readText(from: subtitleURL)
            } catch {
                AppLog.error(.audioAlignment, "\(subtitleURL.lastPathComponent) unreadable: \(error)")
                lyricAlignment.errorMessage = "Couldn't read \(subtitleURL.lastPathComponent)."
                return
            }
        } else if let textGridURL = subtitleImport.pendingSubtitleTextGridURL,
                  let cues = Self.textGridLineCues(textGridURL),
                  cues.isEmpty == false {
            resolvedSRT = SubtitleParser.formatSRT(from: cues)
        } else {
            resolvedSRT = nil
        }

        if let srtText = resolvedSRT {
            // We have cue text (from SRT or a TextGrid) — import directly, skip alignment.
            do {
                flushPendingNotePersistenceIfNeeded()
                guard let noteID = document.activeNoteID else {
                    lyricAlignment.errorMessage = "Save or enter note text before importing subtitles."
                    return
                }
                let cues = SubtitleParser.parse(srtText)
                guard cues.isEmpty == false else {
                    lyricAlignment.errorMessage = "The subtitle file contained no cues."
                    return
                }
                try saveAlignedSubtitles(
                    cues: cues,
                    audioURL: audioURL,
                    originalAudioFilename: subtitleImport.pendingSubtitleAudioFilename,
                    noteID: noteID,
                    textGridURL: subtitleImport.pendingSubtitleTextGridURL
                )
            } catch {
                lyricAlignment.errorMessage = error.localizedDescription
            }
        } else if lyricsForAlignment.isEmpty, #available(iOS 26.0, *) {
            // No subtitle file, TextGrid or lyrics — transcribe the audio into this note instead.
            await transcribeImportedAudioIntoNote(
                preparedAudioURL: audioURL,
                originalAudioFilename: subtitleImport.pendingSubtitleAudioFilename
            )
        } else {
            // No subtitle file or TextGrid — run forced alignment.
            await generateAlignedSRT(
                fromPreparedAudioURL: audioURL,
                originalAudioFilename: subtitleImport.pendingSubtitleAudioFilename
            )
            guard lyricAlignment.errorMessage.isEmpty else {
                return
            }
        }

        try? FileManager.default.removeItem(at: audioURL)
        clearPendingSubtitleAudioSelection(removeTemporaryFile: false)
        clearPendingSubtitleFileSelection()
        clearPendingSubtitleTextGridSelection()
    }

    // Reads a companion subtitle/TextGrid file the import can do without; nil (logged) when unreadable.
    static func readOptionalSubtitleSource(_ url: URL) -> String? {
        do {
            return try SubtitleSourceLoader.readText(from: url)
        } catch {
            AppLog.error(.audioAlignment, "\(url.lastPathComponent) unreadable; importing without it — \(error)")
            return nil
        }
    }

    // Line cues from a TextGrid standing in for an SRT; nil (logged) when it can't be read or parsed,
    // so the import falls through to forced alignment.
    static func textGridLineCues(_ url: URL) -> [SubtitleCue]? {
        guard let content = readOptionalSubtitleSource(url) else { return nil }
        do {
            return try SubtitleSourceLoader.deriveCues(fromTextGrid: content)
        } catch {
            AppLog.error(.audioAlignment, "\(url.lastPathComponent) did not parse; aligning instead — \(error)")
            return nil
        }
    }
}
