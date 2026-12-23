import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

/// Random keys, clicks and drags on the tour's pretend desktop: it never breaks down, and what it
/// shows stays consistent.
final class TourFuzzTests: XCTestCase {
    func testAnythingGoes() {
        let rounds = ProcessInfo.processInfo.environment["ROUNDS"].flatMap(Int.init) ?? 60
        check(seeds: 0..<rounds)
    }

    /// A window of the locked group is closed, and the aim then landed on it.
    func testClosingAWindowOfTheLockedGroup() {
        check(seeds: 3567..<3568)
    }

    private func check(seeds: Range<Int>) {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        prefs.multiMonitorMode = true
        let keys = [kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_Return, kVK_Escape, kVK_Tab, kVK_Space, kVK_Delete,
                    kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_ANSI_A, kVK_ANSI_G, kVK_ANSI_Q, kVK_ANSI_W,
                    kVK_ANSI_H, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3]
        var failures: [String] = []
        for seed in seeds {
            var rng = SeededGenerator(seed: UInt64(seed))
            let sim = TourSim()
            sim.animated = false
            let all: [SimWindow] = [.safari, .notes, .terminal, .mail, .music]
            let monitors = Int.random(in: 1...3, using: &rng)
            sim.reset(SimSetup(windows: Array(all.prefix(.random(in: 1...5, using: &rng))),
                               spaces: monitors == 1 ? [3: 2] : [:], monitors: monitors > 1 ? [2: 1, 4: monitors - 1] : [:],
                               spaceCount: monitors == 1 ? 2 : 1, monitorCount: monitors))
            var history: [String] = []
            for _ in 0..<60 {
                guard let id = sim.queue.filter({ !sim.closed.contains($0) }).randomElement(using: &rng) else { break }
                switch Int.random(in: 0..<12, using: &rng) {
                case 0, 1:
                    history.append("tap"); sim.superTap(symbol: "⌥", doubleTap: .toggleMaximize)
                case 2:
                    history.append("click \(id)"); sim.click(id)
                case 3:
                    let step = Int.random(in: -4...4, using: &rng)
                    history.append("drag \(id) \(step)"); sim.beginDrag(id); sim.drag(by: step)
                    if Bool.random(using: &rng) { sim.endDrag() }
                case 4...7:
                    let action = HotkeyAction.allCases.randomElement(using: &rng)!
                    history.append("\(action)"); sim.perform(action)
                default:
                    let key = keys.randomElement(using: &rng)!
                    let flags = [NSEvent.ModifierFlags(), .shift, .option, [.option, .shift]].randomElement(using: &rng)!
                    history.append("key \(key) \(flags.rawValue)")
                    sim.press(keyCode: key, flags: flags, prefs: prefs, characters: "a")
                }
                // A closed one keeps its place in the order, marked as closed.
                let open = Set(sim.windows.map(\.id))
                var wrong: [String] = []
                if Set(sim.queue).count != sim.queue.count { wrong.append("queue holds one twice") }
                if !Set(sim.queue).isSubset(of: open) { wrong.append("queue holds an unknown one") }
                if let selected = sim.selected, !open.subtracting(sim.closed).contains(selected) { wrong.append("selected is gone") }
                if sim.aiming, !Set(sim.aimedIDs).isSubset(of: open.subtracting(sim.closed)) { wrong.append("aims at a closed one") }
                if sim.aiming, sim.aimedIDs.isEmpty, !sim.aimEntries.isEmpty { wrong.append("aims at nothing") }
                if !Set(sim.tiled).isDisjoint(with: sim.closed) { wrong.append("tiled is gone") }
                if sim.groups.contains(where: { $0.ids.count < 2 }) { wrong.append("group of one") }
                if sim.groups.contains(where: { !sim.closed.isDisjoint(with: $0.ids) }) { wrong.append("group holds a closed one") }
                if let locked = sim.lockedGroup, !sim.groups.contains(where: { $0.id == locked }) { wrong.append("locked group is gone") }
                if let full = sim.fullscreen, !sim.queue.contains(full) { wrong.append("fullscreen is gone") }
                if sim.menuFocused, !sim.layoutOptions.indices.contains(sim.menuIndex) { wrong.append("menu past its end") }
                for monitor in 0..<sim.monitorCount {
                    let frames = sim.frames(in: CGRect(x: 0, y: 0, width: 900, height: 500), monitor: monitor)
                    if frames.values.contains(where: { !$0.width.isFinite || $0.width <= 0 || $0.height <= 0 }) { wrong.append("bad frame") }
                }
                guard wrong.isEmpty else {
                    failures.append("seed \(seed) \(wrong) after \(history.suffix(6))")
                    break
                }
            }
        }
        print("tour: \(failures.count) of \(seeds.count) broken")
        XCTAssertEqual(failures.prefix(6), [])
    }
}
