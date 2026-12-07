#if DEBUG
import UIKit

// Debug-only tour of word detail pages, started by launching Kioku with KIOKU_WORD_TOUR set to a JSON
// list [[entryID, "surface"], …] (scripts/word-page-tour.sh does this). It exists to find problem
// classes across a sample of pages instead of one word at a time: each page is opened, scrolled top
// to bottom with a screenshot per step, checked for obvious breakage, and closed.
//
// Everything is written under Documents/word-tour/<run>/ in the app container, where the script
// pulls it from: NN-surface-PP.png per scroll step, NN-surface.json (scroll geometry, so the script
// can stitch a full-length page), and report.txt. A DONE file marks the end. Nothing here ships:
// the whole file is compiled out of release builds.
@MainActor
final class WordPageTour {
    // How a page is judged and what the tour needs to know about the run.
    let words: [(entryID: Int64, surface: String)]
    let outputDirectory: URL

    // Text that means something rendered wrongly. Matched against the page's accessibility text.
    private let suspectText = try? NSRegularExpression(
        pattern: "error|failed|unavailable|couldn.t|\\(null\\)|\\bnil\\b|\\bNaN\\b|Optional\\(|\\$\\{",
        options: [.caseInsensitive]
    )

    // True when this launch asked for a tour, so the app can show the Words screen the tour runs from.
    static var isRequested: Bool { ProcessInfo.processInfo.environment["KIOKU_WORD_TOUR"] != nil }

    // Reads the tour request from the launch environment; nil when this launch isn't a tour.
    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let json = environment["KIOKU_WORD_TOUR"],
              let pairs = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[Any]] else { return nil }
        let parsed = pairs.compactMap { pair -> (Int64, String)? in
            guard pair.count == 2, let id = pair[0] as? NSNumber, let surface = pair[1] as? String else { return nil }
            return (id.int64Value, surface)
        }
        guard parsed.isEmpty == false else { return nil }
        words = parsed
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let run = environment["KIOKU_WORD_TOUR_RUN"] ?? "run"
        outputDirectory = documents.appendingPathComponent("word-tour/\(run)")
    }

    // The first screenshot of the previous page, to catch a page that never changed.
    private var previousFirstShot: Data?

    // The on-screen "automated" sign: a pill over the bottom of the window naming the word and progress.
    private var banner: UILabel?

    // Shows or updates the banner text, creating it on first use; nil text removes it.
    private func showBanner(_ text: String?) {
        guard let window = keyWindow() else { return }
        guard let text else {
            banner?.removeFromSuperview()
            banner = nil
            return
        }
        let label = banner ?? UILabel()
        label.text = "  \(text)  "
        label.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        label.backgroundColor = UIColor.systemRed.withAlphaComponent(0.9)
        label.layer.cornerRadius = 12
        label.clipsToBounds = true
        label.sizeToFit()
        label.frame.size.height = 28
        label.center = CGPoint(x: window.bounds.midX, y: window.bounds.height - window.safeAreaInsets.bottom - 24)
        if label.superview == nil { window.addSubview(label) }
        window.bringSubviewToFront(label)
        banner = label
    }

    // Visits every word: `present` opens its page, `dismiss` closes it. Returns when the report is
    // written. Failures to write are logged; the tour keeps going so one bad page costs one page.
    func run(present: @escaping (Int64, String) -> Bool, dismiss: @escaping () -> Void) async {
        do {
            try FileManager.default.removeItem(at: outputDirectory)
        } catch {
            AppLog.info(.dictionary, "word tour: no earlier run to clear (\(error.localizedDescription))")
        }
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            AppLog.error(.dictionary, "word tour: cannot create \(outputDirectory.path): \(error)")
            return
        }
        // The Words list covers itself for ~3 s while its entry cache warms up.
        try? await Task.sleep(for: .seconds(6))

        var report = ["\(words.count) words"]
        for (index, word) in words.enumerated() {
            let name = String(format: "%02d-%@", index + 1, word.surface)
            let logMark = AppLogFileSink.currentSizeBytes()
            showBanner("WORD TOUR \(index + 1)/\(words.count)  \(word.surface)")
            guard present(word.entryID, word.surface) else {
                report.append("\(name) (entry \(word.entryID)): could not open the page")
                continue
            }
            // Lets glosses, the decomposition and the examples' furigana settle.
            try? await Task.sleep(for: .seconds(5))
            var problems = await capture(name: name)
            problems += logErrors(since: logMark)
            report.append("\(name) (entry \(word.entryID)): " + (problems.isEmpty ? "ok" : problems.joined(separator: "; ")))
            dismiss()
            try? await Task.sleep(for: .seconds(2.5))
        }
        write(report.joined(separator: "\n"), to: "report.txt")
        write("done", to: "DONE")
        showBanner("WORD TOUR DONE")
        try? await Task.sleep(for: .seconds(3))
        showBanner(nil)
    }

    // Scrolls the open page from top to bottom, saving a screenshot at each step and the geometry
    // needed to stitch them, and returns what looked wrong on the way.
    private func capture(name: String) async -> [String] {
        guard let window = keyWindow(), let top = topViewController(of: window.rootViewController),
              let scroll = mainScrollView(in: top.view) else { return ["no scrolling page found"] }
        var problems: [String] = []
        var seenTexts = Set<String>()
        var pieces: [[String: Double]] = []
        let step = max(scroll.bounds.height - 160, 200)
        var index = 0
        // The page grows as it scrolls (lazy sections), so the end is re-measured at every step: the
        // largest offset the content allows right now. setContentOffset does not clamp, so without this
        // the page would scroll on into empty space.
        func maxOffset() -> CGFloat {
            max(-scroll.adjustedContentInset.top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        }
        var growthChecked = false
        while index < 40 {
            let actual = Double(scroll.contentOffset.y)
            banner?.isHidden = true
            savePNG(window, as: "\(name)-\(String(format: "%02d", index)).png")
            banner?.isHidden = false
            if index == 0, let shot = try? Data(contentsOf: outputDirectory.appendingPathComponent("\(name)-00.png")) {
                if shot == previousFirstShot { problems.append("same screen as the previous word; the page did not change") }
                previousFirstShot = shot
            }
            pieces.append(["index": Double(index), "offset": actual])
            if spinnerCount(in: window) > 0 { problems.append("spinner running at step \(index)") }
            for text in accessibilityTexts(in: window) where seenTexts.insert(text).inserted && isSuspect(text) {
                problems.append("text “\(text.prefix(60))”")
            }
            if actual >= Double(maxOffset()) - 1 {
                // At the end: give lazy sections a moment to extend the content, and stop if they don't.
                if growthChecked { break }
                growthChecked = true
                try? await Task.sleep(for: .milliseconds(700))
                if actual >= Double(maxOffset()) - 1 { break }
            }
            growthChecked = false
            scroll.setContentOffset(CGPoint(x: 0, y: min(actual + step, Double(maxOffset()))), animated: true)
            try? await Task.sleep(for: .milliseconds(1100))
            index += 1
        }
        let frame = scroll.convert(scroll.bounds, to: window)
        let geometry: [String: Any] = [
            "windowWidth": window.bounds.width, "windowHeight": window.bounds.height,
            "scrollFrame": [frame.minX, frame.minY, frame.width, frame.height],
            "contentHeight": scroll.contentSize.height, "pieces": pieces,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: geometry) {
            write(String(decoding: data, as: UTF8.self), to: "\(name).json")
        }
        if seenTexts.contains("Definition") == false { problems.append("no Definition text on the page") }
        // Every page ends with the Review and Note sections; not seeing them means the capture stopped early.
        if seenTexts.contains("Review") == false || seenTexts.contains("Note") == false {
            problems.append("bottom of the page not reached (no Review/Note)")
        }
        if pieces.count >= 40 { problems.append("scrolled 40 steps without reaching the end") }
        return problems
    }

    // ERROR lines the app logged after `offset` bytes; a truncated log is read from its start.
    private func logErrors(since offset: Int) -> [String] {
        guard let data = try? Data(contentsOf: AppLogFileSink.fileURL) else { return [] }
        let tail = data.count >= offset ? data.suffix(from: offset) : data
        return String(decoding: tail, as: UTF8.self).split(separator: "\n")
            .filter { $0.contains(" ERROR ") }.map { "log: \($0.prefix(120))" }
    }

    // True when a piece of on-screen text reads like an error or a leaked placeholder.
    private func isSuspect(_ text: String) -> Bool {
        suspectText?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    // Number of activity indicators currently animating anywhere in the window.
    private func spinnerCount(in view: UIView) -> Int {
        let own = (view as? UIActivityIndicatorView)?.isAnimating == true ? 1 : 0
        return own + view.subviews.reduce(0) { $0 + spinnerCount(in: $1) }
    }

    // Every accessibility label under a view. SwiftUI exposes its text this way, not as UILabels.
    private func accessibilityTexts(in view: UIView) -> [String] {
        var texts: [String] = []
        if view.isAccessibilityElement, let label = view.accessibilityLabel, label.isEmpty == false { texts.append(label) }
        for element in view.accessibilityElements ?? [] {
            if let label = (element as? NSObject)?.accessibilityLabel, label.isEmpty == false { texts.append(label) }
        }
        for sub in view.subviews { texts += accessibilityTexts(in: sub) }
        return texts
    }

    // The page body: the largest scroll view whose content overflows it, since the sheet holds other,
    // shorter scroll views. A page that fits on one screen has none, so then the largest one is used.
    private func mainScrollView(in root: UIView) -> UIScrollView? {
        var all: [UIScrollView] = []
        var stack = [root]
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled { all.append(scroll) }
            stack += view.subviews
        }
        let overflowing = all.filter { $0.contentSize.height > $0.bounds.height + 1 }
        return (overflowing.isEmpty ? all : overflowing).max { $0.bounds.height < $1.bounds.height }
    }

    // The frontmost presented controller: the word detail sheet while it is open.
    private func topViewController(of root: UIViewController?) -> UIViewController? {
        var current = root
        while let presented = current?.presentedViewController { current = presented }
        return current
    }

    // The app's key window.
    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
    }

    // Saves what the window shows right now as a PNG in the run folder.
    private func savePNG(_ window: UIWindow, as file: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else {
            AppLog.error(.dictionary, "word tour: no PNG for \(file)")
            return
        }
        do {
            try data.write(to: outputDirectory.appendingPathComponent(file))
        } catch {
            AppLog.error(.dictionary, "word tour: cannot write \(file): \(error)")
        }
    }

    // Writes a text file into the run folder, logging a failure.
    private func write(_ text: String, to file: String) {
        do {
            try text.write(to: outputDirectory.appendingPathComponent(file), atomically: true, encoding: .utf8)
        } catch {
            AppLog.error(.dictionary, "word tour: cannot write \(file): \(error)")
        }
    }
}
#endif
