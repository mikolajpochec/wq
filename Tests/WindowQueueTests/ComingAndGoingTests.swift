import XCTest
@testable import WindowQueue

/// Windows that go away and come back, the desktop a fullscreen window leaves behind, and drags on
/// the strip while things change.
final class ComingAndGoingTests: XCTestCase {
    private func window(_ id: CGWindowID, app: Int = 1, space: UInt64? = 10) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(app), appName: "App\(app)", bundleID: "com.example.\(app)",
                      title: "w\(id)", isMinimized: false, spaceID: space,
                      frame: CGRect(x: CGFloat(id) * 50, y: 0, width: 800, height: 600))
    }
    private func makeModel(_ windows: [ManagedWindow], selected: CGWindowID, space: UInt64 = 10,
                           autoSort: Bool = true) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.stillExists = { _ in false }
        model.autoSortByWorkspace = autoSort
        model.spaceOrder = [10, 20, 30]
        model.currentSpaceID = space
        // Feed one at a time, each after the last one. The order given.
        for count in 1...windows.count {
            if count > 1 { model.select(id: windows[count - 2].id, announce: false) }
            model.reconcile(with: Array(windows.prefix(count)))
        }
        model.select(id: selected, announce: false)
        return model
    }
    private func order(_ m: WindowQueueModel) -> [CGWindowID] { m.windows.map(\.id) }

    /// Green button in and out. Seen as absent for one look, then on space 99, absent again, back.
    func testNativeFullscreenRoundTripKeepsPlace() {
        for blinks in [true, false] {
            let all = [window(1), window(2, app: 2), window(3, app: 3)]
            let m = makeModel(all, selected: 1)
            XCTAssertEqual(order(m), [1, 2, 3])
            if blinks { m.reconcile(with: [all[1], all[2]]) }
            m.currentSpaceID = 99
            m.reconcile(with: [all[1], all[2], window(1, space: 99)])
            m.followFocus(to: 1)
            if blinks { m.reconcile(with: [all[1], all[2]]) }
            m.currentSpaceID = 10
            m.reconcile(with: all)
            XCTAssertEqual(order(m), [1, 2, 3], "blinks \(blinks)")
        }
    }

    /// Selected 3 in an open group with 2, whose app is hidden and shown again.
    func testCyclingAfterAGroupMateWasAway() {
        let all = [window(1), window(2, app: 2), window(3, app: 3), window(4, app: 4)]
        let m = makeModel(all, selected: 1)
        m.makeGroup([2, 3])
        m.select(id: 3, announce: false)
        XCTAssertNotNil(m.openGroupID)
        m.reconcile(with: [all[0], all[2], all[3]])
        m.reconcile(with: all)
        XCTAssertEqual(m.group(of: 3)?.ids, [2, 3])
        XCTAssertEqual(m.selectedID, 3)
        XCTAssertNotNil(m.openGroupID, "group of the selected window is open")
        XCTAssertEqual(m.cycle(by: 1)?.id, 4)
    }

    func testLockAndColourSurviveAMateBeingAway() {
        let all = [window(1), window(2, app: 2), window(3, app: 3), window(4, app: 4)]
        let m = makeModel(all, selected: 1)
        m.isAppHidden = { $0 == 2 }
        let marks = WindowMarks()
        m.makeGroup([2, 3])
        m.select(id: 3, announce: false)
        m.toggleGroupLock()
        marks.syncGroups(m.groups, away: m.awayGroupIDs)
        marks.setTint(.red, forGroup: m.group(of: 3)!.id)
        m.reconcile(with: [all[0], all[2], all[3]]); marks.syncGroups(m.groups, away: m.awayGroupIDs)
        m.reconcile(with: all); marks.syncGroups(m.groups, away: m.awayGroupIDs)
        XCTAssertNotNil(m.group(of: 3))
        XCTAssertNotNil(m.lockedGroupID, "lock")
        XCTAssertEqual(marks.tint(for: 3), .red, "colour")
    }

    /// Hiding the only app of a workspace, with a queue arranged by hand.
    func testHiddenAppKeepsItsPlaceWhenItEmptiedTheWorkspace() {
        let all = [window(1, app: 1, space: 20), window(2, app: 2, space: 10)]
        let m = makeModel(all, selected: 1, space: 20, autoSort: false)
        XCTAssertEqual(order(m), [1, 2])
        m.reconcile(with: [all[1]])
        XCTAssertNotNil(m.emptySlot)
        m.reconcile(with: all)
        XCTAssertEqual(order(m), [1, 2])
    }

    /// Every window of the queue is away at once, none of them on the workspace in view.
    func testAllAwayKeepsOrder() {
        let all = [window(3, space: 20), window(1, space: 20), window(2, space: 20)]
        let m = makeModel(all, selected: 3, space: 20)
        XCTAssertEqual(order(m), [3, 1, 2])
        m.currentSpaceID = 10
        m.reconcile(with: [])
        m.reconcile(with: all.sorted { $0.id < $1.id })
        XCTAssertEqual(order(m), [3, 1, 2])
    }

    func testAllAwayKeepsOrderInView() {
        let all = [window(3), window(1), window(2)]
        let m = makeModel(all, selected: 2)
        m.reconcile(with: [])
        m.reconcile(with: all.sorted { $0.id < $1.id })
        XCTAssertEqual(order(m), [3, 1, 2])
        XCTAssertEqual(m.selectedID, 2, "the one last in use")
    }

    /// A macOS fullscreen window closes; the user lands on desktop 30.
    func testClosingANativeFullscreenWindowSelectsWhereTheUserLands() {
        let all = [window(1), window(2, app: 2, space: 30), window(3, app: 3, space: 99)]
        let m = makeModel(all, selected: 3)
        m.currentSpaceID = 99
        m.select(id: 3, announce: false)
        m.reconcile(with: [all[0], all[1]])
        m.currentSpaceID = 30
        m.reconcile(with: [all[0], all[1]])
        XCTAssertEqual(m.selectedID, 2)
    }

    /// A window ahead closes while [5] is on its way down to the group.
    func testDropOnAGroupAfterAWindowAheadClosed() {
        let all = [window(1), window(5), window(2), window(3)]
        let m = makeModel(all, selected: 5)
        m.makeGroup([2, 3])
        m.reconcile(with: [all[1], all[2], all[3]])
        m.move(id: 5, toVisiblePosition: m.dropPlace(of: 5, at: 1))
        XCTAssertEqual(order(m), [2, 3, 5])
        m.move(id: 5, toVisiblePosition: m.dropPlace(of: 5, at: 1))
        XCTAssertEqual(order(m), [5, 2, 3])
        XCTAssertEqual(m.dropPlace(of: 2, at: 2), 2, "within its own group")
    }

    /// The fullscreen tile unfolds once an icon is carried, which moves the rows below it.
    func testATinyDragBelowTheFullscreenTile() {
        let all = [window(1), window(2), window(3), window(4), window(5, space: 20), window(6, space: 20)]
        let m = makeModel(all, selected: 1)
        m.beginFocus(on: 1)
        let prefs = Preferences()
        let folded = StripLayout(windows: m.visibleWindows, prefs: prefs, collapsed: [1, 2, 3, 4])
        let unfolded = StripLayout(windows: m.visibleWindows, prefs: prefs)
        let start = folded.centreOffset(ofWindowAt: 4)
        XCTAssertEqual(unfolded.dropIndex(start: start, offset: 5, origin: 4, hasUnfolded: true, hasMoved: true), 4)
        XCTAssertEqual(unfolded.dropIndex(start: start, offset: 0, origin: 4, hasUnfolded: true, hasMoved: true), 4)
        let first = unfolded.centreOffset(ofWindowAt: 0)
        XCTAssertEqual(unfolded.dropIndex(start: start, offset: first - start, origin: 4, hasUnfolded: true, hasMoved: true), 0, "what is under the pointer")
        let own = unfolded.centreOffset(ofWindowAt: 4)
        XCTAssertEqual(unfolded.dropIndex(start: own, offset: 5, origin: 4, hasUnfolded: false, hasMoved: true),
                       unfolded.nearestWindowIndex(toOffsetFromTop: own + 5))
    }

    /// Locking the screen with ⌃⌘Q: the keys come up while the login window has them.
    func testFirstTapAfterLockingTheScreen() {
        let taps = ModifierTapMonitor()
        var count = 0
        taps.onTap = { count += 1 }
        var now = Date()
        taps.handle(flags: .control, at: now)
        taps.handle(flags: [.control, .command], at: now + 0.05)
        taps.cancel()
        now += 600
        taps.handle(flags: .option, at: now)
        taps.handle(flags: [], at: now + 0.1)
        XCTAssertEqual(count, 1)
    }

    /// Broken up on purpose, a group is gone for good, and its colour with it.
    func testAGroupBrokenUpWhileAMateIsAwayStaysGone() {
        let all = [window(1), window(2, app: 2), window(3, app: 3), window(4, app: 4)]
        let m = makeModel(all, selected: 1)
        m.makeGroup([2, 3, 4])
        m.reconcile(with: [all[0], all[2], all[3]])
        m.ungroup(containing: 3)
        XCTAssertEqual(m.awayGroupIDs, [])
        m.reconcile(with: all)
        XCTAssertTrue(m.groups.isEmpty)
    }

    /// The number of a group that may come back is not given to another one, which would take its colour.
    func testAGroupThatMayComeBackKeepsItsNumber() {
        let all = [window(1), window(2, app: 2), window(3, app: 3), window(4, app: 4)]
        let m = makeModel(all, selected: 1)
        m.stillExists = { _ in true }
        m.makeGroup([2, 3])
        let number = m.group(of: 2)?.id
        m.reconcile(with: [all[0], all[2], all[3]])
        m.makeGroup([1, 4])
        XCTAssertNotEqual(m.group(of: 1)?.id, number)
        m.reconcile(with: all)
        XCTAssertEqual(m.group(of: 2)?.id, number)
    }

    /// The log is the user's, and tests have no business in it.
    func testTestsWriteNoLog() {
        XCTAssertFalse(Diagnostics.isRecording)
    }

    /// The order is the user's from then on, wherever the window was before.
    func testAReorderDuringFullscreenIsKept() {
        for auto in [false, true] {
            let all = [window(1), window(2), window(3)]
            let m = makeModel(all, selected: 3, autoSort: auto)
            XCTAssertEqual(order(m), [1, 2, 3])
            let full = [all[0], all[1], window(3, space: 99)]
            m.currentSpaceID = 99; m.reconcile(with: full)
            m.move(id: 3, toVisiblePosition: 0)
            XCTAssertEqual(order(m), [3, 1, 2])
            m.reconcile(with: full)
            XCTAssertEqual(order(m), [3, 1, 2])
            m.currentSpaceID = 10; m.reconcile(with: all)
            XCTAssertEqual(order(m), [3, 1, 2], "user's order, auto \(auto)")
        }
    }

    func testMovingAnotherWindowDuringFullscreenIsKept() {
        let all = [window(1), window(2), window(3)]
        let m = makeModel(all, selected: 3, autoSort: false)
        let full = [all[0], all[1], window(3, space: 99)]
        m.currentSpaceID = 99; m.reconcile(with: full)
        m.move(id: 2, toVisiblePosition: 2)
        XCTAssertEqual(order(m), [1, 3, 2])
        m.currentSpaceID = 10; m.reconcile(with: all)
        XCTAssertEqual(order(m), [1, 3, 2])
    }

    func testANewGroupTakesNoColourOver() {
        let all = [window(1), window(2), window(3)]
        let m = makeModel(all, selected: 1); let marks = WindowMarks()
        let sync = { marks.syncGroups(m.groups, away: m.awayGroupIDs) }
        m.makeGroup([1, 2]); sync(); marks.setTint(.red, forGroup: m.group(of: 1)!.id)
        m.reconcile(with: [all[1], all[2]]); sync()   // 1 closed
        m.makeGroup([2, 3]); sync()
        XCTAssertNil(marks.tint(for: 3), "new group starts uncoloured")
    }

    /// With the window that went only hidden, its group could still have come back.
    func testANewGroupTakesNoColourOverFromOneAway() {
        let all = [window(1), window(2), window(3)]
        let m = makeModel(all, selected: 1); let marks = WindowMarks()
        m.isAppHidden = { _ in true }; let sync = { marks.syncGroups(m.groups, away: m.awayGroupIDs) }
        m.makeGroup([1, 2]); sync(); marks.setTint(.red, forGroup: m.group(of: 1)!.id)
        m.reconcile(with: [all[1], all[2]]); sync()   // 1 hidden
        m.makeGroup([2, 3]); sync()
        XCTAssertNil(marks.tint(for: 3), "new group starts uncoloured")
    }

    func testNumbersOfClosedGroupsAreFree() {
        var all = [window(1), window(2)]
        let m = makeModel(all, selected: 1)
        for i in 0..<5 {
            let a = CGWindowID(100 + 2 * i), b = a + 1
            m.reconcile(with: all + [window(a), window(b)])
            XCTAssertEqual(m.makeGroup([a, b])?.id, 1)
            m.reconcile(with: all)
        }
        all.append(window(3)); m.reconcile(with: all)
        XCTAssertEqual(m.makeGroup([1, 2])?.id, 1)
    }

    func testALockLiftedMeanwhileStaysLifted() {
        let all = [window(1), window(2, app: 2), window(3, app: 3), window(4, app: 4)]
        let m = makeModel(all, selected: 2)
        m.makeGroup([1, 2, 3]); m.select(id: 2, announce: false); m.toggleGroupLock()
        m.reconcile(with: [all[1], all[2], all[3]])
        m.toggleGroupLock(); XCTAssertNil(m.lockedGroupID)
        m.reconcile(with: [all[1], all[3]])
        m.reconcile(with: [all[0], all[1], all[3]])
        XCTAssertNil(m.lockedGroupID)
    }

    /// A press that has not moved is a click, even when the rows move under it.
    func testAPressWhileAWindowAheadClosesIsAClick() {
        let layout = StripLayout(windows: [window(2), window(3), window(4)], prefs: Preferences())
        let start = layout.centreOffset(ofWindowAt: 1)
        XCTAssertEqual(layout.dropIndex(start: start, offset: 0, origin: 0, hasUnfolded: false, hasMoved: false), 0)
        XCTAssertEqual(layout.dropIndex(start: start, offset: 0, origin: 0, hasUnfolded: false, hasMoved: true), 1)
    }

    private func w(_ id: CGWindowID, app: Int, space: UInt64 = 10) -> ManagedWindow { window(id, app: app, space: space) }

    func testColourAfterHidingBothHalves() {
        let m = WindowQueueModel(); m.stillExists = { _ in true }; m.autoSortByWorkspace = false
        m.spaceOrder = [10]; m.currentSpaceID = 10
        let marks = WindowMarks()
        let all = [w(1, app: 1), w(2, app: 1), w(3, app: 2), w(4, app: 2), w(5, app: 3)]
        var hidden: Set<pid_t> = []
        m.isAppHidden = { hidden.contains($0) }
        func see() { m.reconcile(with: all.filter { !hidden.contains($0.pid) }); marks.syncGroups(m.groups, away: m.awayGroupIDs) }
        see(); m.makeGroup([1, 2, 3, 4]); marks.syncGroups(m.groups, away: m.awayGroupIDs)
        marks.setTint(.red, forGroup: m.group(of: 1)!.id)
        hidden = [2]; see(); hidden = [1, 2]; see(); hidden = [1]; see()
        XCTAssertEqual(marks.tint(for: 3), .red)
        hidden = []; see()
        XCTAssertEqual(marks.tint(for: 1), .red)
    }

    func testSortingTurnedOnDuringFullscreen() {
        let all = [window(1), window(2), window(3)]
        let m = makeModel(all, selected: 1, autoSort: false)
        let full = [window(1, space: 99), all[1], all[2]]
        m.currentSpaceID = 99; m.reconcile(with: full)
        m.autoSortByWorkspace = true; m.reconcile(with: full)
        m.currentSpaceID = 10; m.reconcile(with: all)
        XCTAssertEqual(m.windows.map(\.id), [1, 2, 3])
    }

    func testThreeAppsHiddenOneAfterAnother() {
        for back in [[1, 2, 3], [1, 3, 2], [2, 1, 3], [2, 3, 1], [3, 1, 2], [3, 2, 1]] {
            let model = WindowQueueModel(); model.stillExists = { _ in true }; model.autoSortByWorkspace = false
            model.spaceOrder = [10]; model.currentSpaceID = 10
            let all = [w(1, app: 1), w(2, app: 2), w(3, app: 3), w(4, app: 4)]
            var hidden: Set<pid_t> = []
            model.isAppHidden = { hidden.contains($0) }
            func see() { model.reconcile(with: all.filter { !hidden.contains($0.pid) }) }
            see(); model.makeGroup([1, 2, 3])
            for p: pid_t in [1, 2, 3] { hidden.insert(p); see() }
            for p in back { hidden.remove(pid_t(p)); see() }
            XCTAssertEqual(model.groups.map(\.ids), [[1, 2, 3]], "back \(back)")
        }
    }

    func testNewWindowBesideAFullscreenOneKeepsPlace() {
        let model = WindowQueueModel(); model.stillExists = { _ in false }; model.autoSortByWorkspace = false
        model.spaceOrder = [10]; model.currentSpaceID = 10
        model.reconcile(with: [w(1, app: 1), w(2, app: 2)]); model.select(id: 1, announce: false)
        model.currentSpaceID = 99
        model.reconcile(with: [w(1, app: 1, space: 99), w(2, app: 2)])
        model.reconcile(with: [w(1, app: 1, space: 99), w(2, app: 2), w(4, app: 1, space: 99)])
        XCTAssertEqual(model.windows.map(\.id), [1, 4, 2])
        model.currentSpaceID = 10
        model.reconcile(with: [w(1, app: 1), w(2, app: 2), w(4, app: 1, space: 99)])
        XCTAssertEqual(model.windows.map(\.id), [1, 4, 2])
    }

    private func w(_ id: CGWindowID) -> ManagedWindow { window(id, app: Int(id)) }
    private func plain(_ all: [ManagedWindow], exists: @escaping (CGWindowID) -> Bool) -> WindowQueueModel {
        let x = WindowQueueModel(); x.stillExists = exists; x.autoSortByWorkspace = false
        x.spaceOrder = [10]; x.currentSpaceID = 10; x.reconcile(with: all); return x
    }

    func testStaleGroupNumberPullsStrangerIn() {
        let all = (1...5).map { w(CGWindowID($0)) }
        var hidden: Set<pid_t> = []
        let x = plain(all, exists: { $0 > 2 }); x.isAppHidden = { hidden.contains($0) }
        x.makeGroup([1, 2, 3])
        x.reconcile(with: Array(all[1...])); x.reconcile(with: Array(all[2...]))   // 1, 2 closed for good
        XCTAssertTrue(x.groups.isEmpty)
        x.makeGroup([4, 5])
        hidden = [4]; x.reconcile(with: [all[2], all[4]])
        hidden = []; x.reconcile(with: Array(all[2...]))
        XCTAssertEqual(x.groups.map { $0.ids.sorted() }, [[4, 5]])
    }

    func testLockSurvivesBothHidden() {
        for backFirst in [1, 2] {
            let all = (1...3).map { w(CGWindowID($0)) }
            var hidden: Set<pid_t> = []
            let x = plain(all, exists: { _ in true }); x.isAppHidden = { hidden.contains($0) }
            func see() { x.reconcile(with: all.filter { !hidden.contains($0.pid) }) }
            x.makeGroup([1, 2]); x.select(id: 1, announce: false); x.toggleGroupLock()
            hidden = [1]; see(); hidden = [1, 2]; see()
            hidden.remove(pid_t(backFirst)); see(); hidden = []; see()
            XCTAssertEqual(x.groups.map(\.ids), [[1, 2]], "back first \(backFirst)")
            XCTAssertNotNil(x.lockedGroupID, "back first \(backFirst)")
        }
    }
}
