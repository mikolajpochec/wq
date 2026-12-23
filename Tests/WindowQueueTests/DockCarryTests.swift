import XCTest
@testable import WindowQueue

/// The Dock carrying a window along to another desktop.
final class DockCarryTests: XCTestCase {
    /// A pretend Dock with a clock of its own. Desktop 10 is on show, window 1 is on it.
    private final class Dock {
        var log: [String] = []
        var shown: UInt64 = 10
        var spaces: [CGWindowID: UInt64] = [1: 10]
        var buttonDown = false, calledOff = false, hasShortcut = true, arrives = true, carries = true
        private var holding: CGWindowID?
        private var queue: [(at: TimeInterval, act: () -> Void)] = []
        private(set) var now: TimeInterval = 0

        lazy var carry = DockCarry(
            send: { [unowned self] message, id in
                log.append("\(message) \(id)")
                holding = message == .begin ? id : nil
            },
            goTo: { [unowned self] target in
                guard hasShortcut else { return false }
                log.append("go \(target)")
                guard arrives else { return true }
                later(0.28) { [unowned self] in
                    shown = target
                    if carries, let holding { spaces[holding] = target }
                }
                return true
            },
            isShowing: { [unowned self] in shown == $0 },
            spaceOf: { [unowned self] in spaces[$0] },
            isButtonDown: { [unowned self] in buttonDown },
            isCalledOff: { [unowned self] in calledOff },
            later: { [unowned self] in later($0, $1) })

        func later(_ delay: TimeInterval, _ act: @escaping () -> Void) { queue.append((now + delay, act)) }

        func run() {
            while let next = queue.indices.min(by: { queue[$0].at < queue[$1].at }) {
                let item = queue.remove(at: next)
                now = item.at
                item.act()
            }
        }

        func move() -> [Bool] {
            var results: [Bool] = []
            carry.carry(1, to: 20) { results.append($0) }
            run()
            return results
        }
    }

    func testHoldsTheWindowOnlyWhileTheDesktopChanges() {
        let dock = Dock()
        XCTAssertTrue(dock.carry.canCarry(to: 20))
        XCTAssertEqual(dock.move(), [true])
        // Whatever an earlier run left in the Dock's hand is let go first.
        XCTAssertEqual(dock.log, ["end 0", "begin 1", "go 20", "end 1"])
        XCTAssertEqual(dock.spaces[1], 20)
        XCTAssertNil(dock.carry.held)
        XCTAssertLessThan(dock.now, 0.6)
    }

    func testLetsGoWhenTheDesktopNeverComes() {
        let dock = Dock()
        dock.arrives = false
        XCTAssertEqual(dock.move(), [false])
        XCTAssertEqual(dock.log.last, "end 1")
        XCTAssertNil(dock.carry.held)
        XCTAssertLessThan(dock.now, 2)
    }

    func testLetsGoWithoutAWayToTheDesktop() {
        let dock = Dock()
        dock.hasShortcut = false
        XCTAssertEqual(dock.move(), [false])
        XCTAssertEqual(dock.log, ["end 0", "begin 1", "end 1"])
    }

    /// Neither says anything about the Dock, so neither counts as its refusal.
    func testOnlyAWindowLeftBehindCountsAsARefusal() {
        let dock = Dock()
        dock.arrives = false
        for _ in 0..<3 { _ = dock.move() }
        dock.hasShortcut = false
        for _ in 0..<3 { _ = dock.move() }
        XCTAssertTrue(dock.carry.canCarry(to: 20))
        dock.hasShortcut = true
        dock.arrives = true
        dock.carries = false
        for _ in 0..<2 {
            dock.shown = 10
            XCTAssertEqual(dock.move(), [false])
        }
        dock.shown = 10
        XCTAssertFalse(dock.carry.canCarry(to: 20), "refused twice, not tried again")
    }

    /// The Dock carries only when it changes the desktop, and a button held is the user's own drag.
    func testStaysOutOfTheWay() {
        let dock = Dock()
        XCTAssertFalse(dock.carry.canCarry(to: 10), "already on show")
        dock.buttonDown = true
        XCTAssertFalse(dock.carry.canCarry(to: 20))
        XCTAssertEqual(dock.move(), [false])
        XCTAssertEqual(dock.log, [])
        let missing = DockCarry(send: nil, goTo: { _ in true }, isShowing: { _ in false }, spaceOf: { _ in nil },
                                isButtonDown: { false }, isCalledOff: { false }, later: { _, act in act() })
        XCTAssertFalse(missing.canCarry(to: 20), "a macOS without the call")
    }

    /// Or the window would come along to wherever the user goes instead.
    func testGoingElsewhereLetsGoAtOnce() {
        let dock = Dock()
        dock.arrives = false
        dock.later(0.1) { dock.calledOff = true }
        XCTAssertEqual(dock.move(), [false])
        XCTAssertEqual(dock.log.last, "end 1")
        XCTAssertLessThan(dock.now, 0.2)
        dock.log = []
        XCTAssertEqual(dock.move(), [false])
        XCTAssertFalse(dock.log.contains("go 20"), "called off before the desktop was asked for")
    }

    func testQuittingOnTheWayLetsGo() {
        let dock = Dock()
        dock.carry.carry(1, to: 20) { _ in }
        XCTAssertEqual(dock.carry.held, 1)
        XCTAssertFalse(dock.carry.canCarry(to: 30), "one at a time")
        dock.carry.release()
        XCTAssertNil(dock.carry.held)
        XCTAssertEqual(dock.log.last, "end 1")
        dock.carry.release()
        XCTAssertEqual(dock.log.last, "end 0", "and at launch, for what a killed run left behind")
    }
}
