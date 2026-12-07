import XCTest
@testable import Kioku

// Pins how WordNet links name the relation between a word and a neighbour.
final class WordNetClassifierTests: XCTestCase {
    // A tiny hierarchy: 1 dog under 3 canine under 4 animal, 2 wolf under 3; 5 and 6 are opposites.
    private let links: [Int: [WordNetLink]] = [
        1: [WordNetLink(relation: "hypernym", target: 3)],
        2: [WordNetLink(relation: "hypernym", target: 3)],
        3: [WordNetLink(relation: "hypernym", target: 4), WordNetLink(relation: "hyponym", target: 1)],
        5: [WordNetLink(relation: "antonym", target: 6)],
    ]

    // Shorthand for classifying two single-meaning words.
    private func relation(_ word: Int, _ neighbor: Int) -> WordRelation? {
        WordNetClassifier.relation(word: [word], neighbor: [neighbor], links: links)
    }

    // Each kind of connection gets its own name, read as what the neighbour is to the word.
    func testRelations() {
        XCTAssertEqual(relation(1, 1), .synonym)
        XCTAssertEqual(relation(3, 1), .narrower)
        XCTAssertEqual(relation(1, 3), .broader)
        XCTAssertEqual(relation(1, 2), .sibling)
        XCTAssertEqual(relation(1, 4), .broader)
        XCTAssertEqual(relation(4, 1), .narrower)
        XCTAssertEqual(relation(5, 6), .opposite)
        XCTAssertNil(relation(1, 5))
    }
}
