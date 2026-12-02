import Foundation

// The words the user skipped on the Learn Next page, kept for a week so a word that isn't worth
// learning now stops coming back, without being lost for good. Stored as entry id → skip time in
// UserDefaults; entries older than the window are dropped when read.
enum LearnNextSkips {
    static let storageKey = "kioku.learnNext.skipped"
    // How long a skip lasts.
    static let window: TimeInterval = 7 * 24 * 60 * 60

    // The entry ids still skipped at `now`.
    static func activeIDs(defaults: UserDefaults = .standard, now: Date = Date()) -> Set<Int64> {
        Set(load(defaults: defaults).filter { now.timeIntervalSince($0.value) < window }.keys)
    }

    // Records a skip of `entryID` at `now`, dropping expired ones while it writes.
    static func skip(_ entryID: Int64, defaults: UserDefaults = .standard, now: Date = Date()) {
        var stored = load(defaults: defaults).filter { now.timeIntervalSince($0.value) < window }
        stored[entryID] = now
        let encodable = Dictionary(uniqueKeysWithValues: stored.map { (String($0.key), $0.value.timeIntervalSince1970) })
        defaults.set(encodable, forKey: storageKey)
    }

    // The raw stored skips: entry id → when.
    private static func load(defaults: UserDefaults) -> [Int64: Date] {
        guard let raw = defaults.dictionary(forKey: storageKey) as? [String: Double] else { return [:] }
        var result: [Int64: Date] = [:]
        for (key, seconds) in raw {
            if let id = Int64(key) { result[id] = Date(timeIntervalSince1970: seconds) }
        }
        return result
    }
}
