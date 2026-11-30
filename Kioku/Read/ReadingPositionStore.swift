import Foundation

// Where the reader stopped in each note, so reopening a long text resumes there. Stored as the
// UTF-16 offset of the first character at the top of the screen — a place in the text, never a
// scroll offset or other layout state — and kept apart from the note itself, which must not carry
// rendering state. An offset past the end of an edited note is clamped by the reader.
enum ReadingPositionStore {
    nonisolated private static let key = "read.resumeLocationByNote.v1"

    // The saved place in `noteID`, or nil when the note was last left at its top.
    nonisolated static func location(for noteID: UUID?, in defaults: UserDefaults = .standard) -> Int? {
        guard let noteID else { return nil }
        return (defaults.dictionary(forKey: key) as? [String: Int])?[noteID.uuidString]
    }

    // Records where the reader is in `noteID`; the top of the note (0) clears the entry.
    nonisolated static func setLocation(_ location: Int, for noteID: UUID?, in defaults: UserDefaults = .standard) {
        guard let noteID else { return }
        var positions = (defaults.dictionary(forKey: key) as? [String: Int]) ?? [:]
        let current = positions[noteID.uuidString]
        if location > 0 {
            guard current != location else { return }
            positions[noteID.uuidString] = location
        } else {
            guard current != nil else { return }
            positions.removeValue(forKey: noteID.uuidString)
        }
        defaults.set(positions, forKey: key)
    }
}
