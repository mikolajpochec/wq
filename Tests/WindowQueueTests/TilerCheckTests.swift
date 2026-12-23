import XCTest
@testable import WindowQueue

/// After placing a window the tiler looks again a few times and puts it back if it slipped. A
/// window the user has dragged meanwhile did not slip.
final class TilerCheckTests: XCTestCase {
    private let window = CGRect(x: 100, y: 100, width: 400, height: 300)

    private func moving(sinceDrag: TimeInterval, pointer: CGPoint) -> Bool {
        WindowTiler.isUserMoving(sinceDrag: sinceDrag, sinceRequest: 0.8, pointer: pointer, window: window)
    }

    func testADragOfTheWindowSinceTheRequestIsTheUsers() {
        XCTAssertTrue(moving(sinceDrag: 0.1, pointer: CGPoint(x: 300, y: 110)))
    }

    func testResizingLeavesThePointerJustOutsideTheEdge() {
        XCTAssertTrue(moving(sinceDrag: 0.1, pointer: CGPoint(x: 503, y: 250)))
    }

    func testADragFromBeforeTheRequestIsNot() {
        XCTAssertFalse(moving(sinceDrag: 3, pointer: CGPoint(x: 300, y: 110)))
    }

    func testADragSomewhereElseIsNot() {
        XCTAssertFalse(moving(sinceDrag: 0.1, pointer: CGPoint(x: 900, y: 500)))
    }

    func testAWindowPlacedBeforeTheQueueHasItIsRemembered() {
        XCTAssertFalse(WindowTiler.isForgettable(1, live: [2], sinceRequest: 0.5))
        XCTAssertTrue(WindowTiler.isForgettable(1, live: [2], sinceRequest: 60))
        XCTAssertTrue(WindowTiler.isForgettable(1, live: [2], sinceRequest: nil))
        XCTAssertFalse(WindowTiler.isForgettable(2, live: [2], sinceRequest: 60))
    }

    /// A layout made again straight after a window changed displays asks from the new display, so
    /// that request alone does not look like a crossing.
    func testAWindowThatJustChangedDisplaysIsStillArriving() {
        XCTAssertTrue(WindowTiler.isArriving(crossesNow: true, sinceCrossing: nil))
        XCTAssertTrue(WindowTiler.isArriving(crossesNow: false, sinceCrossing: 0.1))
        XCTAssertFalse(WindowTiler.isArriving(crossesNow: false, sinceCrossing: 5))
        XCTAssertFalse(WindowTiler.isArriving(crossesNow: false, sinceCrossing: nil))
    }

    /// The pointer may be anywhere by the time of the check; where the button went down tells more.
    func testADragStartedOnTheWindowCountsWhereverItEnded() {
        let asked = CGRect(x: 0, y: 0, width: 50, height: 50)
        XCTAssertTrue(WindowTiler.isUserMoving(sinceDrag: 0.1, sinceRequest: 0.8, pressed: CGPoint(x: 20, y: 10),
                                               pointer: CGPoint(x: 900, y: 900), asked: asked, window: window))
        XCTAssertFalse(WindowTiler.isUserMoving(sinceDrag: 0.1, sinceRequest: 0.8, pressed: CGPoint(x: 800, y: 10),
                                                pointer: CGPoint(x: 900, y: 900), asked: asked, window: window))
    }

    // MARK: What a check makes of the frame

    private let asked = CGRect(x: 0, y: 0, width: 1000, height: 700)

    private func landing(_ width: CGFloat, seen: CGFloat?, crossing: Bool = false, last: Bool = false,
                         moving: Bool = false) -> WindowTiler.Landing {
        func frame(_ width: CGFloat) -> CGRect { CGRect(x: 0, y: 0, width: width, height: 700) }
        return WindowTiler.landing(asked: asked, seen: seen.map(frame), current: frame(width), isCrossing: crossing,
                                   isLast: last, isUserMoving: moving)
    }

    /// An app animating its own window is short of the frame for a moment, just like one that rounds.
    func testAFrameOnlyPassedThroughIsNotTheOneToKnowTheWindowBy() {
        XCTAssertEqual(landing(970, seen: nil), .arriving)
        XCTAssertEqual(landing(985, seen: 970), .arriving)
        XCTAssertEqual(landing(1000, seen: 985), .settled(asked))
        XCTAssertEqual(landing(990, seen: 990), .settled(CGRect(x: 0, y: 0, width: 990, height: 700)))
        XCTAssertEqual(landing(1000, seen: nil), .settled(asked))
        XCTAssertEqual(landing(600, seen: 600), .off)
    }

    /// Dragging an edge in a little right after placing is a resize by hand, not rounding.
    func testASmallResizeByHandIsTheUsers() {
        XCTAssertEqual(landing(980, seen: 1000, moving: true), .taken)
        XCTAssertEqual(landing(980, seen: 980, moving: true), .taken)
        XCTAssertEqual(landing(1000, seen: 1000, moving: true), .settled(asked))
    }

    /// Clamped at first, but still short at the last look. That is the app's rounding after all.
    func testAWindowFromAnotherDisplayIsKnownByItsRoundedFrameInTheEnd() {
        XCTAssertEqual(landing(980, seen: 980, crossing: true), .off)
        XCTAssertEqual(landing(980, seen: 980, crossing: true, last: true), .settled(CGRect(x: 0, y: 0, width: 980, height: 700)))
        XCTAssertEqual(landing(980, seen: 970, crossing: true, last: true), .off)
    }
}
