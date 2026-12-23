import XCTest
@testable import WindowQueue

/// The strip shows the workspace being switched to from the key press on. Everything else keeps to the
/// one on show until macOS has got there, half a second later.
final class StripHeadingTests: XCTestCase {
    private func window(_ id: CGWindowID, space: UInt64) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(id), appName: "App\(id)", bundleID: "x.\(id)", title: "w\(id)",
                      isMinimized: false, spaceID: space, frame: nil)
    }

    /// Windows 1 and 2 on workspace 10, 3 and 4 on 20, none on 30.
    private func makeModel(scope: QueueScope = .currentSpace) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.scope = scope
        model.spaceOrder = [10, 20, 30]
        model.currentSpaceID = 10
        model.reconcile(with: [window(1, space: 10), window(2, space: 10), window(3, space: 20), window(4, space: 20)])
        model.select(id: 2, announce: false)
        return model
    }

    func testTheStripIsAheadAndTheQueueIsNot() {
        let model = makeModel()
        model.head(for: 20)
        XCTAssertEqual(model.stripWindows(onMonitor: nil).map(\.id), [3, 4])
        XCTAssertEqual(model.headedWorkspaceNumber(onMonitor: nil), 2)
        XCTAssertEqual(model.stripSelectedID, 3)
        XCTAssertEqual(model.visibleWindows.map(\.id), [1, 2], "shortcuts still mean the workspace on show")
        XCTAssertEqual(model.selectedID, 2)
        XCTAssertEqual(model.currentSpaceID, 10)
    }

    func testTheWindowLastUsedThereIsMarked() {
        let model = makeModel(scope: .global)
        model.select(id: 4, announce: false)
        model.select(id: 1, announce: false)
        model.head(for: 20)
        XCTAssertEqual(model.stripSelectedID, 4)
        XCTAssertEqual(model.stripWindows(onMonitor: nil).map(\.id), [1, 2, 3, 4])
    }

    func testAWindowPickedThereIsMarked() {
        let model = makeModel(scope: .global)
        model.select(id: 4, announce: false)
        model.head(for: 20)
        XCTAssertEqual(model.stripSelectedID, 4)
    }

    func testAnEmptyWorkspaceShowsItsSlot() {
        let model = makeModel()
        model.head(for: 30)
        XCTAssertEqual(model.stripWindows(onMonitor: nil).map(\.id), [])
        XCTAssertEqual(model.slotPlacement(onMonitor: nil), .end)
        XCTAssertNil(model.stripSelectedID)
        model.currentSpaceID = 30
        XCTAssertEqual(model.slotPlacement(onMonitor: nil), .end, "and nothing changes on arrival")
        model.head(for: 20)
        XCTAssertNil(model.slotPlacement(onMonitor: nil), "left behind at once too")
    }

    func testTheSlotStandsInItsPlaceAmongAllWindows() {
        let model = makeModel(scope: .global)
        model.reconcile(with: [window(1, space: 10), window(5, space: 30)])
        model.head(for: 20)
        XCTAssertEqual(model.slotPlacement(onMonitor: nil), .before(5))
    }

    func testArrivingEndsIt() {
        let model = makeModel()
        model.head(for: 20)
        model.currentSpaceID = 20
        XCTAssertNil(model.headedSpaceID)
        model.select(id: 4, announce: false)
        XCTAssertEqual(model.stripSelectedID, 4)
        XCTAssertNil(model.headedWorkspaceNumber(onMonitor: nil))
    }

    func testEndingUpElsewhereEndsIt() {
        let model = makeModel()
        model.head(for: 20)
        model.currentSpaceID = 30
        XCTAssertNil(model.headedSpaceID)
        XCTAssertEqual(model.stripWindows(onMonitor: nil).map(\.id), [])
    }

    func testTurningBackOnTheWay() {
        let model = makeModel()
        model.head(for: 20)
        model.head(for: 10)
        XCTAssertNil(model.headedSpaceID)
        XCTAssertEqual(model.stripWindows(onMonitor: nil).map(\.id), [1, 2])
        XCTAssertEqual(model.stripSelectedID, 2)
    }

    func testNotGettingThereGivesItUp() {
        let model = makeModel()
        model.head(for: 20)
        model.endHeading(for: 30)
        XCTAssertEqual(model.headedSpaceID, 20, "an older switch's end is not this one's")
        model.endHeading(for: 20)
        XCTAssertNil(model.headedSpaceID)
        XCTAssertEqual(model.stripSelectedID, 2)
    }

    func testAnUnknownWorkspaceIsNotShownAhead() {
        let model = makeModel()
        model.head(for: 99)
        XCTAssertNil(model.headedSpaceID)
    }

    func testAimingOnTheWayAimsWhereTheUserIsGoing() {
        let model = makeModel()
        model.select(id: 4, announce: false)
        model.select(id: 2, announce: false)
        XCTAssertFalse(model.isNothingToAimAt)
        model.head(for: 20)
        XCTAssertEqual(model.beginAiming()?.id, 4, "the window last used there")
        XCTAssertEqual(model.visibleWindows.map(\.id), [3, 4])
        XCTAssertEqual(model.stripWindows(onMonitor: nil).map(\.id), [3, 4])
        XCTAssertEqual(model.headedWorkspaceNumber(onMonitor: nil), 2)
        model.moveAim(by: -1)
        XCTAssertEqual(model.aimingID, 3)
        model.currentSpaceID = 20
        XCTAssertEqual(model.aimingID, 3, "landing leaves the aim alone")
        XCTAssertEqual(model.visibleWindows.map(\.id), [3, 4])
    }

    func testThereIsNothingToAimAtOnTheWayToAnEmptyWorkspace() {
        let model = makeModel()
        model.head(for: 30)
        XCTAssertTrue(model.isNothingToAimAt)
        XCTAssertNil(model.beginAiming())
        model.head(for: 20)
        XCTAssertFalse(model.isNothingToAimAt)
    }

    func testAnAimOnTheWayComesBackIfTheSwitchFails() {
        let model = makeModel()
        model.head(for: 20)
        model.beginAiming()
        model.endHeading(for: 20)
        XCTAssertEqual(model.visibleWindows.map(\.id), [1, 2])
        XCTAssertTrue([1, 2].contains(model.aimingID))
    }

    func testAnOpenAimGoesAlongWithASwitch() {
        let model = makeModel()
        model.beginAiming()
        model.head(for: 20)
        XCTAssertEqual(model.aimingID, 3)
    }

    func testOnlySwitchingIsBlockedOnTheWay() {
        for action in [HotkeyAction.space1, .space9, .goToEmptySpace] { XCTAssertTrue(action.isBlockedOnTheWay, action.rawValue) }
        // These wait for the desktop, or have nothing to do with it.
        for action in [HotkeyAction.moveToSpace1, .moveToEmptySpace, .cycleNext, .closeWindow, .search] {
            XCTAssertFalse(action.isBlockedOnTheWay, action.rawValue)
        }
    }

    /// Drops land by the places drawn.
    func testADropMeanwhileGoesByWhatIsDrawn() {
        let model = makeModel()
        model.head(for: 20)
        model.onMonitor(nil) { model.move(id: 4, toVisiblePosition: 0) }
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 4, 3])
    }

    func testOnlyTheMonitorOfThatWorkspaceIsAhead() {
        let model = WindowQueueModel()
        model.scope = .currentSpace
        model.queuePerMonitor = true
        model.spaceOrder = [10, 20, 30, 40]
        model.monitors = [.init(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), spaceIDs: [10, 20], shownSpaceID: 10),
                          .init(id: 2, frame: CGRect(x: 100, y: 0, width: 100, height: 100), spaceIDs: [30, 40], shownSpaceID: 30)]
        model.currentMonitorID = 1
        model.currentSpaceID = 10
        model.reconcile(with: [window(1, space: 10), window(2, space: 20), window(3, space: 30), window(4, space: 40)])
        model.head(for: 40)
        XCTAssertEqual(model.stripWindows(onMonitor: 1).map(\.id), [1])
        XCTAssertEqual(model.stripWindows(onMonitor: 2).map(\.id), [4])
        XCTAssertNil(model.headedWorkspaceNumber(onMonitor: 1))
        XCTAssertEqual(model.headedWorkspaceNumber(onMonitor: 2), 4)
        model.monitors[1].shownSpaceID = 40
        XCTAssertNil(model.headedSpaceID)
        model.head(for: 30)
        XCTAssertEqual(model.stripWindows(onMonitor: 2).map(\.id), [3])
    }
}
