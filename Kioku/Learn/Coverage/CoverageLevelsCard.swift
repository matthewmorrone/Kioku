import SwiftUI

// Renders the Learn page's JLPT breakdown: one row per level the note's words fall in, with its learned
// count, tappable New/Learning/Learned/Mastered chips that study exactly that cell's words, and a word
// list the row expands to show.
struct CoverageLevelsCard: View {
    let coverage: NoteCoverage
    // Called with a tapped stage chip's words, to choose an activity for them.
    let onStudy: (CoverageStudySelection) -> Void
    // Called with a word tapped in an expanded row.
    let onOpenWord: (SavedWord) -> Void

    // Which level rows are expanded to show their word list — keyed by the same optional JLPT
    // N-number as NoteCoverageLevel.level, so "No level" (nil) can be tracked too.
    @State private var expandedLevels: Set<Int?> = []

    // Every level stacked in a single card (one rounded rectangle, thin dividers between rows)
    // instead of one List Section per level — that gave each level its own header/footer inset,
    // which added up to more empty chrome than content on notes with several levels present.
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(coverage.levels.enumerated()), id: \.element.level) { index, level in
                if index > 0 {
                    Divider().padding(.leading, 14)
                }
                levelRow(level)
                    // One row stands for them all: the whole card can run past the screen's edge.
                    .tourTarget(index == 0 ? .noteLearnLevels : nil)
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    // One level row: a single tappable header line (level label + "x/y learned" caption +
    // chevron) that expands to reveal the word list, plus the three stage chips. Collapsing the
    // header and chevron into one line (instead of a full-width chevron button below the chips)
    // removes a whole row's worth of height per level.
    private func levelRow(_ level: NoteCoverageLevel) -> some View {
        let isExpanded = expandedLevels.contains(level.level)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isExpanded {
                        expandedLevels.remove(level.level)
                    } else {
                        expandedLevels.insert(level.level)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(levelTitle(level.level))
                        .font(.subheadline.weight(.semibold))
                        .frame(minWidth: 48, alignment: .leading)
                    Text("\(level.learnedCount)/\(level.total) learned")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                stageChip(level, .new, "New")
                stageChip(level, .learning, "Learning")
                stageChip(level, .learned, "Learned")
                stageChip(level, .mastered, "Mastered")
            }

            if isExpanded {
                wordList(level)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // The expanded word list for a level: every word rendered as a small wrapping chip, tinted by
    // its own mastery stage (see stageColor) instead of grouped under New/Learning/Learned text
    // headers — the color carries the distinction, so the chips read as distinct at a glance
    // without needing a label to sort them into. Tapping a chip opens that word's WordDetailView.
    private func wordList(_ level: NoteCoverageLevel) -> some View {
        FlowLayout(spacing: 6) {
            ForEach(MasteryStage.allCases, id: \.self) { stage in
                ForEach(level.words(in: stage)) { word in
                    Button {
                        onOpenWord(word)
                    } label: {
                        Text(word.surface)
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(stageColor(stage).opacity(0.25), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // Traffic-light progression from unstarted to mastered, used to tint word chips in wordList.
    private func stageColor(_ stage: MasteryStage) -> Color {
        switch stage {
        case .new: return .gray
        case .learning: return .orange
        case .learned: return .green
        case .mastered: return .blue
        }
    }

    // A single tappable stage chip. Tapping a non-empty chip resolves its words and opens the
    // mode chooser; an empty chip is disabled.
    private func stageChip(_ level: NoteCoverageLevel, _ stage: MasteryStage, _ title: String) -> some View {
        let words = level.words(in: stage)
        return Button {
            onStudy(CoverageStudySelection(
                title: "\(levelTitle(level.level)) · \(title)",
                words: words
            ))
        } label: {
            VStack(spacing: 2) {
                Text("\(words.count)").font(.headline.monospacedDigit())
                Text(title).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(words.isEmpty)
        .opacity(words.isEmpty ? 0.4 : 1)
    }

    // Human label for a JLPT level row: "N5"…"N1", or "No level" for words not on any list.
    private func levelTitle(_ level: Int?) -> String {
        guard let level else { return "No level" }
        return DictionaryStore.jlptLabel(for: level)
    }
}
