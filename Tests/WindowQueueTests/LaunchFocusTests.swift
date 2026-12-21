import XCTest
@testable import WindowQueue

/// A window opened from a shortcut or the launcher gets the keyboard, unless the user moved on.
final class LaunchFocusTests: XCTestCase {
    private let command = LaunchFocus.Launch(selectedID: 1, steeringTo: nil, isDirect: true)
    private let launcher = LaunchFocus.Launch(selectedID: 1, steeringTo: nil, isDirect: false)

    /// Window 9 of a new process 90, opened while window 1 of process 10 is selected and in front.
    private func state(_ change: (inout LaunchFocus.State) -> Void = { _ in }) -> LaunchFocus.State {
        var state = LaunchFocus.State(windowID: 9, windowPID: 90, isNewProcess: true, frontmostPID: 10,
                                      selectedID: 1, selectedPID: 10, steeringTo: nil, isAiming: false,
                                      sinceLaunch: 0.4, sinceArrival: 0)
        change(&state)
        return state
    }

    func testNewProcessOfACommandComesUpEvenIfMacOSDidNotActivateIt() {
        XCTAssertEqual(LaunchFocus.step(state(), launch: command), .bringUp)
    }

    func testAppInFrontTakesTheSelectionAlong() {
        for launch in [command, launcher] {
            XCTAssertEqual(LaunchFocus.step(state { $0.frontmostPID = 90; $0.isNewProcess = false }, launch: launch),
                           .bringUp)
        }
    }

    func testRunningAppIsWaitedForThenLeftAlone() {
        XCTAssertEqual(LaunchFocus.step(state { $0.isNewProcess = false }, launch: command), .wait)
        XCTAssertEqual(LaunchFocus.step(state { $0.isNewProcess = false; $0.sinceArrival = 2 }, launch: command),
                       .standDown)
    }

    func testBackgroundProcessDuringALauncherDoesNotStealTheKeyboard() {
        XCTAssertEqual(LaunchFocus.step(state(), launch: launcher), .wait)
        XCTAssertEqual(LaunchFocus.step(state { $0.sinceArrival = 2 }, launch: launcher), .standDown)
    }

    func testUserWhoMovedOnIsLeftAlone() {
        XCTAssertEqual(LaunchFocus.step(state { $0.selectedID = 2; $0.selectedPID = 20; $0.sinceLaunch = 3 },
                                        launch: command), .standDown)
    }

    func testSelectionShiftingRightAfterTheLaunchIsNotMovingOn() {
        XCTAssertEqual(LaunchFocus.step(state { $0.selectedID = 2; $0.selectedPID = 20 }, launch: command), .bringUp)
    }

    func testSelectionOnTheLaunchedAppOrOnNothingIsNotMovingOn() {
        XCTAssertEqual(LaunchFocus.step(state { $0.selectedID = 8; $0.selectedPID = 90; $0.sinceLaunch = 3 },
                                        launch: command), .bringUp)
        XCTAssertEqual(LaunchFocus.step(state { $0.selectedID = nil; $0.selectedPID = nil; $0.sinceLaunch = 3 },
                                        launch: command), .bringUp)
    }

    func testFocusOnItsWayElsewhereWins() {
        XCTAssertEqual(LaunchFocus.step(state { $0.steeringTo = 2; $0.frontmostPID = 90 }, launch: command), .standDown)
        // One still finishing from before the launch does not count.
        var earlier = command
        earlier.steeringTo = 1
        XCTAssertEqual(LaunchFocus.step(state { $0.steeringTo = 1 }, launch: earlier), .bringUp)
        XCTAssertEqual(LaunchFocus.step(state { $0.steeringTo = 9 }, launch: command), .bringUp)
    }

    func testAimingKeepsTheKeyboard() {
        XCTAssertEqual(LaunchFocus.step(state { $0.isAiming = true; $0.frontmostPID = 90 }, launch: command), .standDown)
    }
}
