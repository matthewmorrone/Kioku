// One WordNet link out of a meaning (synset): the relation's name and the meaning it points at.
nonisolated struct WordNetLink: Equatable, Sendable {
    let relation: String
    let target: Int
}

// Names the relation between two words from their WordNet meanings. A link reads from the source:
// "hyponym" from the word to the neighbour's meaning makes the neighbour the more specific one.
nonisolated enum WordNetClassifier {
    // Direct links in the order they are preferred when a pair has several.
    private static let direct: [(names: Set<String>, relation: WordRelation)] = [
        (["antonym"], .opposite),
        (["hyponym", "instance_hyponym"], .hyponym),
        (["hypernym", "instance_hypernym"], .hypernym),
        (["similar"], .similar),
        (["mero_part", "mero_member", "mero_substance"], .part),
        (["holo_part", "holo_member", "holo_substance"], .whole),
        (["also"], .seeAlso),
        (["derivation"], .relatedForm),
    ]

    // The relation of `neighbor` to `word`, or nil when WordNet connects none of their meanings.
    // `links` must hold the links out of every meaning of both words and out of their hypernym
    // meanings (the two-step cases).
    static func relation(word: Set<Int>, neighbor: Set<Int>, links: [Int: [WordNetLink]]) -> WordRelation? {
        guard word.isEmpty == false, neighbor.isEmpty == false else { return nil }
        if word.isDisjoint(with: neighbor) == false { return .synonym }
        let outward = word.flatMap { links[$0] ?? [] }
        for candidate in direct where outward.contains(where: { candidate.names.contains($0.relation) && neighbor.contains($0.target) }) {
            return candidate.relation
        }
        let wordParents = hypernyms(of: word, links: links)
        let neighborParents = hypernyms(of: neighbor, links: links)
        if wordParents.isDisjoint(with: neighborParents) == false { return .sibling }
        if hypernyms(of: neighborParents, links: links).isDisjoint(with: word) == false { return .hyponym }
        if hypernyms(of: wordParents, links: links).isDisjoint(with: neighbor) == false { return .hypernym }
        return nil
    }

    // The meanings one step up (hypernyms) from any of `synsets`.
    static func hypernyms(of synsets: Set<Int>, links: [Int: [WordNetLink]]) -> Set<Int> {
        Set(synsets.flatMap { links[$0] ?? [] }.filter { $0.relation == "hypernym" }.map(\.target))
    }
}
