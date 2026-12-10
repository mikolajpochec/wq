import XCTest
@testable import WindowQueue

final class QuickMarkTests: XCTestCase {
    private func window(_ id: CGWindowID, app: String, title: String = "") -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: app, bundleID: "com.example.\(app)",
                      title: title, isMinimized: false, spaceID: 1)
    }

    func testWindowMarkGoesToItsWindow() {
        let windows = [window(1, app: "A"), window(2, app: "B")]
        let mark = QuickMark(kind: .window, window: windows[1])
        XCTAssertEqual(mark.target(in: windows, recent: [], current: 1), .window(2))
    }

    func testWindowMarkFindsTheWindowAgainByTitle() {
        let old = window(7, app: "A", title: "notes.md")
        let mark = QuickMark(kind: .window, window: old)
        let windows = [window(1, app: "A", title: "other"), window(9, app: "A", title: "notes.md")]
        XCTAssertEqual(mark.target(in: windows, recent: [1], current: nil), .window(9))
    }

    func testWindowMarkFallsBackToItsAppThenLaunches() {
        let mark = QuickMark(kind: .window, window: window(7, app: "A", title: "gone"))
        XCTAssertEqual(mark.target(in: [window(1, app: "A", title: "x")], recent: [], current: nil), .window(1))
        XCTAssertEqual(mark.target(in: [window(2, app: "B")], recent: [], current: nil),
                       .launch(bundleID: "com.example.A"))
    }

    func testAppMarkPicksTheMostRecentWindowThenWalksOn() {
        let windows = [window(1, app: "A"), window(2, app: "B"), window(3, app: "A"), window(4, app: "A")]
        let mark = QuickMark(kind: .app, window: windows[0])
        XCTAssertEqual(mark.target(in: windows, recent: [2, 3, 1], current: 2), .window(3))
        XCTAssertEqual(mark.target(in: windows, recent: [], current: 3), .window(4))
        XCTAssertEqual(mark.target(in: windows, recent: [], current: 4), .window(1))
    }

    func testMarksPersist() {
        let defaults = UserDefaults(suiteName: "QuickMarkTests")!
        defaults.removePersistentDomain(forName: "QuickMarkTests")
        let store = QuickMarkStore(defaults: defaults)
        store.set(QuickMark(kind: .app, window: window(1, app: "A")), keyCode: 0)
        XCTAssertEqual(QuickMarkStore(defaults: defaults).marks[0]?.appName, "A")
        XCTAssertEqual(store.keys(for: window(5, app: "A")), [0])
        defaults.removePersistentDomain(forName: "QuickMarkTests")
    }

    func testUnbindingFreesTheKeyForGood() {
        let defaults = UserDefaults(suiteName: "QuickMarkTests.unbind")!
        defaults.removePersistentDomain(forName: "QuickMarkTests.unbind")
        defer { defaults.removePersistentDomain(forName: "QuickMarkTests.unbind") }
        let store = QuickMarkStore(defaults: defaults)
        // Neither window is open: the store knows nothing of the queue.
        store.set(QuickMark(kind: .window, window: window(1, app: "A")), keyCode: 18)
        store.set(QuickMark(kind: .app, window: window(2, app: "B")), keyCode: 19)
        XCTAssertEqual(store.unbind(keyCode: 18)?.appName, "A")
        XCTAssertNil(store.unbind(keyCode: 18), "already free")
        XCTAssertEqual(QuickMarkStore(defaults: defaults).marks.keys.sorted(), [19])
    }

    func testDeleteAtAPromptStartsUnbinding() {
        let marks = [18: QuickMark(kind: .window, window: window(1, app: "A"))]
        XCTAssertEqual(QuickMarkPrompt.jump.answer(keyCode: 51, marks: marks), .startUnbinding)
        XCTAssertEqual(QuickMarkPrompt.bind.answer(keyCode: 51, marks: marks), .startUnbinding)
        XCTAssertEqual(QuickMarkPrompt.bind.answer(keyCode: 51, marks: [:]), .refused, "nothing to unbind")
    }

    func testOrdinaryKeysAnswerBindAndJump() {
        for prompt in [QuickMarkPrompt.bind, .jump] {
            XCTAssertEqual(prompt.answer(keyCode: 19, marks: [:]), .key(19))
            XCTAssertEqual(prompt.answer(keyCode: 53, marks: [:]), .cancel)
            XCTAssertEqual(prompt.answer(keyCode: 36, marks: [:]), .refused)
        }
    }

    func testOnlyBoundKeysCanBeUnbound() {
        let mark = QuickMark(kind: .window, window: window(1, app: "A"))
        XCTAssertEqual(QuickMarkPrompt.unbind.answer(keyCode: 18, marks: [18: mark]), .key(18))
        XCTAssertEqual(QuickMarkPrompt.unbind.answer(keyCode: 19, marks: [18: mark]), .refused)
        XCTAssertEqual(QuickMarkPrompt.unbind.answer(keyCode: 53, marks: [18: mark]), .cancel)
        // Delete could be bound before it meant unbinding; it has to come off too.
        XCTAssertEqual(QuickMarkPrompt.unbind.answer(keyCode: 51, marks: [51: mark]), .key(51))
        XCTAssertEqual(QuickMarkPrompt.unbind.answer(keyCode: 51, marks: [18: mark]), .refused)
    }
}
