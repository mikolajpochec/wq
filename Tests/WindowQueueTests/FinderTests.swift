import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class FinderTests: XCTestCase {
    private func window(_ id: CGWindowID, _ title: String) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid_t(id), appName: "App", bundleID: nil, title: title,
                      isMinimized: false, spaceID: nil)
    }

    private func settle() {
        let turn = expectation(description: "a turn of the run loop")
        DispatchQueue.main.async { DispatchQueue.main.async { turn.fulfill() } }
        wait(for: [turn], timeout: 2)
    }

    func testTheHighlightStaysOnItsWindowWhenTheQueueChanges() {
        let model = WindowQueueModel()
        let all = [window(1, "one"), window(2, "two"), window(3, "three")]
        model.reconcile(with: all)
        let state = SearchState(model: model)
        state.moveHighlight(by: 1)
        XCTAssertEqual(state.highlightedWindow?.id, 2)

        var redrawn = false
        let watch = state.objectWillChange.sink { _ in redrawn = true }
        model.reconcile(with: [all[1], all[2]])
        settle()
        XCTAssertTrue(redrawn, "the list on screen shows the window that is gone")
        XCTAssertEqual(state.results.map(\.id), [2, 3])
        XCTAssertEqual(state.highlightedWindow?.id, 2)

        // Its window gone, the highlight takes the one that moved into its place.
        model.reconcile(with: [all[2]])
        settle()
        XCTAssertEqual(state.highlightedWindow?.id, 3)
        watch.cancel()
    }

    func testTypingStartsAgainFromTheBestMatch() {
        let model = WindowQueueModel()
        model.reconcile(with: [window(1, "one"), window(2, "two"), window(3, "three")])
        let state = SearchState(model: model)
        state.moveHighlight(by: 2)
        state.query = "two"
        XCTAssertEqual(state.results.map(\.id), [2])
        XCTAssertEqual(state.highlighted, 0)
        state.query = "nothing like it"
        XCTAssertNil(state.highlightedWindow)
    }

    func testShiftTabGoesBackUp() {
        let combo = KeyCombo(keyCode: kVK_Space, modifiers: UInt32(optionKey))
        XCTAssertEqual(SearchController.meaning(ofKey: kVK_Tab, flags: [], combo: combo), .down)
        XCTAssertEqual(SearchController.meaning(ofKey: kVK_Tab, flags: .maskShift, combo: combo), .up)
    }

    func testAccentsNeedNotBeTyped() {
        XCTAssertNotNil(FuzzyMatch.score("zrodlo", in: "Źródło danych"))
        XCTAssertNotNil(FuzzyMatch.score("źródło", in: "Źródło danych"))
        XCTAssertNotNil(FuzzyMatch.score("cafe", in: "Café menu"))
        XCTAssertNil(FuzzyMatch.score("zrodlo", in: "Zupa"))
    }

    func testTheUpperFunctionKeysHaveNames() {
        XCTAssertEqual(KeyCombo.keyName(for: UInt32(kVK_F13)), "F13")
        XCTAssertEqual(KeyCombo.keyName(for: UInt32(kVK_F19)), "F19")
    }
}
