import XCTest
@testable import Kioku

// Pins the per-note reading position: saved per note, cleared by returning to the top.
final class ReadingPositionStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "ReadingPositionStoreTests")
        defaults.removePersistentDomain(forName: "ReadingPositionStoreTests")
    }

    // Each note keeps its own place.
    func testPositionsArePerNote() {
        let first = UUID(), second = UUID()
        ReadingPositionStore.setLocation(120, for: first, in: defaults)
        ReadingPositionStore.setLocation(40, for: second, in: defaults)
        XCTAssertEqual(ReadingPositionStore.location(for: first, in: defaults), 120)
        XCTAssertEqual(ReadingPositionStore.location(for: second, in: defaults), 40)
    }

    // Scrolling back to the top forgets the place.
    func testTopClearsThePosition() {
        let note = UUID()
        ReadingPositionStore.setLocation(120, for: note, in: defaults)
        ReadingPositionStore.setLocation(0, for: note, in: defaults)
        XCTAssertNil(ReadingPositionStore.location(for: note, in: defaults))
    }
}
