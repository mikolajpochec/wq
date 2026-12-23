import XCTest
@testable import WindowQueue

/// Selection and switching in the situations where it used to go wrong.
final class SelectionAuditTests: XCTestCase {
    private func window(_ id: CGWindowID, pid: pid_t = 1, space: UInt64? = 10, frame: CGRect? = nil) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid, appName: "App\(pid)", bundleID: "com.example.\(pid)",
                      title: "w\(id)", isMinimized: false, spaceID: space, frame: frame)
    }

    private var closed: Set<CGWindowID> = []

    private func makeModel(_ windows: [ManagedWindow], selected: CGWindowID? = nil) -> WindowQueueModel {
        let model = WindowQueueModel()
        // A tab in the background still exists, and a closed window does not.
        model.stillExists = { [weak self] in self?.closed.contains($0) != true }
        model.spaceOrder = [10, 20, 30]
        model.currentSpaceID = 10
        model.reconcile(with: windows)
        if let selected { model.select(id: selected, announce: false) }
        return model
    }

    // MARK: Going between desktops

    func testComingBackFromAnEmptyDesktopSelectsTheWindowLastUsedThere() {
        let model = makeModel([window(1), window(2), window(3)], selected: 2)
        model.currentSpaceID = 20
        XCTAssertNil(model.selectedID)
        model.currentSpaceID = 10
        XCTAssertEqual(model.selectedID, 2)
    }

    func testTheWindowLastUsedMayHaveClosedMeanwhile() {
        let model = makeModel([window(1), window(2), window(3)], selected: 2)
        model.currentSpaceID = 20
        model.reconcile(with: [window(1), window(3)])
        model.currentSpaceID = 10
        XCTAssertEqual(model.selectedID, 1)
    }

    /// super+2, then super+1 during the slide: 1 still counts as on show, and the slide went on to 2.
    func testGoingBackDuringTheSlideIsASwitch() {
        let sliding = SpaceTravel(requested: 20, sinceRequest: 0.2, shown: 10)
        XCTAssertFalse(sliding.isThere(10, isShowing: true))
        XCTAssertEqual(sliding.origin, 20, "a lost key press has to read as still being on the way to 20")
        let arrived = SpaceTravel(requested: 10, sinceRequest: 0.2, shown: 10)
        XCTAssertTrue(arrived.isThere(10, isShowing: true))
        let longAgo = SpaceTravel(requested: 20, sinceRequest: 5, shown: 10)
        XCTAssertTrue(longAgo.isThere(10, isShowing: true), "that switch never happened")
        XCTAssertEqual(longAgo.origin, 10)
        XCTAssertFalse(arrived.isThere(30, isShowing: false))
        // Another monitor's desktop, on show whatever the slide on this one.
        XCTAssertTrue(sliding.isThere(30, isShowing: true))
    }

    func testAskingForAnotherDesktopLeavesTheOneAClosedWindowWasOn() {
        let close = Date()
        func hasLeft(_ space: UInt64, at seconds: TimeInterval, going: UInt64? = nil, shown: UInt64) -> Bool {
            SpaceTravel.hasLeft(space, requested: 20, requestedAt: close.addingTimeInterval(seconds), since: close,
                                destination: going, isShowing: shown == space)
        }
        XCTAssertTrue(hasLeft(10, at: 0.1, going: 20, shown: 10))
        // The close is only noticed once the slide has begun, or is over.
        XCTAssertTrue(hasLeft(10, at: -0.3, going: 20, shown: 10))
        XCTAssertTrue(hasLeft(10, at: -0.3, shown: 20))
        XCTAssertFalse(hasLeft(10, at: -10, shown: 10))
        XCTAssertFalse(hasLeft(20, at: -0.3, going: 20, shown: 10))
        // super+2, then a window sent to 3 and followed there, then closed.
        XCTAssertFalse(hasLeft(30, at: -0.8, shown: 30))
        XCTAssertFalse(hasLeft(30, at: -0.8, going: 30, shown: 20))
    }

    // MARK: Tabs

    /// ⌘T: one look finds both the old tab and the new one, the next only the new one.
    func testANewTabSeenBesideTheOldOneTakesItsPlace() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let slack = window(1, pid: 2, frame: frame), old = window(2, frame: frame), new = window(3, frame: frame)
        let model = makeModel([slack, old], selected: 2)
        var inherited: [CGWindowID] = []
        model.onSelectionInherited = { id, _ in inherited.append(id) }
        model.reconcile(with: [slack, old, new])
        model.reconcile(with: [slack, new])
        XCTAssertEqual(model.windows.map(\.id), [1, 3])
        XCTAssertEqual(model.selectedID, 3)
        XCTAssertEqual(inherited, [])
    }

    /// The new tab was opened from a group the old one is not in. It is in one group afterwards.
    func testANewTabIsOnlyInTheGroupOfTheOneItReplaces() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let old = window(1, frame: frame), new = window(6, frame: frame)
        let others = [window(2), window(3), window(4)]
        let model = makeModel([old] + others, selected: 3)
        model.makeGroup([1, 2])
        model.makeGroup([3, 4])
        model.select(id: 3, announce: false)
        model.reconcile(with: [old] + others + [new])
        XCTAssertEqual(model.group(of: 6)?.ids, [3, 4, 6])
        model.reconcile(with: others + [new])
        XCTAssertEqual(model.groups.map(\.ids), [[6, 2], [3, 4]])
    }

    /// ⌘N and then ⌘W on the first of two full size windows. That one is closed, not covered by a tab.
    func testAClosedWindowHandsNothingToAnotherOfItsSize() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let old = window(2, frame: frame), new = window(3, frame: frame)
        let model = makeModel([window(1), old], selected: 3)
        model.reconcile(with: [window(1), old, new])
        var handed: [CGWindowID] = []
        model.onHandoff = { old, _ in handed.append(old) }
        closed = [2]
        model.reconcile(with: [window(1), new])
        XCTAssertEqual(handed, [])
    }

    func testWindowsFoundAtTheStartAreNoNewTabs() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let model = makeModel([window(1, frame: frame), window(2, frame: frame)])
        var handed: [CGWindowID] = []
        model.onHandoff = { old, _ in handed.append(old) }
        model.reconcile(with: [window(2, frame: frame)])
        XCTAssertEqual(handed, [])
    }

    func testAWindowOfAnotherSizeIsNoTab() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let model = makeModel([window(1, pid: 2, frame: frame), window(2, frame: frame)], selected: 2)
        let other = window(3, frame: frame.insetBy(dx: 50, dy: 50))
        model.reconcile(with: [window(1, pid: 2, frame: frame), window(2, frame: frame), other])
        var handed: [CGWindowID] = []
        model.onHandoff = { old, _ in handed.append(old) }
        model.reconcile(with: [window(1, pid: 2, frame: frame), other])
        XCTAssertEqual(handed, [])
    }

    // MARK: Fullscreen

    func testNoEmptySlotInFullscreen() {
        let model = makeModel([window(1)], selected: 1)
        model.reconcile(with: [window(2, space: 20)])
        XCTAssertNotNil(model.emptySlot)
        model.currentSpaceID = 99
        XCTAssertNil(model.emptySlot)
        model.reconcile(with: [window(2, space: 20), window(1, space: 99)])
        XCTAssertEqual(model.selectedID, 1)
    }

    /// The selected window vanishes from a desktop that is not in view any more (its own fullscreen).
    func testTheSelectionStaysOnTheDesktopInView() {
        let model = makeModel([window(1, space: 20), window(2), window(3, space: 99)], selected: 3)
        model.autoSortByWorkspace = false
        model.reconcile(with: [window(1, space: 20), window(2)])
        XCTAssertEqual(model.selectedID, 2)
    }

    // MARK: Windows that come back

    func testAWindowThatComesBackTakesItsOldPlace() {
        let model = makeModel([window(1, pid: 2), window(2), window(3, pid: 2), window(4)], selected: 4)
        // ⌘H on app 2, and back.
        model.reconcile(with: [window(2), window(4)])
        XCTAssertEqual(model.absentIDs, [1, 3])
        model.reconcile(with: [window(1, pid: 2), window(2), window(3, pid: 2), window(4)])
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 3, 4])
        XCTAssertEqual(model.absentIDs, [])
        XCTAssertEqual(model.selectedID, 4)
    }

    func testAWindowThatComesBackRejoinsItsGroup() {
        let all = [window(1), window(2), window(3)]
        let model = makeModel(all, selected: 1)
        model.makeGroup([1, 2])
        XCTAssertEqual(model.groups.first?.ids, [1, 2])
        model.reconcile(with: [window(2), window(3)])
        XCTAssertEqual(model.groups, [])
        model.reconcile(with: all)
        XCTAssertEqual(model.groups.first?.ids, [1, 2])
    }

    func testAWindowGroupedOtherwiseMeanwhileStaysThere() {
        let all = [window(1), window(2), window(3)]
        let model = makeModel(all, selected: 1)
        model.makeGroup([1, 2])
        model.reconcile(with: [window(2), window(3)])
        model.makeGroup([2, 3])
        model.reconcile(with: all)
        XCTAssertEqual(model.groups.map(\.ids), [[2, 3]])
    }

    // MARK: Busy apps

    func testAMinimizedWindowOfABusyAppStaysInTheQueue() {
        func minimized(_ id: CGWindowID, pid: pid_t) -> ManagedWindow {
            var window = window(id, pid: pid)
            window.isMinimized = true
            return window
        }
        let known = [minimized(1, pid: 1), minimized(2, pid: 1), minimized(3, pid: 2)]
        let kept = WindowEnumerator.unmentioned(known, silent: [1], existing: [1, 3])
        XCTAssertEqual(kept.map(\.id), [1], "2 has closed, and the app of 3 answered without it")
    }

    func testAGroupBrokenUpMeanwhileStaysBrokenUp() {
        let all = [window(1), window(2), window(3)]
        let model = makeModel(all, selected: 1)
        model.makeGroup([1, 2, 3])
        model.reconcile(with: [window(1), window(2)])
        model.ungroup(containing: 1)
        model.reconcile(with: all)
        XCTAssertEqual(model.groups, [])
    }

    func testAWindowRejoinsAGroupThatHasGrownMeanwhile() {
        let all = [window(1), window(2), window(3)]
        let model = makeModel(all, selected: 1)
        model.makeGroup([1, 2, 3])
        model.reconcile(with: [window(1), window(2)])
        model.select(id: 1, announce: false)
        model.reconcile(with: [window(1), window(2), window(4)])
        XCTAssertEqual(model.groups.map(\.ids), [[1, 2, 4]], "opened from inside the group")
        model.reconcile(with: all + [window(4)])
        XCTAssertEqual(model.groups.map(\.ids), [[1, 2, 3, 4]])
    }

    /// A chat app hides its window when that is closed, and shows the same one hours later elsewhere.
    func testAWindowThatComesBackOnAnotherDesktopIsLikeANewOne() {
        let model = makeModel([window(1), window(2), window(3)], selected: 1)
        model.autoSortByWorkspace = false
        model.makeGroup([1, 2])
        model.reconcile(with: [window(1), window(3)])
        model.select(id: 3, announce: false)
        model.reconcile(with: [window(1), window(3), window(2, space: 20)])
        XCTAssertEqual(model.windows.map(\.id), [1, 3, 2])
        XCTAssertEqual(model.groups, [])
    }

    /// Going fullscreen moves a window to a space of its own, which is no move by the user.
    func testAWindowGoingFullscreenKeepsPlaceAndGroup() {
        let model = makeModel([window(1), window(2), window(3)], selected: 1)
        model.autoSortByWorkspace = false
        model.makeGroup([1, 2])
        model.reconcile(with: [window(2), window(3)])
        model.reconcile(with: [window(1, space: 99), window(2), window(3)])
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 3])
        XCTAssertEqual(model.groups.map(\.ids), [[1, 2]])
    }

    // MARK: Following the keyboard

    func testTheWindowWithTheKeyboardIsFollowedOrWaitedFor() {
        XCTAssertEqual(WindowEnumerator.frontWindow(isShown: true, slotIsElsewhere: false), .select)
        XCTAssertEqual(WindowEnumerator.frontWindow(isShown: false, slotIsElsewhere: false), .ignore)
        XCTAssertEqual(WindowEnumerator.frontWindow(isShown: true, slotIsElsewhere: true), .ignore)
        // Opened a moment ago, it has the keyboard before the queue has it.
        XCTAssertEqual(WindowEnumerator.frontWindow(isShown: nil, slotIsElsewhere: false), .remember)
    }

    // MARK: What the WindowServer knows

    func testTheWindowServerTellsWhichWindowsAreStillThere() throws {
        let list = CGWindowListCopyWindowInfo([], kCGNullWindowID) as? [[String: Any]] ?? []
        let ids = list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        try XCTSkipIf(ids.isEmpty, "no window server")
        let some = Set(ids.prefix(3))
        XCTAssertEqual(SpacesBridge.existing(some.union([.max - 5])), some)
        XCTAssertEqual(SpacesBridge.existing([]), [])
        let began = Date()
        let newest = SpacesBridge.newestWindowID()
        XCTAssertLessThan(-began.timeIntervalSinceNow, 0.05)
        XCTAssertGreaterThanOrEqual(newest, some.max() ?? 0)
        XCTAssertLessThan(newest, .max / 2)
    }
}
