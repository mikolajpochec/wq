import XCTest
@testable import WindowQueue

final class SuccessorBringUpTests: XCTestCase {
    private func look(selected: CGWindowID? = 2, closedOnScreen: Bool = false, sinceGone: TimeInterval? = 0.3,
                      elapsed: TimeInterval = 0.5, front: pid_t? = 1, focused: CGWindowID? = nil) -> SuccessorBringUp.Look {
        SuccessorBringUp.Look(selectedID: selected, successorID: 2, successorPID: 20,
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
}
