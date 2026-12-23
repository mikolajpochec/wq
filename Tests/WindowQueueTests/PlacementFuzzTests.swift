import XCTest
@testable import WindowQueue

/// Random windows, limits and preferences given to the two pieces that work out where windows go.
final class PlacementFuzzTests: XCTestCase {
    private var rounds: Int { ProcessInfo.processInfo.environment["ROUNDS"].flatMap(Int.init) ?? 300 }

    private func area(_ rng: inout SeededGenerator) -> CGRect {
        CGRect(x: CGFloat([0, -1920, 64].randomElement(using: &rng)!), y: CGFloat([0, -400, 25].randomElement(using: &rng)!),
               width: CGFloat.random(in: 700...3840, using: &rng).rounded(), height: CGFloat.random(in: 450...1600, using: &rng).rounded())
    }

    private func preference(_ rng: inout SeededGenerator) -> PreferredSize? {
        switch Int.random(in: 0..<8, using: &rng) {
        case 0: return .width(.random(in: 200...2500, using: &rng).rounded())
        case 1: return .height(.random(in: 200...1500, using: &rng).rounded())
        case 2: return .ratio(.random(in: 0.3...3, using: &rng))
        case 3: return PreferredSize(width: .random(in: 200...2500, using: &rng), height: .random(in: 200...1500, using: &rng))
        default: return nil
        }
    }

    private func limits(_ rng: inout SeededGenerator) -> SizeLimits {
        switch Int.random(in: 0..<8, using: &rng) {
        case 0: return .fixed(CGSize(width: .random(in: 100...1200, using: &rng), height: .random(in: 100...900, using: &rng)))
        case 1: return SizeLimits(min: CGSize(width: .random(in: 100...900, using: &rng), height: .random(in: 100...700, using: &rng)))
        case 2: return SizeLimits(max: CGSize(width: .random(in: 300...1500, using: &rng), height: .random(in: 300...1000, using: &rng)))
        case 3: return SizeLimits(min: CGSize(width: 100, height: 150), aspect: .random(in: 0.4...2, using: &rng),
                                  chrome: .random(in: 0...60, using: &rng))
        default: return .none
        }
    }

    private func isSound(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) && rect.width >= 1 && rect.height >= 1
    }

    func testDeclutter() {
        var failures: [String] = [], slowest = 0.0
        for seed in 0..<rounds {
            var rng = SeededGenerator(seed: UInt64(seed))
            let area = area(&rng), gap = [0, 2, 8, 20].randomElement(using: &rng)! as CGFloat
            let count = Int.random(in: 1...12, using: &rng)
            var preferred: [PreferredSize?] = []
            let frames = (0..<count).map { _ -> CGRect in
                let wish = preference(&rng)
                preferred.append(wish)
                let frame = CGRect(x: area.minX + .random(in: -300...area.width, using: &rng),
                                   y: area.minY + .random(in: -300...area.height, using: &rng),
                                   width: .random(in: 60...area.width * 1.3, using: &rng),
                                   height: .random(in: 40...area.height * 1.3, using: &rng))
                return wish?.applied(to: frame, in: area) ?? frame
            }
            let began = Date()
            let out = Declutter.arrange(frames, in: area, gap: gap, preferred: preferred)
            slowest = max(slowest, -began.timeIntervalSinceNow)
            var wrong: [String] = []
            if out.contains(where: { !isSound($0) }) { wrong.append("unsound") }
            if Declutter.overlaps(out) { wrong.append("overlaps") }
            if out.contains(where: { !area.insetBy(dx: -1, dy: -1).contains($0) }) { wrong.append("outside") }
            // Windows it has just put in place stay there the next time.
            let again = Declutter.arrange(out, in: area, gap: gap, preferred: preferred)
            if !zip(out, again).allSatisfy({ $0.insetBy(dx: -0.01, dy: -0.01).contains($1) }) { wrong.append("not settled") }
            if !wrong.isEmpty { failures.append("seed \(seed) x\(count) \(wrong)") }
        }
        print("declutter: \(failures.count) of \(rounds), slowest \(Int(slowest * 1000)) ms")
        XCTAssertEqual(failures, [])
    }

    /// Whether the minimums fit as one row, one column, a grid of equal cells, or (for the counts
    /// that are searched in full) rows filled in order.
    private func fitsSimply(_ least: [CGSize], in area: CGRect, gap: CGFloat) -> Bool {
        let count = least.count
        let widest = least.map(\.width).max()!, highest = least.map(\.height).max()!
        for columns in 1...count {
            let rows = (count + columns - 1) / columns
            if CGFloat(columns) * (widest + gap) - gap <= area.width, CGFloat(rows) * (highest + gap) - gap <= area.height { return true }
            guard count <= 8 || columns == 1 || columns == count else { continue }
            let lines = stride(from: 0, to: count, by: columns).map { least[$0..<min($0 + columns, count)] }
            let width = lines.map { $0.reduce(-gap) { $0 + $1.width + gap } }.max()!
            let height = lines.reduce(-gap) { $0 + $1.map(\.height).max()! + gap }
            if width <= area.width, height <= area.height { return true }
        }
        return false
    }

    func testDeclutterWithMinimums() {
        var failures: [String] = [], slowest = 0.0, possible = 0
        for seed in 0..<rounds {
            var rng = SeededGenerator(seed: UInt64(seed) &+ 2_000_000)
            let area = area(&rng), gap = [0, 2, 8, 20].randomElement(using: &rng)! as CGFloat
            let count = Int.random(in: 1...12, using: &rng)
            // Smaller ones for bigger crowds, so that a good share of the rounds can be solved.
            let share = 1.6 / CGFloat(count).squareRoot()
            var limits: [SizeLimits] = []
            var preferred: [PreferredSize?] = []
            let frames = (0..<count).map { _ -> CGRect in
                let least = CGSize(width: .random(in: 0.1...1, using: &rng) * min(area.width * share, area.width),
                                   height: .random(in: 0.1...1, using: &rng) * min(area.height * share, area.height))
                let isFixed = Int.random(in: 0..<6, using: &rng) == 0
                let limit = isFixed ? SizeLimits.fixed(least) : Bool.random(using: &rng) ? SizeLimits(min: least) : .none
                limits.append(limit)
                let wish = isFixed ? nil : preference(&rng)
                preferred.append(wish)
                let frame = CGRect(x: area.minX + .random(in: -300...area.width, using: &rng),
                                   y: area.minY + .random(in: -300...area.height, using: &rng),
                                   width: isFixed ? least.width : .random(in: limit.min.width + 60...area.width * 1.3, using: &rng),
                                   height: isFixed ? least.height : .random(in: limit.min.height + 40...area.height * 1.3, using: &rng))
                return wish?.applied(to: frame, in: area) ?? frame
            }
            let began = Date()
            let out = Declutter.arrange(frames, in: area, gap: gap, preferred: preferred, limits: limits)
            slowest = max(slowest, -began.timeIntervalSinceNow)
            var wrong: [String] = []
            if out.contains(where: { !isSound($0) }) { wrong.append("unsound") }
            if Declutter.overlaps(out) { wrong.append("overlaps") }
            if out.contains(where: { !area.insetBy(dx: -1, dy: -1).contains($0) }) { wrong.append("outside") }
            // A window with no known minimum still wants to be seen: 16 points or so.
            if fitsSimply(limits.map { CGSize(width: max($0.min.width, 16), height: max($0.min.height, 11)) }, in: area, gap: gap) {
                possible += 1
                for (index, frame) in out.enumerated()
                where frame.width < limits[index].min.width - 0.5 || frame.height < limits[index].min.height - 0.5 {
                    wrong.append("\(index) below its smallest")
                }
                let again = Declutter.arrange(out, in: area, gap: gap, preferred: preferred, limits: limits)
                if !zip(out, again).allSatisfy({ WindowTiler.matches($0, $1) }) { wrong.append("not settled") }
            }
            if !wrong.isEmpty { failures.append("seed \(seed) x\(count) \(wrong)") }
        }
        print("declutter with minimums: \(failures.count) of \(rounds), \(possible) possible, slowest \(Int(slowest * 1000)) ms")
        XCTAssertEqual(failures, [])
        XCTAssertGreaterThan(possible, rounds / 4)
    }

    func testTiling() {
        var failures: [String] = [], slowest = 0.0
        for seed in 0..<rounds {
            var rng = SeededGenerator(seed: UInt64(seed) &+ 1_000_000)
            let area = area(&rng), inset = [0, 1, 5].randomElement(using: &rng)! as CGFloat
            let count = Int.random(in: 1...8, using: &rng)
            let layouts = TileLayout.options(for: count).map(\.frames) + [[CGRect(x: 0, y: 0, width: 1, height: 1)]]
            let units = layouts.filter { $0.count == count }.randomElement(using: &rng)!
            let limits = (0..<count).map { _ in limits(&rng) }, preferred = (0..<count).map { _ in preference(&rng) }
            let holds = Bool.random(using: &rng)
            let began = Date()
            let plan = TileSolver.plan(units: units, limits: limits, in: area, inset: inset,
                                       holdOversized: holds, preferred: preferred)
            slowest = max(slowest, -began.timeIntervalSinceNow)
            var wrong: [String] = []
            if (plan.rooms + plan.frames).contains(where: { !isSound($0) }) { wrong.append("unsound") }
            // Windows that insist on several times the whole screen squeeze the others all the same.
            let demand = limits.map { max($0.min.width / area.width, $0.min.height / area.height) }.reduce(0, +)
            if demand < 1.5, plan.rooms.contains(where: { min($0.width, $0.height) < 15 }) { wrong.append("room of no use") }
            if Declutter.overlaps(plan.rooms) { wrong.append("rooms overlap") }
            if plan.rooms.contains(where: { !area.insetBy(dx: -1, dy: -1).contains($0) }) { wrong.append("room outside") }
            if plan.held.count >= count { wrong.append("all held") }
            for (index, frame) in plan.frames.enumerated() {
                let limit = limits[index]
                if frame.width < limit.min.width - 1 || frame.height < limit.min.height - 1 { wrong.append("\(index) below its smallest") }
                if frame.width > limit.max.width + 1 || frame.height > limit.max.height + 1 { wrong.append("\(index) above its largest") }
            }
            // With the ones that don't fit held out, the others lie clear of each other.
            if holds, count > 1 {
                let laid = plan.frames.indices.filter { !plan.held.contains($0) }.map { plan.frames[$0].insetBy(dx: 7, dy: 7) }
                if plan.held.count + 1 < count, Declutter.overlaps(laid) { wrong.append("windows overlap") }
            }
            if !wrong.isEmpty { failures.append("seed \(seed) x\(count) \(wrong)") }
        }
        print("tiling: \(failures.count) of \(rounds), slowest \(Int(slowest * 1000)) ms")
        XCTAssertEqual(failures, [])
    }
}
