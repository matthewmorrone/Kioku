import SwiftUI

// Regex search and replace over the open note or, when chosen, every note (Read tab debug menu).
// Layout: the pattern and replacement fields with the scope picker, an inline message for a pattern
// that doesn't parse and the Replace button; then the preview, one section per note, each row showing
// a line before and after. Nothing is written until Replace is confirmed.
struct RegexReplaceView: View {
    let text: String
    let openNoteID: UUID?
    let notes: [Note]
    // Writes the replacements and returns how many were made.
    let onApply: ([RegexNoteMatches]) -> Int

    @State private var pattern = ""
    @State private var template = ""
    @State private var includesAllNotes = false
    @State private var results: [RegexNoteMatches] = []
    @State private var isPatternInvalid = false
    @State private var isConfirming = false
    @State private var replacedCount: Int?
    // Stands in for the open note's id until it is saved and has one.
    @State private var unsavedNoteID = UUID()

    private var matchCount: Int { results.reduce(0) { $0 + $1.matchCount } }
    private var changeCount: Int { results.reduce(0) { $0 + $1.changes.count } }
    private var changedNoteCount: Int { results.count { $0.changes.isEmpty == false } }

    var body: some View {
        List {
            Section {
                TextField("Pattern", text: $pattern)
                    .font(.body.monospaced())
                if isPatternInvalid {
                    Text("Invalid pattern")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                TextField("Replacement", text: $template)
                    .font(.body.monospaced())
                Picker("Scope", selection: $includesAllNotes) {
                    Text("This Note").tag(false)
                    Text("All Notes").tag(true)
                }
                .pickerStyle(.segmented)
                Button("Replace \(changeCount)") { isConfirming = true }
                    .disabled(changeCount == 0)
            } footer: {
                Text("$1 inserts the first group, \\n a line break.")
            }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)

            if let replacedCount {
                Text("Replaced \(replacedCount)").foregroundStyle(.secondary)
            }
            if pattern.isEmpty == false, isPatternInvalid == false {
                Text(matchCount == 1 ? "1 match" : "\(matchCount) matches").foregroundStyle(.secondary)
            }
            ForEach(results) { result in
                Section {
                    ForEach(Array(zip(result.changes, result.contexts)), id: \.0.id) { change, context in
                        row(change, in: context)
                    }
                } header: {
                    if includesAllNotes { Text(result.title) }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: search) { await refresh() }
        .onChange(of: pattern) { _, _ in replacedCount = nil }
        .alert(confirmationTitle, isPresented: $isConfirming) {
            Button("Replace", role: .destructive) { replacedCount = onApply(results) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone.")
        }
    }

    // The number of changes, and of notes when more than the open one can change.
    private var confirmationTitle: String {
        let changes = changeCount == 1 ? "1 match" : "\(changeCount) matches"
        guard includesAllNotes else { return "Replace \(changes)?" }
        return "Replace \(changes) in \(changedNoteCount == 1 ? "1 note" : "\(changedNoteCount) notes")?"
    }

    // What to search: the open note's live text, and the other notes as stored when all are included.
    private var search: RegexSearch {
        let openID = openNoteID ?? unsavedNoteID
        var sources = [RegexSearchSource(
            noteID: openID,
            isOpenNote: true,
            title: notes.first { $0.id == openID }?.resolvedTitle ?? "This Note",
            text: text
        )]
        if includesAllNotes {
            sources += notes.filter { $0.id != openID }.map {
                RegexSearchSource(noteID: $0.id, isOpenNote: false, title: $0.resolvedTitle, text: $0.content)
            }
        }
        return RegexSearch(pattern: pattern, template: template, sources: sources)
    }

    // Reruns the search shortly after the last keystroke. The old results go first, so Replace can't
    // write a preview that no longer matches the fields.
    private func refresh() async {
        results = []
        isPatternInvalid = false
        guard pattern.isEmpty == false else { return }
        try? await Task.sleep(for: .milliseconds(250))
        guard Task.isCancelled == false else { return }
        do {
            let found = try await search.run()
            if Task.isCancelled == false { results = found }
        } catch {
            // The only failure is a pattern that doesn't parse, and the field says so.
            if Task.isCancelled == false { isPatternInvalid = true }
        }
    }

    // One change: its line as it is, with the match struck through, and as it would become.
    private func row(_ change: TextConversion, in context: TextLineContext) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Line \(context.lineNumber)")
                .font(.caption)
                .foregroundStyle(.secondary)
            line(context, middle: change.original) {
                $0.strikethroughStyle = .single
                $0.foregroundColor = .red
            }
            .foregroundStyle(.secondary)
            line(context, middle: change.replacement) { $0.foregroundColor = .accentColor }
        }
    }

    // The line with `middle` in the match's place, styled by `style`. Line breaks show as ↵, so adding
    // or removing one is visible.
    private func line(_ context: TextLineContext, middle: String, style: (inout AttributedString) -> Void) -> Text {
        var changed = AttributedString(middle.replacingOccurrences(of: "\n", with: "↵"))
        style(&changed)
        return Text(AttributedString(context.before) + changed + AttributedString(context.after))
    }
}
