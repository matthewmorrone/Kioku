import Foundation

// One parenthesised reading of a line. `position` is where it stood in the line once every such
// parenthesis is taken out, i.e. the end of the text it was written after.
private nonisolated struct Candidate {
    var removals: [NSRange]
    var position: Int
    var reading: String
    // Nothing before this position can belong to the reading: the previous parentheses end there.
    var lowerBound: Int
}

// A word of the line with its UTF-16 range in the stripped line.
private nonisolated struct Word {
    let surface: String
    let start: Int
    let end: Int
}

// Finds readings written in parentheses after a word, 刃(やいば) or 刃（やいば）, and works out which
// characters each one belongs to. Kana in parentheses only counts right after a word with kanji in it
// that it can be the reading of; anything else in parentheses (backing vocals, notes) is left alone.
//
// Word boundaries and readings come from the caller, which passes the app's own segmenter and
// dictionary readings (ReadView.findParenthesizedFurigana); the split of a reading over kanji and
// okurigana is FuriganaAttributedString's. A line is segmented with its parentheses taken out, so
// 食(た)べる is seen as the word 食べる.
nonisolated struct ParenthesizedFuriganaFinder {
    // The words of a text in order; joined they must give the text back.
    let words: (String) -> [String]
    // The readings the dictionary lists for a word as written, inflected forms included.
    let readings: (String) -> [String]

    // A reading the dictionary doesn't list needs at most this many kana per kanji to be offered.
    // 志 (こころざし) and 承る (うけたまわる) reach five; a sung echo soon runs past it.
    static let maximumUnlistedKanaPerKanji = 5

    private static let pattern = try! NSRegularExpression(pattern: "[(（]([\\p{Hiragana}\\p{Katakana}ー]+)[)）]")

    // Every find in `text`, in text order.
    func finds(in text: String) -> [ParenthesizedFurigana] {
        let ns = text as NSString
        var result: [ParenthesizedFurigana] = []
        var lineStart = 0
        while lineStart < ns.length {
            if Task.isCancelled { return result }
            let line = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            result += finds(inLine: ns.substring(with: line), at: line.location)
            lineStart = NSMaxRange(line)
        }
        return result
    }

    // The finds of one line, whose text starts at `offset` in the note.
    private func finds(inLine line: String, at offset: Int) -> [ParenthesizedFurigana] {
        let (stripped, candidates) = strip(line)
        guard candidates.isEmpty == false else { return [] }
        var words: [Word] = []
        var end = 0
        for surface in self.words(stripped) {
            words.append(Word(surface: surface, start: end, end: end + surface.utf16.count))
            end += surface.utf16.count
        }
        guard words.map(\.surface).joined() == stripped else { return [] }

        return joiningSplitRuns(candidates, words: words).compactMap { candidate in
            guard let match = resolve(candidate, words: words, line: stripped) else { return nil }
            // Back from the stripped line to the note: every parenthesis that ends at or before a
            // position pushes it right by its length.
            let runs = match.runs.map { run in
                let shift = candidates.filter { $0.position <= run.location }.flatMap(\.removals).reduce(0) { $0 + $1.length }
                return ParenthesizedFuriganaRun(
                    location: offset + run.location + shift, length: run.length, reading: run.reading
                )
            }
            let removals = candidate.removals.map { NSRange(location: offset + $0.location, length: $0.length) }
            return ParenthesizedFurigana(
                id: removals[0].location,
                removals: removals,
                runs: runs,
                markup: markup(of: match.runs, in: stripped, from: match.start, to: candidate.position),
                isListed: match.isListed
            )
        }
    }

    // Takes every parenthesised kana stretch written directly after kanji or kana out of `line`. One
    // at the start of a line, after a space or after other punctuation is no reading and stays.
    private func strip(_ line: String) -> (text: String, candidates: [Candidate]) {
        let ns = line as NSString
        var stripped = ""
        var candidates: [Candidate] = []
        var copied = 0
        for match in Self.pattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            let before = ns.substring(to: match.range.location)
            guard let previous = before.unicodeScalars.last,
                  ScriptClassifier.isJapaneseScalar(previous) || previous == "々" else { continue }
            // Parentheses straight after another pair have no word of their own.
            guard match.range.location > copied || candidates.isEmpty else { continue }
            stripped += ns.substring(with: NSRange(location: copied, length: match.range.location - copied))
            copied = NSMaxRange(match.range)
            candidates.append(Candidate(
                removals: [match.range],
                position: stripped.utf16.count,
                reading: ns.substring(with: match.range(at: 1)),
                lowerBound: candidates.last?.position ?? 0
            ))
        }
        return (stripped + ns.substring(from: copied), candidates)
    }

    // Joins readings given kanji by kanji inside one run (漢(かん)字(じ)) into one for the whole run,
    // since ruby is placed per run. A run whose last kanji has no reading of its own can't be read from
    // what's written, so its candidates are dropped.
    private func joiningSplitRuns(_ candidates: [Candidate], words: [Word]) -> [Candidate] {
        var result: [Candidate] = []
        var pending: Candidate?
        for candidate in candidates {
            guard let word = words.first(where: { $0.start < candidate.position && candidate.position <= $0.end }) else { continue }
            let run = Self.kanjiRuns(in: word.surface)
                .map { (start: word.start + $0.location, end: word.start + NSMaxRange($0)) }
                .first { $0.start < candidate.position && candidate.position <= $0.end }
            var joined = candidate
            if let open = pending, let run, open.position > run.start {
                joined.removals = open.removals + candidate.removals
                joined.reading = open.reading + candidate.reading
                joined.lowerBound = open.lowerBound
            }
            if let run, candidate.position < run.end {
                pending = joined
            } else {
                pending = nil
                result.append(joined)
            }
        }
        return result
    }

    // The kanji runs `candidate`'s reading belongs to (stripped-line offsets), where the words it covers
    // start, and whether the dictionary agrees; nil when it can't be the reading of what precedes it.
    private func resolve(_ candidate: Candidate, words: [Word], line: String) -> (runs: [ParenthesizedFuriganaRun], start: Int, isListed: Bool)? {
        guard let index = words.firstIndex(where: { $0.start < candidate.position && candidate.position <= $0.end }) else { return nil }
        let word = words[index]
        // The part of the word before the parentheses: all of 食べる(たべる), only 食 in 食(た)べる.
        let start = max(word.start, candidate.lowerBound)
        guard start < candidate.position else { return nil }
        let part = (line as NSString).substring(with: NSRange(location: start, length: candidate.position - start))

        let whole = Self.runs(of: part, reading: candidate.reading, at: start)
        if let whole, isListed(whole, part: part, reading: candidate.reading, word: word) {
            return (whole, start, true)
        }
        // The last kanji alone: 仮名 in 振り仮名(がな).
        if let last = Self.kanjiRuns(in: part).last, last.location > 0, NSMaxRange(last) == part.utf16.count {
            let run = ParenthesizedFuriganaRun(location: start + last.location, length: last.length, reading: candidate.reading)
            let surface = (part as NSString).substring(with: last)
            if isListed([run], part: surface, reading: candidate.reading, word: word) {
                return ([run], run.location, true)
            }
        }
        // Several words read as one: 大人達(おとなたち).
        if candidate.position == word.end, word.start >= candidate.lowerBound,
           let several = resolveSeveralWords(candidate, words: words, endingAt: index) {
            return several
        }
        guard let whole, isPlausible(whole), precededByDigit(start, in: line) == false else { return nil }
        return (whole, start, false)
    }

    // Whether the dictionary lists `runs`' readings: as the reading of the written part itself, or as
    // that part's share of a reading of the whole word.
    private func isListed(_ runs: [ParenthesizedFuriganaRun], part: String, reading: String, word: Word) -> Bool {
        let spoken = KanaNormalizer.katakanaToHiragana(reading)
        if readings(part).contains(where: { KanaNormalizer.katakanaToHiragana($0) == spoken }) { return true }
        return readings(word.surface).contains { listed in
            guard let listedRuns = Self.runs(of: word.surface, reading: listed, at: word.start) else { return false }
            return runs.allSatisfy { run in
                listedRuns.contains {
                    $0.location == run.location && $0.length == run.length
                        && KanaNormalizer.katakanaToHiragana($0.reading) == KanaNormalizer.katakanaToHiragana(run.reading)
                }
            }
        }
    }

    // Reads `candidate` across the word at `last` and the words before it. All of them read as the
    // dictionary lists is a listed find; the last one may instead take what the earlier ones leave
    // over (紅蓮|華 ぐれん|げ, a voiced reading no entry lists), which is an unlisted one.
    private func resolveSeveralWords(
        _ candidate: Candidate, words: [Word], endingAt last: Int
    ) -> (runs: [ParenthesizedFuriganaRun], start: Int, isListed: Bool)? {
        let kana = Array(candidate.reading)
        if let first = firstWord(reading: kana, words: words, endingAt: last, lowerBound: candidate.lowerBound),
           let runs = runs(of: words, from: first.index, shares: first.shares), runs.isEmpty == false {
            return (runs, words[first.index].start, true)
        }
        guard last > 0, ScriptClassifier.containsKanji(words[last].surface) else { return nil }
        for split in stride(from: kana.count - 1, to: 0, by: -1) {
            guard let first = firstWord(
                reading: Array(kana[..<split]), words: words, endingAt: last - 1, lowerBound: candidate.lowerBound
            ), ScriptClassifier.containsKanji(words[first.index].surface),
                let runs = runs(of: words, from: first.index, shares: first.shares + [String(kana[split...])]),
                isPlausible(runs) else { continue }
            return (runs, words[first.index].start, false)
        }
        return nil
    }

    // Splits `reading` over consecutive words ending at `last`, each taking a reading the dictionary
    // lists (kana words read as written): the first word it reaches back to and each word's share.
    // Recurses one word further left per step and always with fewer kana, so it ends.
    private func firstWord(
        reading: [Character], words: [Word], endingAt last: Int, lowerBound: Int
    ) -> (index: Int, shares: [String])? {
        guard last >= 0, words[last].start >= lowerBound, reading.isEmpty == false else { return nil }
        let surface = words[last].surface
        let options = ScriptClassifier.isPureKana(surface) ? [surface] : readings(surface)
        let spoken = KanaNormalizer.katakanaToHiragana(String(reading))
        for option in options {
            let listed = KanaNormalizer.katakanaToHiragana(option)
            guard listed.isEmpty == false, spoken.hasSuffix(listed) else { continue }
            let share = String(reading.suffix(listed.count))
            if listed.count == reading.count { return (last, [share]) }
            if let earlier = firstWord(
                reading: Array(reading.dropLast(listed.count)), words: words, endingAt: last - 1, lowerBound: lowerBound
            ) {
                return (earlier.index, earlier.shares + [share])
            }
        }
        return nil
    }

    // The kanji runs of consecutive words starting at `first`, given each word's share of the reading.
    // nil when a share doesn't fit its word's okurigana.
    private func runs(of words: [Word], from first: Int, shares: [String]) -> [ParenthesizedFuriganaRun]? {
        var result: [ParenthesizedFuriganaRun] = []
        for (word, share) in zip(words[first...], shares) where ScriptClassifier.containsKanji(word.surface) {
            guard let runs = Self.runs(of: word.surface, reading: share, at: word.start) else { return nil }
            result += runs
        }
        return result
    }

    // Whether an unlisted reading is short enough to be one (maximumUnlistedKanaPerKanji).
    private func isPlausible(_ runs: [ParenthesizedFuriganaRun]) -> Bool {
        runs.allSatisfy { $0.reading.count <= $0.length * Self.maximumUnlistedKanaPerKanji }
    }

    // Whether a number is written right before `position`: the reading of 3人(さんにん) belongs to the
    // number too, so without a listed match it can't be given to the counter alone.
    private func precededByDigit(_ position: Int, in line: String) -> Bool {
        (line as NSString).substring(to: position).last?.isNumber == true
    }

    // `line` between `start` and `end` with each run's reading in brackets after it: 食[た]べる.
    private func markup(of runs: [ParenthesizedFuriganaRun], in line: String, from start: Int, to end: Int) -> String {
        let ns = line as NSString
        var result = ""
        var cursor = start
        for run in runs {
            let runEnd = run.location + run.length
            result += ns.substring(with: NSRange(location: cursor, length: runEnd - cursor)) + "[\(run.reading)]"
            cursor = runEnd
        }
        return result + ns.substring(with: NSRange(location: cursor, length: max(0, end - cursor)))
    }

    // The kanji runs of `surface` as UTF-16 ranges.
    static func kanjiRuns(in surface: String) -> [NSRange] {
        let characters = Array(surface)
        return FuriganaAttributedString.kanjiRuns(in: surface).map { run in
            NSRange(
                location: String(characters[..<run.start]).utf16.count,
                length: String(characters[run.start..<run.end]).utf16.count
            )
        }
    }

    // `reading` split over the kanji runs of `surface`, placed at `offset`. nil when it has none or the
    // reading doesn't fit around its okurigana (愛してる read ラララ).
    private static func runs(of surface: String, reading: String, at offset: Int) -> [ParenthesizedFuriganaRun]? {
        let ranges = kanjiRuns(in: surface)
        guard ranges.isEmpty == false,
              let shares = FuriganaAttributedString.normalizedRunReadings(surface: surface, reading: reading),
              shares.count == ranges.count, shares.contains(where: \.isEmpty) == false else { return nil }
        return zip(ranges, shares).map {
            ParenthesizedFuriganaRun(location: offset + $0.location, length: $0.length, reading: $1)
        }
    }
}
