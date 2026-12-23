import XCTest
@testable import WindowQueue

final class PendingLaunchesTests: XCTestCase {
    private var pending = PendingLaunches()
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private var selected: CGWindowID? = 1
    private var changedAt = Date.distantPast
    private var picks = 0

    @discardableResult
    private func launch(at time: TimeInterval, display: UInt32 = 1, isDirect: Bool = true) -> Int {
        picks += 1
        return pending.add(display: display, at: start + time, shown: [:],
                           focus: .init(selectedID: selected, steeringTo: nil, isDirect: isDirect), picks: picks)
    }
    private func go(to id: CGWindowID, at time: TimeInterval) {
        picks += 1; selected = id; changedAt = start + time
    }
    private func match(_ id: CGWindowID, at time: TimeInterval, started: TimeInterval? = nil) -> PendingLaunches.Launch? {
        pending.match(.init(windowID: id, appStarted: started.map { start + $0 }, selectedID: selected,
                            selectionChangedAt: changedAt, picks: picks, now: start + time))
    }

    func testAWindowIsTheLaunchs() {
        XCTAssertFalse(pending.isAwaiting(at: start))
        let id = launch(at: 0)
        XCTAssertTrue(pending.isAwaiting(at: start + 19))
        XCTAssertFalse(pending.isAwaiting(at: start + 21))
        let launch = match(9, at: 2)
        XCTAssertEqual(launch?.id, id)
        pending.opened(9, for: launch!)
        XCTAssertFalse(pending.isAwaiting(at: start + 3))
        XCTAssertNil(match(10, at: 3))
    }

    /// One that sets the volume, say. `open` ends before its window is there, so a moment is given.
    func testACommandThatIsDoneWaitsOnlyForAnAppItStarted() {
        var id = launch(at: 0)
        pending.finished(id, at: start + 0.1)
        XCTAssertEqual(match(9, at: 3)?.id, id)
        XCTAssertNil(match(10, at: 8), "an app that was running all along")
        pending = PendingLaunches()
        id = launch(at: 0)
        pending.finished(id, at: start + 0.1)
        XCTAssertEqual(match(11, at: 12, started: 1)?.id, id, "slow to start")
    }

    func testTwoQuickLaunchesGetAWindowEach() {
        let first = launch(at: 0), second = launch(at: 0.5)
        let one = match(9, at: 2)
        XCTAssertEqual(one?.id, first)
        pending.opened(9, for: one!)
        XCTAssertNil(match(9, at: 2.1), "listed later, the same window is not the second one's")
        // Brought up, it is what is selected when the second opens, however long that takes.
        go(to: 9, at: 2.2)
        pending.broughtUp(9, picks: picks)
        let two = match(10, at: 8)
        XCTAssertEqual(two?.id, second)
        XCTAssertEqual(two?.focus.selectedID, 9)
    }

    /// The first opened nothing. The second is judged by where the user was then.
    func testALaterLaunchIsJudgedByItself() {
        launch(at: 0)
        go(to: 2, at: 5)
        let second = launch(at: 12)
        let found = match(9, at: 12.4)
        XCTAssertEqual(found?.id, second)
        XCTAssertEqual(found?.focus.selectedID, 2)
        pending.opened(9, for: found!)
        XCTAssertNil(match(10, at: 13), "after 12 s the first is only waited for as an app slow to start")
    }

    func testPatienceRunsFromEachLaunch() {
        launch(at: 0)
        let second = launch(at: 18)
        XCTAssertEqual(match(9, at: 21)?.id, second)
    }

    func testAFailedCommandTakesOnlyItselfAway() {
        let first = launch(at: 0), second = launch(at: 0.5)
        pending.remove(second)
        XCTAssertEqual(match(9, at: 1)?.id, first)
        pending.remove(first)
        XCTAssertNil(match(9, at: 1))
        XCTAssertFalse(pending.isAwaiting(at: start + 1))
    }

    /// By when its app started, the window of one launched first but slow is told apart.
    func testAnAppGoesWithTheLaunchThatStartedIt() {
        let first = launch(at: 0, display: 1), second = launch(at: 1, display: 2)
        XCTAssertEqual(match(9, at: 3, started: 1.2)?.id, second)
        XCTAssertEqual(match(10, at: 3, started: 0.2)?.id, first)
    }

    func testAWindowOpenedAfterGoingElsewhereIsTheUsers() {
        launch(at: 0)
        go(to: 2, at: 8)
        XCTAssertNil(match(9, at: 9))
        selected = 9
        XCTAssertNil(match(9, at: 9.5), "nor once it is selected")
    }

    /// A click in the window already in use goes nowhere.
    func testAClickWhereTheUserIsChangesNothing() {
        let id = launch(at: 0)
        picks += 1
        XCTAssertEqual(match(9, at: 6)?.id, id)
    }

    func testOpeningALauncherReplacesWhatWasWaitedFor() {
        launch(at: 0)
        let launcher = launch(at: 1, isDirect: false)
        XCTAssertTrue(pending.isWaitingOnLauncher)
        XCTAssertEqual(match(9, at: 2)?.id, launcher)
        let direct = launch(at: 3)
        XCTAssertFalse(pending.isWaitingOnLauncher)
        XCTAssertEqual(match(10, at: 4)?.id, direct)
    }

    func add(_ p: inout PendingLaunches, _ t: Double, sel: CGWindowID? = 1, picks: Int, display: UInt32 = 1, direct: Bool = true) -> Int {
        p.add(display: display, at: start + t, shown: [:], focus: .init(selectedID: sel, steeringTo: nil, isDirect: direct), picks: picks)
    }
    func m(_ p: inout PendingLaunches, _ id: CGWindowID, _ t: Double, started: Double?, sel: CGWindowID? = 1, changed: Double = -100, picks: Int) -> PendingLaunches.Launch? {
        p.match(.init(windowID: id, appStarted: started.map { start + $0 }, selectedID: sel, selectionChangedAt: start + changed, picks: picks, now: start + t))
    }
    /// The app keeps its closed window and shows the same one at the next launch.
    func testSameWindowShownAgain() {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1)
        let a = m(&p, 50, 0.5, started: -500, picks: 1)
        XCTAssertNotNil(a); p.opened(50, for: a!, at: start + 0.5)
        let second = add(&p, 60, picks: 5)
        XCTAssertEqual(m(&p, 50, 60.5, started: -500, picks: 5)?.id, second)
    }

    func testSlowAppThenQuickOne() {
        var p = PendingLaunches()
        let slow = add(&p, 0, picks: 1)
        let quick = add(&p, 4, picks: 2)
        let q = m(&p, 20, 5, started: 4.1, picks: 2)
        XCTAssertEqual(q?.id, quick); p.opened(20, for: q!)
        XCTAssertTrue(p.isAwaiting(at: start + 9))
        XCTAssertEqual(m(&p, 21, 9, started: 0.2, picks: 2)?.id, slow)
    }

    func testSecondWindowOfFirstApp() {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1); let b = add(&p, 1, picks: 2)
        let a = m(&p, 20, 1.5, started: 0.2, picks: 2)!; p.opened(20, pid: 7, for: a, at: start + 1.5)
        // Its main window after a splash. The other launch may be for this app too, or for one yet to start.
        if let other = m(&p, 21, 1.6, started: 0.2, picks: 2) { p.opened(21, pid: 7, for: other, at: start + 1.6) }
        XCTAssertEqual(m(&p, 22, 2, started: 1.2, picks: 2)?.id, b)
    }

    /// Both windows are made before the first is in the queue and brought up.
    func testBothOpenBeforeFirstIsBroughtUp() {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1); _ = add(&p, 0.3, picks: 2)
        let a = m(&p, 20, 0.6, started: 0.1, picks: 2)!; p.opened(20, for: a)
        let b = m(&p, 21, 0.7, started: 0.4, picks: 2)!; p.opened(21, for: b)
        p.broughtUp(20, picks: 3)
        let step = LaunchFocus.step(.init(windowID: 21, windowPID: 7, isNewProcess: true, frontmostPID: 6, selectedID: 20, selectedPID: 6,
            steeringTo: 20, isAiming: false, sinceLaunch: 0.6, sinceArrival: 0.2), launch: b.focus)
        XCTAssertEqual(step, .bringUp)
    }

    func testLauncherTwiceSameApp() {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1, direct: false)
        let a = m(&p, 50, 1, started: -500, picks: 1)!; p.opened(50, pid: 7, for: a, at: start + 1)
        XCTAssertFalse(p.isWaitingOnLauncher)
        _ = add(&p, 10, picks: 2, direct: false)
        let b = m(&p, 51, 11, started: -500, picks: 2)!; p.opened(51, pid: 7, for: b, at: start + 11)
        XCTAssertFalse(p.isWaitingOnLauncher, "launcher window opened, still waiting -> bringUpLaunched returns")
    }

    func testAppOpenedByHandAfterTwoTerminalWindows() {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1)
        let a = m(&p, 50, 0.3, started: -500, picks: 1)!; p.opened(50, pid: 7, for: a, at: start + 0.3)
        _ = add(&p, 5, picks: 2)
        let b = m(&p, 51, 5.3, started: -500, picks: 2)!; p.opened(51, pid: 7, for: b, at: start + 5.3)
        p.broughtUp(51, picks: 3)
        // 9 s later, clicked on another monitor, opened Preview from the Dock
        XCTAssertNil(m(&p, 60, 15, started: 14.5, sel: 2, changed: 12, picks: 5), "the user's own app is taken for the launch's")
    }

    /// Both presses served at once, the second is only kept for an app the user has not opened since.
    func testAppOpenedByHandAfterTwoQuickWindows() {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1); _ = add(&p, 0.3, picks: 2)
        let a = m(&p, 50, 0.6, started: -500, picks: 2)!; p.opened(50, pid: 7, for: a, at: start + 0.6)
        let b = m(&p, 51, 0.7, started: -500, picks: 2)!; p.opened(51, pid: 7, for: b, at: start + 0.7)
        XCTAssertNil(m(&p, 60, 10, started: 9.5, sel: 2, changed: 8, picks: 4))
    }

    /// A splash and, seconds later, the main window, with a slow app launched in between.
    func testASlowAppIsWaitedForPastAnothersSecondWindow() {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1)
        let a = m(&p, 20, 1, started: 0.2, picks: 1)!; p.opened(20, pid: 7, for: a, at: start + 1)
        let slow = add(&p, 2.5, picks: 2)
        if let other = m(&p, 21, 5, started: 0.2, picks: 2) { p.opened(21, pid: 7, for: other, at: start + 5) }
        XCTAssertEqual(m(&p, 22, 7, started: 2.8, picks: 2)?.id, slow)
    }

    // MARK: - A window in place of the launched one

    /// Chrome asks for a profile first. That window opens where the user is, and the browser's own,
    /// which comes once it is picked, on the workspace Chrome was last used on.
    private func servedByAPicker(picks: Int = 2) -> PendingLaunches {
        var p = PendingLaunches()
        _ = add(&p, 0, picks: 1)
        let a = m(&p, 50, 1, started: -500, picks: 1)!
        p.opened(50, pid: 7, for: a, at: start + 1)
        p.served(by: 50, pid: 7, launch: a, shown: ["main": 8], picks: picks, at: start + 1)
        return p
    }

    func testAWindowInPlaceOfTheLaunchedOneIsTheLaunchsToo() {
        let p = servedByAPicker()
        let found = p.replacement(60, pid: 7, selectedPID: 7, picks: 2, now: start + 3)
        XCTAssertEqual(found?.replaced, 50)
        XCTAssertEqual(found?.launch.shown, ["main": 8], "it belongs where the first one was")
        XCTAssertEqual(found?.launch.picks, 2)
        XCTAssertEqual(found?.launch.focus.selectedID, 50)
        XCTAssertNotNil(p.replacement(60, pid: 7, selectedPID: 7, picks: 2, now: start + 40), "picking can take a while")
    }

    func testWhatIsNotInItsPlace() {
        let p = servedByAPicker()
        XCTAssertNil(p.replacement(50, pid: 7, selectedPID: 7, picks: 2, now: start + 3), "the window itself, listed later")
        XCTAssertNil(p.replacement(60, pid: 8, selectedPID: 7, picks: 2, now: start + 3), "another app's")
        XCTAssertNil(p.replacement(60, pid: 7, selectedPID: 7, picks: 3, now: start + 3), "the user has gone elsewhere")
        XCTAssertNil(p.replacement(60, pid: 7, selectedPID: 7, picks: 2, now: start + 62), "too long ago")
        XCTAssertNil(p.replacement(60, pid: 7, selectedPID: 8, picks: 2, now: start + 3), "a click in another app")
        XCTAssertNotNil(p.replacement(60, pid: 7, selectedPID: nil, picks: 2, now: start + 3), "none is selected once the first closes")
    }

    func testAnotherLaunchEndsIt() {
        var p = servedByAPicker()
        _ = add(&p, 5, picks: 2)
        XCTAssertNil(p.replacement(60, pid: 7, selectedPID: 7, picks: 2, now: start + 6))
    }
}
