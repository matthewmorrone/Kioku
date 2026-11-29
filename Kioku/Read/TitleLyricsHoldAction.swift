import SwiftUI

// The views the ♪'s hold menu opens a note's song in.
enum LyricsDestination {
    case lyrics
    case video
    case wordByWord
}

// What pressing and holding the Read title's ♪ does. With audio attached it opens a menu of the views
// to play the song in (`menu`); with none yet there is nothing to play, so the hold runs `onHoldWithoutMenu`.
struct TitleLyricsHoldAction<MenuContent: View>: ViewModifier {
    let showsMenu: Bool
    @ViewBuilder let menu: () -> MenuContent
    let onHoldWithoutMenu: () -> Void

    // Attaches the hold menu or the plain hold gesture; the two can't share one view, as the menu's
    // own hold would swallow the gesture.
    func body(content: Content) -> some View {
        if showsMenu {
            content.contextMenu { menu() }
        } else {
            content.onLongPressGesture(minimumDuration: 0.35) { onHoldWithoutMenu() }
        }
    }
}
