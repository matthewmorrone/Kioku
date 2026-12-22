import SwiftUI

// The step between picking a coverage cell (or "Study All Words") and actually launching a
// session: shows how many words are in play and lets the user cap the session size — the same
// control (`LearnCountPicker`) Learn's own start screens expose, which a
// Coverage-launched session used to skip entirely by auto-starting straight into the full cell.
struct CoverageStudyLaunchSheet: View {
    let selection: CoverageStudySelection
    @Binding var count: Int
    let onStart: (CoverageStudyMode) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selection.title).font(.headline)
                        Text("\(selection.words.count) words available")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    LearnCountPicker(label: "Items", count: $count)
                }
                Section {
                    ForEach(CoverageStudyMode.allCases) { mode in
                        Button { onStart(mode) } label: {
                            Label(mode.title, systemImage: mode.systemImage)
                        }
                    }
                }
            }
            .navigationTitle("Study")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
