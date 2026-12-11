import Foundation

// UI tests that need a particular note (the App Store screenshot run wants さくら さくら) pass its
// title and text as KIOKU_UITEST_NOTE_TITLE / KIOKU_UITEST_NOTE_TEXT; typing Japanese through
// XCUITest is too slow and flaky to build it in the editor. KIOKU_UITEST_AUDIO, when set, is a
// path on the Mac to a recording the note plays; the simulator reads it the same way it reads the
// dictionary. Debug builds and UI-test launches only.
@MainActor
enum UITestNoteSeeder {
    static let titleKey = "KIOKU_UITEST_NOTE_TITLE"
    static let textKey = "KIOKU_UITEST_NOTE_TEXT"
    static let audioKey = "KIOKU_UITEST_AUDIO"

    // Adds the note the launch environment names, once: upsertNote matches an existing note by its
    // text, so a relaunch in the same run updates it rather than adding a second copy. Attaches the
    // recording only when the note has none yet, so a relaunch doesn't orphan a copy of it. Returns
    // the note's id so the caller can open it.
    static func seedIfRequested(into store: NotesStore) -> UUID? {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard UITestDictionaryInstaller.isUITestLaunch,
              let title = environment[titleKey],
              let text = environment[textKey] else { return nil }
        let id = store.upsertNote(id: nil, title: title, content: text, segments: nil)
        if let audioPath = environment[audioKey], store.note(withID: id)?.audioAttachmentID == nil {
            attachAudio(at: URL(fileURLWithPath: audioPath), to: id, in: store)
        }
        return id
        #else
        return nil
        #endif
    }

    #if DEBUG
    // Copies the recording into the notes audio store and binds it to the note, the same two steps
    // an import takes. A failure is logged and leaves the note text-only, so the test shows that
    // instead of hanging on a missing lyric view.
    private static func attachAudio(at url: URL, to noteID: UUID, in store: NotesStore) {
        let attachmentID = UUID()
        do {
            _ = try NotesAudioStore.shared.saveAudio(from: url, attachmentID: attachmentID)
            store.updateAudioAttachment(id: noteID, attachmentID: attachmentID)
        } catch {
            AppLog.error(.storage, "[UITestNoteSeeder] could not store \(url.lastPathComponent) — \(error.localizedDescription)")
        }
    }
    #endif
}
