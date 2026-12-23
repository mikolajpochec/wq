import CoreGraphics
import Foundation

/// Runs what was asked of the selected window while a desktop was sliding in, once it is there, on the
/// window in use there. After a close, the rest waits for the window that takes over from the closed one.
final class HeldActions {
    /// What it needs to know of the world, and does to it.
    struct Surroundings {
        /// Where a slide is on its way to, nil once it is over or given up.
        var destination: () -> UInt64?
        /// Where windows are being carried to, one by one, with the user going along.
        var carryTarget: () -> UInt64?
        var isShowing: (UInt64) -> Bool
        /// The desktop cycle steps still held wait for. They were asked for first.
        var stepsTarget: () -> UInt64?
        /// Selects the window meant (or, with nil, the one in use on the desktop); false with none.
        var arrive: (_ desktop: UInt64, _ window: CGWindowID?) -> Bool
        var selected: () -> (id: CGWindowID, pid: pid_t, space: UInt64?)?
        /// Counts what the user has picked, by a click or a shortcut.
        var picks: () -> Int
        /// The window that takes over once the selected one has closed.
        var successor: () -> CGWindowID?
        var exists: (CGWindowID) -> Bool
        var later: (TimeInterval, @escaping () -> Void) -> Void
    }

    private let around: Surroundings
    private var held = HeldForArrival<() -> Void>()

    init(_ surroundings: Surroundings) { around = surroundings }

    var isEmpty: Bool { held.isEmpty }

    /// Where the user is on the way to.
    var heading: UInt64? { around.carryTarget() ?? around.destination() }

    /// - Returns: false with nothing to wait for, so the action can go ahead.
    func hold(closes: Bool = false, _ act: @escaping () -> Void) -> Bool {
        guard let target = heading ?? (isRunning ? nil : held.target ?? around.stepsTarget()) else { return false }
        if held.hold(act, until: target, closes: closes) { wait() }
        return true
    }

    /// Cycle steps asked for before the actions have led to this window.
    /// - Parameter arrived: whether the desktop they waited for came.
    func led(to window: CGWindowID, arrived: Bool) {
        if arrived || heading != nil { held.led(to: window, destination: heading) }
    }

    private var isRunning = false
    private static let pause: TimeInterval = 0.05
    /// Longer than `WindowCloser` goes on trying.
    private static let closeLimit: TimeInterval = 2

    private func wait() {
        around.later(Self.pause) { [weak self] in
            guard let self, let target = held.target else { return }
            if around.stepsTarget() != nil { return wait() }
            switch held.step(destination: heading, isShowing: around.isShowing) {
            case .wait:
                wait()
            case .drop:
                Diagnostics.note("held actions dropped: never got to \(target)")
                _ = held.take()
            case .run:
                guard around.arrive(target, held.window) else {
                    _ = held.take()
                    return
                }
                run()
            }
        }
    }

    private func run() {
        while let target = held.target, let next = held.takeFirst() {
            let before = around.selected()
            let successor = next.closes ? around.successor() : nil
            isRunning = true
            next.item()
            isRunning = false
            guard !held.isEmpty else { return }
            // It led to another desktop, and the rest is meant for the window there.
            if let heading {
                held.retarget(heading)
                return wait()
            }
            if next.closes, let before {
                return waitForClose(of: before, successor: successor, on: target, picks: around.picks(), left: Self.closeLimit)
            }
        }
    }

    private func waitForClose(of closed: (id: CGWindowID, pid: pid_t, space: UInt64?), successor: CGWindowID?,
                              on target: UInt64, picks: Int, left: TimeInterval) {
        around.later(Self.pause) { [weak self] in
            guard let self, !held.isEmpty else { return }
            // The user has gone on, and what is held now was asked for over there.
            guard held.target == target else { return wait() }
            let isElsewhere = heading.map { $0 != target } ?? false
            if !isElsewhere, around.exists(closed.id), left > 0 {
                return waitForClose(of: closed, successor: successor, on: target, picks: picks, left: left - Self.pause)
            }
            // It stayed, asking about changes to save, say, or something else was selected meanwhile.
            guard !isElsewhere, !around.exists(closed.id), let now = around.selected(),
                  now.space == closed.space,
                  // macOS may give the keyboard to the app's next window instead.
                  now.id == successor || now.pid == closed.pid && around.picks() == picks
            else {
                Diagnostics.note("held actions dropped: \(closed.id) did not make way")
                _ = held.take()
                return
            }
            run()
        }
    }
}
