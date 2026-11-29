import SwiftUI
import LyricAlignment

// Top action bar for the karaoke view: Re-align (one forced-alignment pass over the whole song;
// press and hold for Re-align from Scratch, which isolates the vocals again first, or Re-align without
// Vocal Stem, which listens to the raw mix instead), the
// Mix / Vocals / Instrumental source toggle, Minimize to the video layout (a note with a video), the overflow menu (breakdown, word by word, Share Lyrics, Replace / Remove audio), and the settings-popup gear (LyricsView+SettingsPopup.swift). Not private: called from panel(geo:) in
// LyricsView.swift.
extension LyricsView {
    // The attached song's audio file, which keys its cached vocal stem.
    private var attachmentAudioURL: URL? {
        attachmentID.flatMap { NotesAudioStore.shared.audioURL(for: $0) }
    }

    // Re-align button (or its live progress chip while a run is in flight), plus the gear that
    // opens the in-place settings popup.
    func reAlignBar() -> some View {
        HStack(spacing: 8) {
            if isReAligning {
                // The progress chip is the button while a run is in flight: tapping it asks
                // before cancelling. `.primary` keeps the status text high-contrast over the bar.
                Button {
                    isShowingCancelReAlignConfirm = true
                } label: {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(reAlignMessage.isEmpty ? "Re-aligning…" : reAlignMessage)
                            .scaledFont(size: 12, weight: .semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .frame(height: 28)
                    .background(Color.accentColor.opacity(0.16))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isCancellingReAlign)
                .accessibilityLabel(reAlignMessage.isEmpty ? "Re-aligning, tap to cancel" : "\(reAlignMessage), tap to cancel")
                .confirmationDialog("Cancel alignment?", isPresented: $isShowingCancelReAlignConfirm, titleVisibility: .visible) {
                    Button("Cancel Alignment", role: .destructive) { onCancelReAlign() }
                    Button("Keep Going", role: .cancel) { }
                }
            } else {
                Button {
                    onReAlign()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .scaledFont(size: 12, weight: .semibold)
                        Text(cues.isEmpty ? "Align" : "Re-align")
                            .scaledFont(size: 12, weight: .semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 16)
                    .frame(height: 28)
                    .background(Color.accentColor.opacity(0.16))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel(cues.isEmpty ? "Align all lyrics to the audio" : "Re-align all lyrics to the audio")
                .contextMenu {
                    Button("Re-align from Scratch", systemImage: "arrow.clockwise") {
                        if let audioURL = attachmentAudioURL { VocalStemCache.delete(for: audioURL) }
                        onReAlign()
                    }
                    .disabled(attachmentAudioURL.map(VocalStemCache.hasStem(for:)) != true)
                    Button("Re-align without Vocal Stem", systemImage: "waveform") {
                        onReAlignWithoutStem()
                    }
                }
            }

            Spacer(minLength: 0)

            // Source toggle: cycles playback between the original mix, the isolated vocal stem and
            // the instrumental. Shown once a stem is cached (the song has been aligned) and hidden
            // while a re-align may be regenerating it.
            if isReAligning == false, attachmentAudioURL.map(VocalStemCache.hasStem(for:)) == true {
                Button {
                    onCycleAudioSource()
                } label: {
                    HStack(spacing: 6) {
                        if isSwitchingAudioSource {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: audioSource.systemImage)
                                .scaledFont(size: 12, weight: .semibold)
                        }
                        Text(audioSource.label)
                            .scaledFont(size: 12, weight: .semibold)
                            .lineLimit(1)
                    }
                    .foregroundStyle(audioSource == .mix ? Color.secondary : Color.accentColor)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background((audioSource == .mix ? Color.secondary : Color.accentColor).opacity(0.16))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSwitchingAudioSource)
                .accessibilityLabel("Playing \(audioSource.label). Tap to switch to \(audioSource.next.label).")
            }

            // Minimize: shrinks the lyrics to the line card over the full video (the video layout).
            if ReleaseFlags.youTubeVideoLayout, youTubeVideoID != nil {
                Button {
                    onToggleVideoMode()
                } label: {
                    barIcon("chevron.down")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Minimize to Video")
            }

            // One overflow menu for everything that isn't a mid-listen toggle: the breakdown and
            // word-by-word views, and Replace / Remove Audio (Replace picks a different song file,
            // optionally with srt / TextGrid; Remove deletes the audio and its cues after a
            // confirmation). The audio entries are hidden mid-run so neither can race the
            // alignment in flight.
            Menu {
                Button("Open Line in Breakdown", systemImage: "text.book.closed") { onOpenBreakdown() }
                Button("Word by Word", systemImage: "arrow.up.left.and.arrow.down.right") { onOpenWordFocus() }
                Button("Share Lyrics", systemImage: "square.and.arrow.up") { shareLyrics() }
                    .disabled(cues.isEmpty)
                if isReAligning == false {
                    Divider()
                    // With YouTube on, Replace Audio opens a submenu of sources; otherwise a file is the only one.
                    if ReleaseFlags.youTubeVideo {
                        Menu("Replace Audio", systemImage: "arrow.triangle.2.circlepath") {
                            Button("Audio File…", systemImage: "waveform") { onReplaceAudio() }
                            Button("YouTube Link…", systemImage: "play.rectangle") { onAddYouTube() }
                            if ReleaseFlags.youTubeSearch {
                                Button("Search YouTube…", systemImage: "magnifyingglass") { onSearchYouTube() }
                            }
                        }
                    } else {
                        Button("Replace Audio…", systemImage: "arrow.triangle.2.circlepath") { onReplaceAudio() }
                    }
                    if youTubeVideoID != nil {
                        Button("Remove Video", systemImage: "play.slash") { onRemoveYouTube() }
                    }
                    Button("Remove Audio", systemImage: "trash", role: .destructive) {
                        isShowingRemoveAudioConfirm = true
                    }
                }
            } label: {
                barIcon("ellipsis")
            }
            .accessibilityLabel("More")
            .confirmationDialog("Remove this note's audio?", isPresented: $isShowingRemoveAudioConfirm, titleVisibility: .visible) {
                Button("Remove Audio", role: .destructive) { onRemoveAudio() }
            }

            Button {
                isShowingSettingsPopup = true
            } label: {
                barIcon("gearshape")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Lyrics Settings")
            .popover(isPresented: $isShowingSettingsPopup) {
                settingsPopup
                    .presentationCompactAdaptation(.popover)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.18))
    }

    // Hands the song's lyrics, with furigana and the translations shown on screen, to the share sheet
    // (LyricsExportText): to save, print or send.
    private func shareLyrics() {
        let text = LyricsExportText.make(
            cues: cues,
            cueRanges: highlightRanges,
            noteText: noteText,
            furigana: furiganaBySegmentLocation,
            furiganaLength: furiganaLengthBySegmentLocation,
            translation: { displayedTranslation(for: $0) }
        )
        guard text.isEmpty == false,
              let root = UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController })
                .first else { return }
        // The sheet goes on whatever is showing on top (the lyrics view may itself be presented).
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        // iPad shows the sheet as a popover, which needs an anchor.
        activity.popoverPresentationController?.sourceView = top.view
        activity.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: 60, width: 1, height: 1)
        top.present(activity, animated: true)
    }

    // A secondary top-bar button face: one 28 pt circle so every icon in the bar is the same size.
    // `tint` marks an active state (looping, recording).
    func barIcon(_ systemName: String, tint: Color = .secondary) -> some View {
        Image(systemName: systemName)
            .scaledFont(size: 13, weight: .semibold)
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(tint.opacity(0.16))
            .clipShape(Circle())
    }
}
