import Carbon.HIToolbox
import Combine
import XCTest
@testable import WindowQueue

final class PolishTests: XCTestCase {
    private func window(_ id: CGWindowID, space: UInt64 = 1) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "A", bundleID: "a", title: "\(id)", isMinimized: false, spaceID: space)
    }

    private func changes(of model: WindowQueueModel, during body: () -> Void) -> Int {
        var count = 0
        let watch = model.objectWillChange.sink { count += 1 }
        body()
        watch.cancel()
        return count
    }

    /// Each one redraws every strip.
    func testPickingTheSelectedWindowAgainChangesNothing() {
        let model = WindowQueueModel()
        model.reconcile(with: [window(1), window(2)])
        model.select(id: 1, announce: false)
        XCTAssertEqual(changes(of: model) { model.select(id: 1, announce: false) }, 0)
        XCTAssertEqual(changes(of: model) { model.select(id: 2, announce: false) }, 1)
    }

    func testLeavingAimingThatIsNotOnChangesNothing() {
        let model = WindowQueueModel()
        model.reconcile(with: [window(1), window(2)])
        XCTAssertEqual(changes(of: model) { model.endAiming() }, 0)
    }

    func testMovingManyWindowsToAnotherDesktopIsOneChange() {
        let model = WindowQueueModel()
        let ids = (1...6).map { CGWindowID($0) }
        model.reconcile(with: ids.map { window($0) })
        let count = changes(of: model) { model.updateSpaces(Dictionary(uniqueKeysWithValues: ids.map { ($0, 2) })) }
        XCTAssertLessThanOrEqual(count, 2)
        XCTAssertTrue(model.windows.allSatisfy { $0.spaceID == 2 })
    }

    func testReduceMotionTurnsAnimationsOff() {
        let system = Preferences.reducesMotion
        defer { Preferences.reducesMotion = system }
        Preferences.reducesMotion = { false }
        XCTAssertTrue(Preferences().animates(.stripLayout))
        Preferences.reducesMotion = { true }
        XCTAssertFalse(Preferences().animates(.stripLayout))
    }

    func testTheFindersOwnShortcutClosesIt() {
        let combo = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
        func meaning(_ key: Int, _ flags: CGEventFlags) -> SearchController.Press {
            SearchController.meaning(ofKey: key, flags: flags, combo: combo)
        }
        XCTAssertEqual(meaning(kVK_Space, .maskAlternate), .close)
        XCTAssertEqual(meaning(kVK_Space, []), .type)
        XCTAssertEqual(meaning(kVK_ANSI_V, .maskCommand), .ignore)
        XCTAssertEqual(meaning(kVK_ANSI_A, .maskAlternate), .type, "Option types letters like \u{105}")
        XCTAssertEqual(meaning(kVK_ANSI_A, .maskShift), .type)
        XCTAssertEqual(meaning(kVK_Escape, []), .close)
    }

    /// Held a moment too long, the press that opened the finder comes again, and is not a second one.
    func testHoldingTheFindersShortcutDoesNotCloseItAgain() {
        let combo = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
        func held(_ key: Int, _ flags: CGEventFlags) -> SearchController.Press {
            SearchController.meaning(ofKey: key, flags: flags, combo: combo, isRepeat: true)
        }
        XCTAssertEqual(held(kVK_Space, .maskAlternate), .ignore)
        XCTAssertEqual(held(kVK_DownArrow, []), .down)
        XCTAssertEqual(held(kVK_ANSI_A, []), .type)
    }

    /// A press on the strip is newer than one on a window, whichever kind of monitor saw it.
    func testTheLastPressIsForgottenWhenTheNextIsOnOurOwnWindow() {
        defer { WindowTiler.noteMouse(isDown: false, at: nil) }
        WindowTiler.noteMouse(isDown: true, at: CGPoint(x: 5, y: 5))
        XCTAssertEqual(WindowTiler.lastPress, CGPoint(x: 5, y: 5))
        WindowTiler.noteMouse(isDown: true, at: nil)
        XCTAssertNil(WindowTiler.lastPress)
        XCTAssertNil(WindowTiler.lastRelease)
    }

    func testTheStripAtTheTopIsNotTakenForTheMenuBar() {
        func height(_ taken: Double, _ side: StripSide) -> Double {
            DockReservation.menuBarHeight(takenAtTop: taken, gap: 54, side: side, thinnest: 24)
        }
        XCTAssertEqual(height(37, .top), 37)
        XCTAssertEqual(height(91, .top), 37)
        XCTAssertEqual(height(37, .left), 37)
    }

    func testManyRequestsInOneTurnAreOnePieceOfWork() {
        var runs = 0
        let sync = Coalesced { runs += 1 }
        for _ in 0..<5 { sync.request() }
        XCTAssertEqual(runs, 0, "not before the changes have landed")
        let first = expectation(description: "first")
        DispatchQueue.main.async { first.fulfill() }
        wait(for: [first], timeout: 2)
        XCTAssertEqual(runs, 1)
        sync.request()
        let second = expectation(description: "second")
        DispatchQueue.main.async { second.fulfill() }
        wait(for: [second], timeout: 2)
        XCTAssertEqual(runs, 2)
    }

    func testWaitingEndsAsSoonAsThingsAreInPlace() {
        var looks = 0
        let start = Date()
        let over = expectation(description: "over")
        Settling.wait(upTo: 2, every: 0.02, until: { looks += 1; return looks == 3 }, then: { over.fulfill() })
        wait(for: [over], timeout: 3)
        XCTAssertEqual(looks, 3)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    func testWaitingEndsAtTheLimitWhateverHappens() {
        let start = Date()
        let over = expectation(description: "over")
        Settling.wait(upTo: 0.2, every: 0.02, until: { false }, then: { over.fulfill() })
        wait(for: [over], timeout: 3)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.19)
    }
}
