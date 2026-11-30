import Foundation

// Compile-time switches for features that may need to ship dark. Flip one to false to remove that
// feature from every screen without touching its code; stored data is kept so flipping it back on
// restores everything.
enum ReleaseFlags {
    // Master switch for everything YouTube. Off hides every piece below, whatever its own switch says,
    // and leaves saved video ids on their notes without ever showing them.
    static let youTube = false

    // The YouTube pieces, each built on the ones above it.
    // A note with audio takes a pasted link; its video plays muted behind Read and the lyrics, black
    // bars cropped. Includes Remove Video.
    static let youTubeVideo = youTube && true
    // The lyrics view's video layout: the line card over the full video, fill/fit, and its toggle.
    static let youTubeVideoLayout = youTubeVideo && true
    // Search YouTube… beside the link entry.
    static let youTubeSearch = youTubeVideo && true
    // The video's audio as the note's audio: for a note without any, and as the replace-or-keep
    // choice on a note that has some.
    static let youTubeAudio = youTubeVideo && true
    // An empty note is offered the uploader's Japanese captions as its text.
    static let youTubeCaptions = youTubeAudio && true
    // New from YouTube in the Notes import menu.
    static let youTubeNewNote = youTubeSearch && youTubeAudio && true
}
