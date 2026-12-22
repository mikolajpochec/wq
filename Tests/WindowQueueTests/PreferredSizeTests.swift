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
            XCTAssertTrue(preferred.isMet(kind, by: size))
            XCTAssertFalse(preferred.isMet(kind, by: CGSize(width: 900, height: 800)))
            for other in PreferredSize.Kind.allCases where other != kind {
                XCTAssertFalse(preferred.isMet(other, by: size), "only what is set")
            }
        }
    }

    // MARK: - Together

    func testWidthAndHeightAddUpInEitherOrder() {
        let both = PreferredSize(width: 700, height: 600)
        XCTAssertEqual(PreferredSize.width(700).adding(.height(600)), both)
        XCTAssertEqual(PreferredSize.height(600).adding(.width(700)), both)
        XCTAssertEqual(both.adding(.width(900)), PreferredSize(width: 900, height: 600), "a new width replaces only the width")
        XCTAssertEqual(both.label, "700 × 600")
        XCTAssertEqual(both.removing(.width), .height(600))
        XCTAssertNil(PreferredSize.height(600).removing(.height), "nothing left")
    }

    func testRatioAddsUpWithOneSideAndWithBothWhenTheyAgree() {
        XCTAssertEqual(PreferredSize.width(800).adding(.ratio(2)), PreferredSize(width: 800, ratio: 2))
        XCTAssertEqual(PreferredSize.width(800).adding(.ratio(2)).label, "800 wide, 2.00")
        XCTAssertEqual(PreferredSize(width: 800, height: 400).adding(.ratio(2)), PreferredSize(width: 800, height: 400, ratio: 2))
    }

    func testOfThreeThatCannotAllBeTheNewestWins() {
        XCTAssertEqual(PreferredSize(width: 800, height: 600).adding(.ratio(2)), PreferredSize(width: 800, ratio: 2),
                       "the width and the new ratio say the height")
        XCTAssertEqual(PreferredSize(width: 800, ratio: 2).adding(.height(600)), PreferredSize(width: 800, height: 600))
        XCTAssertEqual(PreferredSize(height: 600, ratio: 2).adding(.width(800)), PreferredSize(width: 800, height: 600))
    }

    func testPickingFromTheMenu() {
        let size = CGSize(width: 700, height: 600)
        typealias Choice = PreferredSize.Choice
        let wide = Choice.current(.width).applied(to: nil, measured: size)
        XCTAssertEqual(wide, .width(700))
        let both = Choice.current(.height).applied(to: wide, measured: size)
        XCTAssertEqual(both, PreferredSize(width: 700, height: 600))
        XCTAssertEqual(Choice.without(.width).applied(to: both, measured: size), .height(600))
        XCTAssertNil(Choice.without(.width).applied(to: wide, measured: size))
        XCTAssertEqual(Choice.with(.ratio(1)).applied(to: wide, measured: size), PreferredSize(width: 700, ratio: 1))
        XCTAssertNil(Choice.clear.applied(to: both, measured: size))
        XCTAssertEqual(Choice.current(.height).applied(to: wide, measured: nil), wide, "nothing to read, nothing lost")
    }

    func testAFreeWindowGetsAllOfIt() {
        let start = CGSize(width: 300, height: 300)
        XCTAssertEqual(PreferredSize(width: 700, height: 600).applied(to: start, within: area.size), CGSize(width: 700, height: 600))
        XCTAssertEqual(PreferredSize(width: 800, ratio: 2).applied(to: start, within: area.size), CGSize(width: 800, height: 400))
        XCTAssertEqual(PreferredSize(height: 400, ratio: 2).applied(to: start, within: area.size), CGSize(width: 800, height: 400))
        XCTAssertEqual(PreferredSize(width: 3200, height: 1600, ratio: 2).applied(to: start, within: area.size),
                       CGSize(width: 1600, height: 800), "too big: smaller in the same shape")
    }

    func testTilingAimsForWidthAndHeightTogether() {
        let frames = tile(columns(2), [PreferredSize(width: 1000, height: 700), nil])
        XCTAssertEqual(frames, [CGRect(x: 0, y: 0, width: 1000, height: 1000), CGRect(x: 1000, y: 0, width: 600, height: 1000)],
                       "the height has nobody to give the rest to")
        let rows = TileLayout.options(for: 2).first { $0.kind == "Rows" }!.frames
        XCTAssertEqual(tile(rows, [PreferredSize(width: 1000, height: 700), nil])[0].size, CGSize(width: 1600, height: 700))
    }

    func testTilingAimsForASideAndARatioTogether() {
        XCTAssertEqual(tile(columns(2), [PreferredSize(width: 1000, ratio: 2), nil]).map(\.size),
                       [CGSize(width: 1000, height: 1000), CGSize(width: 600, height: 1000)])
        XCTAssertEqual(tile(columns(2), [PreferredSize(height: 500, ratio: 2), nil])[0].size, CGSize(width: 1000, height: 1000))
    }

    func testDeclutterKeepsWidthAndHeightTogether() {
        let frames = [CGRect(x: 0, y: 0, width: 1000, height: 700), area]
        let out = Declutter.arrange(frames, in: area, gap: 0, preferred: [PreferredSize(width: 1000, height: 700), nil])
        XCTAssertFalse(Declutter.overlaps(out))
        XCTAssertEqual(out[0].size, CGSize(width: 1000, height: 700))
    }

    /// Piles where the cheapest cuts would take from the height to disturb the others less.
    func testDeclutterGivesUpNeitherSideWhileTheOtherWindowsCanMakeRoom() {
        let area = CGRect(x: 0, y: 0, width: 2560, height: 1600)
        let size = PreferredSize(width: 1051, height: 991)
        let piles = [
            [CGRect(x: 650, y: 390, width: 1051, height: 991), CGRect(x: 135, y: 34, width: 1879, height: 841),
             CGRect(x: 816, y: 741, width: 918, height: 819)],
            [CGRect(x: 967, y: 109, width: 1051, height: 991), CGRect(x: 874, y: 29, width: 1302, height: 1266), area, area, area],
        ]
        for pile in piles {
            let out = Declutter.arrange(pile, in: area, gap: 8, preferred: pile.indices.map { $0 == 0 ? size : nil })
            XCTAssertFalse(Declutter.overlaps(out))
            XCTAssertEqual(out[0].width, 1051, accuracy: 1)
            XCTAssertEqual(out[0].height, 991, accuracy: 1)
        }
    }

    // MARK: - The menu

    func testPickingTheCurrentSizeAgainKeepsIt() {
        let size = CGSize(width: 1051, height: 991)
        let both = PreferredSize(width: 1051, height: 991)
        let items = PreferredSize.menu(for: both, measured: size).joined()
        for key in ["w", "h"] {
            let item = items.first { $0.key == key }
            XCTAssertEqual(item?.ticked, true)
            XCTAssertEqual(item?.choice.applied(to: both, measured: size), both)
        }
        let wide = items.first { $0.title.hasPrefix("Current Width") }
        XCTAssertEqual(wide?.title, "Current Width (1051)")
    }

    func testEachMeasureIsTakenOffByItsOwnItem() {
        let both = PreferredSize(width: 1051, height: 991)
        let size = CGSize(width: 400, height: 300)
        let removals = PreferredSize.menu(for: both, measured: size).joined().filter { $0.title.hasPrefix("Remove") }
        XCTAssertEqual(removals.map(\.title), ["Remove Width (1051)", "Remove Height (991)"])
        XCTAssertEqual(removals.map { $0.choice.applied(to: both, measured: size) }, [.height(991), .width(1051)])
        XCTAssertFalse(PreferredSize.menu(for: .width(1051), measured: size).joined().contains { $0.title.hasPrefix("Remove") },
                       "No Preferred Size does that")
    }

    func testBothSurviveARestart() {
        let name = "PreferredSizeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let both = PreferredSize(width: 700, height: 600)
        PreferredSizes(defaults: defaults).set(both, forApp: "a", windows: [])
        XCTAssertEqual(PreferredSizes(defaults: defaults).appSize("a"), both)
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

    func testPreferredHeightMovesRowsAndLeavesAColumnFull() {
        let rows = TileLayout.options(for: 2).first { $0.kind == "Rows" }!.frames
        XCTAssertEqual(tile(rows, [.height(700), nil]).map(\.height), [700, 300])
        XCTAssertEqual(tile(columns(2), [.height(700), nil])[0], CGRect(x: 0, y: 0, width: 800, height: 1000))
    }

    func testPreferredRatioSetsTheWidthOfAColumn() {
        XCTAssertEqual(tile(columns(2), [.ratio(1), nil]).map(\.size), [CGSize(width: 1000, height: 1000), CGSize(width: 600, height: 1000)])
        XCTAssertEqual(tile(columns(2), [.ratio(0.5), nil]).map(\.width), [500, 1100])
    }

    func testWindowsThatAllPreferLessShareTheWholeAreaInProportion() {
        let same = PreferredSize(width: 400, height: 300)
        XCTAssertEqual(tile(columns(2), [same, same]), columns(2).map {
            CGRect(x: $0.minX * 1600, y: 0, width: 800, height: 1000)
        })
        XCTAssertEqual(tile(columns(2), [.width(400), .width(600)]).map(\.width), [640, 960])
        let rows = TileLayout.options(for: 2).first { $0.kind == "Rows" }!.frames
        XCTAssertEqual(tile(rows, [.height(300), .height(200)]).map(\.height), [600, 400])
        XCTAssertEqual(tile(columns(2), [.ratio(0.25), .ratio(0.75)]).map(\.width), [400, 1200])
    }

    func testRoomNobodyPrefersGoesToTheWindowsThatCanGrow() {
        let small = SizeLimits(max: CGSize(width: 500, height: 1000))
        XCTAssertEqual(tile(columns(2), [.width(400), .width(400)], limits: [small, .none]).map(\.width), [500, 1100])
    }

    /// Whatever the windows prefer, a layout of windows that take any size leaves no hole.
    func testTilingCoversTheWholeAreaWhateverIsPreferred() {
        let wishes: [PreferredSize?] = [nil, .width(300), .width(1500), .height(250), .height(900), .ratio(0.3), .ratio(1), .ratio(3),
                                        PreferredSize(width: 500, height: 400), PreferredSize(width: 900, ratio: 2)]
        for count in 2...6 {
            for layout in TileLayout.options(for: count) {
                for start in wishes.indices {
                    for step in 0..<wishes.count {
                        let preferred = (0..<count).map { wishes[(start + $0 * step) % wishes.count] }
                        let frames = tile(layout.frames, preferred)
                        let covered = frames.map { $0.width * $0.height }.reduce(0, +)
                        XCTAssertEqual(covered, area.width * area.height, accuracy: 1, "\(layout.name) \(preferred)")
                        XCTAssertFalse(Declutter.overlaps(frames), "\(layout.name) \(preferred)")
                        XCTAssertTrue(frames.allSatisfy(area.contains), "\(layout.name) \(preferred)")
                    }
                }
            }
        }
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
