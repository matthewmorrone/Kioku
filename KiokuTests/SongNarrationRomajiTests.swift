import XCTest
@testable import Kioku

// Verifies which words of an English gist, definition or note are taken as romaji and spoken as kana,
// and which stay English even though they could be spelled in kana.
@MainActor
final class SongNarrationRomajiTests: XCTestCase {
    // Checks each text against how it should be spoken.
    private func assertSpoken(_ cases: [(text: String, spoken: String)], line: UInt = #line) {
        for (text, spoken) in cases {
            XCTAssertEqual(SongNarrationRomaji.kana(in: text), spoken, line: line)
        }
    }

    // Romaji words and phrases become kana; the English around them doesn't change.
    func testRomajiBecomesKana() {
        assertSpoken([
            ("破片 is normally read hahen, but it is sung kakera here.", "破片 is normally read はへん, but it is sung かけら here."),
            ("te-form plus iru.", "て-form plus いる."),
            ("the kanji reads sora but is sung uchuu", "the kanji reads そら but is sung うちゅう"),
            ("so kon'ya is tonight", "so こんや is tonight"),
            ("the particle ni marks place, wo the object", "the particle に marks place, を the object")
        ])
    }

    // English words that spell cleanly as kana, contractions, names and other languages stay as they are.
    func testEnglishStaysEnglish() {
        for text in [
            "I made sake for the men.", "They're here; you're not, he's gone.", "I don’t care", "Oh, no, no, no",
            "Take me home to Osaka and Tokyo.", "The sun shone and we awoke before nine", "women began to undo it",
            "light. From French lumière.", "dawn, from French aurore"
        ] {
            XCTAssertEqual(SongNarrationRomaji.kana(in: text), text)
        }
    }

    // "no" and "to" are particles only between two romaji words.
    func testParticlesBetweenRomaji() {
        assertSpoken([
            ("kimi no namae is the title", "きみ の なまえ is the title"),
            ("kimi to boku, you and I", "きみ と ぼく, you and I"),
            ("it changes from kakera to hahen", "it changes from かけら to はへん"),
            ("there is no kakera", "there is no かけら")
        ])
    }

    // A bracket right after Japanese is a reading when it repeats the kana or holds romaji, and a
    // translation otherwise.
    func testBracketedReadings() {
        assertSpoken([
            ("まで (made) means until", "まで (まで) means until"),
            ("のように (no you ni), like or as if", "のように (の よう に), like or as if"),
            ("一つ (one) of them", "一つ (one) of them")
        ])
    }

    // Every listed English word spells cleanly as kana; one that doesn't is never looked up.
    func testLookalikesAllSpellKana() {
        XCTAssertGreaterThan(EnglishKanaLookalikes.words.count, 2000)
        let unspellable = EnglishKanaLookalikes.words.filter { RomajiToKana.convert($0)?.kana == nil }
        XCTAssertEqual(unspellable, [])
    }
}
