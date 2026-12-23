import Foundation
import XCTest
@testable import Kioku

// Verifies SongBreakdownParser against fixture markdown that mirrors the prompt's expected
// output shape: header, italic romaji, dash-bullet word entries, **Gist:** marker, optional
// grammar note, and `---` section separators. Covers chorus references (sameAsLine and
// parallelTo) plus vocalization lines that lack romaji/bullets/gist.
@MainActor
final class SongBreakdownParserTests: XCTestCase {

    private func parser() -> SongBreakdownParser {
        SongBreakdownParser()
    }

    // Verifies romaji written where the gloss belongs lands in the romaji slot, not the definition.
    func testRomajiInTheGlossSlotIsNotADefinition() throws {
        let markdown = """
        **Line 1: 深くなるほど**
        *fukaku naru hodo*

        - **ほど** — (hodo)
        - **ます** — (honorific)

        **Gist:** The deeper it gets.
        """

        let words = try parser().parse(markdown: markdown)[0].words
        XCTAssertEqual(words[0].sungRomaji, "hodo")
        XCTAssertEqual(words[0].definition, "")
        XCTAssertEqual(words[1].definition, "(honorific)")
    }

    // Verifies a single well-formed section parses all four layers.
    func testParsesSingleFullyPopulatedLine() throws {
        let markdown = """
        **Line 1: 君の名前を呼んだ**
        *kimi no namae wo yonda*

        - **君** (kimi) — you, intimate / second-person
        - **名前** (namae) — name
        - **呼んだ** (yonda) — called, past tense of 呼ぶ

        **Gist:** Called your name.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 1)
        let line = lines[0]
        XCTAssertEqual(line.index, 1)
        XCTAssertEqual(line.original, "君の名前を呼んだ")
        XCTAssertEqual(line.romaji, "kimi no namae wo yonda")
        XCTAssertEqual(line.words.count, 3)
        XCTAssertEqual(line.words[0].surface, "君")
        XCTAssertEqual(line.words[0].sungRomaji, "kimi")
        XCTAssertEqual(line.words[0].definition, "you, intimate / second-person")
        XCTAssertEqual(line.gist, "Called your name.")
        XCTAssertNil(line.reference)
        XCTAssertNil(line.grammarNote)
    }

    // Verifies multi-section input splits on horizontal rules and yields independent lines.
    func testParsesMultipleLinesSeparatedByHorizontalRule() throws {
        let markdown = """
        **Line 1: 君の名前を呼んだ**
        *kimi no namae wo yonda*

        - **呼ぶ** (yobu) — to call

        **Gist:** Called your name.

        ---

        **Line 2: 振り返らない**
        *furikaeranai*

        - **振り返る** (furikaeru) — to look back

        **Gist:** Won't turn around.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].index, 1)
        XCTAssertEqual(lines[1].index, 2)
        XCTAssertEqual(lines[1].original, "振り返らない")
        XCTAssertEqual(lines[1].romaji, "furikaeranai")
    }

    // Verifies a grammar note captured below the gist is associated with the same line.
    func testParsesGrammarNoteAfterGist() throws {
        let markdown = """
        **Line 1: 振り返らない**
        *furikaeranai*

        - **振り返る** (furikaeru) — to look back, turn around

        **Gist:** Won't turn around.

        The literary negative -ない vs the polite -ません; the subject is unwritten.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].grammarNote, "The literary negative -ない vs the polite -ません; the subject is unwritten.")
    }

    // Verifies "= line N" is captured as a sameAsLine reference and bullets stay empty.
    func testParsesSameAsLineReference() throws {
        let markdown = """
        **Line 1: 君の名前を呼んだ**
        *kimi no namae wo yonda*

        - **呼ぶ** (yobu) — to call

        **Gist:** Called your name.

        ---

        **Line 3: 君の名前を呼んだ**

        = line 1
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 2)
        let repeated = lines[1]
        XCTAssertEqual(repeated.index, 3)
        XCTAssertEqual(repeated.reference, .sameAsLine(1))
        XCTAssertTrue(repeated.words.isEmpty)
    }

    // Verifies "Parallel to line N with substitution: X → Y" carries the substitution text.
    func testParsesParallelToLineReferenceWithSubstitution() throws {
        let markdown = """
        **Line 1: 君の名前を呼んだ**
        *kimi no namae wo yonda*

        - **名前** (namae) — name

        **Gist:** Called your name.

        ---

        **Line 4: たまには君の声を聴かせて**
        *tama ni wa kimi no koe wo kikasete*

        Parallel to line 1 with substitution: 名前 → 声.

        - **聴かせて** (kikasete) — let me hear

        **Gist:** Let me hear your voice once in a while.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 2)
        let parallel = lines[1]
        XCTAssertEqual(parallel.reference, .parallelTo(line: 1, substitution: "名前 → 声"))
        XCTAssertEqual(parallel.words.count, 1)
        XCTAssertEqual(parallel.words[0].surface, "聴かせて")
        XCTAssertEqual(parallel.gist, "Let me hear your voice once in a while.")
    }

    // Verifies a vocalization-only section collapses to the grammar note holding the bracket text.
    func testParsesVocalizationLine() throws {
        let markdown = """
        **Line 5: Ah〜**

        [Vocal exclamation]
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 1)
        let line = lines[0]
        XCTAssertEqual(line.original, "Ah〜")
        XCTAssertNil(line.romaji)
        XCTAssertTrue(line.words.isEmpty)
        XCTAssertNil(line.gist)
        XCTAssertEqual(line.grammarNote, "[Vocal exclamation]")
    }

    // Verifies bullet variants (asterisk bullet, en-dash separator) still parse correctly.
    func testTolerantBulletAndDashVariants() throws {
        let markdown = """
        **Line 1: テスト**
        *tesuto*

        * **テスト** (tesuto) – a test (en-dash variant)
        - **試験** (shiken) -- exam (double-hyphen variant)

        **Gist:** A test.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].words.count, 2)
        XCTAssertEqual(lines[0].words[0].definition, "a test (en-dash variant)")
        XCTAssertEqual(lines[0].words[1].definition, "exam (double-hyphen variant)")
    }

    // Verifies a response without any **Line N:** headers throws noLinesParsed instead of
    // returning an empty array, so the UI can surface the raw response for debugging.
    func testThrowsWhenNoLinesParsed() {
        let markdown = """
        I'm sorry, I can't help with that request.
        """

        XCTAssertThrowsError(try parser().parse(markdown: markdown)) { error in
            guard let parseError = error as? SongBreakdownParseError else {
                XCTFail("Expected SongBreakdownParseError, got \(error)")
                return
            }
            switch parseError {
            case .noLinesParsed:
                break
            default:
                XCTFail("Expected .noLinesParsed, got \(parseError)")
            }
        }
    }

    // Verifies a header variant `**Line N:** original` (close-bold after the colon) still parses.
    func testHeaderVariantWithBoldClosingAfterColon() throws {
        let markdown = """
        **Line 1:** 君の名前を呼んだ
        *kimi no namae wo yonda*

        - **呼ぶ** (yobu) — to call

        **Gist:** Called your name.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].original, "君の名前を呼んだ")
    }

    // Verifies the parser preserves furigana-mismatch romaji exactly as written, without
    // attempting to normalize against the surface — the prompt explicitly wants these
    // flagged in the romaji field as sung, not as written.
    func testPreservesFuriganaMismatchInSungRomaji() throws {
        let markdown = """
        **Line 1: 愛人の破片**
        *hito no kakera*

        - **愛人** (hito) — lover; sung as 'hito' though written 愛人
        - **破片** (kakera) — fragment; sung as 'kakera' though written 破片

        **Gist:** Fragments of a lover.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].romaji, "hito no kakera")
        XCTAssertEqual(lines[0].words[0].sungRomaji, "hito")
        XCTAssertEqual(lines[0].words[1].sungRomaji, "kakera")
    }

    // Regression: when the model omits horizontal-rule separators between lines and just
    // stacks `**Line N:**` blocks back-to-back, each header must still start a new
    // SongLine. Before this was fixed, only Line 1 was parsed and every subsequent line
    // leaked into Line 1's grammar-note tail (visible to the user as a giant italic blob).
    func testParsesMultipleLinesWithoutHorizontalRules() throws {
        let markdown = """
        **Line 1: 朽ちた花びらに黄昏の翅が**
        *kuchita hanabira ni tasogare no hane ga*

        **Gist:** Twilight wings on withered petals.

        **Line 2: 冷んやりと流れてゆくビリジアン風ミステリアス**
        *hiyari to nagarete yuku birijian fuu misuteriasu*

        **Gist:** A cool viridian mystery flows.

        **Line 3: もう触れられないあの日の命を**
        *mou furerarenai ano hi no inochi wo*

        **Gist:** The life of that day, no longer touchable.
        """

        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].index, 1)
        XCTAssertEqual(lines[1].index, 2)
        XCTAssertEqual(lines[2].index, 3)
        XCTAssertEqual(lines[0].original, "朽ちた花びらに黄昏の翅が")
        XCTAssertEqual(lines[1].original, "冷んやりと流れてゆくビリジアン風ミステリアス")
        XCTAssertEqual(lines[2].original, "もう触れられないあの日の命を")
        XCTAssertEqual(lines[0].gist, "Twilight wings on withered petals.")
        XCTAssertEqual(lines[1].gist, "A cool viridian mystery flows.")
        XCTAssertEqual(lines[2].gist, "The life of that day, no longer touchable.")
        // The bug we're guarding against: subsequent line headers leaking into Line 1.
        XCTAssertNil(lines[0].grammarNote)
    }

    // A streamed buffer cut mid-section still yields every complete header, plus the partial
    // last line with whatever bullets have arrived — and never throws, even when empty.
    func testParsePartialReturnsIncompleteTrailingSectionWithoutThrowing() {
        XCTAssertTrue(parser().parsePartial(markdown: "Some preamble with no header yet").isEmpty)

        let partial = """
        **Line 1: 君の名前を呼んだ**
        *kimi no namae wo yonda*

        - **君** (kimi) — you

        **Gist:** Called your name.

        ---

        **Line 2: 夜の風が吹く**
        *yoru no kaze ga fuku*

        - **夜** (yoru) — nig
        """
        let lines = parser().parsePartial(markdown: partial)
        XCTAssertEqual(lines.map(\.index), [1, 2])
        XCTAssertEqual(lines[0].gist, "Called your name.")
        XCTAssertEqual(lines[1].words.count, 1)
        XCTAssertNil(lines[1].gist)
    }

    // A mixed-language header keeps its non-Japanese text verbatim in `original`, so an
    // English line with an embedded Japanese phrase round-trips as one line.
    func testParsesMixedLanguageHeaderVerbatim() throws {
        let markdown = """
        **Line 4: I said 愛してる to her**
        *I said aishiteru to her*

        - **愛してる** (aishiteru) — "I love you", contracted 愛している

        **Gist:** I told her I loved her.
        """
        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].original, "I said 愛してる to her")
        XCTAssertEqual(lines[0].words.first?.surface, "愛してる")
    }

    // A blank line in the source lyrics sometimes comes back as a header with nothing after
    // the colon rather than being omitted outright. It has nothing to display or narrate, and
    // used to survive parsing as a near-empty SongLine (SongLineCard would render just the
    // "Line N" label over blank space) — dropped now so it never reaches a consumer.
    func testSkipsHeaderWithBlankOriginal() throws {
        let markdown = """
        **Line 1: 君の名前を呼んだ**
        *kimi no namae wo yonda*

        **Gist:** Called your name.

        ---

        **Line 2:**

        ---

        **Line 3: 夜の風が吹く**
        *yoru no kaze ga fuku*

        **Gist:** The night wind blows.
        """
        let lines = try parser().parse(markdown: markdown)
        XCTAssertEqual(lines.map(\.index), [1, 3])
    }

    // Verifies bullets whose surface lost its bold markers still parse as words instead of
    // collapsing into the grammar note.
    func testParsesBulletsWithoutBoldSurface() throws {
        let markdown = """
        **Line 1: 手を繋ごう海にゆこうよ**
        *te wo tsunagou umi ni yukou yo*

        - 手 (te) — hand
        - 繋ごう (tsunagou) [volitional] — let's join or hold
        - *海* (umi) — sea
        - よ — emphasis particle

        **Gist:** Let's hold hands and go to the sea.
        """

        let line = try XCTUnwrap(parser().parse(markdown: markdown).first)
        XCTAssertEqual(line.words.map(\.surface), ["手", "繋ごう", "海", "よ"])
        XCTAssertEqual(line.words[1].sungRomaji, "tsunagou")
        XCTAssertEqual(line.words[1].grammarTag, "volitional")
        XCTAssertEqual(line.words[1].definition, "let's join or hold")
        XCTAssertEqual(line.words[3].definition, "emphasis particle")
        XCTAssertNil(line.grammarNote)
    }

    // A gist opening with [vocalization] marks the line and is stripped from the gist; a
    // [vocalization] word tag lands in grammarTag.
    func testParsesVocalizationMarkers() throws {
        let markdown = """
        **Line 1: ラララ**
        *rarara*

        - **ラララ** (rarara) [vocalization] — wordless refrain

        **Gist:** [vocalization] Wordless refrain.
        """
        let line = try XCTUnwrap(try parser().parse(markdown: markdown).first)
        XCTAssertEqual(line.isVocalization, true)
        XCTAssertEqual(line.gist, "Wordless refrain.")
        XCTAssertEqual(line.words.first?.grammarTag, "vocalization")
    }

    // A **Segmentation:** line becomes the line's segmentation note, not part of the pattern note.
    func testSegmentationLineIsLiftedOutOfThePatternNote() throws {
        let markdown = """
        **Line 1: 夢のように**
        *yume no you ni*

        - **夢** (yume) — dream
        - **の** (no) [particle] — attributive
        - **ように** (you ni) — like

        **Segmentation:** の and ように read as one set phrase, のように (like, as if).

        **Gist:** Like a dream.
        """
        let line = try XCTUnwrap(parser().parse(markdown: markdown).first)
        XCTAssertEqual(line.segmentationNote, "の and ように read as one set phrase, のように (like, as if).")
        XCTAssertNil(line.grammarNote)
        XCTAssertEqual(line.words.count, 3)
    }

    // The braces around quoted romaji never reach the shown text; the spoken text has kana there.
    // Text without a complete pair has no spoken version of its own.
    func testRomajiMarksSplitShownAndSpokenText() throws {
        let line = try XCTUnwrap(parser().parse(markdown: """
        **Line 1: 酒を飲むまで**
        *sake wo nomu made*

        - **酒** (sake) — alcohol, or {Sake}
        - **まで** (made) [particle] — until

        **Segmentation:** {made} could join the verb.

        **Gist:** Until I drink {sake.

        Pattern to bank: {nomu made} is until drinking, and {破片} stays.
        """).first)
        XCTAssertEqual(line.words.map(\.definition), ["alcohol, or Sake", "until"])
        XCTAssertEqual(line.words.map(\.spokenDefinition), ["alcohol, or さけ", nil])
        XCTAssertEqual(line.segmentationNote, "made could join the verb.")
        XCTAssertEqual(line.gist, "Until I drink sake.")
        XCTAssertNil(line.spokenGist)
        XCTAssertEqual(line.grammarNote, "Pattern to bank: nomu made is until drinking, and 破片 stays.")
        XCTAssertEqual(line.spokenGrammarNote, "Pattern to bank: のむ まで is until drinking, and 破片 stays.")
    }

    // Resolving a fix keeps the spoken versions.
    func testResolvingAFixKeepsSpokenText() throws {
        let fix = try XCTUnwrap(SongLineFix(markup: "typo 弧独 → 孤独"))
        let line = SongLine(
            index: 1, original: "弧独", romaji: "kodoku",
            words: [SongWord(surface: "弧独", sungRomaji: "kodoku", definition: "kodoku", spokenDefinition: "こどく")],
            gist: "kodoku", grammarNote: "kodoku", reference: nil, fixes: [fix],
            spokenGist: "こどく", spokenGrammarNote: "こどく"
        ).resolving(fix, applied: true)
        XCTAssertEqual(line.words.first?.surface, "孤独")
        XCTAssertEqual([line.words.first?.spokenDefinition, line.spokenGist, line.spokenGrammarNote], ["こどく", "こどく", "こどく"])
    }
}
