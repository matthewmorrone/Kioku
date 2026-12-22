import Foundation

// The content words of a dictionary entry's English, reduced so that forms of one word meet (edge and
// edged, memory and memories). Two entries that share one are too close in meaning for one to be a fair
// wrong answer to the other: 刃 "edge (of a knife or sword)" against 刃物 "edged tool", 包丁 "kitchen
// knife" and 剣 "sword". WordNet can't rule these out, since to it they are separate things.
nonisolated enum MeaningWords {
    // Words that say nothing about what an entry means: grammar words and the ones dictionary glosses are
    // built with ("to become …", "something that …", "esp.").
    private static let ignored: Set<String> = [
        "the", "and", "for", "with", "from", "are", "was", "been", "being", "its", "into", "onto", "out", "off",
        "over", "under", "about", "than", "that", "this", "these", "those", "not", "non", "one", "ones", "oneself",
        "someone", "something", "somebody", "somewhere", "anything", "etc", "esp", "usu", "used", "using", "use",
        "very", "more", "most", "such", "like", "when", "where", "which", "who", "whose", "what", "how", "too",
        "all", "any", "some", "other", "another", "each", "every", "per", "via", "within", "without", "between",
        "after", "before", "during", "get", "gets", "become", "make", "made", "doing", "have", "having", "going",
        "coming", "come", "take", "put", "give", "keep", "let", "way", "thing", "things", "person", "people",
        "state", "act", "kind", "type",
    ]

    // Endings taken off to reach a word's stem, longest first so "edged" loses "ed" and not just "d".
    private static let endings = ["ness", "ing", "ies", "ied", "ed", "es", "er", "ly", "y", "s", "e"]

    // The stems of every content word in `glosses`.
    static func stems(of glosses: some Sequence<String>) -> Set<String> {
        var stems: Set<String> = []
        for gloss in glosses {
            let plain = gloss.lowercased().replacingOccurrences(of: "'s", with: "")
            for word in plain.split(whereSeparator: { $0.isLetter == false }) where word.count > 2 {
                let word = String(word)
                if ignored.contains(word) == false { stems.insert(stem(of: word)) }
            }
        }
        return stems
    }

    // Drops endings while at least three letters stay (properly → proper → prop, which proper reaches
    // too), then a doubled last letter (cutting → cut). Crude, and safe to be: two unrelated words
    // meeting only costs a quiz one possible wrong answer.
    private static func stem(of word: String) -> String {
        var stem = word
        while let ending = endings.first(where: { stem.hasSuffix($0) && stem.count - $0.count >= 3 }) {
            stem.removeLast(ending.count)
        }
        if stem.count > 3, let last = stem.last, stem.dropLast().last == last { stem.removeLast() }
        return stem
    }
}
