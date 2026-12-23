import AppKit
import XCTest
@testable import WindowQueue

final class SingleWindowMoverTests: XCTestCase {
    /// Stands in for macOS: where the windows are, and which ways of asking it goes along with.
    private final class World {
        var spaces: [CGWindowID: UInt64] = [:]
        var asked: [String] = []
        var paused: TimeInterval = 0
        /// Moves that take effect once this much time has been waited.
        var due: [(at: TimeInterval, id: CGWindowID, space: UInt64)] = []

        func way(_ name: String, moves: Set<CGWindowID>, after: TimeInterval = 0,
                 takes: @escaping (ManagedWindow, UInt64) -> Bool = { _, _ in true }) -> SingleWindowMover.Way {
            .init(name: name, takes: takes) { windows, target in
                self.asked.append("\(name) \(windows.map(\.id))")
                for window in windows where moves.contains(window.id) {
                    self.due.append((self.paused + after, window.id, target))
                }
                return nil
            }
        }

        func mover(_ ways: [SingleWindowMover.Way]) -> SingleWindowMover {
            SingleWindowMover(ways: ways, spaces: { ids in
                for move in self.due where move.at <= self.paused { self.spaces[move.id] = move.space }
                self.due.removeAll { $0.at <= self.paused }
                return self.spaces.filter { ids.contains($0.key) }
            }, pause: { self.paused += $0 })
        }
    }

    private func window(_ id: CGWindowID, space: UInt64? = 1) -> ManagedWindow {
        ManagedWindow(id: id, element: nil, pid: 1, appName: "A", bundleID: nil, title: "", isMinimized: false, spaceID: space)
    }

    func testTheFirstWayThatWorksIsTheOnlyOneAsked() {
        let world = World()
        world.spaces = [1: 1, 2: 1]
        var mover = world.mover([world.way("new", moves: [1, 2]), world.way("old", moves: [])])
        XCTAssertEqual(mover.move([window(1), window(2)], to: 5), [])
        XCTAssertEqual(world.asked, ["new [1, 2]"])
        XCTAssertLessThan(world.paused, 0.02, "it is done in a few milliseconds, so nothing should wait longer")
    }

    func testAWindowAlreadyThereIsNotAskedToMove() {
        let world = World()
        world.spaces = [1: 5, 2: 1]
        var mover = world.mover([world.way("new", moves: [2])])
        XCTAssertEqual(mover.move([window(1, space: 5), window(2)], to: 5), [])
        XCTAssertEqual(world.asked, ["new [2]"])
        XCTAssertEqual(mover.move([window(1, space: 5)], to: 5), [])
        XCTAssertEqual(world.asked, ["new [2]"])
    }

    func testWhatOneWayLeavesBehindTheNextIsAskedFor() {
        let world = World()
        world.spaces = [1: 1, 2: 1, 3: 1]
        var mover = world.mover([world.way("new", moves: [1]), world.way("old", moves: [2])])
        XCTAssertEqual(mover.move([window(1), window(2), window(3)], to: 5).map(\.id), [3])
        XCTAssertEqual(world.asked, ["new [1, 2, 3]", "old [2, 3]"])
    }

    func testASlowMoveIsWaitedFor() {
        let world = World()
        world.spaces = [1: 1]
        var mover = world.mover([world.way("new", moves: [1], after: 0.15), world.way("old", moves: [])])
        XCTAssertEqual(mover.move([window(1)], to: 5), [])
        XCTAssertEqual(world.asked, ["new [1]"])
    }

    /// macOS 27.3 turns the way that works before it down, and only waiting shows that.
    func testAWayMacOSKeepsRefusingIsNotWaitedForAgain() {
        let world = World()
        world.spaces = [1: 1]
        var mover = world.mover([world.way("new", moves: []), world.way("old", moves: [])])
        for _ in 0..<2 { XCTAssertEqual(mover.move([window(1)], to: 5).map(\.id), [1]) }
        XCTAssertLessThan(world.paused, 1.1)
        let before = world.paused
        XCTAssertEqual(mover.move([window(1)], to: 5).map(\.id), [1])
        XCTAssertEqual(world.paused, before)
        XCTAssertEqual(world.asked.count, 4)
    }

    /// A window in macOS fullscreen is on a space of its own, which it must not be torn out of.
    func testAWindowAWayIsNoUseForGoesToTheNext() {
        let world = World()
        world.spaces = [1: 99, 2: 1]
        var mover = world.mover([world.way("new", moves: [1, 2], takes: { window, _ in window.spaceID != 99 }), world.way("old", moves: [])])
        XCTAssertEqual(mover.move([window(1, space: 99), window(2)], to: 5).map(\.id), [1])
        XCTAssertEqual(world.asked, ["new [2]", "old [1]"])
        // Not having been asked, it has not been refused either.
        for _ in 0..<3 { _ = mover.move([window(1, space: 99)], to: 5) }
        world.asked = []
        XCTAssertEqual(mover.move([window(2, space: 5)], to: 1), [])
        XCTAssertEqual(world.asked, ["new [2]"])
    }

    /// It keeps its frame, so on another monitor's desktop it would lie where that monitor is not.
    func testTheDirectMoveIsForDesktopsOfOneMonitor() {
        func suits(_ from: UInt64?, _ to: UInt64) -> Bool {
            BridgedWindowMove.suits(from: from, to: to, desktops: [1, 2, 8, 9], sharingDisplay: to < 5 ? [1, 2] : [8, 9])
        }
        XCTAssertTrue(suits(1, 2))
        XCTAssertTrue(suits(9, 8))
        XCTAssertFalse(suits(1, 8))
        XCTAssertFalse(suits(99, 2), "macOS fullscreen")
        XCTAssertFalse(suits(nil, 2), "nobody knows which monitor it is on")
    }

    func testWithoutAnyWayEverythingIsLeft() {
        var mover = World().mover([])
        XCTAssertEqual(mover.move([window(1)], to: 5).map(\.id), [1])
    }

    /// The names macOS has for it today. Where they are gone the older ways take over.
    func testMacOSHasTheMoveItIsAskedFor() throws {
        try XCTSkipIf(NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") == nil, "not on this macOS")
        XCTAssertNotNil(BridgedWindowMove.way)
    }
}
