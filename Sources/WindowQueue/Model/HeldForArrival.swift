import CoreGraphics
import Foundation

/// What was asked of the selected window while a desktop was still sliding in. Until it is there, the
/// selection is a window of the desktop being left, which is not the one meant.
struct HeldForArrival<Item> {
    enum Step: Equatable { case wait, run, drop }

    /// The desktop the items are meant for, nil with nothing held.
    private(set) var target: UInt64?
    /// The window the items are meant for, when cycle steps asked for before them led to one.
    private(set) var window: CGWindowID?
    private var items: [(item: Item, closes: Bool)] = []

    var isEmpty: Bool { items.isEmpty }

    /// Items held for another desktop go. The user has moved on from the one they were meant for.
    /// - Returns: whether nothing was held before, so somebody has to start waiting.
    @discardableResult
    mutating func hold(_ item: Item, until target: UInt64, closes: Bool = false) -> Bool {
        let isFirst = items.isEmpty
        if self.target != target { items = []; window = nil }
        self.target = target
        items.append((item, closes))
        return isFirst
    }

    /// Cycle steps asked for before the items led on to a window of another desktop. That is the
    /// window they are meant for.
    mutating func retarget(_ target: UInt64) {
        guard !items.isEmpty else { return }
        self.target = target
        window = nil
    }

    /// Cycle steps asked for before the items led to this window.
    /// - Parameter destination: the desktop a slide is taking the user to for it, if any.
    mutating func led(to window: CGWindowID, destination: UInt64?) {
        if let destination { return retarget(destination) }
        if !items.isEmpty { self.window = window }
    }

    /// The items, in the order they were asked for, no longer held.
    mutating func take() -> [Item] {
        defer { items = []; target = nil; window = nil }
        return items.map(\.item)
    }

    /// The item asked for first, no longer held, and whether it closes a window.
    mutating func takeFirst() -> (item: Item, closes: Bool)? {
        guard !items.isEmpty else { return nil }
        window = nil
        defer { if items.isEmpty { target = nil } }
        return items.removeFirst()
    }

    /// - Parameter destination: the desktop a slide is on its way to, nil once it is over or given up.
    func step(destination: UInt64?, isShowing: (UInt64) -> Bool) -> Step {
        guard let target else { return .drop }
        if let destination { return destination == target ? .wait : .drop }
        return window != nil || isShowing(target) ? .run : .drop
    }
}

extension HotkeyAction {
    /// Whether using it on the one window aimed at makes that the selected one.
    /// Closed or minimized, it leaves the keyboard with the window in use, and the selection stays there.
    var selectsAimed: Bool {
        switch self {
        case .closeWindow, .minimizeWindow, .moveToStart, .moveToEnd: return false
        default: return true
        }
    }

    /// Goes to another workspace, which does nothing until the switch under way is over. macOS finishes that
    /// slide first in any case, and the strip would show one workspace and then the other.
    var isBlockedOnTheWay: Bool { spaceIndex != nil || self == .goToEmptySpace }

    /// Whether the action is about the selected window or the desktop in view, and so waits for a desktop on its way.
    /// Ending a recording or a lock on a group is about no window in particular.
    func waitsForArrival(isRecording: Bool, isGroupLocked: Bool) -> Bool {
        switch self {
        case .toggleRecording: return !isRecording
        case .toggleGroupLock: return !isGroupLocked
        case .moveLeft, .moveRight, .moveToStart, .moveToEnd, .closeWindow, .toggleMaximize, .maximizeWindow,
             .minimizeWindow, .toggleGroup, .labelWindow, .cycleWindowColour, .preferredSize, .screenshotWindow,
             .bindWindowKey, .bindAppKey, .moveToEmptySpace, .declutter:
            return true
        default: return moveSpaceIndex != nil || isMoveToMonitor
        }
    }
}
