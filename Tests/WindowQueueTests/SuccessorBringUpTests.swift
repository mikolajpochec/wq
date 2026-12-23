import XCTest
@testable import WindowQueue

final class SuccessorBringUpTests: XCTestCase {
    private func look(selected: CGWindowID? = 2, closedOnScreen: Bool = false, sinceGone: TimeInterval? = 0.3,
                      elapsed: TimeInterval = 0.5, front: pid_t? = 1, focused: CGWindowID? = nil) -> SuccessorBringUp.Look {
        SuccessorBringUp.Look(selectedID: selected, closedID: 1, successorID: 2, successorPID: 20,
                              closedOnScreen: closedOnScreen, sinceGone: sinceGone, elapsed: elapsed,
                              frontmostPID: front, frontFocusedID: focused)
    }

    func testWaitsWhileTheClosedWindowIsStillShown() {
        XCTAssertEqual(SuccessorBringUp.step(look(closedOnScreen: true, sinceGone: nil, elapsed: 0.1)), .wait)
    }

    func testGivesMacOSAMomentToRefocusAfterTheWindowGoes() {
        XCTAssertEqual(SuccessorBringUp.step(look(sinceGone: 0.1)), .wait)
    }

    func testBringsUpTheSuccessorWhenFocusWentNowhere() {
        // The closed window's app stays frontmost with nothing focused.
        XCTAssertEqual(SuccessorBringUp.step(look(front: 1, focused: nil)), .bringUp)
    }

    func testBringsUpTheSuccessorWhenAnotherWindowOfItsAppHasFocus() {
        XCTAssertEqual(SuccessorBringUp.step(look(front: 20, focused: 7)), .bringUp)
    }

    func testStandsDownWhenTheSelectionMovedOn() {
        // macOS focused another window and the queue followed it, or the user picked one.
        XCTAssertEqual(SuccessorBringUp.step(look(selected: 5)), .standDown)
        XCTAssertEqual(SuccessorBringUp.step(look(selected: nil)), .standDown)
        XCTAssertEqual(SuccessorBringUp.step(look(selected: 5, closedOnScreen: true, sinceGone: nil)), .standDown)
    }

    func testStandsDownWhenTheSuccessorAlreadyHasFocus() {
        XCTAssertEqual(SuccessorBringUp.step(look(front: 20, focused: 2)), .standDown)
    }

    func testStandsDownWhenTheWindowNeverCloses() {
        XCTAssertEqual(SuccessorBringUp.step(look(closedOnScreen: true, sinceGone: nil, elapsed: 3.1)), .standDown)
    }

    /// A window asking to save stays selected until it is really gone, so cancelling leaves the
    /// selection where it was.
    func testWaitsWithTheClosingWindowStillSelected() {
        XCTAssertEqual(SuccessorBringUp.step(look(selected: 1, closedOnScreen: true, sinceGone: nil)), .wait)
        XCTAssertEqual(SuccessorBringUp.step(look(selected: 1, sinceGone: 0.3)), .bringUp)
        XCTAssertEqual(SuccessorBringUp.step(look(selected: 1, closedOnScreen: true, sinceGone: nil, elapsed: 3.1)), .standDown)
    }

    /// Close, then super+N at once. The successor must not pull the user back.
    func testStandsDownWhenTheUserAskedForAnotherDesktop() {
        var look = look(selected: 2)
        look.userLeft = true
        XCTAssertEqual(SuccessorBringUp.step(look), .standDown)
    }

    func testStandsDownForAWindowThatOnlyWentFullscreen() {
        var look = look(selected: 2)
        look.isFullscreen = true
        XCTAssertEqual(SuccessorBringUp.step(look), .standDown)
    }
}
