import AVFoundation
import XCTest
@testable import Kioku

// Verifies that starting another line replaces the one playing: the old line's sound and its pending
// timer both stop, instead of running on under the new line.
@MainActor
final class SongLiveListenControllerTests: XCTestCase {
    // Writes a silent audio file for the clip steps to play from.
    private func silentAudioFile(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let frames = AVAudioFrameCount(seconds * 8000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    // Skipping from a half-second clip to a long one: past the point where the first clip's timer
    // would have ended the line, the second line is still playing. The second clip is far longer than
    // the wait because the app launching alongside the tests can hold the main thread for seconds.
    func testSkippingEndsTheLineInProgress() async throws {
        let controller = SongLiveListenController()
        controller.configure(
            steps: [
                .clip(lineIndex: 1, startMs: 0, endMs: 500),
                .clip(lineIndex: 2, startMs: 500, endMs: 59_500)
            ],
            sourceAudioURL: try silentAudioFile(seconds: 60),
            originalByLineIndex: [1: "一", 2: "二"]
        )
        defer { controller.stop() }
        controller.playLine(1)
        if let error = controller.lastError { throw XCTSkip("Listen-along can't start here: \(error)") }
        XCTAssertEqual(controller.currentSegment?.lineIndex, 1)

        controller.playLine(2)
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(controller.isPlaying)
        XCTAssertEqual(controller.currentSegment?.lineIndex, 2)
    }
}
