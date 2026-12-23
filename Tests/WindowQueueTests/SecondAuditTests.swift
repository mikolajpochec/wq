import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class SecondAuditTests: XCTestCase {
    private let area = NSRect(x: 0, y: 0, width: 2496, height: 1409)

    private func isFilled(_ frame: NSRect, given: NSRect? = nil, fullscreen: Bool = false) -> Bool {
        MonitorPlanner.isFilled(frame, area: area, gaps: .init(outer: 2, inner: 0), given: given, isFullscreen: fullscreen)
    }

    /// A window 715 pt wide at most is centred: pressing the shortcut again has to undo that.
    func testAWindowTooSmallToFillTheScreenStillCountsAsFilled() {
        let centred = NSRect(x: 955, y: 2, width: 715, height: 1405)
        XCTAssertFalse(isFilled(centred), "never asked to fill")
        XCTAssertTrue(isFilled(centred, given: centred))
        XCTAssertTrue(isFilled(centred, fullscreen: true))
        XCTAssertFalse(isFilled(centred.offsetBy(dx: 80, dy: 0), given: centred), "moved away since")
        XCTAssertTrue(isFilled(area.insetBy(dx: 2, dy: 2)))
    }

    func testAWindowOpenedLongAfterMovingOnIsNotTheLaunchedOne() {
        XCTAssertTrue(LaunchPlacement.isMeant(isNewProcess: false, sinceSelection: nil), "still where they were")
        XCTAssertTrue(LaunchPlacement.isMeant(isNewProcess: false, sinceSelection: 0.4), "the app coming forward")
        XCTAssertFalse(LaunchPlacement.isMeant(isNewProcess: false, sinceSelection: 6))
        XCTAssertTrue(LaunchPlacement.isMeant(isNewProcess: true, sinceSelection: 6), "a slow start")
    }

    func testTheUpdateWindowIsMadeAgainForANewerRelease() {
        func outdated(_ shown: String?, visible: Bool = true, busy: Bool = false) -> Bool {
            UpdateWindowController.isOutdated(shown: shown, isVisible: visible, available: "1.3.0", isBusy: busy)
        }
        XCTAssertTrue(outdated(nil, visible: false))
        XCTAssertTrue(outdated("1.2.0"))
        XCTAssertFalse(outdated("1.3.0"))
        XCTAssertFalse(outdated("1.2.0", busy: true), "one being installed is left to finish")
        XCTAssertTrue(outdated("1.3.0", visible: false))
    }

    func testFilesAreNeverSavedHidden() {
        XCTAssertEqual(ScreenCapture.fileName(title: ".env - repo", appName: "Zed"), "env - repo")
        XCTAssertEqual(ScreenCapture.fileName(title: "...", appName: "Zed"), "Zed")
        XCTAssertEqual(ScreenCapture.fileName(title: "a/b: c", appName: "Zed"), "a-b- c")
        XCTAssertEqual(ScreenCapture.fileName(title: " ", appName: "Zed"), "Zed")
    }

    func testTheToursPromptStaysUpUntilAKeyThatMeansSomething() {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        let sim = TourSim()
        sim.animated = false
        sim.reset([.safari, .notes])
        sim.press(keyCode: kVK_ANSI_S, flags: [.control, .option], prefs: prefs)
        XCTAssertNotNil(sim.markPrompt)
        sim.press(keyCode: kVK_ANSI_X, flags: [], prefs: prefs)
        XCTAssertNotNil(sim.markPrompt, "X is no size")
        sim.press(keyCode: kVK_ANSI_W, flags: [], prefs: prefs)
        XCTAssertNil(sim.markPrompt)
        XCTAssertTrue(sim.done.contains(.sizedWindow))
        sim.press(keyCode: kVK_ANSI_S, flags: [.control, .option], prefs: prefs)
        sim.press(keyCode: kVK_Escape, flags: [], prefs: prefs)
        XCTAssertNil(sim.markPrompt)
    }
}
