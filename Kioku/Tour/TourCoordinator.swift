import Combine
import SwiftUI

// Runs the first-visit tours. Tagged views report their window frames here; ContentView asks it
// to start a tab's tour when that tab appears, and a note's Learn page asks for its own;
// TourOverlay renders whichever step is current.
// One shared instance, like WordOfTheDayNavigation, so `.tourTarget` can report frames from
// anywhere in the hierarchy (toolbars included) without threading an environment object.
@MainActor
final class TourCoordinator: ObservableObject {
    static let shared = TourCoordinator()

    // The tour being shown and the step within it; nil when no tour is running.
    @Published private(set) var activeTour: TourID?
    @Published private(set) var stepIndex = 0
    // Frame of the current step's target in window coordinates. Published separately from the
    // full frame table so scrolling a tagged view only redraws the overlay while it's that view's turn.
    @Published private(set) var currentTargetFrame: CGRect?

    private var framesByTarget: [TourTargetID: CGRect] = [:]
    private var pendingStart: Task<Void, Never>?
    private let defaults: UserDefaults

    // Takes the defaults store so the seen flags live with the app's other preferences.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // The step on screen, if a tour is running.
    var currentStep: TourStep? {
        guard let activeTour else { return nil }
        let steps = TourCatalog.steps(for: activeTour)
        return steps.indices.contains(stepIndex) ? steps[stepIndex] : nil
    }

    // Step count of the running tour, for the "2 of 5" label.
    var stepCount: Int {
        activeTour.map { TourCatalog.steps(for: $0).count } ?? 0
    }

    // Records where a tagged view sits on screen; nil when it leaves the hierarchy.
    func report(_ frame: CGRect?, for target: TourTargetID) {
        framesByTarget[target] = frame
        if currentStep?.target == target {
            currentTargetFrame = frame
        }
    }

    // Starts a tour unless it has been seen or the UI tests launched the app (a tour would
    // cover what they tap). Waits a moment first so the screen's controls
    // have laid out and reported their frames, and drops the start if the user moves on meanwhile.
    func startIfUnseen(_ tour: TourID) {
        pendingStart?.cancel()
        guard activeTour == nil,
              UITestDictionaryInstaller.isUITestLaunch == false,
              TourCatalog.steps(for: tour).isEmpty == false,
              defaults.bool(forKey: TourCatalog.seenKey(for: tour)) == false else { return }
        pendingStart = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard Task.isCancelled == false, let self, self.activeTour == nil else { return }
            self.activeTour = tour
            self.stepIndex = -1
            self.advance()
        }
    }

    // Abandons a tour that hasn't appeared yet, when the user switches tabs during the delay.
    func cancelPendingStart() {
        pendingStart?.cancel()
        pendingStart = nil
    }

    // Moves to the next step whose target is on screen. A control that isn't showing (a button
    // hidden in this state) is skipped rather than pointed at empty space; past the last step the
    // tour ends.
    func advance() {
        guard let activeTour else { return }
        let steps = TourCatalog.steps(for: activeTour)
        guard let next = nextVisibleStepIndex(after: stepIndex, in: steps) else {
            // Nothing was ever shown: leave the tour unseen so it can run on a later visit.
            if stepIndex < 0 {
                withAnimation(.easeOut(duration: 0.25)) {
                    self.activeTour = nil
                    stepIndex = 0
                    currentTargetFrame = nil
                }
                return
            }
            finish()
            return
        }
        moveTo(next, in: steps)
    }

    // Moves back to the previous step whose target is on screen; does nothing on the first one.
    func goBack() {
        guard let activeTour else { return }
        let steps = TourCatalog.steps(for: activeTour)
        guard let previous = nextVisibleStepIndex(before: stepIndex, in: steps) else { return }
        moveTo(previous, in: steps)
    }

    // Shared cursor move for advance/goBack: updates stepIndex + currentTargetFrame together
    // under one animation so the callout and its arrow never show a half-updated frame.
    private func moveTo(_ index: Int, in steps: [TourStep]) {
        withAnimation(.easeInOut(duration: 0.3)) {
            stepIndex = index
            currentTargetFrame = framesByTarget[steps[index].target]
        }
    }

    // Scans forward from the step after `stepIndex` for the next one whose target is on screen.
    private func nextVisibleStepIndex(after stepIndex: Int, in steps: [TourStep]) -> Int? {
        var next = stepIndex + 1
        while next < steps.count, isVisible(steps[next].target) == false {
            next += 1
        }
        return next < steps.count ? next : nil
    }

    // Scans backward from the step before `stepIndex` for the previous one whose target is on screen.
    private func nextVisibleStepIndex(before stepIndex: Int, in steps: [TourStep]) -> Int? {
        var previous = stepIndex - 1
        while previous >= 0, isVisible(steps[previous].target) == false {
            previous -= 1
        }
        return previous >= 0 ? previous : nil
    }

    // Whether any earlier step is on screen to go back to, so the card can dim its back arrow.
    var canGoBack: Bool {
        guard let activeTour else { return false }
        let steps = TourCatalog.steps(for: activeTour)
        return steps.indices.contains(stepIndex) && steps[..<stepIndex].contains { isVisible($0.target) }
    }

    // Ends the running tour and marks it seen, whether it was completed or skipped.
    func finish() {
        guard let activeTour else { return }
        defaults.set(true, forKey: TourCatalog.seenKey(for: activeTour))
        withAnimation(.easeOut(duration: 0.25)) {
            self.activeTour = nil
            stepIndex = 0
            currentTargetFrame = nil
        }
    }

    // Ends a screen's tour because the screen is closing, whether it is running or still waiting to
    // start. A running one counts as seen, like closing it with its ✕.
    func screenClosed(_ tour: TourID) {
        cancelPendingStart()
        if activeTour == tour { finish() }
    }

    // Clears every seen flag so each tour shows again on that screen's next visit (Settings'
    // Replay Tours).
    func resetAll() {
        for tour in TourID.allCases {
            defaults.removeObject(forKey: TourCatalog.seenKey(for: tour))
        }
    }

    // A target counts as on screen when it has reported a frame with some size.
    private func isVisible(_ target: TourTargetID) -> Bool {
        guard let frame = framesByTarget[target] else { return false }
        return frame.width > 0 && frame.height > 0
    }
}
