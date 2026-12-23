import XCTest
@testable import WindowQueue

/// Putting back the desktop a launched window dragged another monitor to.
final class LaunchPlacementTests: XCTestCase {
    private let main = "MAIN", side = "SIDE", third = "THIRD"

    func testNothingChangedRestoresNothing() {
        let shown: [String: UInt64] = [main: 7, side: 123]
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: shown, now: shown, target: main,
                                                       opened: .init(display: side, space: 123)), [:])
    }

    func testOtherDisplaySlidToTheAppsDesktopIsPutBack() {
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: [main: 7, side: 123], now: [main: 7, side: 5],
                                                       target: main, opened: .init(display: side, space: 5)),
                       [side: 123])
    }

    func testWindowOnAHiddenDesktopCountsBeforeTheSlideShows() {
        // The slide takes a moment; the display still reports the old desktop.
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: [main: 7, side: 123], now: [main: 7, side: 123],
                                                       target: main, opened: .init(display: side, space: 5)),
                       [side: 123])
    }

    func testTargetDisplayIsNeverSwitched() {
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: [main: 7, side: 123], now: [main: 6, side: 123],
                                                       target: main, opened: .init(display: main, space: 6)),
                       [:])
    }

    func testDisplayThatSlidWithoutTheWindowIsPutBackToo() {
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: [main: 7, side: 123, third: 9],
                                                       now: [main: 7, side: 123, third: 10],
                                                       target: main, opened: .init(display: side, space: 123)),
                       [third: 9])
    }

    func testUnknownStartingPointIsLeftAlone() {
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: [main: 7], now: [main: 7, side: 5],
                                                       target: main, opened: .init(display: side, space: 5)),
                       [:])
    }

    func testUnknownOpeningStillUsesWhatIsOnShow() {
        XCTAssertEqual(LaunchPlacement.spacesToRestore(before: [main: 7, side: 123], now: [main: 7, side: 5],
                                                       target: main, opened: nil),
                       [side: 123])
    }

    // MARK: - The workspace a launched window belongs on

    private func home(opened: UInt64?, before: [String: UInt64], now: [String: UInt64]? = nil, movedOn: Bool = false,
                      heading: UInt64? = nil) -> UInt64? {
        LaunchPlacement.home(opened: opened, before: before, now: now ?? before, target: main, hasMovedOn: movedOn,
                             heading: heading, desktops: [6, 7, 8])
    }

    func testAWindowOpenedOnAnotherWorkspaceIsBroughtToTheUsers() {
        XCTAssertEqual(home(opened: 6, before: [main: 7, side: 123]), 7)
    }

    func testAWindowOpenedWhereTheUserIsStays() {
        XCTAssertNil(home(opened: 7, before: [main: 7, side: 123]))
    }

    /// macOS goes to the app's other windows by itself, which the user did not ask for.
    func testASlideMacOSMadeDoesNotCount() {
        XCTAssertEqual(home(opened: 6, before: [main: 7], now: [main: 6]), 7)
    }

    func testTheUserHavingGoneElsewhereMeanwhileCounts() {
        XCTAssertEqual(home(opened: 6, before: [main: 7], now: [main: 8], movedOn: true), 8)
        XCTAssertEqual(home(opened: 6, before: [main: 7], now: [main: 7], movedOn: true, heading: 8), 8, "still sliding")
        XCTAssertNil(home(opened: 6, before: [main: 7], now: [main: 6], movedOn: true))
        XCTAssertEqual(home(opened: 6, before: [main: 7], now: [main: 7], movedOn: true, heading: 123), 7, "another monitor's desktop")
    }

    /// A window in macOS fullscreen cannot leave its space, and none can join one.
    func testFullscreenSpacesAreLeftAlone() {
        XCTAssertNil(home(opened: 40, before: [main: 7]))
        XCTAssertNil(home(opened: 6, before: [main: 40]))
    }

    func testAnUnknownPlaceIsLeftAlone() {
        XCTAssertNil(home(opened: nil, before: [main: 7]))
        XCTAssertNil(home(opened: 6, before: [side: 123, third: 9]))
    }

    /// Without separate Spaces for each display there is one entry, for all of them.
    func testOneSetOfWorkspacesForEveryMonitor() {
        XCTAssertEqual(home(opened: 6, before: ["Main": 7]), 7)
    }
}
