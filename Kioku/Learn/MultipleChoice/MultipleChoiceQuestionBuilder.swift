import Foundation

// Writes Multiple Choice's cards: which questions each word gets (StudyCardPlan) and, for each one, wrong
// answers that look like they could be right.
struct MultipleChoiceQuestionBuilder {
    // Finds wrong answers close in meaning to the word asked; without it they come from the pools alone.
    let lexicon: Lexicon?
    // What the user has answered so far for a word, by kind of question.
    let directionStats: (Int64) -> [String: DirectionStats]

    // Number of answer choices presented per question (correct + up to three distractors).
    static let optionCount = 4
    // How many pool candidates the on-device refinement pass is shown per question. Enough to give
    // it a real choice, short enough that the small context window doesn't blunt its judgement.
    static let candidateCount = 10

    // This word's near misses (Lexicon.nearMissEntries) written in the field the question answers in.
    private func nearMissCandidates(for item: StudyItem, field: StudyField) -> [DistractorCandidate] {
        let forms = [item.kanji, item.surface, item.kana].compactMap { $0 }
        let entries = lexicon?.nearMissEntries(forms: forms, ownEntryID: item.id, count: 6) ?? []
        return entries.compactMap { entry in
            let text: String? = switch field {
            case .kanji: entry.firstEverydayKanji?.text
            case .kana: entry.kanaForms.first?.text
            case .meaning: entry.senses.first?.glosses.first
            }
            let tags = entry.senses.compactMap(\.pos).flatMap { $0.components(separatedBy: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let stems = MeaningWords.stems(of: entry.senses.flatMap(\.glosses))
            return text.map { DistractorCandidate(text: $0, wordClass: WordClass.from(posTags: tags), meaningStems: stems) }
        }
    }

    // Builds one card per item, in random order: the questions StudyCardPlan says the word needs next.
    // Items the selection can't ask, or none of whose questions can be written, are dropped.
    func cards(
        from items: [StudyItem],
        selection: DirectionSelection,
        dictionaryDistractorPool: [StudyField: [DistractorCandidate]]
    ) -> [[MultipleChoiceQuestion]] {
        // Per-field answer pools so distractor selection stays O(1) per question. Each candidate
        // carries its owner's word class, which is what lets the selector keep an option set from
        // being three nouns and the verb that must therefore be the answer. The learner's own
        // saved words lead; the dictionary-wide pool only fills in behind them (and never
        // reintroduces a spelling already offered by a saved word).
        let fieldPools: [StudyField: [DistractorCandidate]] = [
            .kanji: merged(candidates(from: items, field: .kanji), dictionaryDistractorPool[.kanji] ?? []),
            .kana: merged(candidates(from: items, field: .kana), dictionaryDistractorPool[.kana] ?? []),
            .meaning: merged(candidates(from: items, field: .meaning), dictionaryDistractorPool[.meaning] ?? []),
        ]

        return items.map { item in
            StudyCardPlan.steps(
                seed: item.id, selection: selection, hasKanjiForm: item.hasKanjiForm,
                directionStats: directionStats(item.id)
            )
            .compactMap { question(for: item, step: $0, among: items, fieldPools: fieldPools) }
        }
        .filter { $0.isEmpty == false }
        .shuffled()
    }

    // Writes one question, drawing up to three distinct distractors from the other items' answer-side
    // strings plus the dictionary-wide supplement. Nil when prompt and answer would read identically or
    // the answer side has no distinct distractors.
    private func question(
        for item: StudyItem,
        step: StudyCardStep,
        among items: [StudyItem],
        fieldPools: [StudyField: [DistractorCandidate]]
    ) -> MultipleChoiceQuestion? {
        let prompt = item.value(for: step.prompt)
        let correct = item.value(for: step.answer)
        // A word whose kanji and kana both fall back to the same surface has no real
        // distinction between the two sides — skip rather than ask it.
        guard prompt != correct else { return nil }

        // Every other item whose own prompt-side value also equals this question's prompt is
        // "correct-equivalent" (e.g. やみ and くらやみ both meaning "darkness") — its answer-side
        // value must be excluded from the distractor pool, not just the literal `correct`
        // string, or a synonym gets offered as a "wrong" option.
        let collidingAnswers = Set(
            items.filter { $0.value(for: step.prompt) == prompt }.map { $0.value(for: step.answer) }
        )
        // The word's other right answers are ruled out too: every meaning it has (ただ asked as "ordinary"
        // can't offer "usual"), or its other spellings and readings (宙 read そら can't offer ちゅう).
        let ownAnswers = item.acceptedAnswers(for: step.answer) + (step.answer == .meaning ? item.entryGlosses : [])
        // So is any word that means nearly the same, whichever side the options are written on.
        let ownStems = MeaningWords.stems(of: item.glosses + item.entryGlosses)
        let nearCandidates = nearMissCandidates(for: item, field: step.answer)
        var distractorPool = merged(nearCandidates, fieldPools[step.answer] ?? [])
            .filter { collidingAnswers.contains($0.text) == false && $0.text != correct }
            .filter { candidate in
                candidate.meaningStems.isDisjoint(with: ownStems)
                    && ownAnswers.contains { DistractorRefinementPolicy.matchesLoosely($0, candidate.text) } == false
            }
        guard distractorPool.isEmpty == false else { return nil }

        // Shuffled first so the selector's ties break randomly; it then reorders by how well
        // each candidate imitates the answer's word class and okurigana. Ranked once for up to
        // `candidateCount` candidates — the on-screen options take the top
        // `optionCount - 1` of that ranking, and the AI refinement pass gets the same ranked
        // shortlist (rather than an unranked random slice, which could hand the model options
        // no better than what the heuristic already picked).
        distractorPool.shuffle()
        // Words close in meaning to this one go to the front, since the selector keeps candidate
        // order among equally good ones. Only those that passed the filters above.
        let near = Set(nearCandidates.map(\.text))
        distractorPool = distractorPool.filter { near.contains($0.text) } + distractorPool.filter { near.contains($0.text) == false }
        let ranked = DistractorSelector.choose(
            from: distractorPool,
            answer: DistractorCandidate(text: correct, wordClass: item.wordClass),
            prompt: prompt,
            count: Self.candidateCount
        )
        let distractors = Array(ranked.prefix(Self.optionCount - 1))

        var options = distractors + [correct]
        options.shuffle()
        return MultipleChoiceQuestion(
            entryID: item.id,
            prompt: prompt,
            shown: step.shown.map { item.value(for: $0) },
            options: options,
            correct: correct,
            credits: step.credits,
            hasKanjiForm: item.hasKanjiForm,
            answerField: step.answer,
            acceptedAnswers: ownAnswers,
            candidatePool: ranked
        )
    }

    // The distinct answer-side strings available for one field, each tagged with the word class of
    // the item it came from. Deduplicated by text: two items sharing a spelling would otherwise let
    // the same string be offered twice in one question.
    private func candidates(from items: [StudyItem], field: StudyField) -> [DistractorCandidate] {
        var seen: Set<String> = []
        var result: [DistractorCandidate] = []
        for item in items {
            let text = item.value(for: field)
            guard seen.insert(text).inserted else { continue }
            result.append(DistractorCandidate(
                text: text, wordClass: item.wordClass, meaningStems: MeaningWords.stems(of: item.entryGlosses)
            ))
        }
        return result
    }

    // Combines two candidate lists, keeping `primary`'s entries over `supplement`'s wherever both
    // offer the same text — a saved word's own word-class read is more precise than the bulk
    // dictionary pool's (computed from every sense rather than the ones actually studied).
    private func merged(_ primary: [DistractorCandidate], _ supplement: [DistractorCandidate]) -> [DistractorCandidate] {
        var seen: Set<String> = []
        var result: [DistractorCandidate] = []
        for candidate in primary + supplement {
            guard seen.insert(candidate.text).inserted else { continue }
            result.append(candidate)
        }
        return result
    }
}
