import XCTest
@testable import WindowQueue

/// What the checks after a focus make of the app's answers.
final class FocusProgressTests: XCTestCase {
    private func progress(focused: CGWindowID?, listed: Int = 2, front: Bool = true, attempt: Int = 5) -> WindowFocuser.Progress {
        WindowFocuser.progress(target: 7, focused: focused, listed: listed, isFrontmost: front, attempt: attempt)
    }

    func testTheRightWindowOfTheFrontAppHasLanded() {
        XCTAssertEqual(progress(focused: 7), .landed)
        XCTAssertEqual(progress(focused: 7, attempt: 0), .landed)
    }

    func testAnotherWindowOrAppIsNotThereYet() {
        XCTAssertEqual(progress(focused: 8), .notYet)
        XCTAssertEqual(progress(focused: 7, front: false), .notYet)
    }

    /// Spotify and the like tell nothing at all, so there is nothing to wait for.
    func testAnAppThatTellsNothingIsLeftAloneAfterAFewLooks() {
        XCTAssertEqual(progress(focused: nil, listed: 0, attempt: 1), .notYet)
        XCTAssertEqual(progress(focused: nil, listed: 0, attempt: 3), .unknowable)
        XCTAssertEqual(progress(focused: nil, listed: 1, attempt: 3), .notYet)
        XCTAssertEqual(progress(focused: nil, listed: 0, front: false, attempt: 3), .notYet)
    }

    /// Closed right after being cycled to. Nothing to bring back, and no ⌘` for its app. A window going
    /// fullscreen is off the screen for a moment too, so one look is not enough to tell.
    func testAClosedWindowIsNoLongerWaitedFor() {
        func look(misses: Int, front: Bool = true) -> WindowFocuser.Progress {
            WindowFocuser.progress(target: 7, focused: 8, listed: 2, isFrontmost: front, attempt: 1, misses: misses)
        }
        XCTAssertEqual(look(misses: 1), .missing)
        XCTAssertEqual(look(misses: 1, front: false), .missing)
        XCTAssertEqual(look(misses: 2), .gone)
        XCTAssertEqual(look(misses: 2, front: false), .gone)
    }

    /// A window opened right after cycling keeps the keyboard it was given.
    func testAWindowOpenedSinceTakesOver() {
        XCTAssertEqual(WindowFocuser.progress(target: 7, focused: 9, listed: 3, isFrontmost: true, attempt: 1, focusedIsNew: true), .superseded)
        XCTAssertEqual(WindowFocuser.progress(target: 7, focused: 9, listed: 3, isFrontmost: false, attempt: 1, focusedIsNew: true), .notYet)
        XCTAssertEqual(WindowFocuser.progress(target: 7, focused: 7, listed: 3, isFrontmost: true, attempt: 1, focusedIsNew: true), .landed)
    }

    // MARK: Another app in front just after landing

    /// The app from before, or one asked for a moment ago, comes to the front late. Any other is one
    /// the user went to.
    func testOnlyALateActivationIsTurnedBack() {
        func goesOn(_ front: pid_t?, travelled: Bool = false) -> Bool {
            WindowFocuser.isLateActivation(front: front, target: 1, before: 2, asked: [1, 3], travelled: travelled)
        }
        XCTAssertTrue(goesOn(1), "in front, with another of its windows")
        XCTAssertTrue(goesOn(2))
        XCTAssertTrue(goesOn(3))
        XCTAssertTrue(goesOn(nil))
        XCTAssertFalse(goesOn(4), "⌘Tab to another app")
        XCTAssertTrue(goesOn(4, travelled: true), "macOS picks one itself on arriving at another desktop")
    }

    func testMacOSPicksAnAppForAMomentAfterArriving() {
        XCTAssertTrue(SpaceSwitcher.isSettlingIn(sinceTravel: 0.1))
        XCTAssertTrue(SpaceSwitcher.isSettlingIn(sinceTravel: 1))
        XCTAssertFalse(SpaceSwitcher.isSettlingIn(sinceTravel: 3))
        XCTAssertFalse(SpaceSwitcher.isSettlingIn(sinceTravel: nil))
    }
}
