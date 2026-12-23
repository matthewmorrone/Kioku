import XCTest
@testable import Kioku

// Verifies the rows of an expanded breakdown card: a word listed twice in a line gets a row on each
// of its occurrences, each naming its own place in the word list.
@MainActor
final class SongLineSegmentWordsTests: XCTestCase {
    // Builds a segment piece for `text` at a UTF-16 location in the line, without readings.
    private func piece(_ text: String, at location: Int) -> SongLineSegmentPiece {
        SongLineSegmentPiece(location: location, cache: LineFuriganaCache(
            sourceText: text,
            segmentationRanges: [text.startIndex..<text.endIndex],
            furiganaBySegmentLocation: [:],
            furiganaLengthBySegmentLocation: [:]
        ))
    }

    // 飛び永遠飛び: the second 飛び's row sits on the second occurrence and has a scroll id of its own.
    func testRepeatedWordRowsKeepTheirOwnPlace() {
        let fly = SongWord(surface: "飛び", sungRomaji: "", definition: "fly or leap")
        let eternity = SongWord(surface: "永遠", sungRomaji: "", definition: "eternity")
        let rows = SongLineSegmentWords.rows(
            words: [fly, eternity, fly],
            in: "飛び永遠飛び",
            pieces: [piece("飛び", at: 0), piece("永遠", at: 2), piece("飛び", at: 4)]
        )
        XCTAssertEqual(rows.map(\.pieceLocations), [[0], [2], [4]])
        XCTAssertEqual(rows.map(\.wordIndices), [[0], [1], [2]])
        let ids = rows.flatMap(\.wordIndices).map { SongLineCard.wordRowID(lineIndex: 1, wordIndex: $0) }
        XCTAssertEqual(Set(ids).count, 3)
    }
}
