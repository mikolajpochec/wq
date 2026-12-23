import XCTest
@testable import WindowQueue

/// Two monitors that share one workspace, with "Displays have separate Spaces" off.
final class SharedSpacesTests: XCTestCase {
    private func window(_ id: CGWindowID, space: UInt64, x: CGFloat) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(id), appName: "A\(id)", bundleID: nil, title: "w\(id)",
                      isMinimized: false, spaceID: space, frame: CGRect(x: x, y: 0, width: 400, height: 400))
    }

    /// Two displays sharing one Space ("Displays have separate Spaces" off): 1, 2 left, 3, 4 right.
    private func sharedSpaces() -> WindowQueueModel {
        let model = WindowQueueModel()
        model.spaceOrder = [10]
        model.currentSpaceID = 10
        model.monitors = [
            .init(id: 1, frame: CGRect(x: -1000, y: 0, width: 1000, height: 800), spaceIDs: []),
            .init(id: 2, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), spaceIDs: []),
        ]
        model.currentMonitorID = 1
        model.reconcile(with: [window(1, space: 10, x: -900), window(2, space: 10, x: -500),
                               window(3, space: 10, x: 100), window(4, space: 10, x: 500)])
        return model
    }

    func testFullscreenLeavesTheOtherMonitorsWindowsInTheGlobalCycle() {
        let model = sharedSpaces()
        model.scope = .global
        model.select(id: 1, announce: false)
        model.beginFocus(on: 1)
        XCTAssertTrue(model.isCovered(model.windows.first { $0.id == 2 }!), "control: same monitor")
        XCTAssertFalse(model.isCovered(model.windows.first { $0.id == 3 }!))
        XCTAssertEqual(model.cycle(by: 1)?.id, 3)
    }

    func testFullscreenLeavesTheOtherMonitorAimableAndCyclable() {
        let model = sharedSpaces()
        model.scope = .monitor
        model.queuePerMonitor = true
        model.select(id: 1, announce: false)
        model.beginFocus(on: 1)
        model.currentMonitorID = 2
        model.select(id: 3, announce: false)
        XCTAssertEqual(model.visibleWindows.map(\.id), [3, 4], "what AppDelegate.beginAiming checks")
        XCTAssertNotNil(model.beginAiming(), "nil here while the keyboard is taken anyway")
        model.endAiming()
        XCTAssertEqual(model.cycle(by: 1)?.id, 4)
    }
}
