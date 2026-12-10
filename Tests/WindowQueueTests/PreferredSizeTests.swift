import XCTest
@testable import WindowQueue

final class PreferredSizeTests: XCTestCase {
    private let area = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    private func columns(_ count: Int) -> [CGRect] {
        TileLayout.options(for: count).first { $0.kind == "Columns" }!.frames
    }
    private func tile(_ units: [CGRect], _ preferred: [PreferredSize?], limits: [SizeLimits]? = nil,
                      inset: CGFloat = 0) -> [CGRect] {
        TileSolver.frames(units: units, limits: limits ?? units.map { _ in .none }, in: area, inset: inset,
                          preferred: preferred)
    }

    // MARK: - The size itself

    func testParsing() {
        XCTAssertEqual(PreferredSize.parse("1200", as: .width), .width(1200))
        XCTAssertEqual(PreferredSize.parse(" 900 pt ", as: .height), .height(900))
        XCTAssertEqual(PreferredSize.parse("16:9", as: .ratio), .ratio(16.0 / 9))
        XCTAssertEqual(PreferredSize.parse("4 / 3", as: .ratio), .ratio(4.0 / 3))
        XCTAssertEqual(PreferredSize.parse("1,5", as: .ratio), .ratio(1.5))
        for bad in ["", "abc", "0", "-5", "nan", "inf", "50", "99999"] {
            XCTAssertNil(PreferredSize.parse(bad, as: .width), bad)
        }
        for bad in ["", "16:", "16:0", "0:9", "1:2:3", "1000:1", "nan"] {
            XCTAssertNil(PreferredSize.parse(bad, as: .ratio), bad)
        }
    }

    func testResizingAFreeWindowChangesOnlyWhatItMust() {
        let size = CGSize(width: 800, height: 600), room = area.size
        XCTAssertEqual(PreferredSize.width(1200).applied(to: size, within: room), CGSize(width: 1200, height: 600))
        XCTAssertEqual(PreferredSize.height(900).applied(to: size, within: room), CGSize(width: 800, height: 900))
        XCTAssertEqual(PreferredSize.width(3000).applied(to: size, within: room), CGSize(width: 1600, height: 600))
        XCTAssertEqual(PreferredSize.ratio(1).applied(to: size, within: room), CGSize(width: 800, height: 800))
        XCTAssertEqual(PreferredSize.ratio(0.5).applied(to: size, within: room), CGSize(width: 500, height: 1000))
    }

    func testTheCurrentSizeTakenAsPreferredChangesNothing() {
        let size = CGSize(width: 1234, height: 567)
        XCTAssertEqual(PreferredSize.measured(.width, of: size), .width(1234))
        XCTAssertEqual(PreferredSize.measured(.height, of: size), .height(567))
        for kind in PreferredSize.Kind.allCases {
            let preferred = PreferredSize.measured(kind, of: size)
            let same = preferred.applied(to: size, within: area.size)
            XCTAssertEqual(same.width, size.width, accuracy: 0.01)
            XCTAssertEqual(same.height, size.height, accuracy: 0.01)
            XCTAssertTrue(preferred.isMet(by: size))
            XCTAssertFalse(preferred.isMet(by: CGSize(width: 900, height: 800)))
        }
    }

    // MARK: - Tiling

    func testColumnTakesThePreferredWidthAndTheOthersShareTheRest() {
        let frames = tile(columns(3), [nil, .width(1000), nil])
        XCTAssertEqual(frames.map(\.width), [320, 960, 320], "as near 1000 as leaves the others usable")
        XCTAssertEqual(tile(columns(3), [nil, .width(700), nil]).map(\.width), [450, 700, 450])
    }

    func testPreferredWidthCountsWithoutTheGaps() {
        XCTAssertEqual(tile(columns(2), [.width(1000), nil], inset: 5)[0].width, 1000)
    }

    func testNarrowColumnGivesRoomAway() {
        XCTAssertEqual(tile(columns(2), [.width(500), nil]).map(\.width), [500, 1100])
    }

    func testPreferencesThatDoNotFitTogetherShrinkAlike() {
        XCTAssertEqual(tile(columns(2), [.width(1500), .width(1500)]).map(\.width), [800, 800])
        let frames = tile(columns(2), [.width(1500), .width(750)])
        XCTAssertEqual(frames[0].width / frames[1].width, 2, accuracy: 0.05)
        XCTAssertEqual(frames[0].width + frames[1].width, 1600)
    }

    func testPreferredHeightMovesRowsAndCentresInAColumn() {
        let rows = TileLayout.options(for: 2).first { $0.kind == "Rows" }!.frames
        XCTAssertEqual(tile(rows, [.height(700), nil]).map(\.height), [700, 300])
        XCTAssertEqual(tile(columns(2), [.height(700), nil])[0], CGRect(x: 0, y: 150, width: 800, height: 700))
    }

    func testPreferredRatioIsKeptInsideTheCell() {
        let frame = tile(columns(2), [.ratio(1), nil])[0]
        XCTAssertEqual(frame.size, CGSize(width: 800, height: 800))
        // A tall one needs less width, so its neighbour gets it.
        XCTAssertEqual(tile(columns(2), [.ratio(0.5), nil]).map(\.width), [500, 1100])
    }

    func testPreferenceInAGridKeepsItsColumnsInLine() {
        let grid = TileLayout.options(for: 4).first { $0.name == "Grid" }!.frames
        XCTAssertEqual(tile(grid, [.width(1000), nil, nil, nil]).map(\.width), [1000, 600, 1000, 600])
    }

    func testAWindowsOwnLimitsWin() {
        let stubborn = SizeLimits(min: CGSize(width: 900, height: 0))
        XCTAssertEqual(tile(columns(2), [.width(1200), nil], limits: [.none, stubborn]).map(\.width), [700, 900])
        XCTAssertEqual(tile(columns(2), [.width(600), nil], limits: [stubborn, .none]).map(\.width), [900, 700])
        let simulator = SizeLimits(aspect: 0.5)
        let phone = tile(columns(2), [.width(400), nil], limits: [simulator, .none])[0]
        XCTAssertEqual(phone.size, CGSize(width: 400, height: 800))
    }

    func testHardMinimumIsNotSqueezedForAPreference() {
        let wide = SizeLimits(min: CGSize(width: 1500, height: 0))
        let frames = tile(columns(2), [nil, .width(800)], limits: [wide, .none])
        XCTAssertGreaterThanOrEqual(frames[0].width, 1500)
    }

    func testAPreferenceNeverPutsAWindowBehindAPlaceholder() {
        let plan = TileSolver.plan(units: columns(2), limits: [.none, .none], in: area, inset: 0,
                                   holdOversized: true, preferred: [.width(3000), .width(3000)])
        XCTAssertTrue(plan.held.isEmpty)
    }

    func testNoPreferenceChangesNothing() {
        let limits: [SizeLimits] = [SizeLimits(min: CGSize(width: 900, height: 0)), .none, .none]
        XCTAssertEqual(tile(columns(3), [nil, nil, nil], limits: limits), tile(columns(3), [], limits: limits))
    }

    // MARK: - Declutter

    func testDeclutterShrinksTheOtherWindowFirst() {
        let frames = [CGRect(x: 0, y: 0, width: 1100, height: 1000), CGRect(x: 0, y: 0, width: 1600, height: 1000)]
        for order in [[0, 1], [1, 0]] {
            let preferred: [PreferredSize?] = [.width(1100), nil]
            let out = Declutter.arrange(order.map { frames[$0] }, in: area, gap: 0, preferred: order.map { preferred[$0] })
            XCTAssertFalse(Declutter.overlaps(out))
            XCTAssertEqual(out[order.firstIndex(of: 0)!].width, 1100, accuracy: 1)
        }
    }

    func testDeclutterKeepsARatioWhenItMustShrink() {
        let frames = [CGRect(x: 0, y: 0, width: 1000, height: 1000), area]
        let out = Declutter.arrange(frames, in: area, gap: 0, preferred: [.ratio(1), .width(1000)])
        XCTAssertFalse(Declutter.overlaps(out))
        XCTAssertEqual(out[0].width, out[0].height, accuracy: 1)
    }

    func testDeclutteringAgainChangesNothing() {
        let preferred: [PreferredSize?] = [.width(1400), nil]
        let once = Declutter.arrange([CGRect(x: 0, y: 0, width: 1400, height: 1000), area], in: area, gap: 8, preferred: preferred)
        var again = once
        again[0].size.width = 1400
        XCTAssertEqual(Declutter.arrange(again, in: area, gap: 8, preferred: preferred), once)
    }

    // MARK: - Remembering

    func testAppSizeSurvivesARestartAndAWindowsOwnWins() {
        let name = "PreferredSizeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let sizes = PreferredSizes(defaults: defaults)
        sizes.set(.ratio(1), forApp: "a", windows: [])
        sizes.set(.width(900), forWindow: 1, app: "a")
        XCTAssertEqual(sizes.size(for: 1, app: "a"), .width(900))
        XCTAssertEqual(sizes.size(for: 2, app: "a"), .ratio(1))
        XCTAssertNil(sizes.size(for: 2, app: "b"))
        XCTAssertNil(sizes.size(for: 2, app: nil))

        let later = PreferredSizes(defaults: defaults)
        XCTAssertEqual(later.size(for: 1, app: "a"), .ratio(1), "a window's own size goes with the window")

        sizes.set(nil, forWindow: 1, app: "a")
        XCTAssertNil(sizes.size(for: 1, app: "a"), "none for this window, whatever the app's is")
        sizes.set(.height(500), forApp: "a", windows: [1, 2])
        XCTAssertEqual(sizes.size(for: 1, app: "a"), .height(500), "a size for all the app's windows is for all of them")
        sizes.set(nil, forApp: "a", windows: [])
        XCTAssertNil(PreferredSizes(defaults: defaults).appSize("a"))
    }

    func testClosedWindowsAreForgotten() {
        let name = "PreferredSizeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let sizes = PreferredSizes(defaults: defaults)
        sizes.set(.width(900), forWindow: 1, app: nil)
        sizes.set(.width(800), forWindow: 2, app: nil)
        sizes.prune(keeping: [2])
        XCTAssertNil(sizes.size(for: 1, app: nil))
        XCTAssertEqual(sizes.size(for: 2, app: nil), .width(800))
    }
}
