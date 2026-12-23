import XCTest
@testable import Kioku

// Manual harness: segments the Moonlight Densetsu lyrics with the app's real
// segmenter (longest-match + deinflection) and dumps, per line, the chosen
// surface tokens and their lemmas — the "stemmed result". Also emits a flat,
// de-duplicated lemma vocabulary used to bias transcription / drive word-level
// alignment. Prints between grep-able markers. Skipped by default so it doesn't inflate the
// passing-test count; opt in with `KIOKU_RUN_DUMPS=1 xcodebuild test ... -only-testing:KiokuTests/StemmedLyricsDumpTests`.
@MainActor
final class StemmedLyricsDumpTests: XCTestCase {

    func testDumpStemmedLyrics() throws {
        guard ProcessInfo.processInfo.environment["KIOKU_RUN_DUMPS"] != nil else {
            throw XCTSkip("Set KIOKU_RUN_DUMPS=1 to print this dump")
        }
        guard let lyricsURL = Bundle(for: type(of: self)).url(forResource: "muunraito-densetsu.note", withExtension: "txt") else {
            throw XCTSkip("Moonlight Densetsu's lyrics aren't in the test bundle.")
        }
        let lines = try String(contentsOf: lyricsURL, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { $0.isEmpty == false }
        let resources = try TestReadResources.shared()
        let segmenter = resources.segmenter

        var vocab: [String] = []
        var seen = Set<String>()

        print(">>>STEMMED_BEGIN")
        for (i, line) in lines.enumerated() {
            let edges = segmenter.longestMatchResult(for: line).selectedEdges
            let tokens = edges.map { edge -> String in
                let lemma = segmenter.preferredLemma(for: edge.surface) ?? edge.lemma
                for w in [edge.surface, lemma] where w.isEmpty == false && seen.insert(w).inserted {
                    vocab.append(w)
                }
                return lemma.isEmpty || lemma == edge.surface ? edge.surface : "\(edge.surface)→\(lemma)"
            }
            print(String(format: "%2d  %@", i + 1, tokens.joined(separator: " | ")))
        }
        print(">>>STEMMED_END")

        // Flat vocabulary (surfaces + lemmas) for prompt biasing / word alignment.
        print(">>>VOCAB_BEGIN")
        print(vocab.joined(separator: "\n"))
        print(">>>VOCAB_END")

        XCTAssertFalse(vocab.isEmpty)
    }
}
