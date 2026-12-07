#if DEBUG
import SwiftUI

// Debug-only hook that lets a launch with KIOKU_WORD_TOUR set open word detail pages from the Words
// screen one after another (see WordPageTour). A normal launch returns immediately.
extension WordsView {
    // Runs the tour if this launch asked for one: presents each word's detail sheet through the same
    // state the Words list uses, so the page is the real one.
    func runWordPageTourIfRequested() async {
        guard let tour = WordPageTour() else { return }
        await tour.run(
            present: { entryID, surface in
                guard let word = detailWord(entryID: entryID, surfaceHint: surface) else { return false }
                selectedDetailWord = word
                return true
            },
            dismiss: { selectedDetailWord = nil }
        )
    }
}
#endif
