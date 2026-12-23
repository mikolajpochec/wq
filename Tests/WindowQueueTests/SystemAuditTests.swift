import XCTest
@testable import WindowQueue

final class SystemAuditTests: XCTestCase {
    // MARK: What counts as a drag

    private func tiledPair() -> SimDesktop {
        let desk = SimDesktop()
        desk.tile(layout: TileLayout.options(for: 2).first { $0.name == "Side by side" }!)
        return desk
    }

    /// A click in a window, after which its app changes its own size a moment later.
    private func resizeAfterClick(_ desk: SimDesktop, at point: NSPoint?) {
        desk.pressedAt = point
        desk.mouse = true
        desk.advance(0.05)
        desk.mouse = false
        desk.windows[1]!.frame.size.width -= 100
        desk.tracker.frameChanged(1)
        desk.advance(2)
    }

    func testAnAppResizingItselfAfterAClickIsNoDrag() {
        for inside in [true, false] {
            let desk = tiledPair()
            let mate = desk.f(2)
            resizeAfterClick(desk, at: inside ? NSPoint(x: desk.f(1).midX, y: desk.f(1).midY) : nil)
            XCTAssertEqual(desk.f(2), mate)
            XCTAssertTrue(desk.isTiled)
        }
    }

    func testAQuickPullOfAnEdgeReportedLateStillCounts() {
        let desk = tiledPair()
        let mate = desk.f(2)
        resizeAfterClick(desk, at: NSPoint(x: desk.f(1).maxX + 3, y: desk.f(1).midY))
        XCTAssertEqual(desk.f(2).minX, mate.minX - 100)
    }

    // MARK: Apps that are stuck

    func testAStuckAppIsAskedOnceAndPlacedWhenItAnswers() {
        var waiting: [() -> Void] = []
        let late = LateNudges { _, then in waiting.append(then) }
        var asked: [NSRect] = []
        var answers = false
        let set: (NSRect) -> (landed: NSRect?, answered: Bool) = { asked.append($0); return (answers ? $0 : nil, answers) }
        let frames = (1...5).map { NSRect(x: 0, y: 0, width: CGFloat($0) * 100, height: 100) }
        for frame in frames { XCTAssertNil(late.nudge(1, of: 9, to: frame, set: set)) }
        XCTAssertEqual(asked, [frames[0]], "every question to it costs its whole timeout")
        XCTAssertTrue(late.isStuck(9))
        XCTAssertFalse(late.isStuck(8))
        XCTAssertEqual(waiting.count, 1)
        answers = true
        waiting.removeFirst()()
        XCTAssertEqual(asked, [frames[0], frames[4]], "the last place it was given")
        XCTAssertFalse(late.isStuck(9))
        XCTAssertEqual(late.nudge(1, of: 9, to: frames[1], set: set), frames[1])
    }

    // MARK: Size limits

    func testRoundingToTextRowsIsNoLimit() {
        let asked = CGSize(width: 900, height: 700), landed = CGSize(width: 893, height: 676)
        XCTAssertFalse(SizeLimits.isRefusal(asked: asked, landed: landed))
        XCTAssertEqual(SizeLimits.none.learning(asked: asked, landed: landed), .none)
        XCTAssertTrue(SizeLimits.isRefusal(asked: asked, landed: CGSize(width: 910, height: 700)))
        XCTAssertTrue(SizeLimits.isRefusal(asked: asked, landed: CGSize(width: 700, height: 700)))
        let area = CGSize(width: 1000, height: 800)
        let probed = SizeLimits.infer(tiny: CGSize(width: 105, height: 33), full: CGSize(width: 993, height: 780),
                                      wide: CGSize(width: 993, height: 390), tall: CGSize(width: 497, height: 780), area: area)
        XCTAssertEqual(probed?.max, SizeLimits.none.max)
    }

    func testTheScreensSizeIsNotTheWindowsLargest() {
        let usable = CGSize(width: 1736, height: 1129)
        let tall = SizeLimits.none.learning(asked: CGSize(width: 1245, height: 1405),
                                            landed: CGSize(width: 1245, height: 1129), usable: usable)
        XCTAssertEqual(tall, .none)
        let small = SizeLimits.none.learning(asked: CGSize(width: 1245, height: 1000),
                                             landed: CGSize(width: 1245, height: 600), usable: usable)
        XCTAssertEqual(small.max.height, 600)
    }

    func testAGuessIsNotKeptForGood() {
        let now = Date()
        let limits = SizeLimits(min: CGSize(width: 0, height: 767))
        var guesses = SizeGuesses()
        guesses.note(limits, for: 1, isProbed: true, now: now)
        guesses.note(limits, for: 2, isProbed: false, now: now)
        XCTAssertEqual(guesses.limits(of: 1, now: now.addingTimeInterval(30)), limits)
        XCTAssertNil(guesses.limits(of: 1, now: now.addingTimeInterval(61)), "a probe has shown it can be smaller")
        XCTAssertEqual(guesses.limits(of: 2, now: now.addingTimeInterval(300)), limits, "there is nothing better to go by")
        XCTAssertNil(guesses.limits(of: 2, now: now.addingTimeInterval(601)))
        guesses.prune(keeping: [1])
        XCTAssertNil(guesses.limits(of: 2, now: now))
        guesses.forgetAll()
        XCTAssertNil(guesses.limits(of: 1, now: now))
    }
}
