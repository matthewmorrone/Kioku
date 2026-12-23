import XCTest

// Captures the App Store listing's screens 1–6 (karaoke, read, look up, search, handwriting,
// flashcards) as screenshots attached to the run, named "listing-0N-…". Run only by
// listing-screenshots.yml, which sets the simulator to dark mode with a 9:41 status bar first. Each
// step leaves the app where the next one starts, so each screen group is one test rather than many.
final class ListingScreenshotsUITests: KiokuUITestCase {
    let noteTitle = "さくら さくら"
    let noteText = "さくら\u{3000}さくら\nやよいの空は\n見わたす限り\nかすみか雲か\n匂いぞ\u{3000}出ずる\nいざや\u{3000}いざや\n見にゆかん"

    // Moon Pride's lyrics and recording come from the private alignment-data repo, which
    // scripts/ensure_alignment_fixtures.sh copies into build/alignment-fixtures; they are handed to
    // the app as a seeded note. The recording is never played: the shot is taken on the untouched
    // lyric view, so no sound comes out of the Mac.
    let karaokeTitle = "ムーンプライド"

    // Opens Moon Pride's lyrics so the karaoke screen is captured with its lines timed to the audio.
    // Opening the lyrics on a note with audio and no timings starts alignment, which can take minutes
    // on a CI simulator, so the test waits for it to finish before the shot.
    func testCaptureKaraokeScreen() throws {
        let fixtures = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("build/alignment-fixtures")
        guard FileManager.default.fileExists(atPath: fixtures.appendingPathComponent("muunpuraido.audio.mp3").path) else {
            throw XCTSkip("Moon Pride isn't in build/alignment-fixtures; run scripts/ensure_alignment_fixtures.sh build/alignment-fixtures.")
        }
        let lyrics = try String(contentsOf: fixtures.appendingPathComponent("muunpuraido.note.txt"), encoding: .utf8)
        let recording = fixtures.appendingPathComponent("muunpuraido.audio.mp3")
        let app = launchApp(extraEnvironment: [
            "KIOKU_UITEST_NOTE_TITLE": karaokeTitle,
            "KIOKU_UITEST_NOTE_TEXT": lyrics,
            "KIOKU_UITEST_AUDIO": recording.path,
        ])

        selectTab(app, "Notes")
        let row = app.staticTexts[karaokeTitle].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60), "Moon Pride note not listed")
        row.tap()

        let showLyrics = app.descendants(matching: .any)["Show Lyrics"].firstMatch
        XCTAssertTrue(showLyrics.waitForExistence(timeout: 60), "lyrics button missing")
        showLyrics.tap()

        let aligning = app.descendants(matching: .any)["Aligning Lyrics"].firstMatch
        sleep(2)
        if wait(for: aligning, toMatch: "exists == false", timeout: 900) == false { record(app, "alignment never finished") }
        let hideLyrics = app.descendants(matching: .any)["Hide Lyrics"].firstMatch
        XCTAssertTrue(hideLyrics.waitForExistence(timeout: 60), "lyrics view never opened")
        sleep(3)
        shoot(app, "listing-01-karaoke")
    }

    // Walks the five screens in order and attaches each as a full-screen screenshot.
    func testCaptureListingScreens() {
        let app = launchSeeded()
        openNote(app)
        // Furigana and the toolbar settle once segmentation finishes; give them a moment past the
        // first laid-out line so no spinner is caught mid-load.
        sleep(8)
        shoot(app, "listing-02-read")

        let star = openLookup(app, lineStart: "やよいの空は", characterIndex: 4, word: "空")
        sleep(2)
        shoot(app, "listing-03-lookup")
        // Saved now so the flashcards at the end have a card; the shot above shows it unsaved.
        if star.label == "Save" { toggleStar(star, expecting: "Unsave") }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.08)).tap()
        wait(for: star, toMatch: "exists == false", timeout: 10)

        selectTab(app, "Words")
        let field = app.textFields["Search Japanese or English"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 30), "Words search field missing")
        field.tap()
        field.typeText("食べる")
        XCTAssertTrue(app.staticTexts["to eat"].firstMatch.waitForExistence(timeout: 30), "no results for 食べる")
        // Search with the keyboard dismissed, as the listing shows it.
        let searchKey = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["search", "Search", "検索"])).firstMatch
        if searchKey.exists { searchKey.tap() } else { field.typeText("\n") }
        sleep(2)
        shoot(app, "listing-04-search")

        field.tap()
        let handwriting = app.buttons["Handwriting input"].firstMatch
        XCTAssertTrue(handwriting.waitForExistence(timeout: 15), "handwriting toggle missing")
        handwriting.tap()
        sleep(2)
        drawRiver(app)
        sleep(2)
        shoot(app, "listing-05-handwriting")

        // The handwriting pad covers the tab bar; the results list dismisses it when scrolled.
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertTrue(wait(for: app.tabBars.buttons["Learn"], toMatch: "hittable == true", timeout: 15), "keyboard still covers the tab bar")
        selectTab(app, "Learn")
        let start = app.buttons["Start Flashcards"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 30), "Flashcards start screen missing")
        XCTAssertTrue(wait(for: start, toMatch: "isEnabled == true", timeout: 30), "Start Flashcards stays disabled")
        start.tap()
        XCTAssertTrue(app.buttons["Know"].firstMatch.waitForExistence(timeout: 30), "session didn't start")
        sleep(1)
        shoot(app, "listing-06-study")
    }

    // Launches with the さくら さくら note seeded (see UITestNoteSeeder) on top of the usual UI-test setup.
    private func launchSeeded() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        let dictionary = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/dictionary.sqlite")
        app.launchEnvironment["KIOKU_UITEST_DICTIONARY"] = dictionary.path
        app.launchEnvironment["KIOKU_UITEST_NOTE_TITLE"] = noteTitle
        app.launchEnvironment["KIOKU_UITEST_NOTE_TEXT"] = noteText
        app.launch()
        let notes = app.tabBars.buttons["Notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 120), "app never finished launching")
        wait(for: notes, toMatch: "hittable == true", timeout: 90)
        return app
    }

    // Opens the seeded note from the Notes tab and waits for its first line to be laid out.
    private func openNote(_ app: XCUIApplication) {
        selectTab(app, "Notes")
        let row = app.staticTexts[noteTitle].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60), "seeded note not listed")
        row.tap()
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "やよいの空は")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 60), "note's lines not laid out")
    }

    // Taps the character at `characterIndex` of the line starting `lineStart` until the lookup for
    // `word` appears (a tap before segmentation lands on nothing), and returns the lookup's star.
    private func openLookup(_ app: XCUIApplication, lineStart: String, characterIndex: Int, word: String) -> XCUIElement {
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", lineStart)).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "line \(lineStart) missing")
        let sheetWord = app.buttons["Speak \(word)"].firstMatch
        // Body text is about 19 points a character; nudge either side in case the guess is off.
        let centre = 19 * (CGFloat(characterIndex) + 0.5)
        let offsets = [centre, centre - 5, centre + 6]
        var attempt = 0
        while sheetWord.exists == false && attempt < offsets.count * 3 {
            let x = offsets[attempt % offsets.count]
            line.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.65)).withOffset(CGVector(dx: x, dy: 0)).tap()
            _ = sheetWord.waitForExistence(timeout: 5)
            attempt += 1
        }
        if sheetWord.exists == false { record(app, "no lookup for \(word)") }
        XCTAssertTrue(sheetWord.exists, "lookup for \(word) never appeared")
        let star = app.buttons["lookupSaveStar"].firstMatch
        XCTAssertTrue(star.exists, "lookup has no save star")
        return star
    }

    // Draws 川 as three top-to-bottom strokes in the handwriting canvas, which fills the lower part
    // of the keyboard area under the candidate strip.
    private func drawRiver(_ app: XCUIApplication) {
        let window = app.windows.firstMatch
        for x in [0.38, 0.5, 0.62] {
            let top = window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.79))
            let bottom = window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.95))
            top.press(forDuration: 0.05, thenDragTo: bottom, withVelocity: 600, thenHoldForDuration: 0.05)
        }
        XCTAssertTrue(app.buttons["Add 川"].firstMatch.waitForExistence(timeout: 15), "handwriting didn't offer 川")
    }

    // Attaches a full-screen screenshot (status bar included) under `name`.
    private func shoot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
