import XCTest
@testable import Kioku

// Pins IndexedRubyApplier: the token index's readings replace the resolver's where they overlap,
// join the segments a run crosses, and leave the rest of the sentence alone.
final class IndexedRubyApplierTests: XCTestCase {
    // 兵士たちは: the resolver cut 兵士 in two and read each half alone (つわもの, さむらい); the index's
    // single run へいし replaces both and the two segments become one.
    func testIndexedRunReplacesCompoundCutByTheResolver() {
        let applied = IndexedRubyApplier.apply(
            [IndexedRuby(location: 0, length: 2, reading: "へいし")],
            byLocation: [0: "つわもの", 1: "さむらい"],
            lengthByLocation: [0: 1, 1: 1],
            segments: [NSRange(location: 0, length: 1), NSRange(location: 1, length: 1), NSRange(location: 2, length: 3)]
        )
        XCTAssertEqual(applied.byLocation, [0: "へいし"])
        XCTAssertEqual(applied.lengthByLocation, [0: 2])
        XCTAssertEqual(applied.segments, [NSRange(location: 0, length: 2), NSRange(location: 2, length: 3)])
    }

    // Ruby the index has no run for stays as the resolver made it.
    func testResolverRubyOutsideIndexedRunsIsKept() {
        let applied = IndexedRubyApplier.apply(
            [IndexedRuby(location: 0, length: 2, reading: "へいし")],
            byLocation: [0: "つわもの", 1: "さむらい", 6: "あし"],
            lengthByLocation: [0: 1, 1: 1, 6: 1],
            segments: [NSRange(location: 0, length: 2), NSRange(location: 6, length: 2)]
        )
        XCTAssertEqual(applied.byLocation, [0: "へいし", 6: "あし"])
        XCTAssertEqual(applied.segments, [NSRange(location: 0, length: 2), NSRange(location: 6, length: 2)])
    }

    // No indexed runs: nothing changes.
    func testWithoutIndexedRubyTheResolversIsUntouched() {
        let applied = IndexedRubyApplier.apply(
            [],
            byLocation: [0: "せわ"],
            lengthByLocation: [0: 2],
            segments: [NSRange(location: 0, length: 2)]
        )
        XCTAssertEqual(applied.byLocation, [0: "せわ"])
        XCTAssertEqual(applied.lengthByLocation, [0: 2])
    }

    // The index read 奈良 but not 県 of the resolver's single ruby ならけん over 奈良県: replacing it
    // would leave 県 bare, so the resolver's ruby stays.
    func testPartialCoverageKeepsTheResolversRuby() {
        let applied = IndexedRubyApplier.apply(
            [IndexedRuby(location: 0, length: 2, reading: "なら")],
            byLocation: [0: "ならけん"],
            lengthByLocation: [0: 3],
            segments: [NSRange(location: 0, length: 3)]
        )
        XCTAssertEqual(applied.byLocation, [0: "ならけん"])
        XCTAssertEqual(applied.lengthByLocation, [0: 3])
    }

    // When the index reads both 奈良 and 県, together they cover the resolver's ruby and replace it
    // with one ruby each.
    func testRunsThatTogetherCoverTheResolversRubyReplaceIt() {
        let applied = IndexedRubyApplier.apply(
            [IndexedRuby(location: 0, length: 2, reading: "なら"), IndexedRuby(location: 2, length: 1, reading: "けん")],
            byLocation: [0: "ならけん"],
            lengthByLocation: [0: 3],
            segments: [NSRange(location: 0, length: 3)]
        )
        XCTAssertEqual(applied.byLocation, [0: "なら", 2: "けん"])
        XCTAssertEqual(applied.lengthByLocation, [0: 2, 2: 1])
    }

    // A word the resolver gave no ruby at all (お読み) takes the index's.
    func testRunWithNoResolverRubyIsAdded() {
        let applied = IndexedRubyApplier.apply(
            [IndexedRuby(location: 1, length: 1, reading: "よ")],
            byLocation: [:],
            lengthByLocation: [:],
            segments: [NSRange(location: 0, length: 3)]
        )
        XCTAssertEqual(applied.byLocation, [1: "よ"])
    }
}
