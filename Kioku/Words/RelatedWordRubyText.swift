import SwiftUI

// One related word's headword drawn with furigana for the Related Words rows of the word page. It
// resolves the readings and draws them with the same FuriganaResolver and KiokuCoreTextRendererView
// the example sentences use, so a word reads the same here as inside a sentence. Until the readings
// resolve, or with no segmenter, the headword draws as plain text.
struct RelatedWordRubyText: View {
    let surface: String
    let segmenter: (any TextSegmenting)?
    let surfaceReadingData: SurfaceReadingDataMap
    let kanjiReadingFallback: KanjiReadingFallbackMap
    var textSize: Double = 17

    @AppStorage(TypographySettings.furiganaGapKey) private var furiganaGap = TypographySettings.defaultFuriganaGap
    // Resolved once per appearance; nil before the resolver has run.
    @State private var cache: LineFuriganaCache?

    var body: some View {
        Group {
            if let cache, cache.furiganaBySegmentLocation.isEmpty == false {
                KiokuCoreTextRendererView(
                    text: surface,
                    segmentationRanges: cache.segmentationRanges,
                    furiganaBySegmentLocation: cache.furiganaBySegmentLocation,
                    furiganaLengthBySegmentLocation: cache.furiganaLengthBySegmentLocation,
                    isFuriganaVisible: true,
                    isVisualEnhancementsEnabled: true,
                    isColorAlternationEnabled: false,
                    textSize: .constant(textSize),
                    lineSpacing: 4,
                    kerning: 0,
                    furiganaGap: furiganaGap,
                    evenSegmentColor: .label,
                    oddSegmentColor: .label,
                    isLineWrappingEnabled: true,
                    isRubySpacingEnabled: true,
                    selectedHighlightRange: nil,
                    playbackHighlightRange: nil,
                    selectionHighlightColor: .clear,
                    playbackHighlightColor: .clear,
                    unknownSegmentLocations: [],
                    isHighlightUnknownEnabled: false,
                    unknownSegmentColor: .label,
                    accentTextRange: nil,
                    accentTextColor: .init(Color.accentColor),
                    underlinedRanges: [],
                    debugFlags: KiokuDebugOverlayView.Flags(),
                    illegalMergeLocation: nil,
                    onSegmentTapped: { _, _, _ in },
                    isScrollEnabled: false
                )
                .allowsHitTesting(false)
            } else {
                // The renderer pads its text 4 pt left and 8 pt below, and the row pulls that back; the
                // plain headword (kana-only words have no ruby) takes the same padding so the pull-back
                // lines it up with the lines under it instead of shifting it left onto the gloss.
                Text(surface)
                    .font(.system(size: textSize, weight: .medium))
                    .padding(.leading, 4)
                    .padding(.bottom, 8)
            }
        }
        .onAppear(perform: resolveIfNeeded)
    }

    // Segments the headword and resolves its readings through the Read tab's resolver, as the example
    // sentences do. Cheap: the reading map is preloaded.
    private func resolveIfNeeded() {
        guard cache == nil, let segmenter, surface.isEmpty == false else { return }
        let edges = segmenter.longestMatchEdges(for: surface)
        let resolved = FuriganaResolver(
            segmenter: segmenter,
            kanjiReadingFallback: kanjiReadingFallback
        ).build(for: surface, edges: edges, surfaceReadingData: surfaceReadingData)
        cache = LineFuriganaCache(
            sourceText: surface,
            segmentationRanges: edges.map { $0.start..<$0.end },
            furiganaBySegmentLocation: resolved.byLocation,
            furiganaLengthBySegmentLocation: resolved.lengthByLocation
        )
    }
}
