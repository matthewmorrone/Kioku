import Foundation

// Rewrites part of a cue's text while keeping its word timings pointed at the right characters —
// used when the note's text is edited in place (English → katakana) and the saved alignment should
// follow without a re-align. The audio didn't change, so no time moves: checkpoints before the edit
// stay put, the ones inside it merge into one covering the new text (at the earliest of their
// times), and the ones after it shift by the change in length.
nonisolated enum CueTextReplacement {
    // The one contiguous edit that turns `old` into `new`, found by trimming their common prefix and
    // suffix: the UTF-16 range of `old` that was replaced and what replaced it. Nil when the texts are
    // equal.
    static func singleEdit(from old: String, to new: String) -> (range: NSRange, replacement: String)? {
        let oldText = old as NSString
        let newText = new as NSString
        let shortest = min(oldText.length, newText.length)
        var prefix = 0
        while prefix < shortest, oldText.character(at: prefix) == newText.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < shortest - prefix, oldText.character(at: oldText.length - 1 - suffix) == newText.character(at: newText.length - 1 - suffix) { suffix += 1 }
        let range = NSRange(location: prefix, length: oldText.length - prefix - suffix)
        let replacement = newText.substring(with: NSRange(location: prefix, length: newText.length - prefix - suffix))
        guard range.length > 0 || replacement.isEmpty == false else { return nil }
        return (range, replacement)
    }

    // `cue` with the UTF-16 `range` of its text replaced by `replacement`; nil if the range doesn't
    // fit the cue's text.
    static func replacing(_ range: NSRange, with replacement: String, in cue: SubtitleCue) -> SubtitleCue? {
        let text = cue.text as NSString
        guard range.location >= 0, NSMaxRange(range) <= text.length else { return nil }
        let newLength = (replacement as NSString).length
        let delta = newLength - range.length
        var updated = cue
        updated.text = text.replacingCharacters(in: range, with: replacement)

        var kept: [CueCharTiming] = []
        var mergedTime: Int?
        for cp in cue.checkpoints {
            let end = cp.charOffsetInCue + cp.charLength
            if end <= range.location {
                kept.append(cp)
            } else if cp.charOffsetInCue >= NSMaxRange(range) {
                kept.append(CueCharTiming(timeMs: cp.timeMs, charOffsetInCue: cp.charOffsetInCue + delta, charLength: cp.charLength))
            } else {
                mergedTime = min(mergedTime ?? cp.timeMs, cp.timeMs)
            }
        }
        if let mergedTime, newLength > 0 {
            kept.append(CueCharTiming(timeMs: mergedTime, charOffsetInCue: range.location, charLength: newLength))
        }
        updated.checkpoints = kept.sorted { $0.charOffsetInCue < $1.charOffsetInCue }
        return updated
    }

    // `cues` with each edit applied to the cue whose note line (`lineRanges`, one per cue) holds it,
    // word timings kept. `edits` must run last-first so earlier offsets in a shared cue stay valid.
    // nil when nothing in the cues changed.
    static func applying(_ edits: [TextConversion], to cues: [SubtitleCue], lineRanges: [NSRange?]) -> [SubtitleCue]? {
        var updated = cues
        var changed = false
        for edit in edits {
            guard let i = lineRanges.firstIndex(where: { $0.map { NSLocationInRange(edit.range.location, $0) } == true }),
                  i < updated.count, let lineRange = lineRanges[i] else { continue }
            let cueText = updated[i].text as NSString
            // The cue normally matches its note line character for character; if it doesn't, fall
            // back to the edited text wherever it appears in the cue.
            var local = NSRange(location: edit.range.location - lineRange.location, length: edit.range.length)
            if NSMaxRange(local) > cueText.length || cueText.substring(with: local) != edit.original {
                local = cueText.range(of: edit.original)
            }
            guard local.location != NSNotFound,
                  let cue = replacing(local, with: edit.replacement, in: updated[i]) else { continue }
            updated[i] = cue
            changed = true
        }
        return changed ? updated : nil
    }
}
