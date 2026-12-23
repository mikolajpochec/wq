import XCTest
@testable import WindowQueue

final class StripAuditTests: XCTestCase {
    private func window(_ id: CGWindowID, _ title: String = "w") -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(id), appName: "App", bundleID: nil, title: title,
                      isMinimized: false, spaceID: 1)
    }

    /// The badge counts the windows behind the fullscreen one; grouped ones have a tile of their own.
    func testGroupedWindowsAreNotAlsoInTheStack() {
        let layout = StripLayout(windows: (1...6).map { window($0) }, prefs: Preferences(),
                                 collapsed: Set(1...6), groups: [4: 1, 5: 1, 6: 1])
        XCTAssertEqual(layout.hiddenWindows.map(\.id), [1, 2, 3])
    }

    func testAStackOfOneIsJustTheWindow() {
        let layout = StripLayout(windows: (1...3).map { window($0) }, prefs: Preferences(),
                                 collapsed: [1, 2, 3], groups: [2: 1, 3: 1])
        XCTAssertEqual(layout.hiddenWindows, [])
        XCTAssertEqual(layout.elements.compactMap(\.window?.id), [1])
    }

    func testTheAimPassesOverCoveredWindowsInsideAGroupToo() {
        let model = WindowQueueModel()
        model.currentSpaceID = 1
        model.reconcile(with: (1...5).map { window($0) })
        model.makeGroup([2, 3, 4])
        model.select(id: 3, announce: false)
        model.beginFocus(on: 3)
        model.beginAiming()
        XCTAssertEqual(model.aimInsideGroupID, 1)
        XCTAssertEqual(model.aimingID, 3)
        _ = model.moveAim(by: 1)
        XCTAssertEqual(model.aimingID, 3, "the others are behind it")
        _ = model.aimAll()
        XCTAssertEqual(model.aimedIDs, [3])
    }

    func testALabelIsNeverBlank() {
        XCTAssertEqual(WindowLabel.text(for: window(1, "🎉")), "🎉")
        XCTAssertEqual(WindowLabel.text(for: window(1, "***")), "***")
        XCTAssertEqual(WindowLabel.text(for: window(1, "(3) Inbox")), "(3) Inbox")
        XCTAssertEqual(WindowLabel.text(for: window(1, ".zshrc")), ".zshrc")
        XCTAssertEqual(WindowLabel.text(for: window(1, "● notes.txt")), "notes.txt")
        XCTAssertEqual(WindowLabel.text(for: window(1, "✳ Fix the build")), "Fix the build")
        XCTAssertEqual(WindowLabel.text(for: window(1, " ")), "App")
    }
}
