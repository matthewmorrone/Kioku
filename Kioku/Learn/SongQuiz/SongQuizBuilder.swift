import Foundation

// Decides where the Song Quiz stops and what it asks there, from the song's breakdown, each line's
// sung time range (SongLineCueMatcher) and the cached song questions. Word and line questions come from
// the breakdown's own word bullets, definitions and gists, so the quiz quizzes exactly what the
// Breakdown screen teaches; distractors are other words, glosses and gists from the same song.
enum SongQuizBuilder {
    // Roughly one stop per this many quizzable lines.
    static let linesPerStop = 3
    // Upper bound on word and line stops in one run, so a long song doesn't turn into an exam.
    static let maxLineStops = 12
    // A stop after one line and a stop before the next closer together than this are one stop, so the
    // song doesn't play for a moment only to pause again.
    static let minimumPlayedGapMs = 2000

    // Which bullets can be asked about: no particles or vocalizations, which make poor questions.
    private static let visibility = SongWordVisibility(
        showsParticles: false,
        showsKatakana: true,
        showsVocalizations: false,
        showsPatterns: false
    )

    // Builds the ordered stops for one run. Word and line stops land on randomly chosen lines that have
    // a time range and an askable word: half are asked what the line said once it has been sung, half
    // about one of its words before it is. Each song question is asked before the first timed line
    // after the one it needs heard, or after the song when no such line exists.
    static func stops<G: RandomNumberGenerator>(
        lines: [SongLine],
        ranges: [Int: (startMs: Int, endMs: Int)],
        songQuestions: [SongQuizSongQuestion],
        using generator: inout G
    ) -> [SongQuizStop] {
        let linesByIndex = Dictionary(lines.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        let timedLines = lines.filter { ranges[$0.index] != nil }.sorted { $0.index < $1.index }
        let askable = timedLines.compactMap { line -> (SongLine, [SongWord])? in
            let words = askableWords(in: line, linesByIndex: linesByIndex)
            return words.isEmpty ? nil : (line, words)
        }
        let surfacePool = uniqueValues(askable.flatMap { $0.1.map(\.surface) })
        let glossPool = uniqueValues(askable.flatMap { $0.1.map { SongDefinitionCleaner.clean($0.definition) } })

        let lineStopCount = min(maxLineStops, max(1, askable.count / linesPerStop))
        let chosen = Array(askable.shuffled(using: &generator).prefix(lineStopCount))

        // Asked before the line they're keyed by is sung.
        var questionsByLine: [Int: [SongQuizQuestion]] = [:]
        // Asked once the line they're keyed by has been sung.
        var questionAfterLine: [Int: SongQuizQuestion] = [:]
        // The lines already asked about as a whole, so a chorus isn't asked twice.
        var askedLineTexts = Set<String>()
        for (position, (line, words)) in chosen.enumerated() {
            let lineText = SongLineCueMatcher.normalize(line.original)
            if position.isMultiple(of: 2), askedLineTexts.contains(lineText) == false,
               let question = lineMeaningQuestion(line: line, lines: lines, linesByIndex: linesByIndex, using: &generator) {
                questionAfterLine[line.index] = question
                askedLineTexts.insert(lineText)
                continue
            }
            guard let word = words.randomElement(using: &generator) else { continue }
            let question = wordQuestion(
                word: word, line: line, surfacePool: surfacePool, glossPool: glossPool, using: &generator
            )
            questionsByLine[line.index, default: []].append(question)
        }

        var afterSong: [SongQuizQuestion] = []
        for songQuestion in songQuestions {
            if let line = timedLines.first(where: { $0.index > songQuestion.afterLine }) {
                questionsByLine[line.index, default: []].append(.song(songQuestion))
            } else {
                afterSong.append(.song(songQuestion))
            }
        }

        var stops: [SongQuizStop] = []
        for (position, line) in timedLines.enumerated() {
            guard let range = ranges[line.index] else { continue }
            if let questions = questionsByLine[line.index] {
                let followsLineStop = position > 0 && questionAfterLine[timedLines[position - 1].index] != nil
                if followsLineStop, let previous = stops.last, let previousMs = previous.startMs,
                   range.startMs - previousMs < minimumPlayedGapMs {
                    stops[stops.count - 1] = SongQuizStop(
                        lineIndex: line.index, startMs: previousMs, questions: previous.questions + questions
                    )
                } else {
                    stops.append(SongQuizStop(lineIndex: line.index, startMs: range.startMs, questions: questions))
                }
            }
            if let question = questionAfterLine[line.index] {
                let nextStartMs = position + 1 < timedLines.count ? ranges[timedLines[position + 1].index]?.startMs : nil
                let endMs = min(range.endMs, nextStartMs ?? range.endMs)
                stops.append(SongQuizStop(lineIndex: line.index, startMs: endMs, questions: [question]))
            }
        }
        if afterSong.isEmpty == false {
            stops.append(SongQuizStop(lineIndex: nil, startMs: nil, questions: afterSong))
        }
        return stops
    }

    // The bullets of `line` worth asking about, following a "= line N" repeat to its target's
    // bullets. A bullet must appear verbatim in the line so it can be blanked out of it.
    static func askableWords(in line: SongLine, linesByIndex: [Int: SongLine]) -> [SongWord] {
        let words = line.words.isEmpty
            ? (line.reference.flatMap { linesByIndex[$0.targetLineIndex]?.words } ?? [])
            : line.words
        return words.filter { word in
            visibility.shows(word)
                && line.original.contains(word.surface)
                && SongDefinitionCleaner.clean(word.definition).isEmpty == false
        }
    }

    // One question about `word`, varying the kind: picking the missing word, typing it, or picking
    // its meaning. A kind whose distractor pool is too small falls back to typing the word.
    private static func wordQuestion<G: RandomNumberGenerator>(
        word: SongWord,
        line: SongLine,
        surfacePool: [String],
        glossPool: [String],
        using generator: inout G
    ) -> SongQuizQuestion {
        let blanked = blankedLine(line.original, removing: word.surface)
        let gloss = SongDefinitionCleaner.clean(word.definition)
        let surfaceChoices = choices(answer: word.surface, pool: surfacePool, using: &generator)
        let glossChoices = choices(answer: gloss, pool: glossPool, using: &generator)
        let typed = SongQuizQuestion.fillTyped(
            blankedLine: blanked, answer: word.surface, accepted: acceptedAnswers(for: word)
        )
        switch Int.random(in: 0..<3, using: &generator) {
        case 0:
            guard let surfaceChoices else { return typed }
            return .fillChoice(blankedLine: blanked, answer: word.surface, choices: surfaceChoices)
        case 1:
            guard let glossChoices else { return typed }
            return .meaning(surface: word.surface, line: line.original, answer: gloss, choices: glossChoices)
        default:
            return typed
        }
    }

    // "What did that line say?", with the gists of other lines as the wrong answers. nil when the line
    // has no gist of its own or too few other lines say something clearly different.
    private static func lineMeaningQuestion<G: RandomNumberGenerator>(
        line: SongLine,
        lines: [SongLine],
        linesByIndex: [Int: SongLine],
        using generator: inout G
    ) -> SongQuizQuestion? {
        guard let answer = gist(of: line, linesByIndex: linesByIndex) else { return nil }
        let pool = lines.compactMap { other -> String? in
            guard isVariant(other, of: line) == false,
                  let otherGist = gist(of: other, linesByIndex: linesByIndex),
                  readsAlike(answer, otherGist) == false else { return nil }
            return otherGist
        }
        guard let gistChoices = choices(answer: answer, pool: uniqueValues(pool), using: &generator) else { return nil }
        return .lineMeaning(line: line.original, answer: answer, choices: gistChoices)
    }

    // What a line says: its own gist, or an exact repeat's from the line it repeats. A line that only
    // parallels another says something else, so it doesn't borrow that line's gist.
    private static func gist(of line: SongLine, linesByIndex: [Int: SongLine]) -> String? {
        guard line.isVocalization != true else { return nil }
        if line.gist?.isEmpty != false, case .parallelTo? = line.reference { return nil }
        let gist = SongListenScript.effectiveGist(for: line, linesByIndex: linesByIndex)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return gist?.isEmpty == false ? gist : nil
    }

    // Whether two lines share their wording (one contains the other, or the breakdown ties them to the
    // same line). The gist of one could then pass as a right answer for the other.
    private static func isVariant(_ other: SongLine, of line: SongLine) -> Bool {
        let otherText = SongLineCueMatcher.normalize(other.original)
        let lineText = SongLineCueMatcher.normalize(line.original)
        if otherText.contains(lineText) || lineText.contains(otherText) { return true }
        return (other.reference?.targetLineIndex ?? other.index) == (line.reference?.targetLineIndex ?? line.index)
    }

    // Whether two gists share more than half of their words, too close to tell a right answer from a
    // wrong one.
    static func readsAlike(_ first: String, _ second: String) -> Bool {
        let firstWords = Set(first.lowercased().split { $0.isLetter == false && $0 != "'" })
        let secondWords = Set(second.lowercased().split { $0.isLetter == false && $0 != "'" })
        let sharedCount = firstWords.intersection(secondWords).count
        return sharedCount * 2 > firstWords.union(secondWords).count
    }

    // The line with the first occurrence of `surface` replaced by a blank.
    static func blankedLine(_ line: String, removing surface: String) -> String {
        guard let range = line.range(of: surface) else { return line }
        return line.replacingCharacters(in: range, with: "＿＿＿")
    }

    // What a typed answer may be: the written surface, or its sung reading in kana.
    static func acceptedAnswers(for word: SongWord) -> [String] {
        let romaji = word.sungRomaji.lowercased().filter { $0.isLetter || $0 == "'" || $0 == "-" }
        let kana = RomajiToKana.convert(romaji)?.kana
        return uniqueValues([word.surface] + (kana.map { [$0] } ?? []))
    }

    // The answer plus three different distractors from `pool`, shuffled; nil when the pool can't
    // supply three.
    private static func choices<G: RandomNumberGenerator>(
        answer: String,
        pool: [String],
        using generator: inout G
    ) -> [String]? {
        let distractors = pool.filter { $0 != answer }.shuffled(using: &generator).prefix(3)
        guard distractors.count == 3 else { return nil }
        return ([answer] + distractors).shuffled(using: &generator)
    }

    // `values` with duplicates and blanks removed, first occurrence kept.
    private static func uniqueValues(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { $0.isEmpty == false && seen.insert($0).inserted }
    }
}
