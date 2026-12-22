import SwiftUI

// Renders the Learn page's sorting pass: the note's undecided words one at a time, each marked Know or
// Don't Know. Every answer is saved as it is given, so leaving part-way keeps what was sorted.
// Major sections: progress row with Undo and Done, the word with its line, the reading and meaning
// behind a tap, and the two answer buttons.
struct NoteSortView: View {
    // Fixed when the pass starts: marking a word takes it out of the page's own unsorted list.
    let words: [NoteWord]
    let dictionaryStore: DictionaryStore?
    let onDone: () -> Void

    @EnvironmentObject private var wordsStore: WordsStore

    @State private var index = 0
    @State private var isRevealed = false
    // The current word's reading and meanings, resolved off the main thread.
    @State private var content: WordCardContent?
    // Each answered word's card from before the answer, newest last, so Undo can step back.
    @State private var answered: [SavedWord?] = []

    var body: some View {
        VStack(spacing: 0) {
            header
            if words.indices.contains(index) {
                Spacer(minLength: 16)
                wordCard(words[index])
                Spacer(minLength: 16)
                answerButtons
            }
        }
        .padding(20)
        .task(id: index) { await loadContent() }
    }

    // How far through the pass the user is, with Undo and a way out.
    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                Button { undo() } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(answered.isEmpty)
                Spacer()
                Text("\(min(index + 1, words.count)) / \(words.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { onDone() }
            }
            ProgressView(value: Double(index), total: Double(max(words.count, 1)))
        }
    }

    // The word as the note's dictionary form, its line, and what it means once asked for.
    private func wordCard(_ word: NoteWord) -> some View {
        VStack(spacing: 20) {
            Text(word.card.surface)
                .font(.system(size: 48, weight: .bold))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text(highlightedLine(word))
                .font(.title3)
                .multilineTextAlignment(.center)
            // The revealed text takes the button's place, in a box tall enough for either so the word
            // above doesn't move.
            Group {
                if isRevealed {
                    revealedContent
                } else {
                    Button("Show Meaning") { isRevealed = true }
                        .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .top)
        }
    }

    // The reading, when it isn't already the word itself, and the meanings.
    @ViewBuilder
    private var revealedContent: some View {
        if let content {
            VStack(spacing: 6) {
                if let kana = content.kana, kana != content.surface {
                    Text(kana).font(.title2)
                }
                Text(content.meanings.joined(separator: "; "))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        } else {
            ProgressView()
        }
    }

    // Don't Know on the left, Know on the right, matching the flashcards' Again and Know.
    private var answerButtons: some View {
        HStack(spacing: 12) {
            answerButton("Don't Know", state: .notLearned)
            answerButton("Know", state: .learned)
        }
    }

    // One answer, in the color the word's mark has everywhere else.
    private func answerButton(_ title: String, state: LearnedState) -> some View {
        Button { answer(state) } label: {
            Label(title, systemImage: LearnedStateStyle.menuIcon(for: state))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(LearnedStateStyle.color(for: state))
    }

    // The word's line with the word itself in the accent color.
    private func highlightedLine(_ word: NoteWord) -> AttributedString {
        let line = word.line as NSString
        let range = word.rangeInLine
        guard range.location >= 0, NSMaxRange(range) <= line.length else { return AttributedString(word.line) }
        var occurrence = AttributedString(line.substring(with: range))
        occurrence.foregroundColor = .accentColor
        var before = AttributedString(line.substring(to: range.location))
        before.foregroundColor = .secondary
        var after = AttributedString(line.substring(from: NSMaxRange(range)))
        after.foregroundColor = .secondary
        return before + occurrence + after
    }

    // Marks the current word and moves on, leaving the pass after the last one.
    private func answer(_ state: LearnedState) {
        guard words.indices.contains(index) else { return }
        answered.append(wordsStore.markSorted(words[index].card, as: state))
        move(to: index + 1)
        if index >= words.count { onDone() }
    }

    // Takes back the last answer and shows its word again.
    private func undo() {
        guard let previous = answered.popLast(), index > 0 else { return }
        wordsStore.undoMarkSorted(entryID: words[index - 1].id, previous: previous)
        move(to: index - 1)
    }

    // Shows the word at `newIndex` with its meaning hidden again.
    private func move(to newIndex: Int) {
        content = nil
        isRevealed = false
        index = newIndex
    }

    // Resolves the current word's reading and meanings, through the resolver the study cards use, so
    // the pass shows what a flashcard will: the user's own card when the word is already saved, read the
    // way this note reads it.
    private func loadContent() async {
        guard words.indices.contains(index), let dictionaryStore else { return }
        let word = words[index]
        let card = wordsStore.word(forEntryID: word.id) ?? word.card
        let entry = word.entry
        let reading = word.reading
        let resolved = await Task.detached(priority: .userInitiated) {
            WordCardContentResolver.resolve(word: card, entry: entry, store: dictionaryStore, noteReading: reading)
        }.value
        guard Task.isCancelled == false else { return }
        content = resolved
    }
}
