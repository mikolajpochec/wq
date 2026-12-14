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
}
