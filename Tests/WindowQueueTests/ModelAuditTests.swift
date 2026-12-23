import Combine
import XCTest
@testable import WindowQueue

final class ModelAuditTests: XCTestCase {
    private func window(_ id: CGWindowID, app: String = "a", title: String? = nil, space: UInt64 = 1) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: app, bundleID: app, title: title ?? "\(id)",
                      isMinimized: false, spaceID: space)
    }

    private func model(_ ids: [CGWindowID]) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.spaceOrder = [1, 2]
        model.currentSpaceID = 1
        model.reconcile(with: ids.map { window($0) })
        return model
    }

    private func close(_ id: CGWindowID, in model: WindowQueueModel) {
        model.reconcile(with: model.windows.filter { $0.id != id })
    }

    // MARK: Open group

    func testAGroupClosesWhenTheSelectionPassesOutOfIt() {
        let model = model([9, 1, 2, 3])
        model.makeGroup([1, 2, 3])
        model.select(id: 1, announce: false)
        XCTAssertNotNil(model.openGroupID)
        close(1, in: model)
        XCTAssertEqual(model.openGroupID, model.selectedID.flatMap { model.group(of: $0)?.id })
    }

    func testAGroupOpensWhenTheSelectionPassesIntoIt() {
        let model = model([8, 1, 2, 3, 9])
        model.makeGroup([1, 2, 3])
        model.select(id: 9, announce: false)
        close(9, in: model)
        XCTAssertEqual(model.selectedID, 3)
        XCTAssertEqual(model.openGroupID, model.group(of: 3)?.id)
    }

    func testAGroupClosesOnAnEmptyWorkspace() {
        let model = model([1, 2, 3])
        model.makeGroup([1, 2])
        model.select(id: 1, announce: false)
        model.showEmptySlot(for: 2)
        XCTAssertNil(model.selectedID)
        XCTAssertNil(model.openGroupID)
    }

    // MARK: Aim

    func testTheAimStaysInTheGroupWhenItsWindowCloses() {
        let model = model([9, 1, 2, 3])
        model.makeGroup([1, 2, 3])
        model.aimingID = 1
        XCTAssertTrue(model.enterAimedGroup())
        model.aimingID = 1
        close(1, in: model)
        XCTAssertEqual(model.aimingID, 2)
        XCTAssertEqual(model.aimedWindows.map(\.id), [2])
    }

    func testAimingLeavesAGroupThatIsNoMore() {
        let model = model([1, 2, 3, 4, 5])
        model.makeGroup([1, 2])
        model.makeGroup([4, 5])
        model.aimingID = 1
        XCTAssertTrue(model.enterAimedGroup())
        close(2, in: model)
        XCTAssertNil(model.aimInsideGroupID)
        model.aimingID = 4
        XCTAssertTrue(model.enterAimedGroup())
    }

    func testPickingAWindowOutsideTheGroupLeavesTheAimAsItIs() {
        let model = model([1, 2, 3, 4])
        model.makeGroup([1, 2])
        model.aimingID = 1
        XCTAssertTrue(model.enterAimedGroup())
        model.toggleAim(4)
        XCTAssertNotNil(model.aimInsideGroupID)
        XCTAssertEqual(model.aimedWindows.map(\.id), [1])
    }

    func testTheAimFollowsToTheWorkspaceInViewOrEnds() {
        let model = WindowQueueModel()
        model.scope = .currentSpace
        model.spaceOrder = [1, 2, 3]
        model.currentSpaceID = 1
        model.reconcile(with: [window(1), window(2), window(3, space: 2)])
        model.select(id: 1, announce: false)
        model.beginAiming()
        model.currentSpaceID = 2
        XCTAssertEqual(model.aimedWindows.map(\.id), [3])
        model.currentSpaceID = 3
        XCTAssertNil(model.aimingID)
    }

    func testRegroupingTheSelectedWindowClosesTheGroupItLeft() {
        let model = model([1, 2, 3, 4])
        model.makeGroup([1, 2, 3])
        model.select(id: 1, announce: false)
        model.makeGroup([1, 4])
        XCTAssertNil(model.openGroupID)
    }

    func testAGroupOpenedOnlyForTheAimClosesWithIt() {
        let model = model([1, 2, 3, 4])
        model.makeGroup([1, 2])
        model.select(id: 4, announce: false)
        model.beginAiming()
        model.aimingID = 1
        XCTAssertTrue(model.enterAimedGroup())
        model.endAiming()
        XCTAssertNil(model.openGroupID)
    }

    func testEnteringAndLeavingAGroupLandsOnAWindowInView() {
        let model = WindowQueueModel()
        model.scope = .currentSpace
        model.spaceOrder = [1, 2]
        model.currentSpaceID = 1
        model.reconcile(with: [window(1, space: 2), window(2), window(3), window(4)])
        model.makeGroup([1, 2, 3])
        model.select(id: 4, announce: false)
        model.beginAiming()
        model.moveAim(by: -1)
        XCTAssertTrue(model.enterAimedGroup())
        XCTAssertFalse(model.aimedWindows.isEmpty)
        XCTAssertTrue(model.leaveAimedGroup())
        XCTAssertEqual(model.aimedWindows.map(\.id), [2, 3])
    }

    /// The desktop, the monitors and the monitor worked on change one after another; in between there
    /// can be nothing to aim at.
    func testTheAimFollowsToAnotherMonitor() {
        for byWorkspace in [true, false] {
            let model = WindowQueueModel()
            model.scope = .monitor
            model.monitorScopeByWorkspace = byWorkspace
            model.spaceOrder = [1, 2]
            model.monitors = [.init(id: 10, frame: CGRect(x: 0, y: 0, width: 100, height: 100), spaceIDs: [1], shownSpaceID: 1),
                              .init(id: 20, frame: CGRect(x: 100, y: 0, width: 100, height: 100), spaceIDs: [2], shownSpaceID: 2)]
            model.currentMonitorID = 10
            model.currentSpaceID = 1
            model.reconcile(with: [window(1), window(2), window(3, space: 2), window(4, space: 2)])
            model.select(id: 1, announce: false)
            model.beginAiming()
            XCTAssertEqual(model.aimedWindows.map(\.id), [1])
            model.changeView {
                model.currentSpaceID = 2
                model.currentMonitorID = 20
            }
            XCTAssertEqual(model.aimedWindows.map(\.id), [3], "by workspace: \(byWorkspace)")
        }
    }

    // MARK: Moving

    func testMovingABlockIsOneChangeToTheQueue() {
        let model = model((1...8).map { CGWindowID($0) })
        var states: [[CGWindowID]] = []
        let watch = model.$windows.dropFirst().sink { states.append($0.map(\.id)) }
        defer { watch.cancel() }
        model.moveGroup([1, 2], by: 1)
        XCTAssertEqual(states, [[3, 1, 2, 4, 5, 6, 7, 8]])
        states = []
        model.move(ids: [1, 2], toVisiblePosition: 6)
        XCTAssertEqual(states, [[3, 4, 5, 6, 7, 8, 1, 2]])
        states = []
        model.move(ids: [1, 2], toVisiblePosition: 6)
        XCTAssertEqual(states, [])
    }

    // MARK: Saved order

    func testAWindowWithNoReadableTitleTakesItsAppsPlace() {
        let model = WindowQueueModel()
        model.autoSortByWorkspace = false
        model.reconcile(with: [window(1, app: "mail", title: ""), window(2, app: "web", title: "news"),
                               window(3, app: "web", title: "")])
        // The exact match comes first, wherever it is in the list.
        model.applyOrder(keys: ["web\u{1}maps", "web\u{1}news", "mail\u{1}inbox"])
        XCTAssertEqual(model.windows.map(\.id), [3, 2, 1])
    }

    func testSavesWhileThingsKeepChangingAndOnlyOnceForAll() {
        var saves = 0
        let save = DelayedSave(after: 0.15) { saves += 1 }
        let done = expectation(description: "changes")
        var left = 20
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { timer in
            save.request()
            left -= 1
            if left == 0 { timer.invalidate(); done.fulfill() }
        }
        wait(for: [done], timeout: 5)
        XCTAssertGreaterThanOrEqual(saves, 1)
        XCTAssertLessThanOrEqual(saves, 5)
        save.request()
        let before = saves
        save.flush()
        XCTAssertEqual(saves, before + 1)
        save.flush()
        XCTAssertEqual(saves, before + 1, "nothing left to save")
    }

    func testAMarkedWindowsTitleIsNotWrittenDownEveryTimeItChanges() {
        let name = "ModelAuditTests.marks"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let store = QuickMarkStore(defaults: defaults)
        store.set(QuickMark(kind: .window, window: window(1, title: "a")), keyCode: 18)
        store.refresh(from: [window(1, title: "b")])
        XCTAssertEqual(store.marks[18]?.title, "b")
        XCTAssertEqual(QuickMarkStore(defaults: defaults).marks[18]?.title, "a", "not yet")
        store.flush()
        XCTAssertEqual(QuickMarkStore(defaults: defaults).marks[18]?.title, "b")
    }

    // MARK: Layouts on the move

    func testALayoutCarriedOverWholeStaysTogether() {
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 3, 2: 1], home: 1, isCarrying: true), .nothing)
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 3, 2: 3], home: 1, isCarrying: false), .moved(to: 3))
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 3, 2: 1, 4: nil], home: 1, isCarrying: false), .left([1]))
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 3, 2: 2], home: 1, isCarrying: false), .left([1, 2]))
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 1, 2: nil], home: 1, isCarrying: false), .nothing)
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 3, 2: nil], home: 1, isCarrying: false), .left([1]))
    }

    // MARK: Shortcuts and commands

    func testTwoActionsOnTheSameKeysAreAConflictOfOurOwn() {
        var prefs = Preferences()
        XCTAssertTrue(HotkeyManager.conflicts(in: prefs).isEmpty)
        prefs.bindings[HotkeyAction.search.rawValue] = prefs.combo(for: .cycleNext)
        let conflicts = HotkeyManager.conflicts(in: prefs)
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(Set([conflicts.first?.action, conflicts.first?.owner]), [.cycleNext, .search])
        let combos = HotkeyManager.bindings(for: prefs, commands: []).map(\.combo)
        XCTAssertEqual(combos.count, Set(combos).count, "each is registered once")
    }

    func testACommandWithNothingToRunLeavesItsKeysAlone() {
        let commands = [CustomCommand(keys: "super+Return", run: "  "), CustomCommand(keys: "super+Return", run: "true")]
        let statuses = CustomCommand.statuses(for: commands, prefs: Preferences())
        XCTAssertEqual(statuses.first, .noCommand)
        guard case .live = statuses.last else { return XCTFail("\(statuses)") }
    }

    func testFieldsOfTheUsersOwnSurviveASave() throws {
        let file = Data(#"{"_comment":"mine","v":[1,2.5,null,true],"commands":[{"keys":"super+T","run":"true","note":{"why":"x"}}]}"#.utf8)
        var commands = try CustomCommand.decodeFile(file)
        commands[0].run = "false"
        commands.append(CustomCommand(keys: "super+B", run: "true"))
        let saved = CustomCommand.encodeFile(commands, onto: file)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? NSDictionary)
        XCTAssertEqual(object, [
            "_comment": "mine", "v": [1, 2.5, NSNull(), true],
            "commands": [["keys": "super+T", "run": "false", "note": ["why": "x"]], ["keys": "super+B", "run": "true"]],
        ] as NSDictionary)
    }
}
