import AppKit
import XCTest
@testable import WindowQueue

/// The selection goes where the keyboard is, and a key a mode takes is no tap of super.
final class KeyboardFollowTests: XCTestCase {
    private let a: CGWindowID = 4_000_000_001, b: CGWindowID = 4_000_000_002, c: CGWindowID = 4_000_000_003

    private func window(_ id: CGWindowID, pid: pid_t = 999_999, space: UInt64 = 10, minimized: Bool = false) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid, appName: "App", bundleID: "x", title: "w\(id)",
                      isMinimized: minimized, spaceID: space, frame: nil)
    }

    private func fill(_ model: WindowQueueModel, _ windows: [ManagedWindow], selected: CGWindowID) {
        model.scope = .global
        model.spaceOrder = [10, 20]
        model.currentSpaceID = 10
        model.reconcile(with: windows)
        model.select(id: selected, announce: false)
    }

    func testASwallowedKeyIsReported() throws {
        let previous = KeyboardGrabber.onSwallow
        defer { KeyboardGrabber.onSwallow = previous }
        let taps = ModifierTapMonitor()
        var tapped = 0
        taps.modifiers = .option
        taps.onTap = { tapped += 1 }
        KeyboardGrabber.onSwallow = { taps.cancel(keyAt: $0) }
        let grabber = KeyboardGrabber()
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true))
        let now = Date()
        for swallows in [true, false] {
            tapped = 0
            grabber.onKeyDown = { _ in swallows }
            taps.handle(flags: .option, at: now)
            XCTAssertEqual(grabber.handle(type: .keyDown, event: event) == nil, swallows)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            taps.handle(flags: [], at: now.addingTimeInterval(0.15))
            XCTAssertEqual(tapped, swallows ? 0 : 1)
        }
    }

    /// The main thread was busy, and hears of the key only once super is down.
    func testAKeyFromBeforeSuperIsNotPartOfTheTap() {
        let taps = ModifierTapMonitor()
        var tapped = 0
        taps.modifiers = .option
        taps.onTap = { tapped += 1 }
        let now = Date()
        for (key, expected) in [(-0.05, 1), (0.05, 0)] {
            tapped = 0
            taps.handle(flags: .option, at: now)
            taps.cancel(keyAt: now.addingTimeInterval(key))
            taps.handle(flags: [], at: now.addingTimeInterval(0.15))
            XCTAssertEqual(tapped, expected)
        }
    }

    func testTheWheelsPickSurvivesTheNoticeOfTheOneBefore() {
        let app = AppDelegate()
        fill(app.model, [window(a), window(b), window(c)], selected: b)
        let enumerator = WindowEnumerator(model: app.model)
        enumerator.hasMovedOn = app.hasMovedOn(from:)
        app.lastFocusedID = b
        app.scrolled(by: 1, onStripOf: nil)
        XCTAssertEqual(app.model.selectedID, c)
        let element = AXUIElementCreateApplication(999_999)
        enumerator.adoptExternalFocus(b, element: element)
        XCTAssertEqual(app.model.selectedID, c)
        enumerator.adoptExternalFocus(a, element: element)
        XCTAssertEqual(app.model.selectedID, a, "a window the user went to otherwise")
        app.scrollFocusWork?.cancel()
        app.scrollFocusWork = nil
        // Off to C without WindowQueue, on with the wheel, and back to B, which is no old news then.
        app.lastFocusedID = b
        app.model.select(id: c, announce: false)
        app.scrolled(by: -2, onStripOf: nil)
        XCTAssertEqual(app.model.selectedID, a)
        enumerator.adoptExternalFocus(b, element: element)
        XCTAssertEqual(app.model.selectedID, b)
        app.model.select(id: a, announce: false)
        app.scrollFocusWork?.cancel()
        app.scrollFocusWork = nil
        enumerator.adoptExternalFocus(b, element: element)
        XCTAssertEqual(app.model.selectedID, b, "nothing is waiting any more")
    }

    /// A window opened on desktop 10, and the user is on the empty desktop 20 by the time it is listed.
    func testAFocusRememberedLeavesTheEmptyWorkspaceAlone() {
        let model = WindowQueueModel()
        fill(model, [window(a)], selected: a)
        let enumerator = WindowEnumerator(model: model)
        enumerator.adoptExternalFocus(b, element: AXUIElementCreateApplication(999_999))
        XCTAssertEqual(enumerator.pendingExternalFocusID, b)
        model.currentSpaceID = 20
        model.reconcile(with: [window(a), window(b)])
        enumerator.adoptPendingFocus()
        XCTAssertNil(model.selectedID)
        XCTAssertEqual(model.emptySlot?.spaceID, 20)
        XCTAssertNil(enumerator.pendingExternalFocusID)
    }

    func testAnAppThatNamesNoWindowGetsItsFrontOne() {
        let windows = [window(a, pid: 1), window(b, pid: 2), window(c, pid: 2)]
        XCTAssertEqual(WindowEnumerator.front(of: 2, among: windows, frontToBack: [9, a, c, b], selected: a), c)
        XCTAssertNil(WindowEnumerator.front(of: 2, among: windows, frontToBack: [c, b], selected: b), "hovered to, it need not be in front")
        XCTAssertEqual(WindowEnumerator.front(of: 2, among: windows, frontToBack: [c], selected: b), c, "that one is out of view")
        XCTAssertNil(WindowEnumerator.front(of: 3, among: windows, frontToBack: [a, b, c], selected: nil))
        XCTAssertNil(WindowEnumerator.front(of: 2, among: windows, frontToBack: [a], selected: nil), "none of its windows is in view")
    }
}
