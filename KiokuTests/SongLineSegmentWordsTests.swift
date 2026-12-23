import SwiftUI
import XCTest
@testable import Kioku

// Verifies the rows of an expanded breakdown card: a word listed twice in a line gets a row on each
// of its occurrences, each naming its own place in the word list, and a line with no rows never splits.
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

    // A repeated line whose words are all hidden has no rows, so opening it keeps the sentence on
    // screen instead of an empty split.
    func testLineWithoutRowsNeverSplits() {
        let pieces = [piece("運命", at: 0)]
        let destiny = SongWord(surface: "運命", sungRomaji: "", definition: "destiny")
        let cases: [(words: [SongWord], splits: Bool)] = [([], false), ([destiny], true)]
        for (words, splits) in cases {
            let view = SongLineSegmentsView(
                isExpanded: true,
                lineIndex: 32,
                pieces: pieces,
                rows: SongLineSegmentWords.rows(words: words, in: "運命", pieces: pieces),
                textSize: 28,
                furiganaGap: 0,
                playbackHighlightRange: nil,
                onTap: {},
                onWordTapped: { _ in },
                sentence: { EmptyView() }
            )
            XCTAssertEqual(view.isExpanded, splits)
        }
    }
}
