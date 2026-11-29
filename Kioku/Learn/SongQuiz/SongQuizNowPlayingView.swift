import SwiftUI

// Renders the Song Quiz while the song plays between stops. Major sections: the line being sung
// (from the breakdown, matched to the playhead), and a pause/resume button. Observes the player
// directly so the line follows the playhead without republishing the whole session.
struct SongQuizNowPlayingView: View {
    @ObservedObject var player: AudioPlaybackController
    let session: SongQuizSession

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(systemName: "music.note")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(session.lineText(atMs: player.currentTimeMs) ?? " ")
                .font(.title2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .animation(.easeInOut(duration: 0.2), value: player.currentTimeMs / 500)
            Button {
                session.togglePause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title)
                    .frame(width: 64, height: 64)
                    .background(Color(.systemOrange).opacity(0.2), in: Circle())
                    .foregroundStyle(Color(.systemOrange))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}
