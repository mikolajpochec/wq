import XCTest
@testable import WindowQueue

final class WindowSizeLimitsTests: XCTestCase {
    private let area = CGSize(width: 1000, height: 800)

    // Landings recorded from an AppKit window with `contentAspectRatio` 1:2 and a 32 pt title bar.
    func testInfersAspectRatio() throws {
        let limits = try XCTUnwrap(SizeLimits.infer(tiny: CGSize(width: 9, height: 50),
                                                    full: CGSize(width: 384, height: 800),
                                                    wide: CGSize(width: 184, height: 400),
                                                    tall: CGSize(width: 384, height: 800), area: area))
        XCTAssertEqual(try XCTUnwrap(limits.aspect), 0.5, accuracy: 0.001)
        XCTAssertEqual(limits.chrome, 32)
        XCTAssertEqual(limits.fitted(in: CGSize(width: 900, height: 432)), CGSize(width: 200, height: 432))
        XCTAssertEqual(limits.fitted(in: CGSize(width: 100, height: 800)), CGSize(width: 100, height: 232))
    }

    func testInfersMinimumAndMaximum() throws {
        let limits = try XCTUnwrap(SizeLimits.infer(tiny: CGSize(width: 400, height: 332),
                                                    full: CGSize(width: 700, height: 532),
                                                    wide: CGSize(width: 700, height: 400),
                                                    tall: CGSize(width: 500, height: 532), area: area))
        XCTAssertNil(limits.aspect)
        XCTAssertEqual(limits.min, CGSize(width: 400, height: 332))
        XCTAssertEqual(limits.max, CGSize(width: 700, height: 532))
    }

    func testMinimumOnlyLeavesMaximumOpen() throws {
        let limits = try XCTUnwrap(SizeLimits.infer(tiny: CGSize(width: 600, height: 200),
                                                    full: CGSize(width: 1000, height: 800),
                                                    wide: CGSize(width: 1000, height: 400),
                                                    tall: CGSize(width: 600, height: 800), area: area))
        XCTAssertNil(limits.aspect)
        XCTAssertEqual(limits.max.width, .infinity)
        XCTAssertEqual(limits.max.height, .infinity)
    }

    func testWindowThatNeverMovedTellsNothing() {
        let same = CGSize(width: 500, height: 500)
        XCTAssertNil(SizeLimits.infer(tiny: same, full: same, wide: same, tall: same, area: area))
    }

    func testColumnsGiveAFixedWindowsSpareRoomToTheOthers() {
        let units = (0..<3).map { CGRect(x: CGFloat($0) / 3, y: 0, width: 1.0 / 3, height: 1) }
        let limits: [SizeLimits] = [.none, .fixed(CGSize(width: 200, height: 300)), .none]
        let frames = TileSolver.frames(units: units, limits: limits,
                                       in: CGRect(x: 0, y: 0, width: 1200, height: 800), inset: 0)
        XCTAssertEqual(frames[1].size, CGSize(width: 200, height: 300))
        XCTAssertEqual(frames[1].minY, 250)
        XCTAssertEqual(frames[0], CGRect(x: 0, y: 0, width: 500, height: 800))
        XCTAssertEqual(frames[2], CGRect(x: 700, y: 0, width: 500, height: 800))
    }

    func testMinimumWidthTakesRoomFromNeighbours() {
        let units = [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)]
        var wide = SizeLimits.none
        wide.min = CGSize(width: 800, height: 0)
        let frames = TileSolver.frames(units: units, limits: [wide, .none],
                                       in: CGRect(x: 0, y: 0, width: 1200, height: 800), inset: 2)
        XCTAssertEqual(frames[0], CGRect(x: 2, y: 2, width: 800, height: 796))
        XCTAssertEqual(frames[1], CGRect(x: 806, y: 2, width: 392, height: 796))
    }

    func testAspectWindowInMainAndStackShrinksItsColumn() {
        let units = [CGRect(x: 0, y: 0, width: 0.5, height: 1),
                     CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]
        var simulator = SizeLimits.none
        simulator.aspect = 0.5
        simulator.chrome = 0
        let frames = TileSolver.frames(units: units, limits: [simulator, .none, .none],
                                       in: CGRect(x: 0, y: 0, width: 1600, height: 800), inset: 0)
        XCTAssertEqual(frames[0], CGRect(x: 0, y: 0, width: 400, height: 800))
        XCTAssertEqual(frames[1], CGRect(x: 400, y: 0, width: 1200, height: 400))
        XCTAssertEqual(frames[2], CGRect(x: 400, y: 400, width: 1200, height: 400))
    }

    func testMaximizeCentresAnAspectWindow() {
        var simulator = SizeLimits.none
        simulator.aspect = 0.5
        simulator.chrome = 28
        let frames = TileSolver.frames(units: [CGRect(x: 0, y: 0, width: 1, height: 1)], limits: [simulator],
                                       in: CGRect(x: 0, y: 0, width: 1600, height: 828), inset: 0)
        XCTAssertEqual(frames[0], CGRect(x: 600, y: 0, width: 400, height: 828))
    }

    func testShareStaysInProportionWithinLimits() {
        let sizes = TileSolver.share(900, ranges: [0...100, 0...CGFloat.infinity, 0...CGFloat.infinity],
                                     weights: [1, 1, 1])
        XCTAssertEqual(sizes[0], 100, accuracy: 0.01)
        XCTAssertEqual(sizes[1], 400, accuracy: 0.01)
        XCTAssertEqual(sizes[2], 400, accuracy: 0.01)
    }

    private let halves = [CGRect(x: 0, y: 0, width: 0.5, height: 1), CGRect(x: 0.5, y: 0, width: 0.5, height: 1)]

    func testNeighbourShrinksBeforeAnyoneIsHeld() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let limits = [SizeLimits(min: CGSize(width: 700, height: 300)), .none]
        let plan = TileSolver.plan(units: halves, limits: limits, in: area, inset: 0, holdOversized: true)
        XCTAssertTrue(plan.held.isEmpty)
        XCTAssertEqual(plan.frames[0].width, 700)
        XCTAssertEqual(plan.frames[1].width, 300)
    }

    func testWindowTooBigEvenForAShrunkNeighbourIsHeld() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let limits = [SizeLimits(min: CGSize(width: 700, height: 300)), SizeLimits(min: CGSize(width: 500, height: 300))]
        let plan = TileSolver.plan(units: halves, limits: limits, in: area, inset: 0, holdOversized: true)
        XCTAssertEqual(plan.held, [0])
        // The other gets its full share; the held one keeps its minimum, over its room, inside the area.
        XCTAssertEqual(plan.rooms[1].width, 500)
        XCTAssertEqual(plan.frames[1].width, 500)
        XCTAssertEqual(plan.frames[0].size, CGSize(width: 700, height: 800))
        XCTAssertEqual(plan.frames[0].minX, 0)
        XCTAssertEqual(plan.rooms[0].width, 500)
    }

    func testOneWindowAlwaysStaysIn() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let big = SizeLimits.fixed(CGSize(width: 900, height: 700))
        let plan = TileSolver.plan(units: halves, limits: [big, big], in: area, inset: 0, holdOversized: true)
        XCTAssertEqual(plan.held.count, 1)
        let none = TileSolver.plan(units: halves, limits: [big, big], in: area, inset: 0, holdOversized: false)
        XCTAssertTrue(none.held.isEmpty)
    }

    func testLearnsMinimumAndMaximumFromALanding() {
        let limits = SizeLimits.none.learning(asked: CGSize(width: 400, height: 900), landed: CGSize(width: 600, height: 700))
        XCTAssertEqual(limits.min, CGSize(width: 600, height: 0))
        XCTAssertEqual(limits.max, CGSize(width: CGFloat.infinity, height: 700))
        XCTAssertEqual(limits.learning(asked: CGSize(width: 601, height: 699), landed: CGSize(width: 600, height: 700)), limits)
    }

    /// Eight rows on a low screen, some of which need more than the whole of it. Every window stays
    /// in sight, those that need nothing in particular too.
    func testNoWindowVanishesWhenOthersNeedMoreThanThereIs() {
        let needs: [CGFloat] = [390, 0, 0, 193, 150, 835, 0, 150]
        let parts = TileSolver.share(469, ranges: needs.map { $0...10_000 }, weights: needs.map { _ in 1 })
        XCTAssertEqual(parts.reduce(0, +), 469, accuracy: 0.01)
        let even = 469.0 / 8
        for part in parts { XCTAssertGreaterThanOrEqual(part, even * 0.6 - 0.01) }
        XCTAssertEqual(parts.max(), parts[5], "the one that needs the most still gets the most")
        XCTAssertGreaterThan(parts[0], parts[3])
    }
}
