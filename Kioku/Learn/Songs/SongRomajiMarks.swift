import Foundation

// The curly braces the model puts around romaji it quotes in English text, "a verb plus {mama}"
// (SongBreakdownPrompt rule 10d), so narration knows for certain it is Japanese even when it spells an
// English word. SongBreakdownParser splits each marked text into what the card shows and what the
// narrator says, so nothing past the parser ever sees a brace.
nonisolated enum SongRomajiMarks {
    // `text` as shown: the braces gone, including one still open while the reply streams in.
    static func removing(from text: String) -> String {
        text.filter { $0 != "{" && $0 != "}" }
    }

    // `text` as narrated, each marked piece as kana for the Japanese voice; nil when nothing is
    // marked, so the shown text is spoken as it is.
    static func spoken(_ text: String) -> String? {
        var result = ""
        var rest = text[...]
        var hasMark = false
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            result += rest[..<open]
            result += kana(for: rest[rest.index(after: open)..<close])
            rest = rest[rest.index(after: close)...]
            hasMark = true
        }
        result += rest
        return hasMark ? removing(from: result) : nil
    }

    // One marked piece as hiragana, capitals included; as written when it isn't all romaji.
    private static func kana(for marked: Substring) -> String {
        let romaji = marked.lowercased().replacingOccurrences(of: "’", with: "'")
        return RomajiToKana.convert(romaji)?.kana ?? String(marked)
    }
}
