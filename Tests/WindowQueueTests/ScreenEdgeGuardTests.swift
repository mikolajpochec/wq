import XCTest
@testable import WindowQueue

final class ScreenEdgeGuardTests: XCTestCase {
    private let target = CGRect(x: 60, y: 30, width: 1400, height: 900)

    private func landing(_ frame: CGRect, isPlaced: Bool = false) -> ScreenEdgeGuard.Landing {
        ScreenEdgeGuard.landing(frame, target: target, isPlaced: isPlaced)
    }

    func testAWindowAtItsTargetIsInPlace() {
        XCTAssertEqual(landing(target), .inPlace)
        XCTAssertEqual(landing(target.offsetBy(dx: 1, dy: -1)), .inPlace)
    }

    /// A terminal keeps to whole rows and columns: asking again and again changes nothing.
    func testRoundingToTextRowsIsInPlace() {
        XCTAssertEqual(landing(CGRect(x: 60, y: 30, width: 1391, height: 884)), .inPlace)
    }

    func testAWindowThatWentElsewhereHasDrifted() {
        XCTAssertEqual(landing(CGRect(x: 0, y: 30, width: 1460, height: 900)), .drifted)
        XCTAssertEqual(landing(CGRect(x: 60, y: 30, width: 1300, height: 900)), .drifted)
        XCTAssertEqual(landing(CGRect(x: 0, y: 30, width: 1391, height: 884)), .drifted, "the right size in the wrong place")
    }

    /// Tiled or filled right after the trim, it is no longer the trim's to correct.
    func testAWindowPlacedSinceIsLeftAlone() {
        XCTAssertEqual(landing(CGRect(x: 60, y: 30, width: 700, height: 900), isPlaced: true), .takenOver)
    }
}

/// When a trim may start, and how it is seen through.
final class ScreenEdgeGuardTimingTests: XCTestCase {
    private let zoomed = CGRect(x: 0, y: 40, width: 1800, height: 1129)
    private let target = CGRect(x: 64, y: 40, width: 1736, height: 1129)

    /// A window on a pretend clock, followed the way the guard follows a real one.
    private struct Run {
        var frame: CGRect
        var attempts: [TimeInterval] = []
        var end: TimeInterval = 0
        var outcome = ""
    }

    /// - Parameters:
    ///   - scene: the frame the window has by itself at a time, and whether it is in fullscreen.
    ///   - ignoresUntil: frames set before this are dropped by its app.
    private func run(ignoresUntil: TimeInterval = 0, accepts: Bool = true,
                     scene: (TimeInterval) -> (frame: CGRect, isFullscreen: Bool)) -> Run {
        var now: TimeInterval = 0
        var taken: CGRect?
        var run = Run(frame: scene(0).frame)
        func current() -> CGRect { taken ?? scene(now).frame }
        func set() {
            run.attempts.append(now)
            if accepts, now >= ignoresUntil { taken = target }
        }

        var wait = EdgeTrimWait(at: 0)
        now += EdgeTrimWait.firstLook
        waiting: while true {
            guard now < 60 else { run.outcome = "never ends"; return run }
            switch wait.look(frame: current(), isFullscreen: scene(now).isFullscreen, looksFullscreen: false, at: now) {
            case .look(let after): now += after
            case .ready: break waiting
            case .giveUp:
                run.frame = current(); run.end = now; run.outcome = "gave up waiting"
                return run
            }
        }

        set()
        var checks = EdgeTrimChecks(target: target, landed: current())
        now += checks.firstLook
        checking: while true {
            guard now < 60 else { run.outcome = "never ends"; return run }
            switch checks.look(frame: current(), isFullscreen: scene(now).isFullscreen, isPlaced: false) {
            case .inPlace(let next?): now += next
            case .wait(let next): now += next
            case .reapply(let next):
                set()
                checks.applied(landed: current())
                now += next
            case .inPlace(nil): run.outcome = "in place"; break checking
            case .takenOver: run.outcome = "taken over"; break checking
            case .fullscreen: run.outcome = "fullscreen"; break checking
            case .giveUp: run.outcome = "gave up"; break checking
            }
        }
        run.frame = current()
        run.end = now
        return run
    }

    func testAZoomedWindowIsTrimmedOnce() {
        let run = run { _ in (zoomed, false) }
        XCTAssertEqual(run.frame, target)
        XCTAssertEqual(run.attempts.count, 1)
        XCTAssertGreaterThanOrEqual(run.attempts[0], 0.3)
        XCTAssertLessThan(run.attempts[0], 0.5)
        XCTAssertEqual(run.outcome, "in place")
        XCTAssertLessThan(run.end, 2, "nothing went wrong, so there is no late look")
    }

    /// From the log. Every attempt of the first 1.2 s was dropped and nobody looked again.
    func testAWindowThatIgnoresFramesForAWhileEndsUpTrimmed() {
        let run = run(ignoresUntil: 1.5) { _ in (zoomed, false) }
        XCTAssertEqual(run.frame, target)
        XCTAssertEqual(run.outcome, "in place", "the last attempt is verified")
    }

    func testAWindowThatIgnoresFramesLongerThanTheFirstChecksEndsUpTrimmed() {
        let run = run(ignoresUntil: 1.9) { _ in (zoomed, false) }
        XCTAssertEqual(run.frame, target)
        XCTAssertEqual(run.outcome, "in place")
    }

    func testAWindowThatNeverTakesTheFrameIsGivenUpOn() {
        let run = run(accepts: false) { _ in (zoomed, false) }
        XCTAssertEqual(run.outcome, "gave up")
        XCTAssertLessThan(run.end, 5)
        XCTAssertLessThanOrEqual(run.attempts.count, 6)
        XCTAssertGreaterThan(run.end, run.attempts.last ?? .infinity, "the last attempt was looked at")
    }

    /// A frame that changes with no resize notice still restarts the wait.
    func testTheTrimWaitsForAnAnimationToEnd() {
        let run = run { now in
            (CGRect(x: 0, y: 40, width: 900 + 900 * min(now, 1), height: 1129), false)
        }
        XCTAssertGreaterThanOrEqual(run.attempts.first ?? 0, 1.25)
        XCTAssertEqual(run.attempts.count, 1)
        XCTAssertEqual(run.frame, target)
    }

    func testAWindowLeavingFullscreenIsTrimmedOnceItIsOutAndStill() {
        let run = run(ignoresUntil: 2) { now in (zoomed, now < 2) }
        XCTAssertGreaterThanOrEqual(run.attempts.first ?? 0, 2.25)
        XCTAssertLessThan(run.attempts.first ?? .infinity, 3)
        XCTAssertEqual(run.attempts.count, 1)
        XCTAssertEqual(run.frame, target)
    }

    func testAWindowStayingInFullscreenIsNeverTrimmed() {
        let run = run { _ in (zoomed, true) }
        XCTAssertEqual(run.attempts, [])
        XCTAssertEqual(run.outcome, "gave up waiting")
        XCTAssertLessThan(run.end, 15)
    }

    func testAWindowThatNeverStandsStillIsGivenUpOn() {
        let run = run { now in (zoomed.offsetBy(dx: now * 100, dy: 0), false) }
        XCTAssertEqual(run.attempts, [])
        XCTAssertEqual(run.outcome, "gave up waiting")
    }

    /// Going fullscreen right after the trim, it is not pulled at on the way.
    func testAWindowGoingFullscreenDuringTheChecksIsLeftAlone() {
        let run = run(ignoresUntil: 60) { now in (zoomed, now > 0.6) }
        XCTAssertEqual(run.outcome, "fullscreen")
        XCTAssertTrue(run.attempts.allSatisfy { $0 <= 0.6 })
    }

    func testANoticeKeepsTheWaitGoing() {
        var wait = EdgeTrimWait(at: 0)
        _ = wait.look(frame: zoomed, isFullscreen: true, looksFullscreen: false, at: 9)
        wait.noticed(at: 9.5)
        guard case .look = wait.look(frame: zoomed, isFullscreen: true, looksFullscreen: false, at: 12) else {
            return XCTFail("a new notice starts the patience over")
        }
        XCTAssertEqual(wait.look(frame: zoomed, isFullscreen: true, looksFullscreen: false, at: 25), .giveUp)
    }

    /// However long a drag takes, the trim comes after it and a full wait.
    func testAHeldMouseButtonStartsTheWaitOver() {
        var wait = EdgeTrimWait(at: 0)
        _ = wait.look(frame: zoomed, isFullscreen: false, looksFullscreen: false, at: 0.1)
        for second in 1...30 {
            guard case .look = wait.heldByMouse(at: TimeInterval(second)) else { return XCTFail("the drag goes on") }
        }
        guard case .look = wait.look(frame: zoomed, isFullscreen: false, looksFullscreen: false, at: 30.1) else {
            return XCTFail("only just let go")
        }
        XCTAssertEqual(wait.look(frame: zoomed, isFullscreen: false, looksFullscreen: false, at: 30.45), .ready)
    }

    /// Still shaped like fullscreen, it may be animating out behind a frame that does not change.
    func testAFullscreenShapeHasToStandStillLonger() {
        var wait = EdgeTrimWait(at: 0)
        _ = wait.look(frame: zoomed, isFullscreen: false, looksFullscreen: true, at: 0.1)
        guard case .look = wait.look(frame: zoomed, isFullscreen: false, looksFullscreen: true, at: 1) else {
            return XCTFail("too early")
        }
        XCTAssertEqual(wait.look(frame: zoomed, isFullscreen: false, looksFullscreen: true, at: 2.2), .ready,
                       "but one that stays that way on a desktop is trimmed all the same")
    }

    func testAMovingWindowIsNotSetAgainMidFlight() {
        var checks = EdgeTrimChecks(target: target, landed: zoomed)
        guard case .wait = checks.look(frame: zoomed.insetBy(dx: 100, dy: 0), isFullscreen: false, isPlaced: false) else {
            return XCTFail("it is still on its way somewhere")
        }
        guard case .reapply = checks.look(frame: zoomed.insetBy(dx: 100, dy: 0), isFullscreen: false, isPlaced: false) else {
            return XCTFail("it has stopped in the wrong place")
        }
    }

    func testAPlacedOrRoundedWindowKeepsItsOldAnswers() {
        var checks = EdgeTrimChecks(target: target, landed: target)
        guard case .inPlace(_?) = checks.look(frame: CGRect(x: 64, y: 40, width: 1729, height: 1112),
                                              isFullscreen: false, isPlaced: false) else {
            return XCTFail("a terminal keeps to whole rows")
        }
        XCTAssertEqual(checks.look(frame: CGRect(x: 64, y: 40, width: 800, height: 1129),
                                   isFullscreen: false, isPlaced: true), .takenOver)
    }

    /// The notices our own frames cause are ignored until past the next look, and no longer than
    /// before when the first attempt holds.
    func testNoticesAreIgnoredUntilPastTheNextLook() {
        var checks = EdgeTrimChecks(target: target, landed: zoomed)
        XCTAssertEqual(checks.ignoreNotices, 1.7, accuracy: 0.001)
        var next: TimeInterval? = checks.firstLook
        while next != nil {
            XCTAssertGreaterThan(checks.ignoreNotices, next!)
            switch checks.look(frame: zoomed, isFullscreen: false, isPlaced: false) {
            case .reapply(let after): checks.applied(landed: zoomed); next = after
            case .wait(let after): next = after
            default: next = nil
            }
        }
    }

    func testAWindowIsInFullscreenWhenNoDesktopHoldsIt() {
        XCTAssertTrue(ScreenEdgeGuard.isInFullscreen(spaces: [70], desktops: [4, 5]))
        XCTAssertFalse(ScreenEdgeGuard.isInFullscreen(spaces: [5], desktops: [4, 5]))
        XCTAssertFalse(ScreenEdgeGuard.isInFullscreen(spaces: [4, 5, 70], desktops: [4, 5]), "shown on every desktop")
        XCTAssertFalse(ScreenEdgeGuard.isInFullscreen(spaces: [], desktops: [4, 5]), "unknown")
        XCTAssertFalse(ScreenEdgeGuard.isInFullscreen(spaces: [5], desktops: []), "unknown")
    }

    /// Beside a notch fullscreen starts just under the camera, a point above where zoom stops.
    func testTheShapeOfFullscreenBesideANotch() {
        let screen = CGRect(x: 0, y: 0, width: 1800, height: 1169)
        let visible = CGRect(x: 0, y: 40, width: 1800, height: 1129)
        func looks(_ frame: CGRect) -> Bool { ScreenEdgeGuard.looksFullscreen(frame, screen: screen, visible: visible) }
        XCTAssertTrue(looks(CGRect(x: 0, y: 39, width: 1800, height: 1130)))
        XCTAssertFalse(looks(zoomed))
        XCTAssertFalse(looks(CGRect(x: 0, y: 39, width: 900, height: 1130)))
    }
}
