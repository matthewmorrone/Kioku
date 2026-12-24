import SwiftUI
import UIKit

// One example sentence in the word detail view, rendered to match the reference layout:
//   - furigana over kanji (when a segmenter + reading data are available)
//   - the target headword highlighted within the sentence
//   - a speaker button that pronounces the Japanese
//   - the English translation beneath
//
// Reuses the Read tab's resolver + renderer so the readings match the main reader exactly.
// Degrades gracefully: with no segmenter or empty reading data the furigana cache resolves
// empty and the sentence falls back to plain (still highlighted + speakable) text — the same
// "no readings → visual no-op" contract SongStepperView relies on.
struct ExampleSentenceView: View {
    let japanese: String
    let english: String
    // Candidate surfaces to highlight within the sentence (saved surface + the entry's
    // kanji/kana forms). First one found in the sentence wins; nil highlight when none match.
    let highlightSurfaces: [String]
    // The readings the word being shown has (its kana forms). A sentence whose highlighted word is
    // read otherwise (5日 as にち or にっかん under いつか) is another word's example, so it is hidden.
    // Empty means no such check.
    var acceptedReadings: [String] = []
    // True when `highlightSurfaces` leads with the exact token the dictionary's index marks as the word. That
    // token is already the right word in the right reading, so the reading and longer-word checks are skipped.
    var isHighlightVerified = false
    // The readings the dictionary's token index gives this sentence's kanji runs. They replace the
    // resolver's wherever they overlap (IndexedRubyApplier); empty leaves the resolver's alone.
    var indexedRuby: [IndexedRuby] = []
    let segmenter: (any TextSegmenting)?
    let surfaceReadingData: SurfaceReadingDataMap
    let kanjiReadingFallback: KanjiReadingFallbackMap
    let textSize: Double
    let onSpeak: (String) -> Void
    // Called with the surface of a tapped word so the host can open its dictionary entry. Nil keeps
    // the sentence's words inert.
    var onOpenWord: ((String) -> Void)? = nil
    // The dictionary entries a segment's surface names; segments with any (other than the highlighted
    // word) are underlined to show they open. Nil underlines nothing; the underlines are drawn when it
    // becomes available.
    var entryIDs: ((String) -> [Int64])? = nil
    // The entry of the word being shown, so a longer word around the highlight can be told from an
    // inflection of the word itself.
    var ownEntryID: Int64? = nil

    @AppStorage(TypographySettings.furiganaGapKey) private var furiganaGap = TypographySettings.defaultFuriganaGap
    // Computed once per appearance; nil before the resolver has run for this sentence.
    @State private var cache: LineFuriganaCache?
    // UTF-16 ranges of the segments that open an entry. Resolved after the cache, from its segments.
    @State private var underlinedRanges: [NSRange] = []
    // The highlighted word with the number written before it in the same segment (3発), accent-colored
    // and left without an underline as one unit. Nil until the sentence is segmented.
    @State private var accentRange: NSRange?

    // Distance from the top of the renderer to the first text line when furigana is rendered, so the
    // leading speaker button can align with the first HEADWORD line instead of the ruby. It comes from
    // the same RenderGeometry the renderer places its lines with. Zero on the plain-text fallback path.
    private var speakerTopInset: CGFloat {
        guard let cache, cache.furiganaBySegmentLocation.isEmpty == false else { return 0 }
        return RenderGeometry.resolve(textSize: textSize, userLineSpacing: 4, furiganaGap: furiganaGap).topInset
    }

    // Height of one line of the sentence text; the speaker is centred in a box this tall so it sits on
    // the middle of the first line.
    private var firstLineHeight: CGFloat {
        ceil(UIFont.systemFont(ofSize: textSize).lineHeight)
    }

    // The sentence as the speaker should say it: every kanji run replaced by the furigana shown over
    // it. The synthesizer guesses kanji readings on its own and can pick a different one than the
    // ruby (銀杏 read いちょう under ぎんなん), so speaking the shown readings keeps ear and eye in
    // agreement. The plain sentence when no furigana has resolved.
    private var spokenText: String {
        guard let cache, cache.furiganaBySegmentLocation.isEmpty == false else { return japanese }
        let spoken = NSMutableString(string: japanese)
        // Back to front so earlier UTF-16 locations stay valid while later runs are replaced.
        for location in cache.furiganaBySegmentLocation.keys.sorted(by: >) {
            guard let reading = cache.furiganaBySegmentLocation[location],
                  let length = cache.furiganaLengthBySegmentLocation[location],
                  location + length <= spoken.length else { continue }
            spoken.replaceCharacters(in: NSRange(location: location, length: length), with: reading)
        }
        return spoken as String
    }

    // UTF-16 range of the first highlight surface present in the sentence, for the renderer's
    // selected-highlight overlay (and the plain-text fallback's colored run).
    private var highlightRange: NSRange? {
        let ns = japanese as NSString
        for surface in highlightSurfaces where surface.isEmpty == false {
            let range = ns.range(of: surface)
            if range.location != NSNotFound { return range }
        }
        // A sentence spelling the number in digits (5日) still holds the kanji-numeral headword (五日).
        for surface in highlightSurfaces {
            guard let digitForm = KanjiNumeralDigits.digitForm(of: surface) else { continue }
            let range = ns.range(of: digitForm)
            if range.location != NSNotFound { return range }
        }
        return nil
    }

    // True once the furigana has resolved and the ruby over the highlighted word spells none of the
    // accepted readings. A run reaching past the highlight (七十五日 read しちじゅうごにち holds 五日)
    // counts whole, so it matches only when it contains an accepted reading. Kana highlights carry no
    // ruby, so they never mismatch.
    func isReadingMismatch(in cache: LineFuriganaCache) -> Bool {
        guard isHighlightVerified == false, acceptedReadings.isEmpty == false, let range = highlightRange else { return false }
        let ruby = cache.furiganaBySegmentLocation
            .filter { location, _ in
                let length = cache.furiganaLengthBySegmentLocation[location] ?? 1
                return location < range.location + range.length && location + length > range.location
            }
            .sorted { $0.key < $1.key }
            .map(\.value)
            .joined()
        guard ruby.isEmpty == false else { return false }
        let shown = KanaNormalizer.katakanaToHiragana(ruby)
        // Ruby covers only the kanji of a word, so a word with okurigana (痛み) shows いた while its
        // reading is いたみ; the accepted readings are compared with that trailing kana removed too.
        let surface = (japanese as NSString).substring(with: range)
        let okurigana = String(surface.reversed().prefix { ScriptClassifier.isPureKana(String($0)) }.reversed())
        let accepted = acceptedReadings.map(KanaNormalizer.katakanaToHiragana)
        let stems = accepted.compactMap { reading -> String? in
            let kana = KanaNormalizer.katakanaToHiragana(okurigana)
            return okurigana.isEmpty == false && reading.hasSuffix(kana) ? String(reading.dropLast(kana.count)) : nil
        }
        // A stem must equal the ruby exactly: stems can be a single kana and would otherwise match
        // inside unrelated readings.
        return accepted.contains { shown.contains($0) } == false && stems.contains(shown) == false
    }

    // True when a kana highlight sits inside a longer word of the sentence (よ inside よる, の inside
    // のんびり): that sentence is an example of the longer word, not of the one being shown. Kanji
    // highlights are left to the reading check above.
    func isHighlightInsideLongerWord(in cache: LineFuriganaCache) -> Bool {
        guard isHighlightVerified == false, let range = highlightRange,
              ScriptClassifier.isPureKana((japanese as NSString).substring(with: range)) else { return false }
        return cache.segmentationRanges.contains { segment in
            let segmentRange = NSRange(segment, in: japanese)
            return NSIntersectionRange(segmentRange, range).length > 0 && segmentRange.length > range.length
        }
    }

    var body: some View {
        Group {
            if cache.map({ isReadingMismatch(in: $0) == false && isHighlightInsideLongerWord(in: $0) == false }) ?? true {
                rowContent
            }
        }
        // Also keyed on `entryIDs`: at launch the segmenter loads before the page can look up lemmas.
        .task(id: "\(japanese)|\(entryIDs != nil)") {
            // The cache is kept, so it must not be built against the empty launch-time segmenter.
            await segmenter?.waitUntilLoaded()
            // A replaced task still holds the old `entryIDs`, so it must not write after the new one.
            guard Task.isCancelled == false else { return }
            computeCacheIfNeeded()
            if let cache {
                underlinedRanges = entryBackedRanges(in: cache.segmentationRanges, accent: accentRange)
            }
        }
    }

    // The sentence row itself: speaker, furigana'd text, translation.
    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Speaker leads the row so the play affordance is in a consistent spot for every
            // example, instead of ragged-right after sentences of varying width.
            HStack(alignment: .top, spacing: 8) {
                Button {
                    onSpeak(spokenText)
                } label: {
                    Image(systemName: "speaker.wave.2")
                        .font(.subheadline)
                        .frame(height: firstLineHeight)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                // The furigana path reserves a ruby band above the first text line; drop the
                // speaker by that band so it aligns with the headword line, not the ruby.
                .padding(.top, speakerTopInset)
                sentenceView
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(english)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var sentenceView: some View {
        if let cache, cache.furiganaBySegmentLocation.isEmpty == false {
            // Furigana path — mirrors SongLineCard.furiganaRow, adding the target highlight
            // and sizing for an inline example rather than the 28pt song headline.
            KiokuCoreTextRendererView(
                text: japanese,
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
                // Accent TEXT for the target word, not a highlight band — matches the plain
                // fallback's accent-colored run.
                accentTextRange: accentRange ?? highlightRange,
                accentTextColor: .init(Color.accentColor),
                underlinedRanges: underlinedRanges,
                debugFlags: KiokuDebugOverlayView.Flags(),
                illegalMergeLocation: nil,
                onSegmentTapped: { location, _, _ in openWord(at: location, in: cache) },
                isScrollEnabled: false
            )
        } else {
            // Plain fallback — still highlights the target word so it reads like the reference
            // even when furigana data isn't in scope.
            Text(plainAttributed)
                .font(.system(size: textSize))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // Hands the tapped segment's surface to the host, which resolves it to a dictionary entry. The
    // renderer reports the segment's UTF-16 location; taps outside any segment do nothing.
    private func openWord(at location: Int?, in cache: LineFuriganaCache) {
        guard let onOpenWord, let location else { return }
        let match = cache.segmentationRanges.first { range in
            NSRange(range, in: japanese).contains(location)
        }
        guard let match else { return }
        let surface = String(japanese[match])
        onOpenWord(surface)
    }

    // Plain-text rendering with the target surface tinted in the accent color.
    private var plainAttributed: AttributedString {
        var attributed = AttributedString(japanese)
        if let nsRange = highlightRange,
           let range = Range(nsRange, in: attributed) {
            attributed[range].foregroundColor = Color.accentColor
        }
        return attributed
    }

    // Segments the sentence and resolves per-segment readings via the Read tab's resolver,
    // exactly as SongStepperView does. Synchronous and cheap (preloaded reading map).
    private func computeCacheIfNeeded() {
        guard cache == nil else { return }
        let resolved = resolve()
        accentRange = resolved.accentRange
        cache = resolved.cache
    }

    // What the row draws from the sentence itself: its furigana cache and the accent range. An empty
    // cache when there is no segmenter, so the row falls back to plain text.
    private func resolve() -> (cache: LineFuriganaCache, accentRange: NSRange?) {
        guard let segmenter, japanese.isEmpty == false else {
            let empty = LineFuriganaCache(
                sourceText: japanese,
                segmentationRanges: [],
                furiganaBySegmentLocation: [:],
                furiganaLengthBySegmentLocation: [:]
            )
            return (empty, nil)
        }
        let edges = segmenter.longestMatchEdges(for: japanese)
        let resolved = FuriganaResolver(
            segmenter: segmenter,
            kanjiReadingFallback: kanjiReadingFallback
        ).build(
            for: japanese,
            edges: edges,
            surfaceReadingData: surfaceReadingData
        )
        let indexed = IndexedRubyApplier.apply(
            indexedRuby,
            byLocation: resolved.byLocation,
            lengthByLocation: resolved.lengthByLocation,
            segments: edges.map { NSRange($0.start..<$0.end, in: japanese) }
        )
        let split = splitRubyAtHighlight(byLocation: indexed.byLocation, lengthByLocation: indexed.lengthByLocation)
        let ranges = indexed.segments.compactMap { Range($0, in: japanese) }
        let accent = accentRangeIncludingNumber(in: ranges)
        let built = LineFuriganaCache(
            sourceText: japanese,
            segmentationRanges: ranges,
            furiganaBySegmentLocation: split.byLocation,
            furiganaLengthBySegmentLocation: split.lengthByLocation
        )
        return (built, accent)
    }

    // Whether the sentence will show at all: false for one that is another word's example (the
    // highlighted word is read otherwise, or sits inside a longer word). The Examples section asks this
    // for every candidate before counting, so its first three and its "Show N more" count only
    // sentences that appear.
    func isShown() async -> Bool {
        await segmenter?.waitUntilLoaded()
        let built = resolve().cache
        return isReadingMismatch(in: built) == false && isHighlightInsideLongerWord(in: built) == false
    }

    // The highlighted word widened over the digits that precede it in its own segment: 3発 is one word
    // (さんぱつ), so the 3 takes the accent colour with the 発 rather than sitting beside it plain.
    // Nil when the highlight is absent or its segment holds more than digits before it.
    private func accentRangeIncludingNumber(in segments: [Range<String.Index>]) -> NSRange? {
        guard let subject = highlightRange else { return nil }
        for segment in segments {
            let range = NSRange(segment, in: japanese)
            guard range.location < subject.location, NSLocationInRange(subject.location, range),
                  subject.upperBound <= range.upperBound else { continue }
            let lead = (japanese as NSString).substring(with: NSRange(location: range.location, length: subject.location - range.location))
            guard lead.isEmpty == false, lead.allSatisfy({ $0.isNumber }) else { return nil }
            return NSRange(location: range.location, length: subject.upperBound - range.location)
        }
        return nil
    }

    // The segments whose surface has a dictionary entry, as UTF-16 ranges for the underline. The
    // accent-colored highlighted word has none (colour marks it), but a longer word it is part of (化石燃料
    // around 燃料) is underlined whole: that is a different word, and the one a tap opens.
    private func entryBackedRanges(in segments: [Range<String.Index>], accent: NSRange?) -> [NSRange] {
        guard let entryIDs else { return [] }
        let subject = accent ?? highlightRange
        return segments.compactMap { segment in
            let range = NSRange(segment, in: japanese)
            let opened = entryIDs(String(japanese[segment]))
            if let subject, NSIntersectionRange(range, subject).length > 0 {
                let isLonger = range.length > subject.length && NSUnionRange(range, subject) == range
                guard isLonger, let ownEntryID, opened.contains(ownEntryID) == false else { return nil }
            }
            return opened.isEmpty ? nil : range
        }
    }

    // Splits a compound's ruby where the highlighted word ends inside it (化石 in 化石燃料), so the
    // accent colour covers only the reading of the highlighted kanji (かせき) and the rest of the
    // compound (ねんりょう) keeps the sentence colour. The split needs the highlighted word's own
    // dictionary reading to start (or end) the compound's reading; a compound that voices or
    // otherwise changes it keeps its single ruby rather than guess where to cut.
    private func splitRubyAtHighlight(
        byLocation: [Int: String],
        lengthByLocation: [Int: Int]
    ) -> (byLocation: [Int: String], lengthByLocation: [Int: Int]) {
        guard let accent = highlightRange else { return (byLocation, lengthByLocation) }
        let surface = (japanese as NSString).substring(with: accent)
        guard let listed = FuriganaResolver.listedReadings(surface, surfaceReadingData: surfaceReadingData) else {
            return (byLocation, lengthByLocation)
        }
        let readings = listed.map(KanaNormalizer.katakanaToHiragana)
        var newByLocation = byLocation
        var newLengthByLocation = lengthByLocation
        for (location, reading) in byLocation {
            guard let length = lengthByLocation[location],
                  accent.length < length,
                  accent.location >= location,
                  accent.upperBound <= location + length else { continue }
            let compound = KanaNormalizer.katakanaToHiragana(reading)
            if accent.location == location,
               let head = readings.first(where: { compound.hasPrefix($0) && compound.count > $0.count }) {
                newByLocation[location] = head
                newLengthByLocation[location] = accent.length
                newByLocation[accent.upperBound] = String(compound.dropFirst(head.count))
                newLengthByLocation[accent.upperBound] = length - accent.length
            } else if accent.upperBound == location + length,
                      let tail = readings.first(where: { compound.hasSuffix($0) && compound.count > $0.count }) {
                newByLocation[location] = String(compound.dropLast(tail.count))
                newLengthByLocation[location] = length - accent.length
                newByLocation[accent.location] = tail
                newLengthByLocation[accent.location] = accent.length
            }
        }
        return (newByLocation, newLengthByLocation)
    }
}
