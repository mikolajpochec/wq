import Foundation

/// Which running apps are worth asking about their windows.
///
/// Developer tools and browsers start helper processes by the hundred that live for a few seconds
/// and never show a window, though many own a hidden or tiny one. Each used to cost a dozen round
/// trips, waiting on one busy starting up.
enum AppsToAsk {
    /// Apps to listen to, to switch accessibility on for and to ask for their windows.
    /// - Parameters:
    ///   - regular: apps with a Dock icon, which count with or without a window.
    ///   - realWindows: processes that own a window fit for the queue.
    ///   - queued: processes with a window in the queue. A minimized one is no longer ordered in,
    ///     and only its app can say that it is still there.
    static func toWatch(_ running: Set<pid_t>, regular: Set<pid_t>, realWindows: Set<pid_t>,
                        queued: Set<pid_t>) -> Set<pid_t> {
        running.filter { regular.contains($0) || realWindows.contains($0) || queued.contains($0) }
    }

    /// Apps that own a window of a real size, on display or not. Asked too at the first look, when a
    /// minimized window is not in the queue yet to speak for its app.
    static func owners(in windows: [(pid: pid_t, size: CGSize)]) -> Set<pid_t> {
        Set(windows.filter { $0.size.width >= 120 && $0.size.height >= 80 }.map(\.pid))
    }

    /// Whether an app's quitting changes the queue. One LaunchServices has no process id for (see
    /// `RunningApps`) is found by its bundle identifier.
    static func quitMatters(pid: pid_t, bundleID: String?, queued: [(pid: pid_t, bundleID: String?)]) -> Bool {
        queued.contains { pid > 0 ? $0.pid == pid : $0.bundleID == bundleID }
    }
}
