import XCTest
@testable import WindowQueue

/// Tiled windows sent into macOS fullscreen and back at any moment, with drags in between. The
/// layout stands, every window comes back to its place, and the others never move meanwhile.
final class FullscreenVisitFuzzTests: XCTestCase {
    func testVisits() {
        let rounds = ProcessInfo.processInfo.environment["ROUNDS"].flatMap(UInt64.init) ?? 300
        for seed in 1...rounds { if let fault = run(seed) { XCTFail("seed \(seed): \(fault)") } }
    }

    private func run(_ seed: UInt64) -> String? {
        var rng = SeededGenerator(seed: seed)
        let count = Int.random(in: 2...5, using: &rng)
        let layout = TileLayout.options(for: count).randomElement(using: &rng)!
        let desk = SimDesktop(gap: [0, 4, 10, 20].randomElement(using: &rng)!)
        desk.notificationDelay = Double.random(in: 0...0.2, using: &rng)
        desk.tile(layout: layout, settle: Bool.random(using: &rng))
        var log = ["\(layout.name) x\(count) gap \(desk.gap)"]
        func frames() -> [CGWindowID: NSRect] { desk.windows.mapValues(\.frame) }
        // As in the app, notices are the tiler's own until things have settled.
        func notify(_ id: CGWindowID) {
            if desk.clock > desk.settledAt { desk.tracker.frameChanged(id) } else { desk.tracker.noteVisit(id) }
        }
        for _ in 0..<5 {
            let id = CGWindowID(Int.random(in: 1...count, using: &rng))
            if Bool.random(using: &rng) {
                let before = frames()
                let clicked = Bool.random(using: &rng)
                let stay = Double.random(in: 0.1...4, using: &rng)
                log.append("visit \(id) clicked \(clicked) for \(stay)")
                desk.pressedAt = NSPoint(x: before[id]!.minX + 20, y: before[id]!.maxY - 10)
                if clicked { desk.mouse = true; desk.advance(0.05); desk.mouse = false }
                desk.fullscreen = [id]
                desk.windows[id]?.frame = NSRect(x: 0, y: 0, width: 1800, height: 1140)
                notify(id)
                desk.advance(stay)
                if Bool.random(using: &rng) {
                    desk.mouse = true; notify(id); desk.advance(0.05); desk.mouse = false
                }
                for (other, frame) in before where other != id && desk.f(other) != frame {
                    return "\(other) moved during the visit, \(log)"
                }
                desk.fullscreen = []
                if Bool.random(using: &rng) {
                    desk.windows[id]?.frame = NSRect(x: 100, y: 90, width: 1500, height: 900)
                    notify(id)
                    desk.advance(0.3)
                }
                desk.windows[id]?.frame = before[id]!
                notify(id)
                desk.advance(3)
                if frames() != before { return "not as before, \(log)" }
            } else {
                let frame = desk.f(id), width = frame.width
                guard frame.maxX < desk.area.maxX - 20, width > 350 else { continue }
                log.append("drag \(id)")
                desk.drag(id, [.right], through: [-20, -60, -120])
                desk.advance(3)
            }
            if !desk.isTiled { return "layout gone, \(log)" }
            let overlaps = desk.overlaps(tolerance: 2)
            if !overlaps.isEmpty { return "\(overlaps), \(log)" }
        }
        return nil
    }
}
