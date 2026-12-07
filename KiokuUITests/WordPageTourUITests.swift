import XCTest

// The UI-test flavour of the word page tour (the other is the in-app tour, Kioku/Words/WordPageTour.swift;
// scripts/word-page-tour.sh MODE=ui|inapp picks one). It opens each word the way a person does, typing
// it into Words search and tapping the result, scrolls the detail sheet top to bottom with a screenshot
// per step, and flags what looks wrong. iOS shows its "running UI automation" indicator while it runs.
//
// Skips unless WORD_TOUR_WORDS is set (the script does that): a JSON list [[entryID, "surface"], …].
// Per page it checks: the sheet opened and shows a Definition; no spinner after the page settled; no
// on-screen text that reads like an error or a leaked placeholder. Findings are collected in an attached
// "word-tour-report" and fail the test at the end, so one bad page never hides the rest.
final class WordPageTourUITests: KiokuUITestCase {
    // Text that means something rendered wrongly. Matched against every static text on the page.
    private let suspectText = try? NSRegularExpression(
        pattern: "error|failed|unavailable|couldn.t|\\(null\\)|\\bnil\\b|\\bNaN\\b|Optional\\(|\\$\\{",
        options: [.caseInsensitive]
    )

    // Drives the tour: reads the words, visits each page, then reports every finding at once.
    func testWordPageTour() throws {
        let env = ProcessInfo.processInfo.environment
        guard let json = env["WORD_TOUR_WORDS"],
              let pairs = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[Any]] else {
            throw XCTSkip("WORD_TOUR_WORDS not set")
        }
        let words = pairs.compactMap { pair -> (Int64, String)? in
            guard pair.count == 2, let id = pair[0] as? NSNumber, let surface = pair[1] as? String else { return nil }
            return (id.int64Value, surface)
        }
        var report = ["\(words.count) words"]
        var findings = 0

        // The device keeps the dictionary the app already has; only a simulator is handed the Mac's file.
        let app = launchApp(installDictionary: false)
        selectTab(app, "Words")
        for (index, word) in words.enumerated() {
            let name = String(format: "%02d-%@", index + 1, word.1)
            let problems = visit(app, surface: word.1, name: name)
            findings += problems.count
            report.append("\(name) (entry \(word.0)): " + (problems.isEmpty ? "ok" : problems.joined(separator: "; ")))
        }

        let summary = XCTAttachment(string: report.joined(separator: "\n"))
        summary.name = "word-tour-report"
        summary.lifetime = .keepAlways
        add(summary)
        XCTAssertEqual(findings, 0, "\(findings) problems across \(words.count) pages; see word-tour-report")
    }

    // Opens one word's detail page from search, walks it top to bottom, closes it, and returns what
    // looked wrong. Every step's screenshot is attached as "<name>-NN".
    private func visit(_ app: XCUIApplication, surface: String, name: String) -> [String] {
        var problems: [String] = []
        let field = app.textFields["Search Japanese or English"].firstMatch
        guard field.waitForExistence(timeout: 30) else { return ["search field missing"] }
        // A tap right after a sheet closes can be lost; retry until the keyboard is up.
        var taps = 0
        while app.keyboards.count == 0 && taps < 5 {
            field.tap()
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
            taps += 1
        }
        let clear = app.buttons["Clear text"].firstMatch
        if clear.exists { clear.tap() }
        field.typeText(surface)
        let row = app.staticTexts[surface].firstMatch
        guard row.waitForExistence(timeout: 20) else {
            shoot(app, "\(name)-no-result")
            return ["no search result for \(surface)"]
        }
        row.tap()

        let definition = app.staticTexts["Definition"].firstMatch
        guard definition.waitForExistence(timeout: 20) else {
            shoot(app, "\(name)-no-detail")
            return ["detail sheet never showed a Definition"]
        }
        // Lets the async parts (decomposition, glosses, examples' furigana) finish before judging.
        sleep(4)
        if app.activityIndicators.count > 0 { sleep(6) }
        if app.activityIndicators.count > 0 { problems.append("spinner still running after 10 s") }

        var seenTexts = Set<String>()
        var step = 0
        var reachedEnd = false
        while step < 14 && reachedEnd == false {
            shoot(app, "\(name)-\(String(format: "%02d", step))")
            for text in app.staticTexts.allElementsBoundByIndex.prefix(150).map(\.label) where text.isEmpty == false {
                if seenTexts.insert(text).inserted, isSuspect(text) { problems.append("text “\(text.prefix(60))”") }
            }
            app.swipeUp(velocity: .slow)
            step += 1
            // A swipe that brings no new text means the page ended; no screenshot of the repeat.
            let after = Set(app.staticTexts.allElementsBoundByIndex.prefix(150).map(\.label))
            reachedEnd = after.isSubset(of: seenTexts)
        }
        if seenTexts.contains("Definition") == false { problems.append("no Definition text while scrolling") }

        // Back to the search: a drag from the sheet header (just below its top edge, near 7% of the
        // screen height) closes it.
        let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.085))
        top.press(forDuration: 0.1, thenDragTo: top.withOffset(CGVector(dx: 0, dy: 700)))
        _ = wait(for: definition, toMatch: "exists == false", timeout: 10)
        return problems
    }

    // True when a piece of on-screen text reads like an error or a leaked placeholder.
    private func isSuspect(_ text: String) -> Bool {
        suspectText?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    // Attaches the current screen as a kept screenshot.
    private func shoot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
