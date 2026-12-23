import Foundation

/// Pure decisions behind bringing a launched window to the monitor being worked on.
enum LaunchPlacement {
    /// Where a window an app opened landed: the display (by UUID) and the desktop it was put on.
    struct Opened: Equatable {
        var display: String
        var space: UInt64
    }

    /// Whether a new window is the one the launch was for, rather than one the user has since opened
    /// themselves in an app they went to.
    /// - Parameters:
    ///   - isNewProcess: its app started after the launch was asked for.
    ///   - sinceSelection: how long the user has been in the window selected now, if that changed
    ///     since the launch. An app coming forward to open a window focuses one it had first, but
    ///     only for a moment.
    ///   - wentElsewhere: the user has picked another window or workspace since, with nothing left to
    ///     pick for the launch itself.
    static func isMeant(isNewProcess: Bool, sinceSelection: TimeInterval?, sinceLaunch: TimeInterval = 0,
                        wentElsewhere: Bool = false) -> Bool {
        // Right after the launch a change can be its own doing.
        if !isNewProcess, wentElsewhere, sinceLaunch > 3 { return false }
        return isNewProcess || (sinceSelection ?? 0) < 3
    }

    /// How long after a launch a window can still be the one it was for.
    static let patience: TimeInterval = 20

    /// The desktop the user is on the way to, for a launch asked for meanwhile. A slide can also be
    /// WindowQueue putting another monitor's desktop back, and then the user is not going anywhere.
    /// - Parameters:
    ///   - focusing: the desktop of the window about to be focused.
    ///   - isPointed: another monitor, with no window on it, has been gone to since.
    static func heading(_ destination: UInt64?, requested: UInt64?, sinceRequest: TimeInterval, focusing: UInt64?,
                        selected: UInt64?, isPointed: Bool) -> UInt64? {
        guard let destination, !isPointed else { return nil }
        let isAskedFor = requested == destination && sinceRequest < 3
        return isAskedFor || focusing == destination || selected == destination ? destination : nil
    }

    /// The desktops on show as they will be once a slide under way is over.
    /// - Parameter display: the display (by UUID) the slide is on.
    static func shown(_ shown: [String: UInt64], headingTo space: UInt64?, on display: String?) -> [String: UInt64] {
        guard let space, let display else { return shown }
        return shown.merging([display: space]) { $1 }
    }

    /// The workspace a launched window is to be brought to: the user's. Nil when it is there already or
    /// cannot be brought.
    /// - Parameters:
    ///   - opened: the desktop the window opened on.
    ///   - before: the desktop on show on each display (by UUID) when the launch began.
    ///   - now: the same now. macOS may have gone to the app's other windows by itself.
    ///   - hasMovedOn: the user has picked another window or workspace since.
    ///   - heading: the desktop a switch under way goes to.
    ///   - desktops: the ordinary desktops of the target display.
    static func home(opened: UInt64?, before: [String: UInt64], now: [String: UInt64], target: String, hasMovedOn: Bool,
                     heading: UInt64?, desktops: Set<UInt64>) -> UInt64? {
        func shown(_ spaces: [String: UInt64]) -> UInt64? { spaces[target] ?? (spaces.count == 1 ? spaces.values.first : nil) }
        // A switch on another monitor says nothing about this one.
        let home = hasMovedOn ? heading.flatMap { desktops.contains($0) ? $0 : nil } ?? shown(now) : shown(before)
        guard let opened, let home, opened != home, desktops.contains(opened), desktops.contains(home) else { return nil }
        return home
    }

    /// The desktops to put back on show once a launched window has been taken to the target display.
    ///
    /// Activating an app whose windows all sit on hidden desktops makes macOS slide a display over
    /// to one of them ("switch to a Space with open windows for the application"), and the new
    /// window opens there. The window is then taken to the monitor worked on, but the display it
    /// left would stay on that desktop for good. Every display other than the target whose desktop
    /// changed since the launch began, or that the window opened on a desktop it was not showing,
    /// gets back the desktop it showed before.
    /// - Parameters:
    ///   - before: the desktop on show on each display (by UUID) when the launch began.
    ///   - now: the desktop on show on each display now; a slide under way may not show here yet.
    ///   - target: the display the window is being taken to, which is left alone.
    ///   - opened: where the window opened, if known.
    /// - Returns: display UUID → desktop to switch it back to.
    static func spacesToRestore(before: [String: UInt64], now: [String: UInt64], target: String,
                                opened: Opened?) -> [String: UInt64] {
        var restore: [String: UInt64] = [:]
        for (display, shown) in before where display != target {
            let slid = now[display].map { $0 != shown } ?? false
            let openedHidden = opened.map { $0.display == display && $0.space != shown } ?? false
            if slid || openedHidden { restore[display] = shown }
        }
        return restore
    }
}
