import XCTest
@testable import Kioku

// Pins when two entries' English counts as nearly the same meaning, which keeps one from being offered
// as a wrong answer to the other.
final class MeaningWordsTests: XCTestCase {
    // Whether two sets of glosses share a content word.
    private func overlap(_ lhs: [String], _ rhs: [String]) -> Bool {
        MeaningWords.stems(of: lhs).isDisjoint(with: MeaningWords.stems(of: rhs)) == false
    }

    // 刃 against the three words it was once quizzed against, and three fair ones.
    func testWordsForNearlyTheSameThingOverlap() {
        let blade = ["edge (of a knife or sword)", "blade", "prong (of an electrical plug)"]
        XCTAssertTrue(overlap(blade, ["edged tool", "cutlery"]))
        XCTAssertTrue(overlap(blade, ["kitchen knife"]))
        XCTAssertTrue(overlap(blade, ["sword (esp. a large, double-edged one)"]))
        XCTAssertFalse(overlap(blade, ["tusk", "fang"]))
        XCTAssertFalse(overlap(blade, ["saw"]))
        XCTAssertFalse(overlap(blade, ["axe", "hatchet"]))
    }

    // Forms of one word meet, whichever ending each has.
    func testFormsOfOneWordMeet() {
        for (one, other) in [
            ("edge", "edged"), ("memory", "memories"), ("proper", "properly"), ("sure", "surely"),
            ("to cut", "cutting"), ("dark", "darkness"), ("to discover", "discovered"),
        ] {
            XCTAssertTrue(overlap([one], [other]), "\(one) / \(other)")
        }
    }

    // The words glosses are built with aren't a shared meaning.
    func testGrammarWordsDoNotCount() {
        XCTAssertFalse(overlap(["to become thin"], ["to become angry"]))
        XCTAssertFalse(overlap(["the state of being alone"], ["the state of the sea"]))
        XCTAssertTrue(MeaningWords.stems(of: ["to be", "one", "(something)"]).isEmpty)
    }
}
