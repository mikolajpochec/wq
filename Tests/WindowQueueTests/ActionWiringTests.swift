import XCTest
@testable import WindowQueue

/// What the app does around an action, from the shortcut to the last step.
final class ActionWiringTests: XCTestCase {
    private let a: CGWindowID = 4_000_000_001, b: CGWindowID = 4_000_000_002, c: CGWindowID = 4_000_000_003
    private func window(_ id: CGWindowID, space: UInt64 = 10) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 999_999, appName: "App", bundleID: "x", title: "w\(id)",
                      isMinimized: false, spaceID: space, frame: nil)
    }
    private func app(_ windows: [ManagedWindow], selected: CGWindowID) -> AppDelegate {
        let app = AppDelegate()
        app.model.scope = .global
        app.model.spaceOrder = [10, 20]
        app.model.currentSpaceID = 10
        app.model.reconcile(with: windows)
        app.model.select(id: selected, announce: false)
        return app
    }
    private let columns = TileLayout.options(for: 2)[0]

    func testTilingAFullscreenWindowEndsFullscreen() {
        let app = app([window(a), window(b), window(c)], selected: b)
        app.model.beginFocus(on: b)
        let windows = app.leavingFullscreen(app.model.windows.filter { $0.id != c })
        XCTAssertNil(app.model.maximizedID)
        XCTAssertEqual(windows.map(\.id), [a, b])
        XCTAssertEqual(app.model.windows.map(\.id), [a, b, c])
        XCTAssertEqual(app.model.windows.filter(app.model.isCovered).map(\.id), [])
    }

    /// Chrome's profile is picked with a click, which is not going elsewhere. The browser's window comes after it.
    func testAClickInTheLaunchedWindowKeepsTheLaunchGoing() throws {
        let app = app([window(a), window(b)], selected: b)
        app.noteLaunch()
        let launch = try XCTUnwrap(app.pendingLaunches.launches.first)
        app.noteServed(window(b), by: launch, shown: ["main": 10])
        app.clickedElsewhere()
        app.clickedElsewhere()
        let found = app.replacement(for: window(c, space: 20))
        XCTAssertEqual(found?.replaced, b)
        XCTAssertEqual(found?.launch.shown, ["main": 10])
        XCTAssertEqual(found?.launch.picks, app.choicesMade, "so it goes to where the first one was")
    }

    func testAShortcutAfterTheLaunchedWindowEndsTheLaunch() throws {
        let app = app([window(a), window(b)], selected: b)
        app.noteLaunch()
        let launch = try XCTUnwrap(app.pendingLaunches.launches.first)
        app.noteServed(window(b), by: launch, shown: ["main": 10])
        app.noteLaunch()
        XCTAssertNil(app.replacement(for: window(c, space: 20)))
    }

    func testTilingOthersLeavesFullscreenAlone() {
        let app = app([window(a), window(b), window(c)], selected: a)
        app.model.beginFocus(on: a)
        _ = app.leavingFullscreen(app.model.windows.filter { $0.id != a })
        XCTAssertEqual(app.model.maximizedID, a)
    }

    func testThePointerIsNotTakenBack() {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100), left = CGPoint(x: 300, y: 50)
        XCTAssertTrue(WindowFocuser.followsLate(isLatest: true, frame: frame, pointer: left, left: left))
        XCTAssertFalse(WindowFocuser.followsLate(isLatest: false, frame: frame, pointer: left, left: left))
        XCTAssertFalse(WindowFocuser.followsLate(isLatest: true, frame: frame, pointer: CGPoint(x: 400, y: 50), left: left), "moved by hand")
        XCTAssertFalse(WindowFocuser.followsLate(isLatest: true, frame: frame, pointer: CGPoint(x: 5, y: 5), left: CGPoint(x: 5, y: 5)))
        XCTAssertFalse(WindowFocuser.followsLate(isLatest: true, frame: nil, pointer: left, left: left))
    }

    /// Selected without the keyboard, it would be the one the next close goes to.
    func testAnAimedWindowPutBackFromFullscreenGetsTheKeyboard() {
        _ = NSApplication.shared
        let own = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        own.isReleasedWhenClosed = false
        own.alphaValue = 0
        own.ignoresMouseEvents = true
        own.orderBack(nil)
        defer { own.orderOut(nil) }
        let x = CGWindowID(own.windowNumber)
        var filled = window(x)
        filled.element = AXUIElementCreateApplication(999_999)
        let app = app([window(a), filled], selected: a)
        own.setFrame(app.tilingArea(of: [filled]), display: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        app.framesBeforeMaximize[x] = NSRect(x: 100, y: 100, width: 400, height: 300)
        app.model.beginAiming()
        app.model.moveAim(by: 1)
        let requests = WindowFocuser.requestCount
        app.perform(.toggleMaximize)
        XCTAssertNil(app.framesBeforeMaximize[x], "put back")
        XCTAssertEqual(app.model.selectedID, x)
        XCTAssertGreaterThan(WindowFocuser.requestCount, requests)
        WindowFocuser.cancel()
    }

    func testGoingToAWorkspaceEndsTheWheelsPick() {
        for (isShown, focuses, expected) in [(true, false, a), (true, true, a), (false, false, a), (false, true, b)] {
            let app = app([window(a), window(b), window(c)], selected: a)
            app.scrolled(by: 1, onStripOf: nil)
            XCTAssertEqual(app.model.selectedID, b)
            app.endScroll(isShown: isShown, focusesSelected: focuses)
            XCTAssertNil(app.scrollFocusWork)
            XCTAssertEqual(app.model.selectedID, expected, "\(isShown) \(focuses)")
        }
    }

    func testAWindowFocusedElsewhereMeanwhileIsWhereTheWheelGoesBackTo() {
        let app = app([window(a), window(b), window(c)], selected: a)
        app.model.onFocusFollowed = { app.focusFollowed(to: $0) }
        app.scrolled(by: 1, onStripOf: nil)
        app.model.followFocus(to: c)
        app.endScroll(isShown: true, focusesSelected: false)
        XCTAssertEqual(app.model.selectedID, c)
    }

    func testAHoverThatDidNotLandIsRaisedOrTakenBack() {
        var asked = 0
        func next(newer: Bool = false, landed: Bool? = false, front: Bool = true, selected: Bool = true, there: Bool = true, canRaise: Bool = true) -> FocusFollowsMouse.Unlanded {
            FocusFollowsMouse.afterHover(isNewerRequest: newer, canRaise: canRaise, isAppInFront: front, isStillSelected: selected,
                                         hasLanded: { asked += 1; return landed }, isStillMeant: { there })
        }
        XCTAssertEqual(next(), .raise)
        XCTAssertEqual(next(there: false), .followFront, "the pointer has left, and the selection has nothing under it")
        XCTAssertEqual(next(landed: true), .leave)
        XCTAssertEqual(next(landed: nil), .leave)
        XCTAssertEqual(next(newer: true), .leave)
        XCTAssertEqual(next(front: false), .leave, "its own notice says where the user is")
        XCTAssertEqual(next(selected: false, there: false), .leave)
        // A stuck app takes its time, and aiming is just opening.
        asked = 0
        XCTAssertEqual(next(canRaise: false), .followFront)
        XCTAssertEqual(next(selected: false, canRaise: false), .leave)
        XCTAssertEqual(asked, 0)
    }

    func testACorrectionDueWhileAimingIsMadeAfterwards() {
        let app = app([window(a), window(b)], selected: a)
        app.model.beginAiming()
        app.endAiming(commit: false)
        XCTAssertEqual(app.frontFollows, 0)
        app.model.beginAiming()
        app.isFollowDue = true
        app.endAiming(commit: false)
        XCTAssertEqual(app.frontFollows, 1)
        XCTAssertFalse(app.isFollowDue)
    }

    /// The keyboard stays where it was, so the selection does too: super+Q would close the other one.
    func testGroupingFromAimingKeepsTheSelection() {
        let app = app([window(a), window(b), window(c)], selected: a)
        app.model.beginAiming()
        app.model.moveAim(by: 1)
        app.model.extendAim(by: 1)
        app.perform(.toggleGroup)
        XCTAssertNil(app.model.aimingID)
        XCTAssertEqual(app.model.groups.map(\.ids), [[b, c]])
        XCTAssertEqual(app.model.selectedID, a)
        XCTAssertNil(app.model.openGroupID)
    }

    /// The selected window may be any of those grouped, and its group is the open one.
    func testGroupingTheSelectedWindowOpensItsGroup() {
        let app = app([window(a), window(b), window(c)], selected: c)
        app.model.beginAiming()
        app.model.extendAim(by: -1)
        app.perform(.toggleGroup)
        XCTAssertEqual(app.model.groups.map(\.ids), [[b, c]])
        XCTAssertEqual(app.model.selectedID, c)
        XCTAssertEqual(app.model.openGroupID, app.model.groups.first?.id)
    }

    func testSendingAnAimedWindowToAnEndKeepsTheSelection() {
        for (action, order) in [(.moveToStart, [b, a, c]), (.moveToEnd, [a, c, b])] as [(HotkeyAction, [CGWindowID])] {
            let app = app([window(a), window(b), window(c)], selected: a)
            app.model.beginAiming()
            app.model.moveAim(by: 1)
            app.perform(action)
            XCTAssertNil(app.model.aimingID)
            XCTAssertEqual(app.model.windows.map(\.id), order)
            XCTAssertEqual(app.model.selectedID, a)
        }
    }

    func testSendingTheSelectedWindowToAnEndStillWorks() {
        let app = app([window(a), window(b), window(c)], selected: b)
        app.perform(.moveToEnd)
        XCTAssertEqual(app.model.windows.map(\.id), [a, c, b])
        app.perform(.moveToStart)
        XCTAssertEqual(app.model.windows.map(\.id), [b, a, c])
        XCTAssertEqual(app.model.selectedID, b)
    }

    func testAKeyStillOnItsWayDoesNotReopenAiming() {
        let app = app([window(a), window(b)], selected: a)
        app.model.beginAiming()
        app.endAiming(commit: false)
        XCTAssertNil(app.model.aimingID)
        app.model.moveAim(by: 1)
        XCTAssertNil(app.model.aimingID)
        app.model.extendAim(by: 1)
        XCTAssertNil(app.model.aimingID)
        app.model.aimAll()
        XCTAssertNil(app.model.aimingID)
        app.keepAimCurrent()
        XCTAssertNil(app.model.aimingID)
    }

    func testAimEndingUnderAMenuIsCleanedUp() {
        let app = app([window(a)], selected: a)
        app.model.beginAiming()
        app.isAimingUp = true
        app.watchForClicksOutside()
        // The menu or the name prompt has the keyboard now, so the grab is off.
        app.model.reconcile(with: [])
        XCTAssertNil(app.model.aimingID)
        app.keepAimCurrent()
        XCTAssertNil(app.aimClickMonitor)
    }

    func testAClickElsewhereEndsTheHold() {
        let app = app([window(a)], selected: a)
        app.holdSpace = (10, Date().addingTimeInterval(2))
        app.clickedElsewhere()
        XCTAssertNil(app.holdSpace)
    }

    func testMinimizingCallsOffTheWheelsFocus() {
        let app = app([window(a), window(b)], selected: a)
        app.scrolled(by: 1, onStripOf: nil)
        XCTAssertEqual(app.model.selectedID, b)
        app.minimize(app.model.selectedWindow!)
        XCTAssertNil(app.scrollFocusWork)
        XCTAssertEqual(app.frontFollows, 1, "the keyboard never left the window before")
        app.scrollFocusWork?.cancel()
    }

    func testALaunchEndsTheHold() {
        let app = app([window(a)], selected: a)
        app.holdSpace = (10, Date().addingTimeInterval(2))
        app.noteLaunch()
        XCTAssertNotNil(app.holdSpace, "a launcher opened, nothing picked yet")
        XCTAssertLessThanOrEqual(app.holdSpace?.until ?? .distantFuture, Date().addingTimeInterval(0.5), "but something will be soon")
        app.noteLaunch(direct: true)
        XCTAssertNil(app.holdSpace)
    }

    func testDeclutterDuringASlide() {
        XCTAssertTrue(HotkeyAction.declutter.waitsForArrival(isRecording: false, isGroupLocked: false))
    }

    func testLaunchDuringASlideOnAnotherMonitor() {
        let shown = LaunchPlacement.shown(["A": 1, "B": 5], headingTo: 3, on: "A")
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: shown, now: ["A": 3, "B": 5], target: "B", opened: nil), [:])
        XCTAssertEqual(LaunchPlacement.shown(["A": 1], headingTo: nil, on: "A"), ["A": 1])
    }

    /// Halfway through a slide the windows of both desktops are on screen.
    func testAMonitorChangingDesktopsIsLandedOnWhereItIsGoing() {
        let both = [window(a), window(b, space: 20)]
        XCTAssertEqual(MonitorPlanner.staying(both, headingTo: 20, onShow: [a]).map(\.id), [b])
        XCTAssertEqual(MonitorPlanner.staying(both, headingTo: nil, onShow: [a]).map(\.id), [a])
    }

    /// A desktop slid back after a launch is not where the user is going.
    func testOnlyASlideAskedForSaysWhereALaunchGoes() {
        XCTAssertEqual(LaunchPlacement.heading(20, requested: 20, sinceRequest: 0.3, focusing: nil, selected: 10, isPointed: false), 20)
        XCTAssertEqual(LaunchPlacement.heading(20, requested: nil, sinceRequest: 90, focusing: 20, selected: 10, isPointed: false), 20)
        XCTAssertEqual(LaunchPlacement.heading(20, requested: nil, sinceRequest: 90, focusing: nil, selected: 20, isPointed: false), 20)
        XCTAssertNil(LaunchPlacement.heading(20, requested: nil, sinceRequest: 90, focusing: nil, selected: 10, isPointed: false))
        XCTAssertNil(LaunchPlacement.heading(20, requested: 20, sinceRequest: 90, focusing: nil, selected: 10, isPointed: false))
        XCTAssertNil(LaunchPlacement.heading(20, requested: 20, sinceRequest: 0.3, focusing: nil, selected: 10, isPointed: true),
                     "another monitor was gone to since")
        XCTAssertNil(LaunchPlacement.heading(nil, requested: 20, sinceRequest: 0.3, focusing: nil, selected: 20, isPointed: false))
    }
}
