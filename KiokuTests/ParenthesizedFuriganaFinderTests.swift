import XCTest
@testable import Kioku

// Which parenthesised kana count as a reading, and which characters each belongs to. The words and
// dictionary readings are given by each test, standing in for the segmenter and dictionary, so these
// pin the matching rules and not the dictionary's contents.
@MainActor
final class ParenthesizedFuriganaFinderTests: XCTestCase {

    // Finds in `text`, whose lines split into `words` once the readings are taken out.
    private func finds(in text: String, words: [String], readings: [String: [String]] = [:]) -> [ParenthesizedFurigana] {
        ParenthesizedFuriganaFinder(
            words: { line in line == words.joined() ? words : [line] },
            readings: { readings[$0] ?? [] }
        ).finds(in: text)
    }

    // Half-width and full-width parentheses, and one of each, all count.
    func test_bothParenthesisWidths() {
        for text in ["刃(やいば)", "刃（やいば）", "刃（やいば)"] {
            let found = finds(in: text, words: ["刃"], readings: ["刃": ["は", "やいば"]])
            XCTAssertEqual(found.map(\.runs), [[ParenthesizedFuriganaRun(location: 0, length: 1, reading: "やいば")]], text)
            XCTAssertEqual(found.map(\.removals), [[NSRange(location: 1, length: 5)]], text)
            XCTAssertEqual(found.map(\.isListed), [true], text)
        }
    }

    // After the whole word, the reading's okurigana stays off the kanji.
    func test_okuriganaInsideTheReading() {
        let found = finds(in: "食べる（たべる）", words: ["食べる"], readings: ["食べる": ["たべる"]])
        XCTAssertEqual(found.first?.runs, [ParenthesizedFuriganaRun(location: 0, length: 1, reading: "た")])
        XCTAssertEqual(found.first?.markup, "食[た]べる")
    }

    // Between the kanji and its okurigana, the word is seen whole and the reading is the kanji's.
    func test_parenthesesBeforeTheOkurigana() {
        let found = finds(in: "食(た)べる", words: ["食べる"], readings: ["食べる": ["たべる"]])
        XCTAssertEqual(found.first?.runs, [ParenthesizedFuriganaRun(location: 0, length: 1, reading: "た")])
        XCTAssertEqual(found.first?.isListed, true)
    }

    // Two readings in one word go to their own kanji, at their places in the original text.
    func test_severalReadingsInOneWord() {
        let found = finds(in: "取（と）り戻（もど）す", words: ["取り戻す"], readings: ["取り戻す": ["とりもどす"]])
        XCTAssertEqual(found.map(\.runs), [
            [ParenthesizedFuriganaRun(location: 0, length: 1, reading: "と")],
            [ParenthesizedFuriganaRun(location: 5, length: 1, reading: "もど")],
        ])
        XCTAssertEqual(found.map(\.isListed), [true, true])
    }

    // Several words with readings on one line are separate finds.
    func test_severalFindsInOneLine() {
        let found = finds(
            in: "僕(ぼく)の刃(やいば)", words: ["僕", "の", "刃"], readings: ["僕": ["ぼく"], "刃": ["やいば"]]
        )
        XCTAssertEqual(found.map(\.runs), [
            [ParenthesizedFuriganaRun(location: 0, length: 1, reading: "ぼく")],
            [ParenthesizedFuriganaRun(location: 6, length: 1, reading: "やいば")],
        ])
    }

    // A reading per kanji becomes one reading over the whole word, removing every pair.
    func test_readingPerKanjiIsJoined() {
        let found = finds(in: "漢(かん)字(じ)", words: ["漢字"], readings: ["漢字": ["かんじ"]])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.runs, [ParenthesizedFuriganaRun(location: 0, length: 2, reading: "かんじ")])
        XCTAssertEqual(found.first?.removals, [NSRange(location: 1, length: 4), NSRange(location: 6, length: 3)])
    }

    // A reading that covers several words is split over them.
    func test_readingAcrossWords() {
        let found = finds(in: "大人達（おとなたち）", words: ["大人", "達"], readings: ["大人": ["おとな"], "達": ["たち"]])
        XCTAssertEqual(found.first?.runs, [
            ParenthesizedFuriganaRun(location: 0, length: 2, reading: "おとな"),
            ParenthesizedFuriganaRun(location: 2, length: 1, reading: "たち"),
        ])
        XCTAssertEqual(found.first?.isListed, true)
    }

    // The last of several words may take a reading no entry lists, what the others leave over.
    func test_readingAcrossWordsWithVoicing() {
        let found = finds(in: "紅蓮華（ぐれんげ）", words: ["紅蓮", "華"], readings: ["紅蓮": ["ぐれん"], "華": ["はな"]])
        XCTAssertEqual(found.first?.runs.map(\.reading), ["ぐれん", "げ"])
        XCTAssertEqual(found.first?.isListed, false)
    }

    // The writer's own reading is offered, but marked as not the dictionary's.
    func test_unlistedReadingIsMarked() {
        let found = finds(in: "運命（さだめ）", words: ["運命"], readings: ["運命": ["うんめい"]])
        XCTAssertEqual(found.first?.runs, [ParenthesizedFuriganaRun(location: 0, length: 2, reading: "さだめ")])
        XCTAssertEqual(found.first?.isListed, false)
    }

    // Katakana for a hiragana reading is still the dictionary's reading, kept as written.
    func test_katakanaReading() {
        let found = finds(in: "刃（ヤイバ）", words: ["刃"], readings: ["刃": ["やいば"]])
        XCTAssertEqual(found.first?.runs.first?.reading, "ヤイバ")
        XCTAssertEqual(found.first?.isListed, true)
    }

    // Parentheses that aren't a reading are left alone: backing vocals, notes, kanji inside, no kanji
    // before, a space or line start before, a sung echo that can't fit the word.
    func test_otherParenthesesAreLeftAlone() {
        XCTAssertTrue(finds(in: "刃（剣）", words: ["刃（剣）"]).isEmpty)
        XCTAssertTrue(finds(in: "刃 (やいば)", words: ["刃 (やいば)"]).isEmpty)
        XCTAssertTrue(finds(in: "(やいば)刃", words: ["(やいば)刃"]).isEmpty)
        XCTAssertTrue(finds(in: "刃（yaiba）", words: ["刃（yaiba）"]).isEmpty)
        XCTAssertTrue(finds(in: "きらきら（ひかる）", words: ["きらきら"]).isEmpty)
        XCTAssertTrue(finds(in: "愛してる（ラララ）", words: ["愛してる"], readings: ["愛してる": ["あいしてる"]]).isEmpty)
        XCTAssertTrue(finds(in: "空（そらをみあげていた）", words: ["空"], readings: ["空": ["そら"]]).isEmpty)
        XCTAssertTrue(finds(in: "刃\n(やいば)", words: ["刃"]).isEmpty)
    }

    // A number read together with its counter isn't given to the counter alone.
    func test_counterAfterNumberNeedsAListedReading() {
        XCTAssertTrue(finds(in: "3人（さんにん）", words: ["3", "人"], readings: ["人": ["ひと"]]).isEmpty)
    }

    // Offsets on a later line count from the start of the text, in UTF-16.
    func test_offsetsOnLaterLines() {
        let found = finds(in: "🗡\n刃（やいば）", words: ["刃"], readings: ["刃": ["やいば"]])
        XCTAssertEqual(found.first?.runs.first?.location, 3)
        XCTAssertEqual(found.first?.removals, [NSRange(location: 4, length: 5)])
    }
}
