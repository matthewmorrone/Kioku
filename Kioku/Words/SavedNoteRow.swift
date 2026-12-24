import SwiftUI

// One source note in the word page's Saved section. Layout: the note's title in bold with a note icon
// before it and a chevron at the trailing edge, then the note's lines the word occurs in as a block
// quote on a tinted panel, between a large 「 at its top left and a 」 at its bottom right.
struct SavedNoteRow: View {
    let title: String
    let lines: [(text: AttributedString, isPointed: Bool)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if lines.isEmpty == false {
                quote
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    // The excerpt between its corner brackets. The brackets are decoration, so VoiceOver skips them.
    private var quote: some View {
        HStack(alignment: .top, spacing: 6) {
            bracket("「")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text)
                        .font(.subheadline)
                        .foregroundStyle(line.isPointed ? .primary : .secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            bracket("」")
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    // One large corner bracket in the accent color.
    private func bracket(_ mark: String) -> some View {
        Text(mark)
            .font(.title2.weight(.semibold))
            .foregroundStyle(Color.accentColor.opacity(0.7))
            .accessibilityHidden(true)
    }
}
