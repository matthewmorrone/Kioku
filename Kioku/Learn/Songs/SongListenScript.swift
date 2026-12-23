import Foundation

// Turns a SongBreakdown into a flat, ordered list of things to play/say: for each line, the
// sung audio clip (when a matched time range is available), then the Japanese original, then
// the English gist, then each word — its sung snippet, its synthesized Japanese reading, then
// its English definition — before moving to the next line. This is the "script" that SongLiveListenController plays
// through live, one step at a time; the language tag on each SongListenSegment is what drives
// the Japanese/English voice switching ("code switching") during synthesis, and the leading
// `.clip` step (when present) is what lets the listener hear the line sung before its
// breakdown explains it.
//
// Mirrors SongLineCard's `.sameAsLine` / `.parallelTo` fall-through: a chorus repeat line
// still speaks its own `original` text (it's literally different/identical lyrics being
// sung), but borrows the referenced line's gist/words when its own are empty, exactly like
// the card falls back for display.
//
// `nonisolated`: a pure function of its inputs, callable without hopping onto the main actor
// — without this, the module's default MainActor isolation would make `build` callable only
// from the main actor.
nonisolated enum SongListenScript {
    // Builds the ordered step list for a full breakdown. Pure function of its inputs so a
    // given breakdown + line-range map always produces the same script (and therefore the
    // same audio). `lineRanges` mirrors the per-line play button's own range lookup
    // (SongLineCueMatcher.computeRanges) — pass an empty map (the default) to render
    // narration-only, e.g. when the note has no audio attachment. `lineCues` (each line's
    // matched cue, SongLineCueMatcher.matchedCues) is what word snippets are cut from;
    // `wordRepeatCount` is how many times each word is heard before its definition;
    // `repeatEarlierWords` false skips words already covered earlier in the song (SongCoveredWords)
    // while still playing every line; `visibility` drops the words and lines the options menu
    // hides (SongWordVisibility), so narration never says what the cards don't show.
    static func build(
        from breakdown: SongBreakdown,
        lineRanges: [Int: (startMs: Int, endMs: Int)] = [:],
        lineCues: [Int: SubtitleCue] = [:],
        wordRepeatCount: Int = 1,
        repeatEarlierWords: Bool = true,
        visibility: SongWordVisibility = .defaults,
        outro: (startMs: Int, endMs: Int)? = nil
    ) -> [SongListenStep] {
        var steps: [SongListenStep] = []
        let linesByIndex = Dictionary(uniqueKeysWithValues: breakdown.lines.map { ($0.index, $0) })
        let uncovered = repeatEarlierWords ? nil : SongCoveredWords.uncoveredWords(
            in: breakdown.lines, words: { effectiveWords(for: $0, linesByIndex: linesByIndex, visibility: visibility) }
        )

        for line in breakdown.lines where visibility.showsLine(line, linesByIndex: linesByIndex) {
            let original = line.original.trimmingCharacters(in: .whitespacesAndNewlines)
            guard original.isEmpty == false else { continue }

            // When the sung clip is available, it already says the line — in the singer's own
            // voice, with correct pronunciation for free. A synthesized reading right after it
            // would just repeat the same words a second time. TTS only speaks the sentence
            // when there's no clip to cover it; SongLiveListenController still highlights the
            // Japanese row during the clip itself (see its synthetic `.sentence`-kind segment
            // for `.clip` steps).
            if let range = lineRanges[line.index] {
                steps.append(.clip(lineIndex: line.index, startMs: range.startMs, endMs: range.endMs))
            } else {
                steps.append(.speech(SongListenSegment(
                    lineIndex: line.index,
                    kind: .sentence,
                    text: original,
                    language: .japanese,
                    spokenText: spokenReading(original: original, romaji: line.romaji)
                )))
            }

            if let gist = effectiveGist(for: line, linesByIndex: linesByIndex), gist.isEmpty == false {
                let spoken = effectiveValue(for: line, linesByIndex: linesByIndex, field: { $0.spokenGist ?? $0.gist }) ?? gist
                steps.append(.speech(SongListenSegment(
                    lineIndex: line.index,
                    kind: .translation,
                    text: gist,
                    language: .english,
                    spokenText: ttsFriendlyText(spoken)
                )))
            }

            // Each word: the singer's own snippet (when the line's alignment brackets it), then the
            // synthesized Japanese reading, then the English definition. `wordRepeatCount` repeats
            // the snippet, or the reading when there's no snippet. `searchFrom` walks the cue text
            // forward so a word sung twice maps in order.
            var searchFrom = 0
            let words = uncovered?[line.index] ?? effectiveWords(for: line, linesByIndex: linesByIndex, visibility: visibility)
            for (wordIndex, word) in words.enumerated() {
                let surface = word.surface.trimmingCharacters(in: .whitespacesAndNewlines)
                guard surface.isEmpty == false else { continue }
                let spoken = SongListenSegment(
                    lineIndex: line.index,
                    kind: .wordSurface,
                    text: surface,
                    language: .japanese,
                    spokenText: spokenReading(original: surface, romaji: word.sungRomaji),
                    wordIndex: wordIndex
                )

                if let cue = lineCues[line.index], let lineEndMs = lineRanges[line.index]?.endMs,
                   let located = SongWordClipLocator.locate(surface, in: cue, lineEndMs: lineEndMs, searchFrom: searchFrom) {
                    let clip = SongListenStep.wordClip(lineIndex: line.index, wordIndex: wordIndex, surface: surface, startMs: located.startMs, endMs: located.endMs)
                    steps.append(contentsOf: Array(repeating: clip, count: max(1, wordRepeatCount)))
                    steps.append(.speech(spoken))
                    searchFrom = located.nextSearchFrom
                } else {
                    steps.append(contentsOf: Array(repeating: .speech(spoken), count: max(1, wordRepeatCount)))
                }

                // `text` is the displayed definition; the TTS-friendly rewrite is only what's spoken.
                let definition = SongDefinitionCleaner.clean(word.definition)
                if definition.isEmpty == false {
                    steps.append(.speech(SongListenSegment(
                        lineIndex: line.index,
                        kind: .wordDefinition,
                        text: definition,
                        language: .english,
                        spokenText: ttsFriendlyText(word.spokenDefinition.map(SongDefinitionCleaner.clean) ?? definition),
                        wordIndex: wordIndex
                    )))
                }
            }

            // The pattern-bank note (displayed by SongLineCard.patternNote), unless the options
            // menu hides patterns.
            if visibility.showsPatterns, let pattern = effectiveSpokenPatternNote(for: line, linesByIndex: linesByIndex), pattern.isEmpty == false {
                let cleaned = SongLineCard.stripInlineMarkdown(SongLineCard.strippingPatternToBankPrefix(pattern))
                if cleaned.isEmpty == false {
                    steps.append(.speech(SongListenSegment(lineIndex: line.index, kind: .patternNote, text: "Pattern to bank: \(ttsFriendlyText(cleaned))", language: .english)))
                }
            }
        }
        // The song's instrumental tail after the last sung line plays as a final clip, held on that
        // line so its card stays current while the music runs out.
        if let outro, let lastLine = steps.last.map({ stepLine($0) }) {
            steps.append(.clip(lineIndex: lastLine, startMs: outro.startMs, endMs: outro.endMs))
        }
        return steps
    }

    // Substitutes a pronunciation-correct kana reading for a Japanese kanji/kana string,
    // derived from the LLM's own resolved romaji (SongLine.romaji / SongWord.sungRomaji —
    // already computed for on-screen display, not new data), for AVSpeechSynthesizer to speak
    // instead of `original`. Kanji readings are ambiguous (homographs, proper nouns, poetic
    // readings), so letting the synthesizer guess from raw kanji is unreliable; kana has only
    // one reading, so once the ambiguity is resolved once (by the LLM, same as furigana would)
    // there's nothing left to mispronounce. Feeding the *romaji* itself to the synthesizer
    // isn't an option: SongListenLanguageRuns classifies Latin script as English, so it would
    // route to the English voice and be read as English words, not Japanese — hence the
    // romaji→kana conversion here rather than passing romaji straight through.
    //
    // Falls back to `original` (today's behavior, i.e. a no-op) whenever anything about this
    // isn't safe: no romaji available, `original` has embedded non-Japanese content (a mixed
    // line per prompt rule 9 — SongListenLanguageRuns already splits those into per-language
    // runs against `original`, and there's no per-run romaji to substitute for just the
    // Japanese portions), or RomajiToKana can't cleanly convert the romaji (proper nouns and
    // loanwords routinely contain sounds outside its wāpuro table). This can only ever improve
    // pronunciation or leave it unchanged — never regress it.
    private static func spokenReading(original: String, romaji: String?) -> String {
        guard let romaji, romaji.isEmpty == false else { return original }
        let hasEmbeddedEnglish = SongListenLanguageRuns.split(original, defaultLanguage: .japanese)
            .contains { $0.language == .english }
        guard hasEmbeddedEnglish == false else { return original }
        guard let converted = RomajiToKana.convert(romaji), converted.didConvert else { return original }
        return converted.kana
    }

    // Rewrites a "/"-separated alternative like "spinning/weaving" as "spinning or weaving" —
    // AVSpeechSynthesizer reads a bare "/" as the literal word "slash" (or mangles it
    // depending on context), which never sounds like natural speech. Only a "/" directly
    // between two word characters is rewritten; one with whitespace already on either side is
    // left alone (not the alternatives-list shape this targets). Applied only to text that
    // reaches the narration script — the visually-displayed card keeps "/" as written.
    //
    // A lone single-letter utterance is spelled out ("capital I") rather than read as a word, so a
    // definition that is just the pronoun "I" is respelled "eye", which the voice says as the word.
    private static func ttsFriendlyText(_ text: String) -> String {
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == "I" { return "eye" }
        return text.replacingOccurrences(of: #"(\w)/(\w)"#, with: "$1 or $2", options: .regularExpression)
    }

    // Same "own value, else the referenced line's value" rule as SongLineCard.effectiveGrammarNote,
    // as narration says it.
    private static func effectiveSpokenPatternNote(for line: SongLine, linesByIndex: [Int: SongLine]) -> String? {
        effectiveValue(for: line, linesByIndex: linesByIndex, field: { $0.spokenGrammarNote ?? $0.grammarNote })
    }

    // Same "own value, else the referenced line's value" rule as SongLineCard.effectiveGist.
    static func effectiveGist(for line: SongLine, linesByIndex: [Int: SongLine]) -> String? {
        effectiveValue(for: line, linesByIndex: linesByIndex, field: \.gist)
    }

    // Shared "own value, else the referenced line's value" rule behind effectiveSpokenPatternNote
    // and effectiveGist — they differ only in which SongLine field they read.
    private static func effectiveValue(
        for line: SongLine,
        linesByIndex: [Int: SongLine],
        field: (SongLine) -> String?
    ) -> String? {
        if let own = field(line), own.isEmpty == false { return own }
        if let reference = line.reference {
            return referencedLine(for: reference, linesByIndex: linesByIndex).flatMap(field)
        }
        return nil
    }

    // A line's words with the "= line N" fall-through SongLineCard also draws on, filtered by
    // the visibility options — the one list both the card shows and listen-along speaks.
    static func effectiveWords(for line: SongLine, linesByIndex: [Int: SongLine], visibility: SongWordVisibility) -> [SongWord] {
        resolvedWords(for: line, linesByIndex: linesByIndex).filter(visibility.shows)
    }

    // A line's own words, or — for a repeat the model left empty ("= line N", "Parallel to line N") —
    // the words of the line it points back to. The one place a repeat's words are resolved, shared by
    // the listen script and the placement of a breakdown on its note.
    static func resolvedWords(for line: SongLine, linesByIndex: [Int: SongLine]) -> [SongWord] {
        if line.words.isEmpty == false { return line.words }
        guard let reference = line.reference else { return [] }
        return referencedLine(for: reference, linesByIndex: linesByIndex)?.words ?? []
    }

    // The line a step belongs to.
    private static func stepLine(_ step: SongListenStep) -> Int {
        switch step {
        case .speech(let segment): return segment.lineIndex
        case .clip(let lineIndex, _, _): return lineIndex
        case .wordClip(let lineIndex, _, _, _, _): return lineIndex
        }
    }

    // Resolves a `.sameAsLine` / `.parallelTo` reference to its target line, if present.
    private static func referencedLine(for reference: LineReference, linesByIndex: [Int: SongLine]) -> SongLine? {
        switch reference {
        case .sameAsLine(let n): return linesByIndex[n]
        case .parallelTo(line: let n, substitution: _): return linesByIndex[n]
        }
    }
}
