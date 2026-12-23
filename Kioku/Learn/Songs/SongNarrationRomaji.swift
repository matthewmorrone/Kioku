import Foundation

// Finds romaji inside English narration ("normally read hahen, but sung kakera here") and rewrites it
// as kana, so SongListenLanguageRuns hands it to the Japanese voice instead of the English one reading
// it as an English word. Only the spoken text goes through here; the card keeps the romaji.
// Romaji the model marked is kana already (SongRomajiMarks); this works out the rest by spelling.
//
// A lowercase word is romaji when all of it spells kana and it isn't an English word
// (EnglishKanaLookalikes). A word that is both ("made", "take") stays English unless the text around it
// settles the matter: "no" or "to" between two romaji words, or a reading in brackets right after the
// Japanese it reads. Capitalized words stay English, since most are names or start a sentence.
nonisolated enum SongNarrationRomaji {
    // Naming one of these right before a word marks it as that language's, not romaji ("French aurore").
    private static let otherLanguages: Set<String> = [
        "Arabic", "Chinese", "Dutch", "English", "French", "German", "Greek", "Hawaiian", "Italian",
        "Korean", "Latin", "Portuguese", "Russian", "Sanskrit", "Spanish"
    ]

    // `text` with its romaji words as kana; everything else is left as written.
    static func kana(in text: String) -> String {
        let words = wordRanges(in: text)
        guard words.isEmpty == false else { return text }
        var readings: [String?] = words.indices.map { index in
            let word = text[words[index]]
            guard word.count > 1, EnglishKanaLookalikes.words.contains(String(word)) == false else { return nil }
            if index > 0, otherLanguages.contains(String(text[words[index - 1]])) { return nil }
            return reading(of: word)
        }
        joinParticles(in: text, words: words, readings: &readings)
        readBracketedReadings(in: text, words: words, readings: &readings)
        guard readings.contains(where: { $0 != nil }) else { return text }

        var result = ""
        var cursor = text.startIndex
        for (range, reading) in zip(words, readings) {
            result += text[cursor..<range.lowerBound]
            result += reading ?? String(text[range])
            cursor = range.upperBound
        }
        result += text[cursor...]
        AppLog.debug(.audioPlayback, "[SongNarrationRomaji] \"\(text)\" is spoken as \"\(result)\"")
        return result
    }

    // Reads "no" and "to" as の and と between two romaji words ("kimi no namae"), except in
    // "from kakera to hahen", where the "to" is English.
    private static func joinParticles(in text: String, words: [Range<String.Index>], readings: inout [String?]) {
        for index in words.indices.dropFirst().dropLast() {
            let word = text[words[index]]
            guard word == "no" || word == "to",
                  readings[index - 1] != nil, readings[index + 1] != nil,
                  text[words[index - 1].upperBound..<words[index].lowerBound] == " ",
                  text[words[index].upperBound..<words[index + 1].lowerBound] == " " else { continue }
            if word == "to", index > 1, text[words[index - 2]].lowercased() == "from" { continue }
            readings[index] = reading(of: word)
        }
    }

    // Reads the whole of a bracket right after Japanese as romaji when every word in it spells kana and
    // it is clearly a reading: some of it is romaji already, "のように (no you ni)", or it repeats the
    // kana before it, "まで (made)". "一つ (one)" is neither, so it stays a translation.
    private static func readBracketedReadings(in text: String, words: [Range<String.Index>], readings: inout [String?]) {
        for first in words.indices {
            let before = text[..<words[first].lowerBound]
            guard let open = before.last, open == "(" || open == "（" else { continue }
            let japanese = before.dropLast().trimmingCharacters(in: .whitespaces)
            guard let end = japanese.unicodeScalars.last, ScriptClassifier.isJapaneseScalar(end) else { continue }
            var last = first
            while last + 1 < words.count, text[words[last].upperBound..<words[last + 1].lowerBound] == " " { last += 1 }
            guard let close = text[words[last].upperBound...].first, close == ")" || close == "）" else { continue }
            let bracketed = (first...last).compactMap { reading(of: text[words[$0]]) }
            guard bracketed.count == last - first + 1 else { continue }
            let hasRomaji = (first...last).contains { readings[$0] != nil }
            guard hasRomaji || japanese.hasSuffix(bracketed.joined()) else { continue }
            for (index, kana) in zip(first...last, bracketed) { readings[index] = kana }
        }
    }

    // The word as hiragana, or nil when it is capitalized or any of it isn't romaji, such as the
    // apostrophe in "you're" (the one in "kon'ya" is part of the spelling).
    private static func reading(of word: Substring) -> String? {
        guard word.contains(where: \.isUppercase) == false else { return nil }
        guard let kana = RomajiToKana.convert(word.replacingOccurrences(of: "’", with: "'"))?.kana,
              kana.unicodeScalars.allSatisfy(ScriptClassifier.isJapaneseScalar) else { return nil }
        return kana
    }

    // The words of `text`: runs of Latin letters, with an apostrophe between two letters kept inside
    // ("don't", "kon'ya").
    private static func wordRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let isApostrophe = text[index] == "'" || text[index] == "’"
            let continues = isApostrophe && start != nil && next < text.endIndex && isLatinLetter(text[next])
            if isLatinLetter(text[index]) || continues {
                start = start ?? index
            } else if let wordStart = start {
                ranges.append(wordStart..<index)
                start = nil
            }
            index = next
        }
        if let start { ranges.append(start..<text.endIndex) }
        return ranges
    }

    // Whether the character is a Latin letter, accented ones included, so "lumière" is one word.
    private static func isLatinLetter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy(SongListenLanguageRuns.isLatinLetter)
    }
}
