import XCTest
@testable import WindowQueue

/// How windows get to another workspace, and when a switch of workspace is tried again.
final class MoveRouteTests: XCTestCase {
    private let ordinary: Set<UInt64> = [10, 20]

    private func route(from space: UInt64?, otherMonitor: Bool = false, minimized: Bool = false,
                       button: Bool = false, triedDock: Bool = false) -> WindowDragMover.Route {
        WindowDragMover.route(from: space, to: 20, desktops: ordinary, otherMonitor: otherMonitor,
                              isMinimized: minimized, isButtonDown: button, triedDock: triedDock)
    }

    func testAWindowIsCarriedByTheDockAndThenByItsTitleBar() {
        XCTAssertEqual(route(from: 10), .dock)
        XCTAssertEqual(route(from: 10, triedDock: true), .titleBar)
        XCTAssertEqual(route(from: 10, minimized: true), .titleBar)
        XCTAssertEqual(route(from: 10, otherMonitor: true), .place)
    }

    func testAFullscreenWindowStaysAndThePointerIsLeftAlone() {
        XCTAssertEqual(route(from: 99), .stays)
        XCTAssertEqual(route(from: 99, otherMonitor: true), .stays)
    }

    func testNothingIsPressedWhileTheUserHoldsAButton() {
        XCTAssertEqual(route(from: 10, button: true), .stays)
        XCTAssertEqual(route(from: 10, button: true, triedDock: true), .stays)
        XCTAssertEqual(route(from: 10, otherMonitor: true, button: true), .place, "that takes no pointer")
    }

    func testAWindowTheDockDeliveredLateIsNotFetchedAgain() {
        XCTAssertEqual(route(from: 20, triedDock: true), .there)
    }

    func testAWindowThatClosedOnTheWayIsNotFetched() {
        XCTAssertEqual(route(from: nil, triedDock: true), .stays)
    }

    func testAWindowClosingInTheDocksHandsIsNoRefusal() {
        var shown: UInt64 = 10
        let carry = DockCarry(send: { _, _ in }, goTo: { shown = $0; return true }, isShowing: { shown == $0 },
                              spaceOf: { _ in nil }, isButtonDown: { false }, isCalledOff: { false },
                              later: { delay, then in self.queue.append((self.now + delay, then)) })
        for _ in 0..<3 {
            shown = 10
            carry.carry(1, to: 20) { XCTAssertFalse($0) }
            while let next = queue.indices.min(by: { queue[$0].0 < queue[$1].0 }) {
                let (time, then) = queue.remove(at: next)
                now = time
                then()
            }
        }
        shown = 10
        XCTAssertTrue(carry.canCarry(to: 20))
    }

    private var queue: [(TimeInterval, () -> Void)] = []
    private var now: TimeInterval = 0

    func testASwitchIsTriedAgainOnlyWhileItIsStillWanted() {
        XCTAssertTrue(SpaceSwitcher.isWorthRetrying(to: 30, from: 10, current: 10, headed: 30))
        XCTAssertFalse(SpaceSwitcher.isWorthRetrying(to: 30, from: 10, current: 20, headed: 30), "went elsewhere")
        XCTAssertFalse(SpaceSwitcher.isWorthRetrying(to: 30, from: 10, current: 10, headed: 10),
                       "a window back there was picked meanwhile")
    }

    func testFocusingAWindowIsHeadingToItsWorkspace() {
        let app = AppDelegate()
        app.leaves(for: 30)
        XCTAssertEqual(app.headedSpace, 30)
        app.leaves(for: 10)
        XCTAssertEqual(app.headedSpace, 10)
    }

    func testAWindowSentToItsOwnWorkspaceKeepsItsPlace() {
        let model = queue([(1, 10), (2, 10), (3, 10), (4, 20), (5, 20)])
        model.arrived([1], onSpace: 10)
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 3, 4, 5])
        model.arrived([1, 4], onSpace: 20)
        XCTAssertEqual(model.windows.map(\.id), [2, 3, 4, 5, 1])
    }

    private func queue(_ windows: [(CGWindowID, UInt64)]) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.scope = .global
        model.spaceOrder = [10, 20]
        model.currentSpaceID = 10
        model.reconcile(with: windows.map { window($0.0, on: $0.1) })
        return model
    }

    private func window(_ id: CGWindowID, on space: UInt64?, minimized: Bool = false) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "A", bundleID: nil, title: "",
                      isMinimized: minimized, spaceID: space, frame: nil)
    }

    func testALayoutIsLedToByAWindowThatMadeIt() {
        let model = queue([(1, 10), (2, 10), (3, 20)])
        XCTAssertEqual(model.last(of: [1, 2], onSpace: 10)?.id, 2)
        XCTAssertEqual(model.last(of: [1, 2, 3], onSpace: 10)?.id, 2, "the last one stayed elsewhere")
        XCTAssertEqual(model.last(of: [2, 1, 9], onSpace: 10)?.id, 1, "the last one closed")
        XCTAssertNil(model.last(of: [3], onSpace: 10))
    }

    func testAFailedCarryEndsWhereItBegan() {
        XCTAssertEqual(WindowDragMover.wayBack(to: 10, anyArrived: false, isCalledOff: false), 10)
        XCTAssertEqual(WindowDragMover.wayBack(to: 20, anyArrived: false, isCalledOff: false), 20,
                       "the window was visited on its own desktop")
        XCTAssertNil(WindowDragMover.wayBack(to: 10, anyArrived: true, isCalledOff: false))
        XCTAssertNil(WindowDragMover.wayBack(to: 10, anyArrived: false, isCalledOff: true))
    }

    func testAMinimizedWindowWithoutAWorkspaceHasNotClosed() {
        let left = [window(1, on: 10), window(2, on: 10), window(3, on: nil, minimized: true), window(4, on: 10)]
        XCTAssertEqual(WindowDragMover.stayed(left, arrived: [1], spaces: [1: 20, 2: 10]).map(\.id), [2, 3])
    }

    func testOnlyAFullscreenWindowIsBoundToItsSpace() {
        XCTAssertTrue(BridgedWindowMove.canLeave(10, desktops: ordinary))
        XCTAssertTrue(BridgedWindowMove.canLeave(nil, desktops: ordinary), "not known")
        XCTAssertFalse(BridgedWindowMove.canLeave(99, desktops: ordinary))
    }
}
