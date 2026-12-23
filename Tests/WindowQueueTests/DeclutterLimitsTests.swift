import XCTest
@testable import WindowQueue

/// Decluttering windows that do not take every size, and crowds that only fit as a grid.
final class DeclutterLimitsTests: XCTestCase {
    private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 870)
    private let besideStrip = CGRect(x: 52, y: 0, width: 1388, height: 870)

    private func least(_ width: CGFloat, _ height: CGFloat) -> SizeLimits {
        SizeLimits(min: CGSize(width: width, height: height))
    }

    private func assertSound(_ out: [CGRect], in area: CGRect, limits: [SizeLimits] = [],
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(Declutter.overlaps(out), "overlap in \(out)", file: file, line: line)
        for (index, frame) in out.enumerated() {
            XCTAssertTrue(area.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(frame) outside", file: file, line: line)
            guard let limit = limits[safe: index] else { continue }
            XCTAssertGreaterThanOrEqual(frame.width, limit.min.width - 0.5, "\(index) in \(out)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(frame.height, limit.min.height - 0.5, "\(index) in \(out)", file: file, line: line)
            XCTAssertLessThanOrEqual(frame.width, limit.max.width + 0.5, "\(index) in \(out)", file: file, line: line)
            XCTAssertLessThanOrEqual(frame.height, limit.max.height + 0.5, "\(index) in \(out)", file: file, line: line)
        }
    }

    // MARK: - Sizes windows accept

    func testAMinimumWidthIsKeptAndTheOtherWindowGivesWay() {
        for limits in [[least(800, 500), .none], [.none, least(800, 500)]] {
            let out = Declutter.arrange([laptop, laptop], in: laptop, gap: 4, limits: limits)
            assertSound(out, in: laptop, limits: limits)
        }
    }

    func testThreeAndFourWindowsOfMixedMinimums() {
        let cases: [[SizeLimits]] = [
            [least(800, 600), least(600, 400), least(600, 400)],
            [least(600, 400), least(800, 600), least(600, 400)],
            [least(900, 400), least(500, 300), least(900, 400)],
            [least(1000, 300), least(400, 500), least(1000, 500), least(400, 300)],
            [least(700, 500), least(700, 300), least(700, 300), least(700, 500)],
            [least(1300, 200), least(1300, 200), least(600, 400), least(700, 400)],
        ]
        for limits in cases {
            let out = Declutter.arrange(limits.map { _ in laptop }, in: laptop, gap: 4, limits: limits)
            assertSound(out, in: laptop, limits: limits)
        }
    }

    /// Cutting the windows in the order they stand in leaves the big one no room.
    func testWindowsChangePlacesWhereNothingElseFits() {
        let limits = [least(600, 400), least(800, 860), least(600, 400)]
        let frames = [CGRect(x: 0, y: 0, width: 600, height: 860), CGRect(x: 300, y: 0, width: 800, height: 860),
                      CGRect(x: 800, y: 0, width: 640, height: 860)]
        assertSound(Declutter.arrange(frames, in: laptop, gap: 4, limits: limits), in: laptop, limits: limits)
    }

    func testAFixedSizeWindowKeepsItsSize() {
        let limits: [SizeLimits] = [.fixed(CGSize(width: 900, height: 600)), .none, .none]
        let frames = [CGRect(x: 270, y: 100, width: 900, height: 600), laptop, laptop]
        let out = Declutter.arrange(frames, in: laptop, gap: 4, limits: limits)
        assertSound(out, in: laptop, limits: limits)
        XCTAssertEqual(out[0].size, CGSize(width: 900, height: 600))
    }

    func testNoWindowIsAskedForMoreThanItsLargestSize() {
        let limits = [SizeLimits(max: CGSize(width: 500, height: 400)), .none]
        let out = Declutter.arrange([laptop, laptop], in: laptop, gap: 4, limits: limits)
        assertSound(out, in: laptop, limits: limits)
        assertSound(Declutter.arrange([laptop], in: laptop, limits: [limits[0]]), in: laptop, limits: [limits[0]])
    }

    func testAKnownMinimumCountsEvenWithNothingInTheWay() {
        let out = Declutter.arrange([CGRect(x: 1200, y: 700, width: 200, height: 100)], in: laptop, limits: [least(500, 400)])
        assertSound(out, in: laptop, limits: [least(500, 400)])
    }

    func testMinimumsThatCannotFitShrinkAlikeInsideTheArea() {
        let limits = [least(1000, 800), least(1000, 800), least(1000, 800)]
        let out = Declutter.arrange([laptop, laptop, laptop], in: laptop, gap: 4, limits: limits)
        assertSound(out, in: laptop)
        for frame in out { XCTAssertGreaterThan(min(frame.width / 320, frame.height / 220), 1, "\(out)") }
        let huge = [least(3000, 2000), .none]
        assertSound(Declutter.arrange([laptop, laptop], in: laptop, gap: 4, limits: huge), in: laptop)
    }

    // MARK: - Placing real windows

    func testAWindowBiggerThanItsCellIsKeptInsideTheArea() {
        let cell = CGRect(x: 722, y: 0, width: 718, height: 870)
        XCTAssertEqual(Declutter.kept(cell, limits: least(1000, 300), in: laptop), CGRect(x: 440, y: 0, width: 1000, height: 870))
        XCTAssertEqual(Declutter.kept(cell, limits: .none, in: laptop), cell)
    }

    /// Windows that land no smaller than they can, as AppKit has it.
    private func settle(_ frames: [CGRect], real: [SizeLimits], area: CGRect) -> (frames: [CGRect], placings: Int) {
        var now = frames, placings = 0, known = real.map { _ in SizeLimits.none }
        Declutter.settle(frames, starts: frames, in: area, gap: 4, limits: known, place: { index, asked in
            placings += 1
            now[index] = CGRect(origin: asked.origin, size: CGSize(width: max(asked.width, real[index].min.width),
                                                                  height: max(asked.height, real[index].min.height)))
            return now[index]
        }, learn: { index, asked, landed in
            let limits = known[index].learning(asked: asked, landed: landed)
            defer { known[index] = limits }
            return limits == known[index] ? nil : limits
        })
        return (now, placings)
    }

    func testARefusedSizeIsLearntAndTheArrangementMadeAgain() {
        let real = [least(800, 300), .none]
        let out = settle([laptop, laptop], real: real, area: laptop)
        assertSound(out.frames, in: laptop, limits: real)
        XCTAssertLessThanOrEqual(out.placings, 4)
    }

    /// Finding out what a window accepts resizes it, so it is put in place again whatever came of it.
    func testAWindowIsPlacedAgainAfterBeingProbed() {
        var now = [laptop, laptop]
        var probes = 0
        Declutter.settle(now, starts: now, in: laptop, gap: 4, limits: [.none, .none], place: { index, asked in
            now[index] = CGRect(origin: asked.origin, size: CGSize(width: max(asked.width, index == 0 ? 800 : 0), height: asked.height))
            return now[index]
        }, learn: { index, _, _ in
            probes += 1
            now[index].size = CGSize(width: 800, height: 435)
            return self.least(800, 600)
        })
        XCTAssertEqual(probes, 1)
        XCTAssertEqual(now[0].size, CGSize(width: 800, height: 870))
        assertSound(now, in: laptop)
    }

    func testLearningStopsWhenNothingCanFitAndNoWindowHangsOff() {
        let real = [least(1000, 800), least(1000, 800), least(1000, 800)]
        let out = settle([laptop, laptop, laptop], real: real, area: laptop)
        for frame in out.frames { XCTAssertTrue(laptop.contains(frame), "\(frame)") }
        XCTAssertLessThanOrEqual(out.placings, 12)
    }

    func testWindowsInTheClearAreNotTouched() {
        let frames = [CGRect(x: 0, y: 0, width: 600, height: 500), CGRect(x: 700, y: 0, width: 600, height: 500)]
        XCTAssertEqual(settle(frames, real: [.none, .none], area: laptop).placings, 0)
    }

    // MARK: - Crowds

    func testSixMaximizedWindowsBecomeThreeByTwo() {
        let out = Declutter.arrange(Array(repeating: besideStrip, count: 6), in: besideStrip, gap: 4)
        assertSound(out, in: besideStrip)
        for frame in out {
            XCTAssertEqual(frame.width, 460, accuracy: 30, "\(out)")
            XCTAssertEqual(frame.height, 433, accuracy: 30, "\(out)")
        }
    }

    func testCrowdsOfMaximizedWindowsAreNoSlivers() {
        for count in 5...12 {
            let out = Declutter.arrange(Array(repeating: besideStrip, count: count), in: besideStrip, gap: 4)
            assertSound(out, in: besideStrip, limits: Array(repeating: least(320, 214), count: count))
            if count == 5 { assertSound(out, in: besideStrip, limits: Array(repeating: least(320, 220), count: 5)) }
        }
    }

    // MARK: - Which windows take part

    private func window(_ id: CGWindowID, space: UInt64?, minimized: Bool = false) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "A", bundleID: nil, title: "\(id)",
                      isMinimized: minimized, spaceID: space)
    }

    func testWindowsInNativeFullscreenAreLeftOut() {
        let windows = [window(1, space: 10), window(2, space: 99), window(3, space: nil), window(4, space: 11),
                       window(5, space: 10, minimized: true), window(6, space: 10)]
        let shown: Set<CGWindowID> = [1, 2, 3, 4, 5]
        XCTAssertEqual(Declutter.candidates(windows, onScreen: shown, spaceOrder: [10, 11]).map(\.id), [1, 3, 4])
        XCTAssertEqual(Declutter.candidates(windows, onScreen: shown, spaceOrder: []).map(\.id), [1, 2, 3, 4],
                       "with no workspaces known there is nothing to tell by")
    }

    // MARK: - The size to start from

    func testATiledWindowInFullscreenStartsFromItsPreferredSizeOrItsCell() {
        let cell = CGRect(x: 0, y: 0, width: 718, height: 870)
        XCTAssertEqual(Declutter.start(laptop, preferred: nil, isTiled: true, cell: cell, in: laptop), cell)
        XCTAssertEqual(Declutter.start(laptop, preferred: .width(900), isTiled: true, cell: cell, in: laptop).size,
                       CGSize(width: 900, height: 870))
        XCTAssertEqual(Declutter.start(laptop, preferred: PreferredSize(width: 900, height: 500), isTiled: true, cell: cell, in: laptop).size,
                       CGSize(width: 900, height: 500))
    }

    func testOtherWindowsStartAsBefore() {
        let frame = CGRect(x: 100, y: 100, width: 700, height: 500)
        XCTAssertEqual(Declutter.start(frame, preferred: .width(900), isTiled: true, cell: nil, in: laptop), frame,
                       "its layout gave it what it could")
        XCTAssertEqual(Declutter.start(frame, preferred: .width(900), isTiled: false, cell: nil, in: laptop).width, 900)
        XCTAssertEqual(Declutter.start(frame, preferred: nil, isTiled: false, cell: nil, in: laptop), frame)
    }
}
