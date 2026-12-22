import XCTest
@testable import Kioku

// Pins that Multiple Choice never offers a second right answer among the wrong ones.
@MainActor
final class MultipleChoiceQuestionBuilderTests: XCTestCase {
    private let builder = MultipleChoiceQuestionBuilder(lexicon: nil, directionStats: { _ in [:] })

    // A word to be asked about, as LearnWordPool resolves it.
    private func item(kanji: String, kana: String, acceptedKana: [String], glosses: [String]) -> StudyItem {
        StudyItem(
            word: SavedWord(canonicalEntryID: 1, surface: kanji), surface: kanji, kanji: nil, kana: kana,
            english: glosses[0], glosses: glosses, hasKanjiForm: true, wordClass: .noun,
            entryGlosses: glosses, acceptedKana: acceptedKana
        )
    }

    // A noun in the dictionary-wide pool, written in `text` and meaning `gloss`.
    private func candidate(_ text: String, meaning gloss: String) -> DistractorCandidate {
        DistractorCandidate(text: text, wordClass: .noun, meaningStems: MeaningWords.stems(of: [gloss]))
    }

    // The options offered for the question answered in `field`.
    private func options(for item: StudyItem, answering field: StudyField, pool: [DistractorCandidate]) throws -> [String] {
        let cards = builder.cards(
            from: [item], selection: .all,
            dictionaryDistractorPool: [.kana: field == .kana ? pool : [candidate("やま", meaning: "mountain")],
                                       .meaning: field == .meaning ? pool : [candidate("mountain", meaning: "mountain")]]
        )
        return try XCTUnwrap(cards.first?.first { $0.answerField == field }).options
    }

    // 刃 is not asked against other words for bladed things.
    func testMeaningOptionsLeaveOutNearSynonyms() throws {
        let blade = item(kanji: "刃", kana: "やいば", acceptedKana: ["やいば"], glosses: ["edge (of a knife or sword)", "blade"])
        let pool = ["edged tool", "kitchen knife", "sword (esp. a large, double-edged one)", "tusk", "saw", "axe"]
            .map { candidate($0, meaning: $0) }
        XCTAssertEqual(
            Set(try options(for: blade, answering: .meaning, pool: pool)),
            ["edge (of a knife or sword)", "tusk", "saw", "axe"]
        )
    }

    // A word read the way its note reads it isn't asked against its own dictionary reading, nor against
    // the reading of a word that means the same.
    func testReadingOptionsLeaveOutTheWordsOtherReadings() throws {
        let sky = item(kanji: "宙", kana: "そら", acceptedKana: ["ちゅう"], glosses: ["space", "air"])
        let pool = [
            candidate("ちゅう", meaning: "middle"), candidate("くうかん", meaning: "space"),
            candidate("かわ", meaning: "river"), candidate("もり", meaning: "forest"), candidate("いけ", meaning: "pond"),
        ]
        XCTAssertEqual(
            Set(try options(for: sky, answering: .kana, pool: pool)), ["そら", "かわ", "もり", "いけ"]
        )
    }
}
