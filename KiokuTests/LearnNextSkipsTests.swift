import XCTest
@testable import Kioku

// Pins the Learn Next skip list: a skip holds for a week, then the word comes back.
@MainActor
final class LearnNextSkipsTests: XCTestCase {
    // A fresh defaults suite per test so nothing leaks into .standard.
    private func makeDefaults() -> UserDefaults {
        let name = "LearnNextSkipsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    // A skipped word is active now and expires after the window.
    func testSkipExpiresAfterWindow() {
        let defaults = makeDefaults()
        let start = Date(timeIntervalSince1970: 1_000_000)
        LearnNextSkips.skip(42, defaults: defaults, now: start)
        XCTAssertEqual(LearnNextSkips.activeIDs(defaults: defaults, now: start.addingTimeInterval(60)), [42])
        XCTAssertTrue(LearnNextSkips.activeIDs(defaults: defaults, now: start.addingTimeInterval(LearnNextSkips.window + 1)).isEmpty)
    }

    // Several skips accumulate.
    func testSkipsAccumulate() {
        let defaults = makeDefaults()
        let start = Date(timeIntervalSince1970: 1_000_000)
        LearnNextSkips.skip(1, defaults: defaults, now: start)
        LearnNextSkips.skip(2, defaults: defaults, now: start)
        XCTAssertEqual(LearnNextSkips.activeIDs(defaults: defaults, now: start), [1, 2])
    }
}
