import Foundation

// UI tests that need a particular note (the App Store screenshot run wants さくら さくら) pass its
// title and text as KIOKU_UITEST_NOTE_TITLE / KIOKU_UITEST_NOTE_TEXT; typing Japanese through
// XCUITest is too slow and flaky to build it in the editor. Debug builds and UI-test launches only.
@MainActor
enum UITestNoteSeeder {
    static let titleKey = "KIOKU_UITEST_NOTE_TITLE"
    static let textKey = "KIOKU_UITEST_NOTE_TEXT"

    // Adds the note the launch environment names, once: upsertNote matches an existing note by its
    // text, so a relaunch in the same run updates it rather than adding a second copy. Returns the
    // note's id so the caller can open it.
    static func seedIfRequested(into store: NotesStore) -> UUID? {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard UITestDictionaryInstaller.isUITestLaunch,
              let title = environment[titleKey],
              let text = environment[textKey] else { return nil }
        return store.upsertNote(id: nil, title: title, content: text, segments: nil)
        #else
        return nil
        #endif
    }
}
