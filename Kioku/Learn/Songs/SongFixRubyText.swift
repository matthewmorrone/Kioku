import SwiftUI

// A word written in the breakdown's reading markup (時[とき]には) drawn with its readings as furigana
// over the kanji runs they belong to, for the fix list's before → after. Text without brackets
// draws as plain text.
//
// Layout: a row of units bottom-aligned; each unit stacks a small reading over its base text, and
// units with no reading carry an invisible reading line so every base sits on one baseline.
struct SongFixRubyText: View {
    let markup: String
    var baseSize: CGFloat = 20
    var strikethrough = false

    // One drawn unit: the base text and the reading over it, empty for none.
    private struct Unit: Identifiable {
        let id: Int
        let base: String
        let ruby: String
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(units) { unit in
                VStack(spacing: 0) {
                    Text(unit.ruby.isEmpty ? " " : unit.ruby)
                        .font(.system(size: baseSize * 0.5))
                        .opacity(unit.ruby.isEmpty ? 0 : 1)
                    Text(unit.base)
                        .font(.system(size: baseSize, weight: .semibold))
                        .strikethrough(strikethrough)
                }
            }
        }
    }

    // Splits the markup into units: each `base[reading]` becomes a ruby unit and the text between
    // them plain units, one per run.
    private var units: [Unit] {
        var result: [Unit] = []
        var plain = ""
        var index = markup.startIndex
        // Closes the plain run collected so far as one unit, so a ruby unit lands after it in order.
        func flushPlain() {
            if plain.isEmpty == false { result.append(Unit(id: result.count, base: plain, ruby: "")) }
            plain = ""
        }
        while index < markup.endIndex {
            let character = markup[index]
            if character == "[", let close = markup[index...].firstIndex(of: "]"), plain.isEmpty == false {
                // The bracket belongs to the kanji run just before it; anything earlier stays plain.
                let run = plain.reversed().prefix { Self.isKanji($0) }
                if run.isEmpty == false {
                    let base = String(run.reversed())
                    plain.removeLast(base.count)
                    flushPlain()
                    result.append(Unit(id: result.count, base: base, ruby: String(markup[markup.index(after: index)..<close])))
                    index = markup.index(after: close)
                    continue
                }
            }
            plain.append(character)
            index = markup.index(after: index)
        }
        flushPlain()
        return result
    }

    // Whether `character` is part of a kanji run (the same set the fix parser reads readings for).
    private static func isKanji(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { $0.properties.isIdeographic || "々〆ヵヶ".unicodeScalars.contains($0) }
    }
}
