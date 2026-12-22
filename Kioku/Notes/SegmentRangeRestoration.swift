import Foundation

// Pure restoration of a note's persisted order-only segments (`Note.segments`) into a UTF-16
// furigana map. Extracted out of ReadView so screens that don't own a ReadView instance (e.g.
// SongStepperView) can still restore the exact readings the user sees/pinned on the Read tab,
// rather than recomputing fresh defaults. ReadView's own instance methods of the same names
// (ReadView+SegmentBuilding.swift) delegate here so every existing call site is unaffected.
nonisolated enum SegmentRangeRestoration {
    // Validates persisted order-only segments: concatenated surfaces must equal the source text.
    // Empty or mismatched inputs return nil, signaling the caller should recompute from scratch.
    static func normalizedSegmentRanges(_ segments: [SegmentRange]?, for sourceText: String) -> [SegmentRange]? {
        guard let segments, segments.isEmpty == false else { return nil }

        let utf16TotalLength = sourceText.utf16.count
        guard utf16TotalLength > 0 else { return nil }

        // Drop empty-surface entries while checking that remaining surfaces concatenate to source.
        let filtered = segments.filter { $0.surface.isEmpty == false }
        guard filtered.isEmpty == false else { return nil }

        // Walk one index forward per segment (O(n) total) rather than recomputing a UTF-16 offset
        // index from the string start each iteration (O(n²)).
        let utf16View = sourceText.utf16
        var startIndex = sourceText.startIndex
        var consumed = 0
        for segmentRange in filtered {
            let surfaceLength = segmentRange.surface.utf16.count
            guard consumed + surfaceLength <= utf16TotalLength,
                  let endIndex = utf16View.index(startIndex, offsetBy: surfaceLength, limitedBy: sourceText.endIndex),
                  startIndex < endIndex,
                  String(sourceText[startIndex..<endIndex]) == segmentRange.surface else {
                return nil
            }
            startIndex = endIndex
            consumed += surfaceLength
        }
        guard consumed == utf16TotalLength else { return nil }

        return filtered
    }

    // Reconciles existing persisted segments against an updated note content by keeping the
    // longest leading run of segments whose surfaces match a prefix of newContent, the longest
    // trailing run whose surfaces match a suffix, and collapsing the diverging middle into a
    // single stub segment. This preserves user splits/merges/furigana for every segment outside
    // the edited region. Returns nil when newContent is empty.
    static func reconcileSegments(_ existing: [SegmentRange], to newContent: String) -> [SegmentRange]? {
        let newUTF16 = newContent.utf16.count
        guard newUTF16 > 0 else { return nil }

        let lengths = existing.map { $0.surface.utf16.count }

        // Walk from the front: accept each segment whose surface matches the corresponding
        // UTF-16 slice of newContent starting at the current prefix cursor.
        var prefixCount = 0
        var prefixOffset = 0
        for (index, segment) in existing.enumerated() {
            let length = lengths[index]
            guard length > 0, prefixOffset + length <= newUTF16 else { break }
            let startIndex = String.Index(utf16Offset: prefixOffset, in: newContent)
            let endIndex = String.Index(utf16Offset: prefixOffset + length, in: newContent)
            guard startIndex < endIndex,
                  String(newContent[startIndex..<endIndex]) == segment.surface else { break }
            prefixCount += 1
            prefixOffset += length
        }

        // If the entire existing array already matches new content exactly, pass through.
        if prefixCount == existing.count, prefixOffset == newUTF16 {
            return existing
        }

        // Walk from the back, halting before prefixCount so prefix and suffix cannot overlap.
        var suffixCount = 0
        var suffixStartInNew = newUTF16
        var i = existing.count - 1
        while i >= prefixCount {
            let length = lengths[i]
            let startOffset = suffixStartInNew - length
            guard length > 0, startOffset >= prefixOffset else { break }
            let startIndex = String.Index(utf16Offset: startOffset, in: newContent)
            let endIndex = String.Index(utf16Offset: suffixStartInNew, in: newContent)
            guard startIndex < endIndex,
                  String(newContent[startIndex..<endIndex]) == existing[i].surface else { break }
            suffixCount += 1
            suffixStartInNew = startOffset
            i -= 1
        }

        var reconciled: [SegmentRange] = []
        reconciled.append(contentsOf: existing.prefix(prefixCount))
        if suffixStartInNew > prefixOffset {
            let startIndex = String.Index(utf16Offset: prefixOffset, in: newContent)
            let endIndex = String.Index(utf16Offset: suffixStartInNew, in: newContent)
            // The changed middle stays one raw stub; the segmenter fills it in with the whole
            // text's context when the note is next shown (segmentsAfterEdit).
            reconciled.append(SegmentRange(surface: String(newContent[startIndex..<endIndex]), needsSegmentation: true))
        }
        reconciled.append(contentsOf: existing.suffix(suffixCount))

        // Stubs left by earlier keystrokes next to this one join it, so one edited stretch is one stub.
        var coalesced: [SegmentRange] = []
        for segment in reconciled {
            if segment.needsSegmentation == true, coalesced.last?.needsSegmentation == true {
                coalesced[coalesced.count - 1].surface += segment.surface
            } else {
                coalesced.append(segment)
            }
        }
        return coalesced.isEmpty ? nil : coalesced
    }

    // The user's word picks from persisted segments, keyed by each segment's UTF-16 start.
    static func chosenEntryIDsFromSegmentRanges(_ segments: [SegmentRange]) -> [Int: Int64] {
        var byLocation: [Int: Int64] = [:]
        var cursor = 0
        for segment in segments {
            if let chosenEntryID = segment.chosenEntryID {
                byLocation[cursor] = chosenEntryID
            }
            cursor += segment.surface.utf16.count
        }
        return byLocation
    }

    // The readings the user pinned, from persisted segments flagged `readingPinned`: every furigana
    // entry of a flagged segment, keyed by its absolute UTF-16 location.
    static func pinnedFuriganaFromSegmentRanges(_ segments: [SegmentRange]) -> [Int: String] {
        var byLocation: [Int: String] = [:]
        var cursor = 0
        for segment in segments {
            if segment.readingPinned == true, let annotations = segment.furigana {
                for annotation in annotations where annotation.end > annotation.start {
                    byLocation[cursor + annotation.start] = annotation.reading
                }
            }
            cursor += segment.surface.utf16.count
        }
        return byLocation
    }

    // Extracts absolute-offset furigana maps from persisted order-only segments by walking
    // the surface cursor. Annotations are stored segment-relative and rebased here.
    static func furiganaFromSegmentRanges(_ segments: [SegmentRange]) -> (byLocation: [Int: String], lengthByLocation: [Int: Int]) {
        var byLocation: [Int: String] = [:]
        var lengthByLocation: [Int: Int] = [:]
        var cursor = 0
        for segment in segments {
            let surfaceLength = segment.surface.utf16.count
            if let annotations = segment.furigana {
                for annotation in annotations {
                    let absoluteStart = cursor + annotation.start
                    let length = annotation.end - annotation.start
                    guard length > 0 else { continue }
                    byLocation[absoluteStart] = annotation.reading
                    lengthByLocation[absoluteStart] = length
                }
            }
            cursor += surfaceLength
        }
        return (byLocation: byLocation, lengthByLocation: lengthByLocation)
    }
}
