import CoreGraphics
import Foundation

/// The monitor WindowQueue has just gone to. macOS counts another screen as the main one only once a
/// focus has landed there, so until then this one is the monitor worked on.
struct MonitorHold {
    /// What took the user there, which says how long it may take the main screen to follow.
    enum Reason: Equatable {
        /// A window being focused, until that has landed or was given up.
        case focus(CGWindowID)
        /// A window focused by the pointer, without anyone checking up on it.
        case hover
        /// The wheel over a strip there; the window it stops at is focused after this long.
        case wheel(focusDelay: TimeInterval)
        /// Aiming started or moved there, for as long as the mode is open.
        case aim
    }

    /// Longer than a jump to another desktop and a slow app take together.
    static let focusPatience: TimeInterval = 3
    static let hoverPatience: TimeInterval = 0.6
    /// On top of the focus delay. A step taken during a jump to another desktop waits for it to land.
    static let wheelSlack: TimeInterval = 1.6

    private(set) var held: CGDirectDisplayID?
    private var reason = Reason.hover
    private var since = Date.distantPast

    /// The latest move wins. Where the user already is, there is nothing to hold, unless an earlier
    /// move elsewhere may still arrive late.
    mutating func go(to monitor: CGDirectDisplayID, for reason: Reason, main: CGDirectDisplayID?, now: Date) {
        guard held != nil || monitor != main else { return }
        held = monitor
        self.reason = reason
        since = now
    }

    mutating func end() {
        held = nil
    }

    /// The monitor worked on, given the main screen's.
    mutating func monitor(main: CGDirectDisplayID?, steeringTo pending: CGWindowID?, isAiming: Bool,
                          now: Date) -> CGDirectDisplayID? {
        guard let monitor = held else { return main }
        let elapsed = now.timeIntervalSince(since)
        let goesOn: Bool
        switch reason {
        case .focus(let id): goesOn = pending == id && elapsed < Self.focusPatience
        case .hover: goesOn = main != monitor && elapsed < Self.hoverPatience
        case .wheel(let delay): goesOn = elapsed < delay + Self.wheelSlack
        case .aim: goesOn = isAiming
        }
        guard goesOn else {
            held = nil
            return main
        }
        return monitor
    }
}
