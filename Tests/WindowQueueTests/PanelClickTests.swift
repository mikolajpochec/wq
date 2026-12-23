import XCTest
@testable import WindowQueue

final class PanelClickTests: XCTestCase {
    private let size = CGSize(width: 58, height: 42)

    func testLettingGoOverTheTileCounts() {
        XCTAssertTrue(PanelClick.counts(releasedAt: CGPoint(x: 10, y: 10), in: size))
        XCTAssertTrue(PanelClick.counts(releasedAt: .zero, in: size))
    }

    func testSlidingOffBeforeLettingGoTakesItBack() {
        XCTAssertFalse(PanelClick.counts(releasedAt: CGPoint(x: -20, y: 10), in: size))
        XCTAssertFalse(PanelClick.counts(releasedAt: CGPoint(x: 10, y: 60), in: size))
    }
}
