import XCTest
@testable import WindowQueue

/// The queue keeps up with windows whatever else goes on, and does no more work the longer it runs.
final class KeepingUpTests: XCTestCase {
    private func window(_ id: CGWindowID) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "App", bundleID: nil, title: "w\(id)", isMinimized: false,
                      spaceID: 10, frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    }
    private func spin(_ time: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(time)) }

    func testATitleThatKeepsChangingHoldsNothingUp() {
        let start = Date()
        var refreshes: [TimeInterval] = []
        let schedule = RefreshSchedule { refreshes.append(Date().timeIntervalSince(start)) }
        let titles = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in schedule.request(after: 0.5) }
        spin(0.2)
        XCTAssertEqual(refreshes, [])
        // A window closes.
        schedule.request(after: 0.1)
        spin(0.25)
        XCTAssertEqual(refreshes.count, 1)
        spin(1.4)
        titles.invalidate()
        XCTAssertTrue((3...4).contains(refreshes.count), "about twice a second for titles alone, \(refreshes)")
        spin(0.7)
        let count = refreshes.count
        spin(0.7)
        XCTAssertEqual(refreshes.count, count, "and nothing once they rest")
    }

    /// A change can show a moment after its notice, so the last notice always gets a look after it.
    func testANoticeJustBeforeARefreshGetsAnother() {
        for (first, wait) in [(0.5, 0.45), (0.15, 0.12)] {
            let start = Date()
            var refreshes: [TimeInterval] = []
            let schedule = RefreshSchedule { refreshes.append(Date().timeIntervalSince(start)) }
            schedule.request(after: first)
            spin(wait)
            let notice = Date().timeIntervalSince(start)
            schedule.request(after: 0.15)
            spin(0.8)
            XCTAssertTrue(refreshes.contains { $0 >= notice + 0.14 }, "\(notice) \(refreshes)")
            XCTAssertEqual(refreshes.count, 2)
        }
    }

    // MARK: Tabs switched while the queue looks

    private func tab(_ id: CGWindowID, pid: pid_t = 1, x: CGFloat = 0) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid, appName: "App\(pid)", bundleID: nil, title: "w\(id)", isMinimized: false,
                      spaceID: 10, frame: CGRect(x: x, y: 0, width: 800, height: 600))
    }
    private var before: ManagedWindow { tab(1, pid: 2, x: 900) }
    private var after: ManagedWindow { tab(3, pid: 3, x: 900) }

    /// Tab 2 of a window is selected and grouped with 3.
    private func tabs() -> WindowQueueModel {
        let model = WindowQueueModel()
        model.isAppHidden = { _ in false }
        model.existing = { $0 }
        model.spaceOrder = [10]
        model.currentSpaceID = 10
        model.reconcile(with: [before, tab(2), after])
        model.select(id: 2, announce: false)
        model.makeGroup([2, 3])
        return model
    }

    func testBothTabsSeenUntilTheNextTimer() {
        let model = tabs()
        model.reconcile(with: [before, tab(2), tab(4), after])
        spin(3.1)
        model.reconcile(with: [before, tab(4), after])
        XCTAssertEqual(model.groups.map(\.ids), [[4, 3]])
        XCTAssertEqual(model.selectedID, 4)
    }

    func testNeitherTabSeenForAMoment() {
        let model = tabs()
        var renamed: [[CGWindowID]] = [], arrived: [CGWindowID] = []
        model.onHandoff = { renamed.append([$0, $1]) }
        model.onWindowsArrived = { arrived += $0.map(\.id) }
        model.reconcile(with: [before, after])
        model.reconcile(with: [before, tab(4), after])
        XCTAssertEqual(model.windows.map(\.id), [1, 4, 3])
        XCTAssertEqual(model.groups.map(\.ids), [[4, 3]])
        XCTAssertEqual(model.selectedID, 4)
        XCTAssertNotNil(model.openGroupID)
        XCTAssertEqual(renamed, [[2, 4]])
        XCTAssertEqual(arrived, [], "a tab is no new window")
    }

    func testAPickMadeMeanwhileStands() {
        let model = tabs()
        model.reconcile(with: [before, after])
        model.select(id: 1, announce: false)
        model.reconcile(with: [before, tab(4), after])
        XCTAssertEqual(model.selectedID, 1)
        XCTAssertEqual(model.windows.map(\.id), [1, 4, 3])
    }

    func testANewWindowAfterAClosedOneIsNoTab() {
        let model = tabs()
        model.existing = { $0.subtracting([2]) }
        var renamed = 0
        model.onHandoff = { _, _ in renamed += 1 }
        model.reconcile(with: [before, after])
        model.reconcile(with: [before, tab(4), after])
        XCTAssertEqual(renamed, 0)
        XCTAssertEqual(model.groups.count, 0)
    }

    func testClosingAWindowStaysCheapAfterManyClosed() {
        let model = WindowQueueModel()
        model.isAppHidden = { _ in false }
        model.spaceOrder = [10]
        model.currentSpaceID = 10
        var asked = 0
        model.existing = { _ in asked += 1; return [] }
        let all = (1...150).map { window(CGWindowID($0)) }
        model.reconcile(with: all)
        model.reconcile(with: Array(all.dropFirst(100)))
        asked = 0
        model.reconcile(with: Array(all.dropFirst(101)))
        XCTAssertLessThanOrEqual(asked, 5)
    }

    // MARK: The group's strip

    func testAGroupsStripGoesWithTheMainOne() {
        XCTAssertTrue(GroupPanelController.belongsOnScreen(hasStrip: true, isStripOff: false, isAiming: false))
        XCTAssertFalse(GroupPanelController.belongsOnScreen(hasStrip: false, isStripOff: false, isAiming: false), "over macOS fullscreen")
        XCTAssertTrue(GroupPanelController.belongsOnScreen(hasStrip: false, isStripOff: false, isAiming: true))
        XCTAssertTrue(GroupPanelController.belongsOnScreen(hasStrip: false, isStripOff: true, isAiming: false), "used without a strip")
    }

    func testAPanelTooLongForTheScreenKeepsItsStart() {
        XCTAssertEqual(GroupPanelController.within(-1206, length: 2900, from: 0, to: 1700), 0)
        XCTAssertEqual(GroupPanelController.within(1500, length: 400, from: 0, to: 1700), 1300)
        XCTAssertEqual(GroupPanelController.within(500, length: 400, from: 0, to: 1700), 500)
    }

    func testTheRoomForAGroupKnowsItsFullscreenWindow() {
        let panel = GroupPanelController(store: PreferencesStore())
        let windows = [window(1), window(2), window(3)]
        let folded = panel.length(for: windows, covered: [2, 3], maximized: 1)
        XCTAssertLessThan(folded, panel.length(for: windows, covered: [2, 3], maximized: nil))
        XCTAssertLessThan(folded, panel.length(for: windows))
    }
}
