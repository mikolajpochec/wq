import XCTest
@testable import WindowQueue

/// Random use of two monitors, with and without desktops of their own, in every scope. Closing a
/// window stays on its monitor while that has others, and cycling reaches everything in view.
final class MonitorFuzzTests: XCTestCase {
    func testTwoMonitors() {
        let range = ProcessInfo.processInfo.environment["SEEDS"]?.split(separator: "-").compactMap { UInt64($0) } ?? [1, 400]
        for seed in range[0]...range[1] { if let fault = run(seed) { XCTFail("seed \(seed): \(fault)") } }
    }

    private func run(_ seed: UInt64) -> String? {
        var rng = SeededGenerator(seed: seed)
        let model = WindowQueueModel()
        let areSeparate = seed % 2 == 0
        model.stillExists = { _ in false }
        model.scope = [.global, .monitor, .currentSpace][Int(seed / 2 % 3)]
        model.queuePerMonitor = seed / 6 % 2 == 0
        model.autoSortByWorkspace = seed / 12 % 2 == 0
        model.spaceOrder = areSeparate ? [10, 11, 20, 21] : [10, 11]
        // The desktop each monitor shows.
        var shown: [CGDirectDisplayID: UInt64] = areSeparate ? [1: 10, 2: 20] : [1: 10, 2: 10]
        func setMonitors() {
            model.monitors = [1, 2].map { (id: CGDirectDisplayID) in
                .init(id: id, frame: CGRect(x: id == 1 ? 0 : 1000, y: 0, width: 1000, height: 800),
                      spaceIDs: areSeparate ? (id == 1 ? [10, 11] : [20, 21]) : [], shownSpaceID: areSeparate ? shown[id] : nil)
            }
        }
        var world: [ManagedWindow] = [], next: CGWindowID = 1, log = ["separate \(areSeparate) \(model.scope) per monitor \(model.queuePerMonitor)"]
        func open(on monitor: CGDirectDisplayID) {
            let spaces: [UInt64] = !areSeparate ? [10, 11] : monitor == 1 ? [10, 11] : [20, 21]
            world.append(ManagedWindow(id: next, element: nil, pid: pid_t(next % 3 + 1), appName: "A", bundleID: nil, title: "w\(next)",
                                       isMinimized: false, spaceID: spaces.randomElement(using: &rng)!,
                                       frame: CGRect(x: monitor == 1 ? 100 : 1100, y: 0, width: 500, height: 500)))
            next += 1
        }
        /// What the enumerator reports once a window has the keyboard.
        func arrive(at window: ManagedWindow) {
            let monitor = model.monitorID(of: window)!
            shown[monitor] = window.spaceID!
            if !areSeparate { shown = [1: window.spaceID!, 2: window.spaceID!] }
            setMonitors()
            model.changeView { model.currentSpaceID = window.spaceID; model.currentMonitorID = monitor }
        }
        setMonitors()
        model.currentSpaceID = 10
        model.currentMonitorID = 1
        for _ in 0..<Int.random(in: 1...6, using: &rng) { open(on: Bool.random(using: &rng) ? 1 : 2) }
        model.reconcile(with: world)

        for _ in 0..<20 {
            switch Int.random(in: 0..<6, using: &rng) {
            case 0:
                open(on: Bool.random(using: &rng) ? 1 : 2)
                log.append("open \(next - 1)")
                model.reconcile(with: world)
            case 1:
                guard let window = world.randomElement(using: &rng) else { continue }
                log.append("go to \(window.id)")
                model.select(id: window.id, announce: false)
                arrive(at: window)
            case 2, 3:
                guard let selected = model.selectedWindow else { continue }
                arrive(at: selected)
                let monitor = model.monitorID(of: selected)
                let mates = world.filter { $0.id != selected.id && $0.spaceID == selected.spaceID && model.monitorID(of: $0) == monitor }
                log.append("close \(selected.id)")
                let successor = model.successor(closing: selected.id)
                if let successor, !mates.isEmpty, model.monitorID(of: successor) != monitor {
                    return "\(successor.id) on the other monitor takes over, \(log)"
                }
                if successor == nil, !mates.isEmpty { return "nothing takes over, \(log)" }
                world.removeAll { $0.id == selected.id }
                model.reconcile(with: world)
                if let now = model.selectedWindow, !mates.isEmpty, model.monitorID(of: now) != monitor {
                    return "\(now.id) on the other monitor is selected, \(log)"
                }
                if let now = model.selectedID, let successor, now != successor.id { return "\(now) selected, not \(successor.id), \(log)" }
            case 4:
                let delta = Bool.random(using: &rng) ? 1 : -1
                log.append("cycle \(delta)")
                let all = Set(model.visibleWindows.map(\.id))
                var seen: Set<CGWindowID> = []
                for _ in 0..<all.count { if let window = model.cycle(by: delta) { seen.insert(window.id) } }
                if seen != all { return "cycled through \(seen.sorted()) of \(all.sorted()), \(log)" }
                if let window = model.selectedWindow { arrive(at: window) }
            default:
                guard let id = model.selectedID else { continue }
                log.append("move \(id)")
                model.move(by: Bool.random(using: &rng) ? 1 : -1)
                if model.selectedID != id { return "the selection moved off, \(log)" }
            }
            if !world.isEmpty, Set(model.windows.map(\.id)) != Set(world.map(\.id)) { return "the queue is not the windows, \(log)" }
        }
        return nil
    }
}
