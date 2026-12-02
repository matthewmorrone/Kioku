import SwiftUI

extension ContentView {
    // Debug builds only: with the launch argument `-KiokuAutoTabCycle`, steps through Notes, Words,
    // Learn and Read on a timer so a profiler trace of tab switching can be recorded without anyone
    // touching the device. Does nothing in release builds or without the argument.
    func startAutoTabCycleIfRequested() {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-KiokuAutoTabCycle") else { return }
        Task { @MainActor in
            // Let startup settle before the first switch.
            try? await Task.sleep(for: .seconds(12))
            for _ in 0..<8 {
                for tab in [ContentTab.notes, .words, .learn, .read] {
                    selectedTab = tab
                    try? await Task.sleep(for: .seconds(1.2))
                }
            }
        }
        #endif
    }
}
