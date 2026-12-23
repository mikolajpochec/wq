import XCTest
@testable import WindowQueue

/// Random runs of everything that changes the queue, checking after each step what must always hold.
/// The seeds are fixed, so a failure names the run and can be repeated.
final class ModelFuzzTests: XCTestCase {
    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private func window(_ id: CGWindowID, space: UInt64) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(id % 4 + 1), appName: "app\(id % 4)", bundleID: nil,
                      title: "w\(id)", isMinimized: false, spaceID: space,
                      // Some of an app's windows lie exactly over each other, like the tabs of one.
                      frame: CGRect(x: 0, y: 0, width: 800 + CGFloat(id % 3) * 100, height: 600))
    }

    func testTheQueueHoldsTogetherWhateverHappens() {
        // More of them, split among processes: SEEDS=1-20000.
        let range = ProcessInfo.processInfo.environment["SEEDS"]?.split(separator: "-").compactMap { UInt64($0) } ?? [1, 300]
        for seed in range[0]...range[1] { run(seed: seed) }
        // Ones that went wrong once.
        for seed: UInt64 in [2204, 60208, 414605, 1676914] { run(seed: seed) }
    }

    private func run(seed: UInt64) {
        var random = Random(state: seed)
        let model = WindowQueueModel()
        // Odd ones linger as tabs do; the others are gone once closed.
        model.stillExists = { $0 % 2 == 1 }
        model.autoSortByWorkspace = seed % 2 == 0
        model.wrapsAround = seed % 3 != 0
        model.scope = seed % 5 == 0 ? .currentSpace : .global
        model.spaceOrder = [1, 2, 3]
        model.currentSpaceID = 1
        var world: [ManagedWindow] = []
        var nextID: CGWindowID = 1
        var hidden: [ManagedWindow] = []
        var log: [String] = []

        func pick() -> CGWindowID? { model.windows.randomElement(using: &random)?.id }
        func some() -> [CGWindowID] {
            Array(model.windows.shuffled(using: &random).prefix(Int.random(in: 1...4, using: &random))).map(\.id)
        }

        for _ in 0..<80 {
            let step = Int.random(in: 0..<28, using: &random)
            switch step {
            case 0, 1, 2:
                world.append(window(nextID, space: UInt64.random(in: 1...3, using: &random)))
                nextID += 1
                log.append("open \(world.last!.id) on \(world.last!.spaceID!)")
                model.reconcile(with: world)
            case 3, 4:
                guard let id = pick() else { continue }
                log.append("close \(id)")
                world.removeAll { $0.id == id }
                model.reconcile(with: world)
            case 5:
                let space = UInt64.random(in: 1...3, using: &random)
                log.append("go to \(space)")
                model.currentSpaceID = space
            case 6:
                let ids = some(), space = UInt64.random(in: 1...3, using: &random)
                log.append("relocate \(ids) to \(space)")
                for index in world.indices where ids.contains(world[index].id) { world[index].spaceID = space }
                model.relocate(ids, toSpace: space)
            case 7:
                guard let id = pick() else { continue }
                log.append("select \(id)"); model.select(id: id, announce: false)
            case 8:
                guard let id = pick() else { continue }
                log.append("focus went to \(id)"); model.followFocus(to: id)
            case 9:
                log.append("cycle +1")
                if let landed = model.cycle(by: 1) { XCTAssertFalse(model.isCovered(landed), "covered: \(log)") }
            case 10:
                log.append("cycle -1"); model.cycle(by: -1)
            case 11:
                let ids = some()
                log.append("group \(ids)"); model.makeGroup(ids)
            case 12:
                guard let id = pick() else { continue }
                log.append("ungroup \(id)"); model.ungroup(containing: id)
            case 13:
                let ids = some()
                log.append("tile \(ids)"); model.setTiled(ids, layout: "x")
            case 14:
                guard let id = model.selectedID else { continue }
                log.append("fullscreen \(id)"); model.beginFocus(on: id)
            case 15:
                log.append("leave fullscreen"); model.endFocus()
            case 16:
                log.append("aim"); _ = model.beginAiming()
            case 17:
                log.append("end aim"); model.endAiming()
            case 18:
                guard model.aimingID != nil else { continue }
                log.append("move aim"); _ = model.moveAim(by: Bool.random(using: &random) ? 1 : -1)
            case 19:
                guard model.aimingID != nil else { continue }
                log.append("extend aim"); _ = model.extendAim(by: Bool.random(using: &random) ? 1 : -1)
            case 20:
                guard model.aimingID != nil, let id = pick() else { continue }
                log.append("toggle aim \(id)"); model.toggleAim(id)
            case 21:
                guard model.aimingID != nil else { continue }
                log.append("enter or leave group"); if !model.enterAimedGroup() { _ = model.leaveAimedGroup() }
            case 22:
                log.append("move +1"); model.move(by: 1)
            case 23:
                let ids = some(), place = Int.random(in: 0...8, using: &random)
                log.append("move \(ids) to \(place)"); model.move(ids: ids, toVisiblePosition: place)
            case 24:
                if hidden.isEmpty {
                    guard let app = world.randomElement(using: &random)?.pid else { continue }
                    hidden = world.filter { $0.pid == app }
                    world.removeAll { $0.pid == app }
                    log.append("hide app \(app)")
                } else {
                    world += hidden
                    hidden = []
                    log.append("show the hidden app")
                }
                model.reconcile(with: world)
            case 25:
                // A tab opened. Both seen at first, or at once only the new one.
                guard let old = world.randomElement(using: &random) else { continue }
                var tab = window(nextID, space: old.spaceID ?? 1)
                nextID += 1
                tab = ManagedWindow(id: tab.id, element: nil, pid: old.pid, appName: old.appName, bundleID: nil, title: tab.title,
                                    isMinimized: false, spaceID: old.spaceID, frame: old.frame)
                log.append("tab \(tab.id) over \(old.id)")
                world.append(tab)
                if Bool.random(using: &random) { model.reconcile(with: world) }
                world.removeAll { $0.id == old.id }
                model.reconcile(with: world)
            case 26:
                guard let index = world.indices.randomElement(using: &random) else { continue }
                log.append("fullscreen \(world[index].id) and back")
                let window = world.remove(at: index)
                model.reconcile(with: world)
                model.currentSpaceID = 99
                var away = window
                away.spaceID = 99
                model.reconcile(with: world + [away])
                if model.selectedID != nil, model.selectedID != window.id { model.followFocus(to: window.id) }
                if model.selectedID != window.id { XCTFail("seed \(seed): not selected in fullscreen, \(log.suffix(6))"); return }
                world.insert(window, at: index)
                model.currentSpaceID = window.spaceID
                model.reconcile(with: world)
            default:
                log.append("lock group"); _ = model.toggleGroupLock()
            }
            let faults = check(model, world: world)
            if !faults.isEmpty {
                XCTFail("seed \(seed): \(faults.joined(separator: "; ")) after \(log.suffix(12).joined(separator: ", "))")
                return
            }
        }
    }

    private func check(_ model: WindowQueueModel, world: [ManagedWindow]) -> [String] {
        var faults: [String] = []
        func expect(_ holds: Bool, _ what: @autoclosure () -> String) { if !holds { faults.append(what()) } }
        let ids = model.windows.map(\.id), present = Set(ids)
        expect(ids.count == present.count, "a window is in the queue twice")
        expect(present == Set(world.map(\.id)), "the queue is not the windows there are")
        for window in world {
            expect(model.windows.first { $0.id == window.id }?.spaceID == window.spaceID, "\(window.id) is on the wrong workspace")
        }
        if let selected = model.selectedID { expect(present.contains(selected), "a window that is gone is selected") }
        if let maximized = model.maximizedID { expect(present.contains(maximized), "a window that is gone is fullscreen") }

        for (name, groups) in [("group", model.groups.map(\.ids)), ("layout", model.tiledGroups.map(\.ids))] {
            expect(groups.allSatisfy { $0.count > 1 }, "a \(name) of one")
            expect(groups.joined().allSatisfy(present.contains), "a \(name) has a window that is gone")
            expect(Set(groups.joined()).count == groups.joined().count, "a window is in two \(name)s")
        }
        let groupIDs = Set(model.groups.map(\.id))
        for (name, id) in [("open", model.openGroupID), ("locked", model.lockedGroupID), ("aimed into", model.aimInsideGroupID)] {
            if let id { expect(groupIDs.contains(id), "the group \(name) is gone") }
        }
        if let open = model.openGroupID, model.aimInsideGroupID == nil {
            expect(model.selectedID.flatMap { model.group(of: $0)?.id } == open, "a group is open with the selection outside it")
        }

        if let aim = model.aimingID {
            expect(present.contains(aim), "the aim is on a window that is gone")
            expect(!model.aimedWindows.isEmpty, "aiming at nothing")
        } else {
            expect(model.aimAnchorID == nil && model.aimPinnedIDs.isEmpty, "leftovers of an aim")
        }
        expect(model.aimPinnedIDs.isSubset(of: present), "a picked window is gone")
        if let slot = model.emptySlot {
            expect(!model.windows.contains { $0.spaceID == slot.spaceID }, "an empty slot for a workspace with windows")
        }
        return faults
    }
}
