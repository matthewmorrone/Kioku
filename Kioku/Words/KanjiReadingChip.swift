import SwiftUI

// One on'yomi or kun'yomi reading of a kanji, on the word page's kanji rows (compact) and on the kanji
// page. Layout: the reading in kana, then, when it has okurigana, the written word in a lighter tone
// (まず 先ず), all in one capsule.
struct KanjiReadingChip: View {
    let reading: KanjiReading
    var isCompact = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: isCompact ? 4 : 6) {
            Text(reading.kana)
            if let written = reading.written {
                Text(written)
                    .foregroundStyle(.secondary)
            }
        }
        .font(isCompact ? .caption.weight(.medium) : .body)
        .lineLimit(1)
        .padding(.horizontal, isCompact ? 7 : 10)
        .padding(.vertical, isCompact ? 3 : 4)
        .background(Color.secondary.opacity(isCompact ? 0.15 : 0.12), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}
