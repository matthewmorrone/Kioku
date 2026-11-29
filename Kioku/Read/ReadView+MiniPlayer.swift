import SwiftUI

// The minimized "now playing" control: takes over the title row's lyrics (♪) button slot
// (ReadView+TitleView.swift) once a note's audio has actually started and the full-screen
// lyrics overlay (LyricsView) is dismissed — otherwise pausing, resuming, or seeing where
// playback is means reopening the whole karaoke view. The ♪ button reopens it, and its hold menu
// picks the view (the same menu as the plain ♪); press and hold on play/pause stops playback and
// puts the plain ♪ button back.
extension ReadView {
    // Playing-but-hidden, or paused mid-track but hidden — either way there's something to
    // resume/scrub. An attachment that's never been started (currentTimeMs still 0) has nothing
    // to show yet, so the title row keeps its normal buttons until playback actually begins.
    var isShowingLyricsMiniPlayer: Bool {
        audioPlayback.activeAudioAttachmentID != nil
            && audioPlayback.isShowingLyricsView == false
            && audioPlayback.hasPlaybackProgress
    }

    // Press and hold on the mini player's play button: ends playback. Stopping rewinds to the
    // start, so isShowingLyricsMiniPlayer turns false and the title row gets its ♪ button back.
    // Not on the scrubber, whose drag a long-press menu would fight.
    @ViewBuilder
    var lyricsMiniPlayerStopMenu: some View {
        Button(role: .destructive) {
            audioPlayback.audioController.stop()
        } label: {
            Label("Stop Playback", systemImage: "xmark")
        }
    }

    var lyricsMiniPlayerInlineControl: some View {
        HStack(spacing: 8) {
            Button {
                if audioPlayback.audioController.isPlaying {
                    audioPlayback.audioController.pause()
                } else {
                    audioPlayback.audioController.play()
                }
            } label: {
                Image(systemName: audioPlayback.audioController.isPlaying ? "pause.fill" : "play.fill")
                    .scaledFont(size: titleButtonIconSize - 2, weight: .semibold)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: titleControlSize == .large ? 36 : 20, height: titleButtonSide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(audioPlayback.audioController.isPlaying ? "Pause" : "Play")
            .contextMenu { lyricsMiniPlayerStopMenu }

            // The slider itself keeps its own drag gesture for scrubbing (a tap-to-reopen layered
            // on top of it would fight that), so reopening the full view is a separate small
            // target rather than the whole scrubber.
            LyricsScrubber(
                controller: audioPlayback.audioController,
                isScrubbing: $isMiniPlayerScrubbing,
                showsTimes: titleControlSize == .small
            )

            // Same glyph as titleLyricsButton (music.note) rather than a chevron — this is still
            // the lyrics control, just minimized, so tapping it to bring back the full view reads
            // as "the same button, restored" instead of an unrelated disclosure affordance.
            Button {
                audioPlayback.isShowingLyricsView = true
            } label: {
                Image(systemName: "music.note")
                    .scaledFont(size: titleButtonIconSize - 2, weight: .semibold)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: titleControlSize == .large ? 36 : 20, height: titleButtonSide)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reopen lyrics")
            .contextMenu { lyricsDestinationMenu }
        }
        .padding(.horizontal, 10)
        .frame(height: titleButtonSide)
        .background(Capsule().fill(ReadToggleAppearance.background))
    }
}
