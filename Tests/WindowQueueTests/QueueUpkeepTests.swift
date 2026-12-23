import Combine
import XCTest
@testable import WindowQueue

/// What the queue remembers about a window has to survive the window being moved about in it.
final class QueueUpkeepTests: XCTestCase {
    private func window(_ id: CGWindowID, pid: pid_t = 1, app: String = "App", frame: CGRect? = nil) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: pid, appName: app, bundleID: "com.example.\(app)",
                      title: "w\(id)", isMinimized: false, spaceID: 10, frame: frame)
    }

    private func makeModel(_ windows: [ManagedWindow]) -> WindowQueueModel {
        let model = WindowQueueModel()
        model.spaceOrder = [10, 20]
        model.currentSpaceID = 10
        model.reconcile(with: windows)
        return model
    }

    /// Names, colours and sizes are pruned on every published queue, so a queue published halfway
    /// through a move, without the moved window, erased all it was marked with.
    private func assertNoWindowGoesMissing(in model: WindowQueueModel, line: UInt = #line, _ change: () -> Void) {
        let all = Set(model.windows.map(\.id))
        let before = model.windows.map(\.id)
        var published: [Set<CGWindowID>] = []
        let subscription = model.$windows.dropFirst().sink { published.append(Set($0.map(\.id))) }
        change()
        subscription.cancel()
        XCTAssertNotEqual(model.windows.map(\.id), before, "the move did nothing", line: line)
        for ids in published { XCTAssertEqual(ids, all, line: line) }
    }

    func testMovingAWindowAlongTheQueueNeverPublishesItWithoutTheWindow() {
        let model = makeModel([window(1), window(2), window(3), window(4)])
        assertNoWindowGoesMissing(in: model) { model.move(id: 1, toVisiblePosition: 2) }
        XCTAssertEqual(model.windows.map(\.id), [2, 3, 1, 4])
        assertNoWindowGoesMissing(in: model) { model.move(id: 4, toVisiblePosition: 0) }
        assertNoWindowGoesMissing(in: model) { model.move(id: 4, toVisiblePosition: 3) }
        XCTAssertEqual(model.windows.map(\.id), [2, 3, 1, 4])
    }

    func testFullscreenNeverPublishesTheQueueWithoutTheWindow() {
        let model = makeModel([window(1), window(2), window(3)])
        assertNoWindowGoesMissing(in: model) { model.beginFocus(on: 3) }
        XCTAssertEqual(model.windows.map(\.id), [3, 1, 2])
        assertNoWindowGoesMissing(in: model) { model.endFocus() }
        XCTAssertEqual(model.windows.map(\.id), [1, 2, 3])
    }

    func testANewFrameAloneIsTakenIn() {
        let old = CGRect(x: 0, y: 0, width: 500, height: 500), new = old.offsetBy(dx: 300, dy: 0)
        let model = makeModel([window(1, frame: old), window(2, frame: old)])
        model.reconcile(with: [window(1, frame: new), window(2, frame: old)])
        XCTAssertEqual(model.windows.first { $0.id == 1 }?.frame, new)
    }

    /// A tab is matched to the one it replaced by frame, which has to be the frame it had last.
    func testATabSwitchedAfterItsWindowMovedKeepsItsPlace() {
        let old = CGRect(x: 0, y: 0, width: 500, height: 500), new = old.offsetBy(dx: 300, dy: 0)
        let model = makeModel([window(1, frame: old), window(2, pid: 2, frame: old), window(3, pid: 3, frame: old)])
        model.reconcile(with: [window(1, frame: new), window(2, pid: 2, frame: old), window(3, pid: 3, frame: old)])
        model.reconcile(with: [window(9, frame: new), window(2, pid: 2, frame: old), window(3, pid: 3, frame: old)])
        XCTAssertEqual(model.windows.map(\.id), [9, 2, 3])
    }

    func testNothingIsPublishedWhenNothingChanged() {
        let frame = CGRect(x: 0, y: 0, width: 500, height: 500)
        let model = makeModel([window(1, frame: frame)])
        var count = 0
        let subscription = model.$windows.dropFirst().sink { _ in count += 1 }
        model.reconcile(with: [window(1, frame: frame)])
        subscription.cancel()
        XCTAssertEqual(count, 0)
    }

    func testFullscreenEndsInPlaceAfterTheNeighbourSwitchedTabs() {
        let a = CGRect(x: 0, y: 0, width: 500, height: 500), b = a.offsetBy(dx: 40, dy: 0)
        let model = makeModel([window(1, frame: a), window(2, pid: 2, frame: b), window(3, pid: 3, frame: b)])
        model.beginFocus(on: 3)
        model.reconcile(with: [window(3, pid: 3, frame: b), window(1, frame: a), window(8, pid: 2, frame: b)])
        model.endFocus()
        XCTAssertEqual(model.windows.map(\.id), [1, 8, 3])
    }

    func testMarksAndSizesFollowAWindowToItsNewID() {
        let marks = WindowMarks()
        marks.setName("Build", for: 1)
        marks.setTint(.red, for: 1)
        marks.renamed(1, to: 2)
        marks.prune(keeping: [2])
        XCTAssertEqual(marks.name(for: 2), "Build")
        XCTAssertEqual(marks.tint(for: 2), .red)
        XCTAssertNil(marks.name(for: 1))

        let defaults = UserDefaults(suiteName: "QueueUpkeepTests")!
        defer { defaults.removePersistentDomain(forName: "QueueUpkeepTests") }
        let sizes = PreferredSizes(defaults: defaults)
        sizes.set(PreferredSize(width: 900), forWindow: 1, app: "a")
        sizes.renamed(1, to: 2)
        sizes.prune(keeping: [2])
        XCTAssertEqual(sizes.size(for: 2, app: "a")?.width, 900)
        XCTAssertNil(sizes.size(for: 1, app: "a"))
    }

    /// Window ids start over after a restart, so the same number can be another app's window.
    func testAQuickMarkDoesNotTrustAnIDOfAnotherApp() {
        let mark = QuickMark(kind: .window, window: window(7, app: "Notes"))
        let windows = [window(7, app: "Mail"), window(3, app: "Notes")]
        XCTAssertEqual(mark.target(in: windows, recent: [], current: nil), .window(3))
    }

    // MARK: Closing

    func testClosingTheSelectedWindowHandsOverToANeighbour() {
        let model = makeModel([window(1), window(2), window(3)])
        model.select(id: 2, announce: false)
        XCTAssertTrue([1, 3].contains(model.successor(closing: 2)?.id ?? 0))
    }

    func testClosingAWindowNotInUseHandsNothingOver() {
        let model = makeModel([window(1), window(2), window(3)])
        model.select(id: 1, announce: false)
        XCTAssertNil(model.successor(closing: 3))
    }

    func testAWindowClosingAlongIsNoSuccessor() {
        let model = makeModel([window(1), window(2), window(3)])
        model.select(id: 2, announce: false)
        XCTAssertEqual(model.successor(closing: 2, along: [3])?.id, 1)
        XCTAssertEqual(model.successor(closing: 2, along: [1])?.id, 3)
        XCTAssertNil(model.successor(closing: 2, along: [1, 3]))
    }
}
