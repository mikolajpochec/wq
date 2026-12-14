import Foundation

/// Pure decisions behind bringing a launched window to the monitor being worked on.
enum LaunchPlacement {
    /// Where a window an app opened landed: the display (by UUID) and the desktop it was put on.
    struct Opened: Equatable {
        var display: String
        var space: UInt64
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
