#!/usr/bin/env python3
"""Which sense of a word a sentence uses, from the words around it (上げる: to raise, to give, to do for).

Tatoeba's index numbers the sense of many tokens ([02] is the entry's second sense); a token of such a
word without a number counts as its first sense. For every entry used two or more ways, one logistic
regression over the reading model's features (reading_model.feature_rows) picks the sense. The app moves
a sense above the first only when the model gives it at least CONFIDENCE, so an entry is kept only if, in
cross-validation, such moves were right at least PRECISION of the time. The app side is
ReadingContextTable.preferredSense; keep CONFIDENCE in step with it."""
import collections
import numpy as np
from sklearn.linear_model import LogisticRegression
import reading_model
import usage_tables as u

CONFIDENCE = 0.8
PRECISION = 0.9
MIN_USES = 5    # uses a sense needs to be learnt
MIN_TOKENS = 20
MIN_MOVES = 10  # cross-validated moves an entry needs before its precision is believed
MAX_TOKENS = 2000
FOLDS = 5


def sense_numbers(index_lines):
    """{sentence id: {headword: sense number}} for the index's numbered tokens."""
    numbers = collections.defaultdict(dict)
    for line in index_lines:
        fields = line.rstrip('\n').split('\t')
        if len(fields) < 3 or not fields[0].isdigit():
            continue
        for token in fields[2].split():
            match = u.INDEX_TOKEN.match(token)
            if match and match.group('sense'):
                numbers[int(fields[0])][match.group('head')] = int(match.group('sense'))
    return numbers


def _tokens(records, class_lines, labels, numbers):
    """{entry id: [(sense number, feature token)]}. `labels` is {(sentence id, surface): entry id}."""
    marked = {entry for (sentence, _), entry in labels.items() if numbers.get(sentence)}
    found = collections.defaultdict(list)
    numbered = set()
    for record, line in zip(records, class_lines):
        sentence = int(record['id'])
        parsed = {(a, b): (name, lemma) for a, b, name, lemma in u.parse_tokens(line)}
        spans = [(a, b) for a, b, *_ in record['g']]
        words = [parsed.get(span, (u.BOUNDARY, None)) for span in spans]
        window_words = [lemma or record['s'][a:b] for (_, lemma), (a, b) in zip(words, spans)]
        for i, (a, b, headword, *_) in enumerate(record['g']):
            entry = labels.get((sentence, record['s'][a:b]))
            if entry not in marked:
                continue
            number = numbers.get(sentence, {}).get(headword)
            if number:
                numbered.add(entry)
            sides = []
            for step in (-1, 1):
                j = i + step
                joined = 0 <= j < len(spans) and (spans[j][0] == b if step > 0 else spans[j][1] == a)
                sides.append(words[j][0] if joined else u.BOUNDARY)
            window = [(o, window_words[i + o]) for o in range(-reading_model.WINDOW, reading_model.WINDOW + 1)
                      if o and 0 <= i + o < len(spans)]
            found[entry].append((number or 1, {'cls': tuple(sides), 'window': window}))
    return {entry: uses for entry, uses in found.items() if entry in numbered}


def rows(records, class_lines, labels, numbers, sense_ids, vectors, idf, unseen_idf):
    """((entry id, sense id, bias, weights blob) rows, a one-line cross-validation summary). `sense_ids`
    maps an entry id to its sense ids in order, which the index's numbers count from 1."""
    out, kept, moves, right = [], 0, 0, 0
    rng = np.random.default_rng(0)
    for entry, uses in sorted(_tokens(records, class_lines, labels, numbers).items()):
        order = sense_ids.get(entry, [])
        counts = collections.Counter(n for n, _ in uses)
        uses = [(n, t) for n, t in uses if counts[n] >= MIN_USES and n <= len(order)]
        if len(uses) < MIN_TOKENS or len({n for n, _ in uses}) < 2:
            continue
        if len(uses) > MAX_TOKENS:
            uses = [uses[i] for i in sorted(rng.choice(len(uses), MAX_TOKENS, replace=False))]
        y = np.array([n for n, _ in uses])
        X = reading_model.feature_rows([t for _, t in uses], vectors, idf, unseen_idf)
        fold = rng.integers(0, FOLDS, len(y))
        fired = correct = 0
        for k in range(FOLDS):
            train, test = fold != k, fold == k
            if not test.any() or len(set(y[train])) < 2:
                continue
            model = LogisticRegression(C=1.0, max_iter=200).fit(X[train], y[train])
            for p, truth in zip(model.predict_proba(X[test]), y[test]):
                winner = model.classes_[p.argmax()]
                if winner != 1 and p.max() >= CONFIDENCE:
                    fired += 1
                    correct += int(winner == truth)
        if fired < MIN_MOVES or correct / fired < PRECISION:
            continue
        kept += 1
        moves += fired
        right += correct
        model = LogisticRegression(C=1.0, max_iter=200).fit(X, y)
        coef, intercept = model.coef_, model.intercept_
        if len(model.classes_) == 2:
            coef = np.vstack([np.zeros(coef.shape[1]), coef[0]])
            intercept = [0.0, intercept[0]]
        for number, w, b in zip(model.classes_, coef, intercept):
            out.append((entry, order[number - 1], float(b), np.asarray(w, dtype='<f4').tobytes()))
    accuracy = f"{100 * right / moves:.1f}%" if moves else "n/a"
    return out, f"{kept} words, {moves} cross-validated moves above the first sense, {accuracy} right"
