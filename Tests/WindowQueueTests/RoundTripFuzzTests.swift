import XCTest
@testable import WindowQueue

/// Windows that go away and come back with nothing done in between leave the queue, the groups and
/// their colours as they were, and what the user did in between stands. Random queues, fixed seeds.
final class RoundTripFuzzTests: XCTestCase {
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

    private struct Look: Equatable {
        var order: [CGWindowID], groups: [Int: Set<CGWindowID>], tints: [CGWindowID: WindowTint]
        var locked: Int?
    }

    func testRoundTrips() {
        let range = ProcessInfo.processInfo.environment["SEEDS"]?.split(separator: "-").compactMap { UInt64($0) } ?? [1, 400]
        for seed in range[0]...range[1] {
            if let fault = run(seed: seed) { XCTFail("seed \(seed): \(fault)") }
        }
    }

    private func run(seed: UInt64) -> String? {
        var random = Random(state: seed)
        let model = WindowQueueModel(), marks = WindowMarks()
        var hidden: Set<pid_t> = []
        model.stillExists = { _ in true }
        model.isAppHidden = { hidden.contains($0) }
        model.autoSortByWorkspace = seed % 2 == 0
        model.spaceOrder = [1, 2, 3]
        model.currentSpaceID = 1
        var world = (1...CGWindowID.random(in: 2...8, using: &random)).map { id in
            ManagedWindow(id: id, element: nil, pid: pid_t(id % 4 + 1), appName: "app\(id % 4)", bundleID: nil, title: "w\(id)",
                          isMinimized: false, spaceID: UInt64.random(in: 1...3, using: &random),
                          frame: CGRect(x: CGFloat(id) * 10, y: 0, width: 800, height: 600))
        }
        func sync() { marks.syncGroups(model.groups, away: model.awayGroupIDs) }
        func reconcile(_ windows: [ManagedWindow]) { model.reconcile(with: windows); sync() }
        func look() -> Look {
            Look(order: model.windows.map(\.id),
                 groups: Dictionary(uniqueKeysWithValues: model.groups.map { ($0.id, Set($0.ids)) }),
                 tints: Dictionary(uniqueKeysWithValues: model.windows.compactMap { window in marks.tint(for: window.id).map { (window.id, $0) } }),
                 locked: model.lockedGroupID)
        }
        func some(_ count: ClosedRange<Int>) -> [CGWindowID] {
            Array(model.windows.shuffled(using: &random).prefix(Int.random(in: count, using: &random))).map(\.id)
        }
        reconcile(world)
        var log: [String] = []

        for _ in 0..<12 {
            guard let chosen = world.randomElement(using: &random) else { break }
            // Selected on its own workspace, as it is when it is the one in use.
            model.currentSpaceID = chosen.spaceID
            model.select(id: chosen.id, announce: false)
            switch Int.random(in: 0..<8, using: &random) {
            case 0:
                let ids = some(2...3)
                log.append("group \(ids)")
                let old = model.groups
                let group = model.makeGroup(ids)
                sync()
                // One made of most of an old one can pass for it.
                if let group, marks.groupTint(group.id) != nil,
                   !old.contains(where: { $0.id == group.id && Set($0.ids).intersection(ids).count > 1 }) { return "a new group has a colour after \(log)" }
                if let group { marks.setTint([.red, .blue, .green].randomElement(using: &random), forGroup: group.id) }
            case 1:
                log.append("ungroup \(chosen.id)")
                model.ungroup(containing: chosen.id)
                sync()
            case 2:
                log.append("lock"); _ = model.toggleGroupLock()
            case 3:
                let place = Int.random(in: 0...7, using: &random)
                log.append("move \(chosen.id) to \(place)")
                model.move(ids: [chosen.id], toVisiblePosition: place)
            case 4:
                let before = look()
                log.append("hide and show \(chosen.pid)")
                hidden = [chosen.pid]
                reconcile(world.filter { $0.pid != chosen.pid })
                hidden = []
                reconcile(world)
                if look() != before { return "\(look()) is not \(before) after \(log)" }
            case 5:
                let before = look(), blinks = Bool.random(using: &random)
                log.append("fullscreen \(chosen.id) and back, blinks \(blinks)")
                let rest = world.filter { $0.id != chosen.id }
                var away = chosen
                away.spaceID = 99
                if blinks { reconcile(rest) }
                model.currentSpaceID = 99
                reconcile(rest + [away])
                if blinks { reconcile(rest) }
                model.currentSpaceID = chosen.spaceID
                reconcile(world)
                if look() != before { return "\(look()) is not \(before) after \(log)" }
            case 6:
                // Several apps, one after another, and back in any order.
                let before = look(), apps = Array(Set(world.map(\.pid)).sorted().shuffled(using: &random).prefix(3))
                let back = apps.shuffled(using: &random)
                log.append("hide \(apps), show \(back)")
                for app in apps { hidden.insert(app); reconcile(world.filter { !hidden.contains($0.pid) }) }
                for app in back { hidden.remove(app); reconcile(world.filter { !hidden.contains($0.pid) }) }
                if look() != before { return "\(look()) is not \(before) after \(log)" }
            default:
                // Reordered while one is in fullscreen. That order stands.
                log.append("fullscreen \(chosen.id), reorder, back")
                var away = chosen
                away.spaceID = 99
                model.currentSpaceID = 99
                reconcile(world.filter { $0.id != chosen.id } + [away])
                let ids = some(1...2), sorted = model.windows.map(\.id), isSorting = model.autoSortByWorkspace
                model.move(ids: ids, toVisiblePosition: Int.random(in: 0...7, using: &random))
                let order = model.windows.map(\.id)
                model.currentSpaceID = chosen.spaceID
                reconcile(world)
                if order != sorted || !isSorting, model.windows.map(\.id) != order { return "\(model.windows.map(\.id)) is not \(order) after \(log)" }
            }
            world = world.map { window in model.windows.first { $0.id == window.id } ?? window }
        }
        return nil
    }
}
