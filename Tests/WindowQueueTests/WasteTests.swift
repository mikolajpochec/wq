import AppKit
import XCTest
@testable import WindowQueue

/// Work that used to be done over and over for nothing.
final class WasteTests: XCTestCase {
    func testSingleMovesAreGivenUpOnceMacOSKeepsRefusing() {
        var moves = WindowSpaceMover.SingleMoves()
        XCTAssertTrue(moves.isWorthTrying)
        moves.note(asked: 1, arrived: 0)
        XCTAssertTrue(moves.isWorthTrying, "one window can have its own reasons")
        moves.note(asked: 2, arrived: 0)
        XCTAssertFalse(moves.isWorthTrying)
    }

    func testAMinimizedWindowSpeaksForItsAppAtTheFirstLook() {
        XCTAssertEqual(AppsToAsk.owners(in: [(1, CGSize(width: 800, height: 600)), (2, CGSize(width: 100, height: 600)),
                                             (3, CGSize(width: 600, height: 60))]), [1])
    }

    func testSingleMovesThatWorkAreKept() {
        var moves = WindowSpaceMover.SingleMoves()
        moves.note(asked: 1, arrived: 0)
        moves.note(asked: 2, arrived: 1)
        moves.note(asked: 1, arrived: 0)
        XCTAssertTrue(moves.isWorthTrying)
    }

    func testAPictureOfAWindowIsKeptAtTheSizeItIsShown() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3000, height: 1500, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let small = WindowPreview.thumbnail(of: try XCTUnwrap(context.makeImage()))
        XCTAssertEqual(small.width, 840)
        XCTAssertEqual(small.height, 420)
        XCTAssertEqual(WindowPreview.thumbnail(of: small).width, 840, "never enlarged")
    }

    func testOldPicturesAreLetGo() {
        let now = Date()
        XCTAssertEqual(WindowPreview.kept([1: now.addingTimeInterval(-1), 2: now.addingTimeInterval(-10)], now: now), [1])
    }

    func testAnAppWithoutADockIconIsAskedOnlyOnceItHasARealWindow() {
        XCTAssertEqual(AppsToAsk.toWatch([1, 2, 3], regular: [1], realWindows: [2], queued: []), [1, 2],
                       "3 has at most a tiny or hidden window")
        XCTAssertEqual(AppsToAsk.toWatch([1, 2, 3], regular: [1], realWindows: [2, 3], queued: []), [1, 2, 3],
                       "its window appeared later")
    }

    /// A minimized window is not ordered in, and only its app can say it is still there.
    func testAnAppWithoutADockIconIsStillAskedWhileItsQueuedWindowIsMinimized() {
        XCTAssertEqual(AppsToAsk.toWatch([2, 3], regular: [], realWindows: [], queued: [2]), [2])
    }

    func testAProcessThatIsGoneIsNotAsked() {
        XCTAssertEqual(AppsToAsk.toWatch([1], regular: [1, 4], realWindows: [5], queued: [6]), [1])
    }

    func testOnlyTheQuitOfAnAppWithAQueuedWindowMatters() {
        let queued: [(pid: pid_t, bundleID: String?)] = [(1, "a"), (2, nil)]
        XCTAssertTrue(AppsToAsk.quitMatters(pid: 1, bundleID: "a", queued: queued))
        XCTAssertTrue(AppsToAsk.quitMatters(pid: 2, bundleID: nil, queued: queued))
        XCTAssertFalse(AppsToAsk.quitMatters(pid: 3, bundleID: "b", queued: queued))
        XCTAssertFalse(AppsToAsk.quitMatters(pid: 3, bundleID: "a", queued: queued), "another copy of the same app")
    }

    /// The iOS Simulator is listed with -1, so its windows are found by the bundle identifier.
    func testAQuitAppWithoutAProcessIDIsFoundByItsBundleIdentifier() {
        let queued: [(pid: pid_t, bundleID: String?)] = [(1, "a")]
        XCTAssertTrue(AppsToAsk.quitMatters(pid: -1, bundleID: "a", queued: queued))
        XCTAssertFalse(AppsToAsk.quitMatters(pid: -1, bundleID: "b", queued: queued))
    }

    func testBordersAreLookedAtSeldomWhileNothingMoves() {
        XCTAssertEqual(WindowBorderController.pollInterval(sinceActivity: 0.5), 0.1)
        XCTAssertEqual(WindowBorderController.pollInterval(sinceActivity: 30), 0.5)
    }
}
