import XCTest
@testable import Kioku

// Pins the tours' saved keys and what each tour covers.
@MainActor
final class TourCatalogTests: XCTestCase {
    // A renamed key would replay a tour for everyone who has already seen it.
    func testSeenKeys() {
        XCTAssertEqual(TourID.allCases.map(TourCatalog.seenKey(for:)), [
            "kioku.tour.seen.read", "kioku.tour.seen.notes", "kioku.tour.seen.words",
            "kioku.tour.seen.learn", "kioku.tour.seen.noteLearn",
        ])
    }

    // Every tour has something to say, and points at each control once.
    func testEveryTourHasDistinctSteps() {
        for tour in TourID.allCases {
            let targets = TourCatalog.steps(for: tour).map(\.target)
            XCTAssertFalse(targets.isEmpty, "\(tour)")
            XCTAssertEqual(Set(targets).count, targets.count, "\(tour)")
        }
    }
}
