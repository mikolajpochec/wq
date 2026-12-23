import XCTest
@testable import WindowQueue

final class FocusFollowsMouseTests: XCTestCase {
    /// The pointer moves, and before it has rested long enough a shortcut selects another window:
    /// the one under the pointer must not take the selection back.
    func testASelectionMadeSinceThePointerMovedWins() {
        XCTAssertTrue(FocusFollowsMouse.isCurrent(selectedThen: 1, now: 1))
        XCTAssertTrue(FocusFollowsMouse.isCurrent(selectedThen: nil, now: nil))
        XCTAssertFalse(FocusFollowsMouse.isCurrent(selectedThen: 1, now: 2))
        XCTAssertFalse(FocusFollowsMouse.isCurrent(selectedThen: nil, now: 2))
    }

    /// A keyboard focus still being checked would take the keyboard back from the window hovered.
    func testHoveringCallsOffAFocusOnItsWayToAnotherWindow() {
        XCTAssertTrue(FocusFollowsMouse.callsOff(pending: 1, hovering: 2))
        XCTAssertFalse(FocusFollowsMouse.callsOff(pending: 2, hovering: 2), "that one is wanted, and raises it too")
        XCTAssertFalse(FocusFollowsMouse.callsOff(pending: nil, hovering: 2))
    }

    // MARK: Launchers

    private let raycast: pid_t = 50, spotlight: pid_t = 51, other: pid_t = 52

    private func panel(_ id: CGWindowID, pid: pid_t, layer: Int = 24, width: CGFloat = 700, height: CGFloat = 60,
                       alpha: Double = 1) -> [String: Any] {
        [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: pid),
         kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
         kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation]
    }

    private func hasKeyboard(_ list: [[String: Any]], _ key: FocusFollowsMouse.KeyWindow,
                             asked: ((pid_t) -> Void)? = nil) -> Bool {
        let ids = [raycast: "com.raycast.macos", spotlight: "com.apple.Spotlight", other: "com.example.hud"]
        return FocusFollowsMouse.launcherHasKeyboard(in: list, bundleID: { ids[$0] }, keyWindow: { asked?($0); return key })
    }

    func testALauncherBeingTypedIntoKeepsTheKeyboard() {
        XCTAssertTrue(hasKeyboard([panel(1, pid: raycast)], .window(1)))
        XCTAssertTrue(hasKeyboard([panel(1, pid: spotlight)], .window(1)))
        XCTAssertTrue(hasKeyboard([panel(1, pid: spotlight)], .window(nil)), "a window without a number")
        XCTAssertTrue(hasKeyboard([panel(1, pid: spotlight)], .unknown), "too busy to answer")
    }

    func testALauncherWithoutTheKeyboardDoesNotStopHoverFocus() {
        XCTAssertFalse(hasKeyboard([panel(1, pid: raycast, layer: 3)], .none), "a note left floating")
        XCTAssertFalse(hasKeyboard([panel(1, pid: raycast, layer: 3)], .window(9)), "its settings window has it")
        XCTAssertFalse(hasKeyboard([], .window(1)))
    }

    /// Asking is a round trip to the app, so only one with a panel up is asked.
    func testOnlyALauncherWithAPanelUpIsAsked() {
        var asked: [pid_t] = []
        let list = [panel(1, pid: other), panel(2, pid: raycast, layer: 0), panel(3, pid: raycast, alpha: 0),
                    panel(4, pid: spotlight, width: 30, height: 24)]
        XCTAssertFalse(hasKeyboard(list, .unknown) { asked.append($0) })
        XCTAssertEqual(asked, [])
        XCTAssertTrue(hasKeyboard(list + [panel(5, pid: raycast), panel(6, pid: raycast)], .window(6)) { asked.append($0) })
        XCTAssertEqual(asked, [raycast], "once for all its panels")
    }
}
