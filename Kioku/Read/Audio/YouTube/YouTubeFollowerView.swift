import SwiftUI

// The muted YouTube video shown full-screen behind the lyrics. Layout: one video surface cropped to
// fill its container (or shown whole, per the fit setting, over a blurred still of its own picture),
// following the song's playback, or a one-line notice when it can't be embedded.
// The song's own audio file stays the clock; this view only forwards its play state and position.
struct YouTubeFollowerView: View {
    @ObservedObject var audio: AudioPlaybackController
    @StateObject private var player: YouTubePlayerController
    // The fit/fill choice made in the video layout: true shows the whole video letterboxed.
    @AppStorage(YouTubeFollowerView.fitsScreenKey) private var prefersFit = false
    // True only where that choice applies (the video layout); everywhere else the video fills.
    private let allowsFit: Bool
    // Whether the video is shown whole right now.
    private var fitsScreen: Bool { allowsFit && prefersFit }


    static let fitsScreenKey = "youtubeVideoFitsScreen"

    // Creates the player for `videoID`, following `audio`. The controller is built inside the
    // autoclosure so SwiftUI creates it once; building it outside would spawn a new web view (and a
    // page reload) on every refresh of the parent.
    init(videoID: String, audio: AudioPlaybackController, allowsFit: Bool = false) {
        self.allowsFit = allowsFit
        self.audio = audio
        _player = StateObject(wrappedValue: YouTubePlayerController(videoID: videoID))
    }

    // Full-bleed video behind the lyrics (cropped to fill, like a lyric-video backdrop), or a small
    // notice when YouTube refuses to play it inline.
    var body: some View {
        ZStack {
            // A fitted video leaves room around it; a blurred still of its own picture fills it. The
            // still comes from the one player's page (ambientFrame), so the fill keeps pace with the picture.
            if fitsScreen && player.errorCode == nil, let frame = player.ambientFrame {
                Color.black.overlay {
                    Image(uiImage: frame)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 30)
                        .overlay(Color.black.opacity(0.3))
                }
                .clipped()
                .animation(.linear(duration: 0.2), value: frame)
            }
            videoLayer
        }
        .clipped()
        .onChange(of: fitsScreen, initial: true) { _, fits in player.collectsAmbientFrames = fits }
    }

    // The video surface itself, cropped to fill or fitted whole, with the sync hooks.
    private var videoLayer: some View {
        GeometryReader { geo in
            if let code = player.errorCode {
                Text(code == 101 || code == 150 ? "This video's owner doesn't allow embedding." : "The video couldn't be played (error \(code)).")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                    .padding(.top, 60)
            } else {
                // The page letterboxes a 16:9 video inside its frame, so the frame is widened to
                // the video's shape and centred; the overflow is clipped, which crops it to fill.
                // Fit mode skips the widening so the whole picture shows inside the screen.
                let fits = fitsScreen
                // Fit mode sizes the surface to exactly the video's shape, so the page's own black
                // letterbox bars don't exist and the blurred copy behind shows above and below.
                let width = fits ? min(geo.size.width, geo.size.height * 16.0 / 9.0) : max(geo.size.width, geo.size.height * 16.0 / 9.0)
                let frameHeight = fits ? width * 9.0 / 16.0 : max(geo.size.height, width * 9.0 / 16.0)
                let crop = cropFit(bars: player.bars, frame: CGSize(width: width, height: frameHeight), container: geo.size, fits: fits)
                YouTubePlayerView(controller: player)
                    .frame(width: width, height: frameHeight)
                    .scaleEffect(crop.scale)
                    .offset(x: crop.offset.width, y: crop.offset.height)
                    .frame(width: crop.window.width, height: crop.window.height)
                    .clipped()
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .onChange(of: audio.isPlaying) { _, _ in syncVideo() }
        // A jump between lines moves the audio's position far more than one playback tick does. The
        // page's own position report only arrives twice a second, so a jump (or any scrub while
        // paused) is forwarded here at once and the video seeks with the audio.
        .onChange(of: audio.currentTimeMs) { old, new in
            if audio.isPlaying == false || abs(new - old) > 700 { syncVideo() }
        }
        .onChange(of: player.isReady) { _, _ in syncVideo() }
        .onAppear {
            player.audioState = { [weak audio] in
                guard let audio else { return (false, 0, 0) }
                return (audio.isPlaying, Double(audio.currentTimeMs) / 1000, audio.duration)
            }
            syncVideo()
        }
        .onDisappear { player.teardown() }
    }

    // How to zoom the player past the video's own black borders: the scale, the shift that recentres
    // the picture, and the window it is shown through. Fill mode covers the container with the
    // picture; fit mode shows the whole picture at its own shape inside the container.
    private func cropFit(bars: YouTubeVideoBars, frame: CGSize, container: CGSize, fits: Bool) -> (scale: CGFloat, offset: CGSize, window: CGSize) {
        guard bars.isNone == false else { return (1, .zero, fits ? frame : container) }
        let content = bars.content
        let contentSize = CGSize(width: frame.width * content.width, height: frame.height * content.height)
        let window: CGSize
        if fits {
            let ratio = min(container.width / contentSize.width, container.height / contentSize.height)
            window = CGSize(width: contentSize.width * ratio, height: contentSize.height * ratio)
        } else {
            window = container
        }
        let scale = max(window.width / contentSize.width, window.height / contentSize.height)
        // The picture's centre sits off the frame's centre by this much; shifting back by it (scaled) recentres it.
        let shiftX = (content.midX - 0.5) * frame.width * scale
        let shiftY = (content.midY - 0.5) * frame.height * scale
        return (scale, CGSize(width: -shiftX, height: -shiftY), window)
    }

    // Asks the video follower to re-check itself against the audio.
    private func syncVideo() {
        player.sync()
    }
}
