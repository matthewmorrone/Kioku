import SwiftUI

// The Jōyō Kanji map: all 2,136 jōyō kanji in a grid, each tile coloured by where the user stands
// with it (JoyoKanjiProgress) — known (in a saved word marked learned), seen (in a note) or not
// met yet. Layout: a summary row of the three counts, then one section per school grade (1–6, then
// Secondary) of small tiles. Tapping a tile opens its KanjiDetailView. A page of the Learn tab's
// pager, after the kana chart.
struct JoyoKanjiMapView: View {
    let dictionaryStore: DictionaryStore?
    @EnvironmentObject private var notesStore: NotesStore
    @EnvironmentObject private var wordsStore: WordsStore

    @State private var kanji: [JoyoKanji] = []
    @State private var progress: JoyoKanjiProgress?
    // True while a drag is under way and just after it ends; tile taps are ignored meanwhile.
    @State private var isSwiping = false
    @State private var isLoading = true
    @State private var presentedKanjiInfo: KanjiInfo?

    private let columns = [GridItem(.adaptive(minimum: 36, maximum: 44), spacing: 4)]

    var body: some View {
        NavigationStack {
            content
                // Room above the Learn pager's page dots, as on the kana chart.
                .padding(.bottom, 52)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    LearnHomeTitle(title: "Jōyō Kanji", systemImage: "square.grid.3x3")
                }
                .sheet(item: $presentedKanjiInfo) { info in
                    KanjiDetailView(info: info, dictionaryStore: dictionaryStore)
                        .presentationDetents([.large])
                        .presentationDragIndicator(.visible)
                }
        }
        // Re-read whenever notes or learned words change, since the page stays mounted in the pager.
        .task(id: standingsKey) { await load() }
    }

    // Spinner while the list loads, then the counts and the grade sections.
    @ViewBuilder
    private var content: some View {
        if isLoading {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if kanji.isEmpty {
            ContentUnavailableView("No kanji data", systemImage: "square.grid.3x3")
        } else if let progress {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                    summary(progress)
                    ForEach(grades, id: \.self) { grade in
                        Section {
                            LazyVGrid(columns: columns, spacing: 4) {
                                ForEach(kanji.filter { $0.grade == grade }, id: \.literal) { item in
                                    tile(item, standing: progress.standing(of: item.literal))
                                }
                            }
                        } header: {
                            Text(grade == 8 ? "Secondary" : "Grade \(grade)")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .background(.bar)
                        }
                    }
                }
                .padding(.horizontal)
            }
            // Marks any drag past a few points as a swipe until just after it ends, so the tap that
            // would otherwise fire when the finger lifts is ignored.
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { _ in isSwiping = true }
                    .onEnded { _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { isSwiping = false }
                    }
            )
        }
    }

    // The grades present, in order (1–6, then 8).
    private var grades: [Int] {
        Array(Set(kanji.map(\.grade))).sorted()
    }

    // Known / seen / not yet counts over the whole list, each beside its tile colour.
    private func summary(_ progress: JoyoKanjiProgress) -> some View {
        let standings = kanji.map { progress.standing(of: $0.literal) }
        let known = standings.filter { $0 == .known }.count
        let seen = standings.filter { $0 == .seen }.count
        return HStack(spacing: 16) {
            legend("Known", count: known, standing: .known)
            legend("Seen", count: seen, standing: .seen)
            legend("Not yet", count: kanji.count - known - seen, standing: .unseen)
        }
        .font(.footnote)
        .padding(.top, 8)
    }

    // One count with a swatch of its tile colour.
    private func legend(_ label: String, count: Int, standing: JoyoKanjiStanding) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(fill(for: standing)).frame(width: 12, height: 12)
            Text("\(label) \(count)").monospacedDigit()
        }
    }

    // A kanji tile, coloured by standing; tapping opens the kanji's page.
    private func tile(_ item: JoyoKanji, standing: JoyoKanjiStanding) -> some View {
        // A tap gesture rather than a Button, ignored while a swipe is in progress: the Learn pager's
        // page swipe began on a tile and a Button fired on release, opening a kanji by accident.
        Text(item.literal)
            .font(.system(size: 20))
            .foregroundStyle(standing == .unseen ? Color.secondary : Color.primary)
            .frame(maxWidth: .infinity, minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 6).fill(fill(for: standing)))
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onTapGesture {
                guard isSwiping == false else { return }
                openKanji(item.literal)
            }
            .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(item.literal), \(standing == .known ? "known" : standing == .seen ? "seen" : "not seen yet")")
    }

    // Tile colour: strong accent for known, light accent for seen, faint grey for not met.
    private func fill(for standing: JoyoKanjiStanding) -> Color {
        switch standing {
        case .known: return Color.accentColor.opacity(0.55)
        case .seen: return Color.accentColor.opacity(0.2)
        case .unseen: return Color.secondary.opacity(0.08)
        }
    }

    // Looks the kanji up off the main actor and opens its page.
    private func openKanji(_ literal: String) {
        let store = dictionaryStore
        Task {
            let info = await Task.detached(priority: .userInitiated) {
                do {
                    return try store?.fetchKanjiInfo(for: literal)
                } catch {
                    AppLog.error(.dictionary, "jōyō map: kanji info for \(literal) failed — \(error)")
                    return nil
                }
            }.value
            presentedKanjiInfo = info
        }
    }

    // Changes whenever a note's text or a learned word changes, so the standings are recounted then.
    private var standingsKey: Int {
        var hasher = Hasher()
        for note in notesStore.notes { hasher.combine(note.id); hasher.combine(note.content.count) }
        for spelling in learnedSpellings { hasher.combine(spelling) }
        return hasher.finalize()
    }

    // The spellings of saved words marked learned, including the forms met in notes.
    private var learnedSpellings: [String] {
        wordsStore.words
            .filter { $0.learnedMark == .learned }
            .flatMap { [$0.surface] + $0.encounteredSurfaces }
    }

    // Loads the jōyō list (once) and works out the standings, both off the main actor.
    private func load() async {
        let store = dictionaryStore
        let texts = notesStore.notes.map(\.content)
        let spellings = learnedSpellings
        let needsList = kanji.isEmpty
        let (list, built) = await Task.detached(priority: .userInitiated) { () -> ([JoyoKanji], JoyoKanjiProgress) in
            var list: [JoyoKanji] = []
            guard needsList else { return (list, JoyoKanjiProgress(noteTexts: texts, learnedSpellings: spellings)) }
            do {
                list = try store?.fetchJoyoKanji() ?? []
            } catch {
                AppLog.error(.dictionary, "jōyō map: kanji list failed — \(error)")
                list = []
            }
            return (list, JoyoKanjiProgress(noteTexts: texts, learnedSpellings: spellings))
        }.value
        if needsList { kanji = list }
        progress = built
        isLoading = false
    }
}
