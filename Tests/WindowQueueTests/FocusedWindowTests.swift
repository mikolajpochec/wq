import XCTest
@testable import WindowQueue

final class FocusedWindowTests: XCTestCase {
    private func window(_ id: CGWindowID, standard: Bool = true, orderedIn: Bool? = true) -> FocusedWindow.Candidate {
        .init(id: id, isStandard: standard, isOrderedIn: orderedIn)
    }

    func testAnOrdinaryFocusedWindowIsTheAnswer() {
        XCTAssertEqual(FocusedWindow.resolve(focused: window(1), main: window(1)), 1)
        XCTAssertEqual(FocusedWindow.resolve(focused: window(1), main: window(2)), 1)
    }

    /// Some Firefox-based browsers: AXFocusedWindow stays on a closed window, AXMainWindow is the one in use.
    func testAClosedWindowStillReportedAsFocusedGivesWayToTheMainOne() {
        let closed = window(29690, standard: false, orderedIn: false)
        XCTAssertEqual(FocusedWindow.resolve(focused: closed, main: window(38970)), 38970)
        // Even while the queue has not noticed it is gone.
        XCTAssertEqual(FocusedWindow.resolve(focused: closed, main: window(38970), isQueued: { _ in true }), 38970)
    }

    func testADialogOrFindBarCountsAsTheWindowItBelongsTo() {
        XCTAssertEqual(FocusedWindow.resolve(focused: window(5, standard: false), main: window(1)), 1)
    }

    func testADialogWithItsOwnQueueEntryIsItself() {
        XCTAssertEqual(FocusedWindow.resolve(focused: window(5, standard: false), main: window(1),
                                             isQueued: { $0 == 5 }), 5)
    }

    func testWithNoUsableMainWindowTheFocusedOneStands() {
        XCTAssertEqual(FocusedWindow.resolve(focused: window(5, standard: false), main: nil), 5)
        XCTAssertEqual(FocusedWindow.resolve(focused: window(5, orderedIn: false), main: window(6, orderedIn: false)), 5)
    }

    func testAnUnknownDisplayStateIsNotTakenForClosed() {
        XCTAssertEqual(FocusedWindow.resolve(focused: window(1, orderedIn: nil), main: window(2)), 1)
    }

    /// An app that answers nothing (Spotify) is handled by its own rule in the focus loop.
    func testNoFocusedWindowStaysNone() {
        XCTAssertNil(FocusedWindow.resolve(focused: nil, main: window(1)))
    }

    func testKeyPressesGoToTheDialogEvenThoughItsWindowIsTheOneInUse() {
        let dialog = FocusedWindow.Candidate(id: 5, isStandard: false, isOrderedIn: true)
        let main = FocusedWindow.Candidate(id: 1, isStandard: true, isOrderedIn: true)
        XCTAssertEqual(FocusedWindow.keyboardTarget(focused: dialog, main: main), 5)
    }

    func testKeyPressesGoToTheMainWindowWhenTheFocusedOneIsClosed() {
        let closed = FocusedWindow.Candidate(id: 5, isStandard: true, isOrderedIn: false)
        let main = FocusedWindow.Candidate(id: 1, isStandard: true, isOrderedIn: true)
        XCTAssertEqual(FocusedWindow.keyboardTarget(focused: closed, main: main), 1)
        XCTAssertNil(FocusedWindow.keyboardTarget(focused: nil, main: main))
    }
}
