import XCTest
@testable import WindowQueue

/// Shortcuts for the selected window, pressed while a desktop is still sliding in.
final class HeldForArrivalTests: XCTestCase {
    private func step(_ held: HeldForArrival<Int>, destination: UInt64?, shown: UInt64) -> HeldForArrival<Int>.Step {
        held.step(destination: destination, isShowing: { $0 == shown })
    }

    func testWaitsForTheDesktopThenRunsInOrder() {
        var held = HeldForArrival<Int>()
        XCTAssertTrue(held.hold(1, until: 30), "the first one starts the wait")
        XCTAssertFalse(held.hold(2, until: 30))
        XCTAssertEqual(step(held, destination: 30, shown: 10), .wait)
        XCTAssertEqual(step(held, destination: nil, shown: 30), .run)
        XCTAssertEqual(held.take(), [1, 2])
        XCTAssertTrue(held.isEmpty)
        XCTAssertNil(held.target)
        XCTAssertTrue(held.hold(3, until: 20), "and the next one starts it again")
    }

    func testASlideThatNeverArrivesDropsThem() {
        var held = HeldForArrival<Int>()
        held.hold(1, until: 30)
        XCTAssertEqual(step(held, destination: nil, shown: 10), .drop)
    }

    /// super+3, super+Q, super+4. The window to close was on 3.
    func testGoingOnToAnotherDesktopDropsThem() {
        var held = HeldForArrival<Int>()
        held.hold(1, until: 30)
        XCTAssertEqual(step(held, destination: 40, shown: 10), .drop)
        XCTAssertEqual(step(held, destination: 40, shown: 30), .drop, "already leaving it again")
        XCTAssertFalse(held.hold(2, until: 40), "the wait is still running")
        XCTAssertEqual(held.target, 40)
        XCTAssertEqual(held.take(), [2])
    }

    /// Cycle steps held before them can lead to a window on yet another desktop, the one then meant.
    func testCyclingOnToAnotherDesktopTakesThemAlong() {
        var held = HeldForArrival<Int>()
        held.retarget(40)
        XCTAssertNil(held.target, "nothing held, nowhere to go")
        held.hold(1, until: 30)
        held.retarget(40)
        XCTAssertEqual(step(held, destination: 40, shown: 30), .wait)
        XCTAssertEqual(held.take(), [1])
    }

    /// super+2, cycle, super+Q, where the step leads to a window that needs no slide. One in macOS
    /// fullscreen, or on another monitor. Desktop 2 is on show too, but its window is not the one meant.
    func testCyclingToAWindowInViewMeansThatWindow() {
        var held = HeldForArrival<Int>()
        held.led(to: 9, destination: nil)
        XCTAssertNil(held.window, "nothing held")
        held.hold(1, until: 20)
        held.led(to: 9, destination: nil)
        XCTAssertEqual(held.window, 9)
        XCTAssertEqual(step(held, destination: nil, shown: 99), .run)
        XCTAssertEqual(held.take(), [1])
        XCTAssertNil(held.window)
        held.hold(2, until: 20)
        held.led(to: 9, destination: nil)
        held.hold(3, until: 30)
        XCTAssertNil(held.window, "the user has gone on")
        held.led(to: 8, destination: 40)
        XCTAssertNil(held.window)
        XCTAssertEqual(held.target, 40)
    }

    func testTakenOneAtATime() {
        var held = HeldForArrival<Int>()
        held.hold(1, until: 20, closes: true)
        held.hold(2, until: 20)
        let first = held.takeFirst()
        XCTAssertEqual(first?.item, 1)
        XCTAssertEqual(first?.closes, true)
        XCTAssertEqual(held.target, 20)
        XCTAssertFalse(held.hold(3, until: 20), "asked for meanwhile, it takes its turn")
        XCTAssertEqual(held.takeFirst()?.item, 2)
        XCTAssertEqual(held.takeFirst()?.item, 3)
        XCTAssertNil(held.takeFirst())
        XCTAssertNil(held.target)
    }

    /// With declutter, which would otherwise mix the windows of both desktops.
    func testOnlyWhatConcernsTheSelectedWindowWaits() {
        let free: Set<HotkeyAction> = [
            .cyclePrevious, .cycleNext, .sortByWorkspace, .search, .openLauncher, .openRaycastCommand,
            .showOverview, .toggleInvisibleStrip, .goToEmptySpace, .jumpToKey,
            .space1, .space2, .space3, .space4, .space5, .space6, .space7, .space8, .space9,
            .focusNextMonitor, .nextMonitor, .previousMonitor,
            .focusMonitor1, .focusMonitor2, .focusMonitor3, .focusMonitor4,
        ]
        for action in HotkeyAction.allCases {
            XCTAssertEqual(action.waitsForArrival(isRecording: false, isGroupLocked: false), !free.contains(action),
                           action.rawValue)
        }
    }

    func testEndingARecordingOrALockConcernsNoWindow() {
        XCTAssertFalse(HotkeyAction.toggleRecording.waitsForArrival(isRecording: true, isGroupLocked: false))
        XCTAssertFalse(HotkeyAction.toggleGroupLock.waitsForArrival(isRecording: false, isGroupLocked: true))
        XCTAssertTrue(HotkeyAction.closeWindow.waitsForArrival(isRecording: true, isGroupLocked: true))
    }

    // MARK: The window meant

    private func window(_ id: CGWindowID, space: UInt64, minimized: Bool = false) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "App", bundleID: "com.example", title: "w\(id)",
                      isMinimized: minimized, spaceID: space, frame: nil)
    }

    private func makeModel(_ windows: [ManagedWindow]) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.spaceOrder = [10, 20, 30]
        model.currentSpaceID = 10
        model.reconcile(with: windows)
        return model
    }

    func testTheWindowLastUsedOnTheDesktopIsMeant() {
        let model = makeModel([window(1, space: 10), window(2, space: 20), window(3, space: 20), window(4, space: 20)])
        model.select(id: 3, announce: false)
        model.select(id: 1, announce: false)
        // Even while the strip still shows the desktop left.
        XCTAssertEqual(model.windowInUse(on: 20, frontToBack: [4, 2, 3])?.id, 3)
        model.select(id: 4, announce: false)
        XCTAssertEqual(model.windowInUse(on: 20, frontToBack: [2, 3, 4])?.id, 4, "selected there already")
    }

    func testWithNoneUsedThereTheOneInFrontIsMeant() {
        let model = makeModel([window(1, space: 10), window(2, space: 20), window(3, space: 20), window(4, space: 20, minimized: true)])
        model.select(id: 1, announce: false)
        XCTAssertEqual(model.windowInUse(on: 20, frontToBack: [1, 4, 3, 2])?.id, 3)
        XCTAssertEqual(model.windowInUse(on: 20)?.id, 2)
    }

    func testAnEmptyDesktopHasNone() {
        let model = makeModel([window(1, space: 10), window(4, space: 20, minimized: true)])
        model.select(id: 1, announce: false)
        XCTAssertNil(model.windowInUse(on: 20, frontToBack: [1]))
        XCTAssertNil(model.windowInUse(on: 30, frontToBack: [1]))
    }

    // MARK: Windows behind a fullscreen one (finder, quick marks)

    func testPickingACoveredWindowEndsFullscreen() {
        let model = makeModel([window(1, space: 10), window(2, space: 10), window(3, space: 20)])
        model.select(id: 2, announce: false)
        model.beginFocus(on: 2)
        model.selectWithinReach(id: 3, announce: false)
        XCTAssertEqual(model.maximizedID, 2, "nothing covers a window of another desktop")
        model.selectWithinReach(id: 2, announce: false)
        XCTAssertEqual(model.maximizedID, 2)
        model.selectWithinReach(id: 1, announce: false)
        XCTAssertNil(model.maximizedID)
        XCTAssertEqual(model.selectedID, 1)
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 3], "back in its place")
    }
}
