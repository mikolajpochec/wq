import XCTest
@testable import WindowQueue

/// Selection and switching around fullscreen windows, groups, bound keys and hidden apps.
final class SelectionUpkeepTests: XCTestCase {
    private func window(_ id: CGWindowID, app: Int = 1, title: String? = nil, minimized: Bool = false,
                        space: UInt64? = 10) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(app), appName: "App\(app)", bundleID: "com.example.\(app)",
                      title: title ?? "w\(id)", isMinimized: minimized, spaceID: space, frame: nil)
    }

    private func makeModel(_ windows: [ManagedWindow], selected: CGWindowID) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.spaceOrder = [10, 20, 30]
        model.currentSpaceID = 10
        model.reconcile(with: windows)
        model.select(id: selected, announce: false)
        return model
    }

    func testAMinimizedFullscreenWindowCoversNothing() {
        let model = makeModel([window(1), window(2), window(3)], selected: 1)
        model.beginFocus(on: 1)
        model.reconcile(with: [window(1, minimized: true), window(2), window(3)])
        XCTAssertFalse(model.isCovered(window(2)))
        model.select(id: 2, announce: false)
        XCTAssertEqual(model.cycle(by: 1)?.id, 3, "cycling should reach the window beside it, not the one in the Dock")
    }

    func testMovingTheAimedFullscreenWindowTakesWhatItCoversAlong() {
        let windows = [window(1), window(2), window(3, space: 20), window(4, space: 20)]
        let byShortcut = makeModel(windows, selected: 1)
        byShortcut.beginFocus(on: 1)
        byShortcut.move(by: 1)
        XCTAssertEqual(byShortcut.windows.map(\.id), [3, 1, 2, 4])

        let aimed = makeModel(windows, selected: 1)
        aimed.beginFocus(on: 1)
        aimed.beginAiming()
        aimed.moveAimedGroup(by: 1)
        XCTAssertEqual(aimed.windows.map(\.id), [3, 1, 2, 4])
    }

    func testMovingAnAimedWindowPastAGroupTakesOnePress() {
        let model = makeModel([window(1), window(2), window(3), window(4)], selected: 4)
        model.makeGroup([2, 3])
        model.select(id: 4, announce: false)
        model.beginAiming()
        model.moveAimedGroup(by: -1)
        XCTAssertEqual(model.windows.map(\.id), [1, 4, 2, 3])
    }

    func testMovingAWindowPastAFullscreenStackTakesOnePress() {
        let model = makeModel([window(1), window(2), window(3), window(4, space: 20)], selected: 1)
        model.beginFocus(on: 1)
        model.select(id: 4, announce: false)
        model.move(by: -1)
        XCTAssertEqual(model.windows.map(\.id), [4, 1, 2, 3])
    }

    func testAMarkStaysWithItsWindowWhenThatIsMissedOnce() {
        let name = "SelectionUpkeepTests.mark"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let store = QuickMarkStore(defaults: defaults)
        let a = window(1, title: "zsh"), b = window(2, title: "zsh")
        store.set(QuickMark(kind: .window, window: a), keyCode: 18)
        store.refresh(from: [b], known: [1, 2])
        store.refresh(from: [a, b], known: [1, 2])
        XCTAssertEqual(store.marks[18]?.target(in: [a, b], recent: [], current: nil), .window(1))
    }

    func testWindowsOfAnAppShownAgainAreNotReportedAsNewlyOpened() {
        let model = makeModel([window(1), window(2, app: 2), window(3, app: 2)], selected: 1)
        model.isAppHidden = { $0 == 2 }
        model.reconcile(with: [window(1)])
        XCTAssertEqual(model.hiddenIDs, [2, 3])
        model.isAppHidden = { _ in false }
        var arrived: [CGWindowID] = []
        model.onWindowsArrived = { arrived += $0.map(\.id) }
        model.reconcile(with: [window(1), window(2, app: 2), window(3, app: 2)])
        XCTAssertEqual(arrived, [])
    }

    /// Closed for good, it hands its key to the window that goes by the same name.
    func testAMarkMovesOnOnceItsWindowHasClosed() {
        let name = "SelectionUpkeepTests.closed"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let store = QuickMarkStore(defaults: defaults)
        store.set(QuickMark(kind: .window, window: window(1, title: "zsh")), keyCode: 18)
        store.refresh(from: [window(2, title: "zsh")], known: [2])
        XCTAssertEqual(store.marks[18]?.windowID, 2)
    }

    /// After super+H's bigger sibling, the app's own ⌘H. The key means that window, not the app.
    func testAKeyBoundToAWindowOfAHiddenAppMeansThatWindow() {
        let mark = QuickMark(kind: .window, window: window(3, app: 2))
        XCTAssertEqual(mark.target(in: [window(1)], recent: [], current: 1, hidden: [2, 3]), .hidden(3))
        XCTAssertEqual(mark.target(in: [window(1), window(3, app: 2)], recent: [], current: 1, hidden: [2]), .window(3))
        XCTAssertEqual(mark.target(in: [window(1)], recent: [], current: 1, hidden: [2]), .launch(bundleID: "com.example.2"))
        let app = QuickMark(kind: .app, window: window(3, app: 2))
        XCTAssertEqual(app.target(in: [window(1)], recent: [], current: 1, hidden: [2, 3]), .launch(bundleID: "com.example.2"))
    }

    /// After "Back to the strip" the group's tile holds the selection, whichever of its windows that is.
    func testCyclingGoesOnFromAGroupSteppedOutOf() {
        for selected in [2, 3, 4] as [CGWindowID] {
            for (delta, expected) in [(1, 5), (-1, 1), (2, 6), (-2, 6)] as [(Int, CGWindowID)] {
                let model = makeModel([window(1), window(2), window(3), window(4), window(5), window(6)], selected: 1)
                model.makeGroup([2, 3, 4])
                model.select(id: selected, announce: false)
                model.closeOpenGroup()
                XCTAssertEqual(model.cycle(by: delta)?.id, expected, "\(selected) by \(delta)")
            }
        }
    }

    /// The tile stands where the group's first window is, so what lies between its windows comes after it.
    func testCyclingFromAGroupWhoseWindowsLieApart() {
        for selected in [2, 4] as [CGWindowID] {
            for (delta, expected) in [(1, 3), (-1, 1)] as [(Int, CGWindowID)] {
                let model = makeModel([window(1), window(2), window(3), window(4), window(5)], selected: 1)
                model.makeGroup([2, 4])
                model.select(id: selected, announce: false)
                model.closeOpenGroup()
                XCTAssertEqual(model.cycle(by: delta)?.id, expected, "\(selected) by \(delta)")
            }
        }
    }

    func testCyclingStopsAtTheEndFromAGroupSteppedOutOf() {
        let model = makeModel([window(1), window(2), window(3)], selected: 1)
        model.wrapsAround = false
        model.makeGroup([2, 3])
        model.select(id: 3, announce: false)
        model.closeOpenGroup()
        XCTAssertNil(model.cycle(by: 1))
        XCTAssertEqual(model.cycle(by: -1)?.id, 1)
    }

    func testALockedGroupSteppedOutOfIsStillWalked() {
        let model = makeModel([window(1), window(2), window(3), window(4)], selected: 1)
        model.makeGroup([2, 3, 4])
        model.select(id: 3, announce: false)
        model.toggleGroupLock()
        model.closeOpenGroup()
        XCTAssertEqual(model.cycle(by: 1)?.id, 4)
    }

    func testMovingWithinAGroupStillGoesWindowByWindow() {
        let model = makeModel([window(1), window(2), window(3), window(4)], selected: 1)
        model.makeGroup([1, 2, 3])
        model.moveGroup([1], by: 1)
        XCTAssertEqual(model.windows.map(\.id), [2, 1, 3, 4])
    }

    /// Going fullscreen can fold away the window aimed at.
    func testTheAimLeavesAWindowThatIsCovered() {
        let model = makeModel([window(1), window(2), window(3)], selected: 1)
        model.beginAiming()
        model.beginFocus(on: 3)
        XCTAssertEqual(model.aimedWindow?.id, 3)
    }

    /// Some apps keep a closed window and open the same one again. That is a window opened.
    func testAClosedWindowOpenedAgainIsReported() {
        let model = makeModel([window(1), window(2, app: 2)], selected: 1)
        model.reconcile(with: [window(1)])
        XCTAssertEqual(model.hiddenIDs, [])
        XCTAssertEqual(model.absentIDs, [2])
        var arrived: [CGWindowID] = []
        model.onWindowsArrived = { arrived += $0.map(\.id) }
        model.reconcile(with: [window(1), window(2, app: 2)])
        XCTAssertEqual(arrived, [2])
    }

    /// The strip shows a group where its first window is, wherever the others are.
    func testMovingPastAGroupWithWindowsApartTakesOnePress() {
        let model = makeModel([window(1), window(2), window(3), window(4)], selected: 4)
        model.makeGroup([1, 3])
        model.moveGroup([1, 3], by: 0)
        let order = model.windows.map(\.id)
        guard order == [1, 2, 3, 4] else { return XCTAssertEqual(order.filter { $0 == 1 || $0 == 3 }, [1, 3]) }
        model.moveGroup([4], by: -1)
        XCTAssertEqual(model.windows.map(\.id), [1, 4, 2, 3])
        model.moveGroup([4], by: 1)
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 3, 4])
    }

    func testCoveredWindowsArePickedNoLonger() {
        let model = makeModel([window(1), window(2), window(3), window(4, space: 20)], selected: 1)
        model.beginAiming()
        model.toggleAim(2)
        model.toggleAim(4)
        XCTAssertEqual(Set(model.aimedWindows.map(\.id)), [1, 2, 4])
        model.beginFocus(on: 3)
        XCTAssertEqual(model.aimedWindows.map(\.id), [4])
    }
}
