import SwiftUI

// The Homophones list on the word page: other words read the same as the reading shown but spelled
// differently (駆ける beside 掛ける, 賭ける, 欠ける under かける). Words spelled the same way are the
// Same Spelling list's, so they are left out here. Kana-written pages skip it: their Definition
// section already lists every word read that way.
extension WordDetailView {
    // The reading whose homophones are listed: the one the header switcher stands on, for a word
    // written with kanji. Nil for kana spellings and until the entries load.
    var homophoneReading: String? {
        guard ScriptClassifier.containsKanji(word.surface), let index = currentSwitchIndex else { return nil }
        return switchableReadings[index].reading
    }

    // Finds the homophones through the one engine entry point
    // (DictionaryStore.homophones). A failed lookup is logged and the section simply stays empty.
    func loadHomophones() async {
        guard let dictionaryStore, let reading = homophoneReading else {
            homophoneEntries = []
            return
        }
        let entryID = activeEntryID
        let sameSpellingIDs = Set(sameSpellingEntries.map(\.entryId))
        homophoneEntries = await Task { @MainActor in
            logged({
                try dictionaryStore.homophones(
                    ofEntryID: entryID,
                    reading: reading,
                    excluding: sameSpellingIDs,
                    includeArchaic: DictionarySettings.includeArchaicReadings,
                    limit: 20
                )
            }) ?? []
        }.value
    }

    // The Homophones section: a row per word, capped at five with a "Show # more…" button, each row
    // opening that word's page like a Related Words row.
    @ViewBuilder
    var homophonesSection: some View {
        if homophoneEntries.isEmpty == false {
            let shown = homophonesExpanded ? homophoneEntries : Array(homophoneEntries.prefix(5))
            Section("Homophones") {
                ForEach(shown, id: \.entryId) { entry in
                    Button {
                        historyStore.record(canonicalEntryID: entry.entryId, surface: entry.primarySearchSurface)
                        presentedRelatedSavedWord = ephemeralSavedWord(for: entry)
                    } label: {
                        relatedWordRow(entry)
                    }
                    .buttonStyle(.plain)
                }
                if homophoneEntries.count > 5 {
                    Button(homophonesExpanded ? "Show fewer" : "Show \(homophoneEntries.count - 5) more…") {
                        homophonesExpanded.toggle()
                    }
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}
