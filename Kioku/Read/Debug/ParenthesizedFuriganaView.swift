import SwiftUI

// Review list for readings written in parentheses after a word, 刃(やいば), to be turned into furigana
// (Read tab debug menu). Layout: a row with All/None and Apply, then one row per find: a checkmark, the
// line it is on with the parentheses struck through, and the word with the reading as furigana.
struct ParenthesizedFuriganaView: View {
    let text: String
    // Whether the dictionary is loaded.
    let isReady: Bool
    let find: (String) async -> [ParenthesizedFurigana]
    // Applies the accepted finds to the text they were found in; false when the note had changed.
    let onApply: ([ParenthesizedFurigana], String) async -> Bool

    // nil while searching.
    @State private var finds: [ParenthesizedFurigana]?
    @State private var contexts: [Int: TextLineContext] = [:]
    @State private var acceptedIDs: Set<Int> = []
    @State private var searchedText = ""
    @State private var isApplying = false

    var body: some View {
        List {
            if let finds, isApplying == false {
                if finds.isEmpty {
                    Text("No readings in parentheses").foregroundStyle(.secondary)
                } else {
                    HStack {
                        Button(acceptedIDs.count == finds.count ? "None" : "All") {
                            acceptedIDs = acceptedIDs.count == finds.count ? [] : Set(finds.map(\.id))
                        }
                        Spacer()
                        Button("Apply \(acceptedIDs.count)") { apply(finds) }
                            .fontWeight(.semibold)
                            .disabled(acceptedIDs.isEmpty)
                    }
                    .buttonStyle(.borderless)
                    ForEach(finds) { row($0) }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        // Reruns when the note changes, by this tool too, or the dictionary arrives.
        .task(id: isReady ? text : nil) { await search() }
    }

    // Looks for readings in the note as it is now. Those the dictionary lists start accepted.
    private func search() async {
        finds = nil
        guard isReady else { return }
        let source = text
        let found = await find(source)
        guard Task.isCancelled == false else { return }
        let lines = TextLineContext.contexts(for: found.compactMap(\.removals.first), in: source)
        contexts = Dictionary(uniqueKeysWithValues: zip(found.map(\.id), lines))
        acceptedIDs = Set(found.filter(\.isListed).map(\.id))
        searchedText = source
        finds = found
    }

    // Applies what's accepted; the note's new text then restarts the search, leaving the skipped ones.
    private func apply(_ finds: [ParenthesizedFurigana]) {
        let accepted = finds.filter { acceptedIDs.contains($0.id) }
        let source = searchedText
        isApplying = true
        Task {
            _ = await onApply(accepted, source)
            isApplying = false
        }
    }

    // One find, dimmed while skipped; the whole row toggles it.
    private func row(_ find: ParenthesizedFurigana) -> some View {
        let isAccepted = acceptedIDs.contains(find.id)
        return Button {
            if isAccepted { acceptedIDs.remove(find.id) } else { acceptedIDs.insert(find.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isAccepted ? "checkmark.circle.fill" : "circle")
                    .scaledFont(size: 20)
                    .foregroundStyle(isAccepted ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    if let context = contexts[find.id] {
                        Text(line(find, in: context))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    SongFixRubyText(markup: find.markup)
                    if find.isListed == false {
                        Text("Not a dictionary reading")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .opacity(isAccepted ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(find.markup)
        .accessibilityAddTraits(isAccepted ? .isSelected : [])
    }

    // The find's line with its (first) parentheses struck through.
    private func line(_ find: ParenthesizedFurigana, in context: TextLineContext) -> AttributedString {
        var removed = AttributedString((searchedText as NSString).substring(with: find.removals[0]))
        removed.strikethroughStyle = .single
        return AttributedString("\(context.lineNumber)  \(context.before)") + removed + AttributedString(context.after)
    }
}
