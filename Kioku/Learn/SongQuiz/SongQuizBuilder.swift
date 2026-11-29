import Foundation

// Decides where the Song Quiz stops and what it asks there, from the song's breakdown, each line's
// sung time range (SongLineCueMatcher) and the cached song questions. Word questions come from the
// breakdown's own word bullets and definitions, so the quiz quizzes exactly what the Breakdown
// screen teaches; distractors are other words and glosses from the same song.
enum SongQuizBuilder {
    // Roughly one stop per this many quizzable lines.
    static let linesPerStop = 3
    // Upper bound on word stops in one run, so a long song doesn't turn into an exam.
    static let maxWordStops = 12

    // Which bullets can be asked about: no particles or vocalizations, which make poor questions.
    private static let visibility = SongWordVisibility(
        showsParticles: false,
        showsKatakana: true,
        showsVocalizations: false,
        showsPatterns: false
    )

    // Builds the ordered stops for one run. Word stops land on randomly chosen lines that have a
    // time range and an askable word; each song question is asked before the first timed line after
    // the one it needs heard, or after the song when no such line exists.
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

        let wordStopCount = min(maxWordStops, max(1, askable.count / linesPerStop))
        let chosen = Array(askable.shuffled(using: &generator).prefix(wordStopCount))

        var questionsByLine: [Int: [SongQuizQuestion]] = [:]
        for (line, words) in chosen {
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

        var stops = questionsByLine.keys.sorted().compactMap { index -> SongQuizStop? in
            guard let range = ranges[index], let questions = questionsByLine[index] else { return nil }
            return SongQuizStop(lineIndex: index, startMs: range.startMs, questions: questions)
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
