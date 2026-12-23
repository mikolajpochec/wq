import XCTest
@testable import WindowQueue

/// With aiming opened by the mouse there are action tiles beside the strip. The layout menu used to
/// go up right on top of them.
final class TilingMenuPlacementTests: XCTestCase {
    private let visible = NSRect(x: 0, y: 0, width: 1600, height: 1000)
    private let size = NSSize(width: 220, height: 300)

    private func menu(beside anchor: NSRect, _ side: StripSide, clearOf obstacle: NSRect?) -> NSRect {
        NSRect(origin: TilingMenuController.origin(for: size, beside: anchor, side: side, in: visible, clearOf: obstacle), size: size)
    }

    func testSitsBesideTheIconsWithNothingInTheWay() {
        let anchor = NSRect(x: 0, y: 400, width: 50, height: 100)
        XCTAssertEqual(menu(beside: anchor, .left, clearOf: nil).origin, NSPoint(x: 60, y: 300))
    }

    func testGoesPastTheActionTilesOnEverySide() {
        let cases: [(StripSide, NSRect, NSRect)] = [
            (.left, NSRect(x: 0, y: 400, width: 50, height: 100), NSRect(x: 60, y: 300, width: 70, height: 300)),
            (.right, NSRect(x: 1550, y: 400, width: 50, height: 100), NSRect(x: 1470, y: 300, width: 70, height: 300)),
            (.top, NSRect(x: 700, y: 950, width: 200, height: 50), NSRect(x: 650, y: 885, width: 300, height: 55)),
            (.bottom, NSRect(x: 700, y: 0, width: 200, height: 50), NSRect(x: 650, y: 60, width: 300, height: 55)),
        ]
        for (side, anchor, tiles) in cases {
            let frame = menu(beside: anchor, side, clearOf: tiles)
            XCTAssertFalse(frame.intersects(tiles), "\(side)")
            XCTAssertTrue(visible.contains(frame), "\(side)")
        }
    }

    func testTilesFurtherAlongTheStripAreNotInTheWay() {
        let anchor = NSRect(x: 0, y: 100, width: 50, height: 50)
        let tiles = NSRect(x: 60, y: 700, width: 70, height: 200)
        XCTAssertEqual(menu(beside: anchor, .left, clearOf: tiles), menu(beside: anchor, .left, clearOf: nil))
    }
}
