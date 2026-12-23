import XCTest
@testable import WindowQueue

final class StripLayoutTests: XCTestCase {
    private func window(_ id: CGWindowID) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "A", bundleID: nil,
                      title: "w\(id)", isMinimized: false, spaceID: 10)
    }

    private var prefs: Preferences {
        var prefs = Preferences()
        prefs.showSpaceBadge = false
        return prefs
    }

    /// A group's tile is drawn a row long, so entries after it must not be pushed further down.
    func testGroupTakesOneRow() {
        let windows = [1, 2, 3].map(window)
        let layout = StripLayout(windows: windows, prefs: prefs, groups: [1: 7, 2: 7])
        let row = StripMetrics.rowHeight(prefs: prefs)
        XCTAssertEqual(layout.topOffset(ofWindowAt: 2), StripMetrics.padding + row + StripMetrics.spacing)
    }

    /// A group whose members are not neighbours in the queue is still one entry: aiming it and the
    /// window after it is one run covering exactly the two tiles.
    func testSpansFollowEntriesNotQueuePositions() {
        let windows = [1, 2, 3, 4].map(window)
        let layout = StripLayout(windows: windows, prefs: prefs, groups: [1: 7, 3: 7])
        let row = StripMetrics.rowHeight(prefs: prefs)
        // Entries: group(1, 3), 2, 4. Aim the group and window 2.
        let spans = layout.spans(ofWindowsAt: [0, 2, 1])
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans[0].start, StripMetrics.padding)
        XCTAssertEqual(spans[0].length, row * 2 + StripMetrics.spacing)
        // The group and window 4 are not neighbours on the strip.
        XCTAssertEqual(layout.spans(ofWindowsAt: [0, 3]).count, 2)
    }

    /// The collapsed stack is as long as the cards it shows.
    func testHiddenStackLengthFollowsCards() {
        let windows = [1, 2, 3].map(window)
        let layout = StripLayout(windows: windows, prefs: prefs, collapsed: [1, 2])
        let stack = StripMetrics.rowHeight(prefs: prefs) + StripMetrics.stackStep
        XCTAssertEqual(layout.spans(ofWindowsAt: [0]).first?.length, stack)
        XCTAssertEqual(layout.topOffset(ofWindowAt: 2), StripMetrics.padding + stack + StripMetrics.spacing)
    }

    // MARK: - Which icon a point is on

    /// While aiming the strip is drawn grown, so the third icon is further along than its layout
    /// says. A middle click there must close that window, not its neighbour.
    func testAPointOnAGrownStripFindsTheIconDrawnThere() {
        let windows = (1...6).map { window(CGWindowID($0)) }
        let layout = StripLayout(windows: windows, prefs: prefs)
        for fraction in [0, 0.5, 1] as [CGFloat] {
            let start: CGFloat = 200
            let anchor = start + layout.totalHeight * fraction
            for index in windows.indices {
                let drawn = anchor + (start + layout.centreOffset(ofWindowAt: index) - anchor) * 1.4
                let offset = layout.offset(atPanelPoint: drawn, start: start, scale: 1.4, fraction: fraction)
                XCTAssertEqual(layout.windowIndex(atOffsetFromTop: offset), index, "aligned to \(fraction)")
            }
        }
    }

    func testAPointOnAStripAtItsOwnSizeIsTakenAsItIs() {
        let layout = StripLayout(windows: [window(1)], prefs: prefs)
        XCTAssertEqual(layout.offset(atPanelPoint: 130, start: 100, scale: 1, fraction: 0.5), 30)
    }

    func testAShortStripIsPlacedByItsAlignment() {
        let starts = [0, 0.5, 1].map { StripLayout.start(inPanel: 500, content: 100, leading: 10, trailing: 10, fraction: $0) }
        XCTAssertEqual(starts, [10, 200, 390])
    }

    /// Too long for the screen, the strip hangs over the end it is not aligned to, or over both.
    func testAStripLongerThanItsPanelHangsOverByItsAlignment() {
        let starts = [0, 0.5, 1].map { StripLayout.start(inPanel: 300, content: 400, leading: 0, trailing: 0, fraction: $0) }
        XCTAssertEqual(starts, [0, -50, -100])
    }

    func testAPointOnAGrownGroupStripFindsTheRowDrawnThere() {
        let row = StripMetrics.rowHeight(prefs: prefs)
        for scale in [1, 1.4] as [CGFloat] {
            for index in 0..<6 {
                let centre = StripMetrics.padding + CGFloat(index) * (row + StripMetrics.spacing) + row / 2
                XCTAssertEqual(StripLayout.groupRow(atPanelPoint: centre * scale, scale: scale, prefs: prefs), index)
            }
        }
        XCTAssertNil(StripLayout.groupRow(atPanelPoint: 0, scale: 1.4, prefs: prefs))
    }
}
