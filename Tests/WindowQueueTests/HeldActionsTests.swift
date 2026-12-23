import XCTest
@testable import WindowQueue

/// Shortcuts pressed while a desktop slides in, on pretend desktops with a clock of their own.
final class HeldActionsTests: XCTestCase {
    private final class World {
        var windows: [(id: CGWindowID, space: UInt64)] = [(1, 10), (2, 20), (3, 20), (4, 20), (5, 30), (6, 30)]
        var selected: CGWindowID? = 1
        var apps: [CGWindowID: pid_t] = [:]
        var picks = 0
        /// The window macOS picks itself after a close.
        var macOSPicks: CGWindowID?
        var shown: UInt64 = 10
        var destination: UInt64?, carryTarget: UInt64?, stepsTarget: UInt64?
        var log: [String] = []
        /// How long windows take to close, nil for one that asks to save first.
        var closing: [CGWindowID: TimeInterval?] = [:]
        private var queue: [(at: TimeInterval, act: () -> Void)] = []
        private(set) var now: TimeInterval = 0

        lazy var held = HeldActions(.init(
            destination: { [unowned self] in destination },
            carryTarget: { [unowned self] in carryTarget },
            isShowing: { [unowned self] in shown == $0 },
            stepsTarget: { [unowned self] in stepsTarget },
            arrive: { [unowned self] desktop, window in
                if let window { selected = window; return true }
                if let selected, space(selected) == desktop { return true }
                guard let there = windows.first(where: { $0.space == desktop }) else { return false }
                selected = there.id
                return true
            },
            selected: { [unowned self] in selected.map { ($0, apps[$0] ?? pid_t($0), space($0)) } },
            picks: { [unowned self] in picks },
            successor: { [unowned self] in successor },
            exists: { [unowned self] id in windows.contains { $0.id == id } },
            later: { [unowned self] in later($0, $1) }))

        func space(_ id: CGWindowID) -> UInt64? { windows.first { $0.id == id }?.space }
        var successor: CGWindowID? {
            guard let selected else { return nil }
            return windows.first { $0.id != selected && $0.space == space(selected) }?.id
        }

        func later(_ delay: TimeInterval, _ act: @escaping () -> Void) { queue.append((now + delay, act)) }

        func run() {
            while let next = queue.indices.min(by: { queue[$0].at < queue[$1].at }) {
                let item = queue.remove(at: next)
                now = item.at
                item.act()
                if now > 20 { return XCTFail("waits for ever") }
            }
        }

        func go(to space: UInt64, takes: TimeInterval = 0.4, fails: Bool = false) {
            destination = space
            later(takes) { [unowned self] in
                guard destination == space else { return }
                destination = nil
                if !fails { shown = space }
            }
        }

        func close() {
            if held.hold(closes: true, { [unowned self] in close() }) { return }
            guard let id = selected else { return }
            log.append("close \(id)")
            let next = successor
            guard let takes = closing[id] ?? 0.1 else { return }
            later(takes) { [unowned self] in
                windows.removeAll { $0.id == id }
                if selected == id { selected = macOSPicks ?? next }
            }
        }

        func label() {
            if held.hold({ [unowned self] in label() }) { return }
            log.append("label \(selected ?? 0)")
        }

        /// Steps on to a window, which can be on another desktop.
        func step(to id: CGWindowID) {
            if !held.isEmpty, held.hold({ [unowned self] in step(to: id) }) { return }
            selected = id
            if let there = space(id), there != shown { go(to: there) }
        }
    }

    func testNothingUnderWayLetsTheActionGoAhead() {
        let world = World()
        world.close()
        XCTAssertEqual(world.log, ["close 1"])
    }

    func testRunsOnTheWindowOfTheDesktopArrivedAt() {
        let world = World()
        world.go(to: 20)
        world.label(); world.close(); world.close(); world.label()
        world.run()
        XCTAssertEqual(world.log, ["label 2", "close 2", "close 3", "label 4"])
    }

    func testAJumpThatNeverLandsDropsThem() {
        let world = World()
        world.go(to: 20, fails: true)
        world.close()
        world.run()
        XCTAssertEqual(world.log, [])
    }

    /// The window carried is known to be there only when the carry is over.
    func testWaitsForACarryToEnd() {
        let world = World()
        world.carryTarget = 20
        world.go(to: 20)
        world.close()
        world.later(0.8) { [unowned world] in
            world.windows[0].space = 20
            world.carryTarget = nil
        }
        world.run()
        XCTAssertEqual(world.log, ["close 1"])
    }

    /// Several windows are carried one at a time, with trips back in between.
    func testATripBackForTheNextWindowIsPartOfTheCarry() {
        let world = World()
        world.carryTarget = 20
        world.go(to: 10)
        world.close()
        world.later(0.8) { [unowned world] in
            world.shown = 20
            world.windows[0].space = 20
            world.carryTarget = nil
        }
        world.run()
        XCTAssertEqual(world.log, ["close 1"])
    }

    /// The desktop never came, and the steps were taken where the user still is.
    func testStepsTakenWithoutArrivingMeanNoWindow() {
        let world = World()
        world.stepsTarget = 20
        world.go(to: 20, fails: true)
        world.close()
        world.later(0.5) { [unowned world] in
            world.stepsTarget = nil
            world.held.led(to: 1, arrived: false)
        }
        world.run()
        XCTAssertEqual(world.log, [])
    }

    /// In macOS fullscreen or on another monitor, so in view without a slide.
    func testStepsToAWindowInViewMeanThatWindow() {
        let world = World()
        world.windows.append((9, 99))
        world.stepsTarget = 20
        world.go(to: 20)
        world.close()
        world.later(0.5) { [unowned world] in
            world.stepsTarget = nil
            world.selected = 9
            world.held.led(to: 9, arrived: true)
        }
        world.run()
        XCTAssertEqual(world.log, ["close 9"])
    }

    func testGoingElsewhereWhileAWindowClosesEndsIt() {
        let world = World()
        world.closing[2] = 0.7
        world.go(to: 20)
        world.close(); world.close()
        world.later(0.55) { [unowned world] in world.go(to: 30, takes: 0.3) }
        world.later(0.9) { [unowned world] in world.selected = 5 }
        world.run()
        XCTAssertEqual(world.log, ["close 2"])
    }

    func testAWindowClickedWhileAnotherClosesIsNotClosed() {
        let world = World()
        world.closing[2] = 0.7
        world.go(to: 20)
        world.close(); world.close()
        world.later(0.6) { [unowned world] in world.selected = 4; world.picks += 1 }
        world.run()
        XCTAssertEqual(world.log, ["close 2"])
    }

    /// macOS gives the keyboard to the app's next window, and the selection follows it.
    func testTheAppsNextWindowCanTakeOver() {
        let world = World()
        world.apps = [2: 7, 4: 7]
        world.macOSPicks = 4
        world.go(to: 20)
        world.close(); world.close()
        world.run()
        XCTAssertEqual(world.log, ["close 2", "close 4"])
    }

    func testTheAppsWindowTheUserClickedIsNotClosed() {
        let world = World()
        world.apps = [2: 7, 4: 7]
        world.closing[2] = 0.7
        world.go(to: 20)
        world.close(); world.close()
        world.later(0.6) { [unowned world] in world.selected = 4; world.picks += 1 }
        world.run()
        XCTAssertEqual(world.log, ["close 2"])
    }

    /// Asking an app the slow way takes a second and a half.
    func testASlowCloseIsWaitedFor() {
        let world = World()
        world.closing[2] = 1.6
        world.go(to: 20)
        world.close(); world.close()
        world.run()
        XCTAssertEqual(world.log, ["close 2", "close 3"])
    }

    func testAWindowThatAsksToSaveKeepsTheRestFromRunning() {
        let world = World()
        world.closing[2] = .some(nil)
        world.go(to: 20)
        world.close(); world.close()
        world.run()
        XCTAssertEqual(world.log, ["close 2"])
        world.label()
        XCTAssertEqual(world.log.last, "label 2", "and nothing is held any more")
    }

    /// The save question is up on 20 when the user goes on to 30 and closes a window there.
    func testAClosePressedForAnotherDesktopMeanwhileStands() {
        let world = World()
        world.closing[2] = .some(nil)
        world.go(to: 20)
        world.close(); world.close()
        world.later(0.6) { [unowned world] in world.go(to: 30); world.close() }
        world.run()
        XCTAssertEqual(world.log, ["close 2", "close 5"])
    }

    /// Label, step, close, close, where the step leads on to another desktop. Both closes go along.
    func testAStepAmongThemTakesTheRestAlong() {
        let world = World()
        world.go(to: 20)
        world.label(); world.step(to: 5); world.close(); world.close()
        world.run()
        XCTAssertEqual(world.log, ["label 2", "close 5", "close 6"])
    }
}
