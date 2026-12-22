import Foundation

// Every first-visit tour: one per tab that has one, and one for a note's Learn page, which is a sheet
// over the Read tab. The case names are part of the saved "seen" keys (TourCatalog.seenKey).
enum TourID: CaseIterable {
    case read
    case notes
    case words
    case learn
    case noteLearn

    // The tours shown over the tabs themselves, by the overlay in ContentView. The Learn page draws its
    // own, since a sheet covers that one.
    static let tabTours: Set<TourID> = [.read, .notes, .words, .learn]

    // The tour for a tab; nil for Settings, which has none.
    init?(tab: ContentTab) {
        switch tab {
        case .read: self = .read
        case .notes: self = .notes
        case .words: self = .words
        case .learn: self = .learn
        case .settings: return nil
        }
    }
}
