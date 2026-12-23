import XCTest
@testable import WindowQueue

/// The time between going to a monitor and macOS counting its screen as the main one. What the
/// shortcuts, the wheel and the badge act on meanwhile.
final class MonitorFollowTests: XCTestCase {
    private typealias Sim = MultiMonitorSim

    /// 1 and 2 on the Dell (monitor 1), 3, 4 and 5 on the main display (monitor 2), nothing on the
    /// built-in one (monitor 3). 1 has the keyboard, and 3 is on top on monitor 2.
    private func desk() -> MultiMonitorSim {
        let sim = Sim.usersDesk()
        for id in [1, 2] as [CGWindowID] { sim.open(id, "Dell\(id)", on: 1) }
        for id in [5, 4, 3] as [CGWindowID] { sim.open(id, "Main\(id)", on: 2) }
        sim.focus(1)
        sim.lags = true
        return sim
    }

    private func queue(_ sim: MultiMonitorSim) -> [CGWindowID] { sim.model.visibleWindows.map(\.id) }

    // MARK: - Cycling right after changing monitor

    func testCyclingRightAfterGoingToAMonitorStaysThere() throws {
        let sim = desk()
        sim.focusMonitor(2)
        XCTAssertEqual(sim.model.selectedID, 3)
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        XCTAssertEqual(sim.model.currentSpaceID, 20)
        let there = queue(sim)
        XCTAssertEqual(Set(there), [3, 4, 5])
        sim.cycle(by: 1)
        let next = there[(try XCTUnwrap(there.firstIndex(of: 3)) + 1) % 3]
        XCTAssertEqual(sim.model.selectedID, next)
    }

    func testMovingInTheQueueRightAfterGoingToAMonitorMoves() {
        let sim = desk()
        sim.focusMonitor(2)
        let before = sim.strip(2)
        sim.model.move(by: before.first == 3 ? 1 : -1)
        XCTAssertNotEqual(sim.strip(2), before)
        XCTAssertEqual(Set(sim.strip(2)), Set(before))
    }

    func testAimingRightAfterGoingToAMonitorStartsThere() {
        let sim = desk()
        sim.focusMonitor(2)
        sim.model.beginAiming()
        XCTAssertEqual(sim.model.aimedWindow?.id, 3)
    }

    func testThePollDoesNotTurnBackBeforeTheFocusLands() {
        let sim = desk()
        sim.focusMonitor(2)
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        XCTAssertEqual(sim.model.selectedID, 3)
        sim.cycle(by: 1)
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 2, "the next focus goes on holding it")
        sim.land()
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        XCTAssertNil(sim.hold.held, "macOS says so itself by now")
    }

    func testAFocusThatNeverLandsIsNotWaitedForForever() {
        let sim = desk()
        sim.focusMonitor(2)
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        for _ in 0..<10 { sim.poll() }
        XCTAssertEqual(sim.model.currentMonitorID, 1)
    }

    func testAFocusGivenUpHandsBackToTheMainScreen() {
        let sim = desk()
        sim.focusMonitor(2)
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        sim.pendingFocus = nil
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 1)
    }

    func testAClickOnABareDesktopWins() {
        let sim = desk()
        sim.focusMonitor(2)
        sim.clickDesktop(of: 3)
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 3, "not the monitor of the window still selected")
    }

    func testThereAndStraightBackAgain() {
        let sim = desk()
        sim.focusMonitor(2)
        sim.focusMonitor(1)
        XCTAssertEqual(sim.model.currentMonitorID, 1)
        // The first focus arrives late, and is then taken over by the second.
        sim.keyWindow = 3
        sim.poll(after: 0.1)
        XCTAssertEqual(sim.model.currentMonitorID, 1)
        XCTAssertEqual(Set(queue(sim)), [1, 2])
    }

    func testCyclingRightAfterMovingAWindowToAMonitorStaysThere() {
        let sim = desk()
        sim.moveToMonitor(2)
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        XCTAssertEqual(Set(queue(sim)), [1, 3, 4, 5])
        XCTAssertEqual(sim.model.selectedID, 1)
        sim.cycle(by: 1)
        XCTAssertTrue([3, 4, 5].contains(sim.model.selectedID))
    }

    func testAWindowOnAHiddenDesktopThereKeepsTheSelection() {
        let sim = desk()
        for id in [3, 4, 5] as [CGWindowID] { sim.windows[id]!.space = 21 }
        sim.refresh()
        sim.focus(3)
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        XCTAssertEqual(sim.model.selectedID, 3, "the desktop on show there is empty, but not where we are going")
    }

    // MARK: - The hold itself

    func testAHoverIsHeldBrieflyAndOnlyUntilTheScreenFollows() {
        let start = Date(timeIntervalSince1970: 0)
        var hold = MonitorHold()
        hold.go(to: 2, for: .hover, main: 1, now: start)
        XCTAssertEqual(hold.monitor(main: 1, steeringTo: nil, isAiming: false, now: start + 0.2), 2)
        XCTAssertEqual(hold.monitor(main: 2, steeringTo: nil, isAiming: false, now: start + 0.3), 2)
        XCTAssertEqual(hold.monitor(main: 1, steeringTo: nil, isAiming: false, now: start + 0.4), 1, "over once it followed")
        hold.go(to: 2, for: .hover, main: 1, now: start)
        XCTAssertEqual(hold.monitor(main: 1, steeringTo: nil, isAiming: false, now: start + 1), 1)
    }

    func testNothingIsHeldWhereTheUserAlreadyIs() {
        var hold = MonitorHold()
        hold.go(to: 1, for: .focus(7), main: 1, now: Date())
        XCTAssertNil(hold.held)
    }

    // MARK: - The wheel and the badge on another monitor's strip

    func testTheWheelCyclesTheStripUnderThePointer() {
        let sim = desk()
        let there = sim.strip(2)
        sim.wheel(1, overStrip: 2)
        XCTAssertEqual(sim.model.selectedID, there[0])
        sim.wheel(1, overStrip: 2)
        XCTAssertEqual(sim.model.selectedID, there[1])
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 2, "until the wheel rests and the window is focused")
        sim.wheelRests()
        sim.poll()
        sim.land()
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 2)
        XCTAssertEqual(sim.model.selectedID, there[1])
    }

    func testTheWheelBackOnTheFirstStripGoesBack() {
        let sim = desk()
        sim.wheel(1, overStrip: 2)
        sim.wheel(1, overStrip: 1)
        XCTAssertTrue([1, 2].contains(sim.model.selectedID))
        XCTAssertEqual(sim.model.currentMonitorID, 1)
    }

    func testTheWheelAndTheBadgeOfAnEmptyStripDoNothing() {
        let sim = desk()
        sim.wheel(1, overStrip: 3)
        XCTAssertEqual(sim.model.selectedID, 1)
        XCTAssertEqual(sim.model.currentMonitorID, 1)
        sim.clickBadge(ofStrip: 3)
        XCTAssertNil(sim.model.aimingID)
    }

    func testTheBadgeAimsOnItsOwnStripForAsLongAsTheModeIsOpen() {
        let sim = desk()
        let there = sim.strip(2)
        sim.clickBadge(ofStrip: 2)
        XCTAssertEqual(sim.model.aimedWindow?.id, there[0])
        for _ in 0..<20 { sim.poll() }
        sim.model.moveAim(by: 1)
        XCTAssertEqual(sim.model.aimedWindow?.id, there[1])
        sim.model.endAiming()
        sim.poll()
        XCTAssertEqual(sim.model.currentMonitorID, 1, "called off, the user is where the keyboard is")
        XCTAssertEqual(sim.model.selectedID, 1)
    }

    func testTheWheelWhileAimingTakesTheAimToTheStripUnderThePointer() {
        let sim = desk()
        let there = sim.strip(2)
        sim.model.beginAiming()
        sim.wheel(1, overStrip: 2)
        XCTAssertEqual(sim.model.aimedWindow?.id, there[0])
        sim.wheel(1, overStrip: 2)
        XCTAssertEqual(sim.model.aimedWindow?.id, there[1])
        sim.poll()
        XCTAssertEqual(sim.model.aimedWindow?.id, there[1])
        XCTAssertEqual(sim.model.selectedID, 1)
    }

    func testStripsSharingOneQueueStayPut() {
        let sim = desk()
        sim.model.scope = .global
        XCTAssertEqual(sim.model.visit(stripOn: 2), .stay)
        sim.model.scope = .monitor
        sim.model.queuePerMonitor = false
        XCTAssertEqual(sim.model.visit(stripOn: 2), .stay)
        let single = Sim([.init(id: 7, frame: NSRect(x: 0, y: 0, width: 1512, height: 982), spaces: [1], shown: 1, name: "Built-in")])
        XCTAssertEqual(single.model.visit(stripOn: 7), .stay)
    }

    // MARK: - Launching after going to an empty monitor

    func testALaunchAfterThePointerCameBackStaysWithTheUser() {
        let sim = desk()
        sim.lags = false
        sim.focusMonitor(3)
        XCTAssertEqual(sim.workedOnDisplay(), 3)
        // Back on the Dell with the mouse, going on in the window that was selected all along.
        sim.pointer = CGPoint(x: -1000, y: 500)
        XCTAssertEqual(sim.workedOnDisplay(), 1)
        sim.noteLaunch()
        sim.launch(9, "Terminal", at: NSRect(x: 3100, y: 100, width: 800, height: 600))
        XCTAssertEqual(sim.display(of: 9), 1)
    }

    func testAnEmptyDesktopShownOnAnotherMonitorTakesTheNextLaunch() {
        let sim = desk()
        sim.lags = false
        sim.goToShownSpace(30)
        XCTAssertEqual(sim.workedOnDisplay(), 3)
        sim.noteLaunch()
        sim.launch(9, "Terminal", at: NSRect(x: 200, y: 200, width: 800, height: 600))
        XCTAssertEqual(sim.display(of: 9), 3)
    }
}
