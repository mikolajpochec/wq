import XCTest
@testable import WindowQueue

/// What is aimed at when windows go away or out of view. A window nobody aimed at must never join,
/// since the next key may close it.
final class AimUpkeepTests: XCTestCase {
    private func window(_ id: CGWindowID, space: UInt64 = 10) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(id), appName: "A\(id)", bundleID: "c.\(id)", title: "w\(id)",
                      isMinimized: false, spaceID: space, frame: nil)
    }

    private func queue(_ ids: [CGWindowID] = [1, 2, 3, 4], selected: CGWindowID) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.existing = { _ in [] }
        model.isAppHidden = { _ in false }
        model.spaceOrder = [10, 20]
        model.currentSpaceID = 10
        model.reconcile(with: ids.map { window($0) })
        model.select(id: selected, announce: false)
        return model
    }

    private func aimed(_ model: WindowQueueModel) -> [CGWindowID] { model.aimedWindows.map(\.id) }

    func testAPickedWindowCloses() {
        let model = queue(selected: 1)
        model.beginAiming()
        model.toggleAim(3)
        XCTAssertEqual(aimed(model), [1, 3])
        model.reconcile(with: [1, 2, 4].map { window($0) })
        XCTAssertEqual(aimed(model), [1])
    }

    func testAPickedWindowLeavesTheView() {
        let model = queue(selected: 2)
        model.scope = .currentSpace
        model.beginAiming()
        model.toggleAim(3)
        model.toggleAim(4)
        model.updateSpaces([4: 20])
        XCTAssertEqual(aimed(model), [2, 3])
    }

    func testTheEndOfARunLeavesTheView() {
        let model = queue(selected: 2)
        model.scope = .currentSpace
        model.beginAiming()
        model.extendAim(by: 2)
        XCTAssertEqual(aimed(model), [2, 3, 4])
        model.updateSpaces([4: 20])
        XCTAssertFalse(aimed(model).contains(1))
        XCTAssertTrue(aimed(model).contains(2))
    }

    func testAWindowOfAnAimedGroupGoes() {
        for closes in [true, false] {
            let model = queue(selected: 1)
            model.scope = .currentSpace
            model.makeGroup([2, 3, 4])
            model.select(id: 1, announce: false)
            model.beginAiming()
            model.moveAim(by: 1)
            XCTAssertEqual(aimed(model), [2, 3, 4])
            if closes { model.reconcile(with: [1, 3, 4].map { window($0) }) } else { model.updateSpaces([2: 20]) }
            XCTAssertEqual(aimed(model), [3, 4], "closes \(closes)")
        }
    }

    func testAnEndOfARunCloses() {
        for (selected, steps, gone, left) in [(1, 2, 1, [2, 3]), (3, -1, 2, [3]), (1, 2, 3, [1, 2]), (1, 2, 2, [1, 3])] as [(CGWindowID, Int, CGWindowID, [CGWindowID])] {
            let model = queue(selected: selected)
            model.beginAiming()
            model.extendAim(by: steps)
            model.reconcile(with: (1...4).filter { $0 != gone }.map { window($0) })
            XCTAssertEqual(aimed(model), left, "\(gone) closed")
        }
    }

    func testAWindowOpeningInsideARunIsNotAimedAt() {
        let model = queue(selected: 2)
        model.beginAiming()
        model.extendAim(by: 1)
        model.reconcile(with: (1...5).map { window($0) })
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 5, 3, 4])
        XCTAssertEqual(aimed(model), [2, 3])
    }

    func testSortingBringsNoStrangerIntoARun() {
        // 9 opens on the first workspace, and 1 moves to the second.
        for (selected, back, next) in [(4, -2, [1: 10, 2: 10, 3: 20, 4: 20, 9: 10]), (1, 0, [1: 20, 2: 10, 3: 20, 4: 20])] as [(CGWindowID, Int, [CGWindowID: UInt64])] {
            let model = queue(selected: selected)
            model.updateSpaces([3: 20, 4: 20])
            model.beginAiming()
            model.moveAim(by: back)
            model.extendAim(by: 1)
            let before = aimed(model)
            XCTAssertEqual(before.count, 2)
            model.reconcile(with: next.keys.sorted().map { window($0, space: next[$0]!) })
            XCTAssertEqual(Set(aimed(model)), Set(before))
        }
    }

    func testARunSurvivesWindowsAndDesktopsMovingAround() {
        let model = queue(selected: 3)
        model.spaceOrder = [10, 20, 30]
        model.updateSpaces([3: 20, 4: 30])
        model.beginAiming()
        model.extendAim(by: 1)
        model.relocate([1], toSpace: 20)
        XCTAssertEqual(aimed(model), [3, 4])
        model.relocate([1], toSpace: 10)
        model.moveAim(by: -1)
        model.extendAim(by: 1)
        let before = Set(aimed(model))
        model.spaceOrder = [20, 10, 30]
        XCTAssertEqual(Set(aimed(model)), before)
    }

    func testPicksOnAnotherWorkspaceAreForgotten() {
        let model = queue([1, 2, 3, 4, 5], selected: 2)
        model.updateSpaces([5: 20])
        model.scope = .currentSpace
        model.beginAiming()
        model.toggleAim(3)
        model.currentSpaceID = 20
        XCTAssertEqual(aimed(model), [5])
        model.currentSpaceID = 10
        XCTAssertEqual(aimed(model).count, 1)
    }

    func testWindowsBehindAFullscreenOneStayAimedAt() {
        let model = queue(selected: 1)
        model.updateSpaces([4: 20])
        model.beginFocus(on: 1)
        model.beginAiming()
        model.extendAim(by: 1)
        let before = aimed(model)
        XCTAssertEqual(before, [1, 2, 3, 4])
        var renamed = model.windows
        renamed[3].title = "new"
        model.reconcile(with: renamed)
        XCTAssertEqual(aimed(model), before)
    }

    func testARunThatLostAnEndStillShrinks() {
        let model = queue(selected: 1)
        model.beginAiming()
        model.extendAim(by: 2)
        model.reconcile(with: [2, 3, 4].map { window($0) })
        model.extendAim(by: -1)
        XCTAssertEqual(aimed(model), [2])
    }

    func testDraggingAnIconBringsNoStrangerIntoARun() {
        for (selected, steps, drag) in [(2, 1, { $0.move(id: 3, toVisiblePosition: 4) }), (2, 2, { $0.move(id: 1, toVisiblePosition: 1) }),
                                        (2, 1, { $0.move(ids: [3], toVisiblePosition: 4) })] as [(CGWindowID, Int, (WindowQueueModel) -> Void)] {
            let model = queue([1, 2, 3, 4, 5], selected: selected)
            model.beginAiming()
            model.extendAim(by: steps)
            let before = Set(aimed(model))
            drag(model)
            XCTAssertEqual(Set(aimed(model)), before, "\(model.windows.map(\.id))")
            model.reconcile(with: model.windows)
            XCTAssertEqual(Set(aimed(model)), before)
        }
    }

    /// The strip of another monitor moves its icons with that monitor's queue in view.
    func testADragOnAnotherMonitorLeavesTheAimHere() {
        let model = queue([1, 2, 3, 4], selected: 1)
        model.monitors = [.init(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), spaceIDs: [10]),
                          .init(id: 2, frame: CGRect(x: 100, y: 0, width: 100, height: 100), spaceIDs: [20])]
        model.currentMonitorID = 1
        model.scope = .monitor
        model.queuePerMonitor = true
        model.updateSpaces([3: 20, 4: 20])
        model.beginAiming()
        model.extendAim(by: 1)
        XCTAssertEqual(aimed(model), [1, 2])
        model.onMonitor(2) { model.move(id: 4, toVisiblePosition: 0) }
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 4, 3])
        XCTAssertEqual(aimed(model), [1, 2])
    }

    func testAnAimedGroupWithAnotherFirstWindowIsSteppedOnFrom() {
        let model = queue(selected: 1)
        model.makeGroup([2, 3])
        model.select(id: 1, announce: false)
        model.beginAiming()
        model.moveAim(by: 1)
        model.move(3, toPlaceInGroup: 0)
        XCTAssertEqual(model.windows.map(\.id), [1, 3, 2, 4])
        XCTAssertEqual(Set(aimed(model)), [2, 3])
        model.moveAim(by: 1)
        XCTAssertEqual(aimed(model), [4])
    }

    func testFullscreenOverPartOfARun() {
        let model = queue(selected: 3)
        model.setTiled([1, 4], layout: "x")
        model.beginAiming()
        model.extendAim(by: 1)
        XCTAssertEqual(aimed(model), [3, 4])
        model.beginFocus(on: 4)
        XCTAssertTrue(Set(aimed(model)).isSubset(of: [3, 4]), "\(aimed(model))")
    }

    func testAWindowIsGoneToForClosingOnlyWhileThatIsWanted() {
        XCTAssertTrue(WindowCloser.mayGo(exists: true, isMinimized: false, userMovedOn: false))
        XCTAssertTrue(WindowCloser.mayGo(exists: false, isMinimized: true, userMovedOn: false))
        XCTAssertFalse(WindowCloser.mayGo(exists: false, isMinimized: false, userMovedOn: false), "closed by an earlier press")
        XCTAssertFalse(WindowCloser.mayGo(exists: true, isMinimized: false, userMovedOn: true))
    }

    /// The keyboard is with the selected window, so that one stays selected when it is in the group.
    func testLockingAGroupKeepsToTheWindowInUse() {
        let model = queue(selected: 3)
        model.makeGroup([2, 3])
        model.select(id: 3, announce: false)
        model.beginAiming()
        XCTAssertEqual(model.windowToLock(in: model.groups[0]), 3)
        model.endAiming()
        model.select(id: 1, announce: false)
        model.updateSpaces([2: 20])
        model.scope = .currentSpace
        model.beginAiming()
        model.moveAim(by: 1)
        XCTAssertEqual(model.windowToLock(in: model.groups[0]), 3, "2 is out of view")
    }

    func testWithNothingLeftTheNearestIsAimedAt() {
        let model = queue(selected: 3)
        model.beginAiming()
        model.reconcile(with: [1, 2, 4].map { window($0) })
        XCTAssertEqual(aimed(model), [2])
    }

    func testRandomRunsNeverTakeInAStranger() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            let model = queue(Array(1...8), selected: .random(in: 1...8, using: &random))
            if Bool.random(using: &random) { model.scope = .currentSpace }
            model.updateSpaces(Dictionary(uniqueKeysWithValues: (5...8).map { ($0, Bool.random(using: &random) ? 20 : 10) }))
            if Bool.random(using: &random) { model.makeGroup(Array((1...8).map { CGWindowID($0) }.shuffled(using: &random).prefix(3))) }
            model.beginAiming()
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                switch Int.random(in: 0...2, using: &random) {
                case 0: model.toggleAim(.random(in: 1...8, using: &random))
                case 1: model.extendAim(by: .random(in: -3...3, using: &random))
                default: model.moveAim(by: .random(in: -2...2, using: &random))
                }
            }
            let before = Set(aimed(model)), gone = CGWindowID.random(in: 1...8, using: &random)
            switch Int.random(in: 0...3, using: &random) {
            case 0: model.reconcile(with: model.windows.filter { $0.id != gone })
            case 1: model.updateSpaces([gone: 20])
            case 2: model.relocate([gone], toSpace: 20)
            default:
                // Not into a group that is open, which would be aimed at with it.
                guard model.groups.isEmpty else { continue }
                model.reconcile(with: model.windows.filter { $0.id != gone } + [window(9, space: Bool.random(using: &random) ? 10 : 20)])
            }
            guard !before.subtracting([gone]).isEmpty else { continue }
            let after = Set(aimed(model))
            XCTAssertTrue(after.isSubset(of: before) && !after.isEmpty, "\(before), \(gone) gone, \(after)")
        }
    }

    /// The keyboard is still with the window in use, and the selection stays with it.
    func testOnlyAnActionThatBringsTheAimedWindowUpSelectsIt() {
        XCTAssertFalse(HotkeyAction.closeWindow.selectsAimed)
        XCTAssertFalse(HotkeyAction.minimizeWindow.selectsAimed)
        XCTAssertFalse(HotkeyAction.moveToStart.selectsAimed)
        XCTAssertFalse(HotkeyAction.moveToEnd.selectsAimed)
        for action in [.maximizeWindow, .toggleMaximize] as [HotkeyAction] {
            XCTAssertTrue(action.selectsAimed)
        }
    }
}
