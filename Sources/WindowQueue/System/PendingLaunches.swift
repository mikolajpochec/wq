import CoreGraphics
import Foundation

/// The launches whose windows have yet to open, and which of them a new window is for.
struct PendingLaunches {
    /// Where the user was when they asked for an app. macOS puts its new window on the screen the app
    /// last used (or the launcher's), so it is brought to the monitor worked on.
    struct Launch {
        let id: Int
        let display: CGDirectDisplayID
        let at: Date
        /// The desktop each display had on show, to undo a slide the launch caused.
        let shown: [String: UInt64]
        /// What had the focus, to tell whether the user has gone elsewhere since.
        var focus: LaunchFocus.Launch
        /// Counts the user's own choices of a window or workspace.
        var picks: Int
        /// Only the window of an app that started after the launch can still be its own.
        var needsNewApp = false
        /// When the command that was run was done.
        var finishedAt: Date?
        /// It has had a window that may have been another launch's.
        var isServed = false
    }

    /// What is known when a window opens.
    struct Arrival {
        var windowID: CGWindowID
        /// When its app started.
        var appStarted: Date?
        var selectedID: CGWindowID?
        var selectionChangedAt: Date
        var picks: Int
        var now: Date
    }

    private(set) var launches: [Launch] = []

    var isWaitingOnLauncher: Bool { launches.contains { !$0.focus.isDirect } }

    /// Windows looked at already. One is seen when it is made and again when it is listed, and one the
    /// user opened would pass for the launch's once it is selected.
    private var settled: [CGWindowID: Date] = [:]
    /// The apps whose windows were taken for a launch's, and when.
    private var served: [pid_t: Date] = [:]
    private var lastID = 0
    /// Launches this close together are each waited for. One longer ago has opened nothing.
    private static let succession: TimeInterval = 3
    /// How long a running app gets to open the window a command asked it for, once that is done.
    private static let afterwards: TimeInterval = 5

    func isAwaiting(at now: Date) -> Bool { launches.contains { Self.isCurrent($0, at: now) } }

    private static func isCurrent(_ launch: Launch, at now: Date) -> Bool {
        now.timeIntervalSince(launch.at) < LaunchPlacement.patience
    }

    @discardableResult
    mutating func add(display: CGDirectDisplayID?, at: Date, shown: [String: UInt64], focus: LaunchFocus.Launch, picks: Int) -> Int {
        lastID += 1
        follow = nil
        launches.removeAll { !Self.isCurrent($0, at: at) }
        // An app can keep the window it closed and show the same one at its next launch.
        settled = settled.filter { at.timeIntervalSince($0.value) < Self.succession }
        served = served.filter { at.timeIntervalSince($0.value) < LaunchPlacement.patience }
        // In a launcher anything can be picked, so nothing is waited for beside it.
        if !focus.isDirect || isWaitingOnLauncher { launches = [] }
        if let display {
            launches.append(Launch(id: lastID, display: display, at: at, shown: shown, focus: focus, picks: picks))
        }
        return lastID
    }

    /// The command behind the launch is done. What it opened may still be on its way.
    mutating func finished(_ id: Int, at: Date) {
        for index in launches.indices where launches[index].id == id { launches[index].finishedAt = at }
    }

    /// The launch opens nothing.
    mutating func remove(_ id: Int) { launches.removeAll { $0.id == id } }

    /// The launch the window is for. With none, it is the user's from then on.
    mutating func match(_ arrival: Arrival) -> Launch? {
        launches.removeAll { !Self.isCurrent($0, at: arrival.now) }
        guard !launches.isEmpty, settled[arrival.windowID] == nil else { return nil }
        if let started = arrival.appStarted, let own = launches.last(where: { $0.at <= started && !Self.isOver($0, arrival) }) { return own }
        let meant = launches.filter { launch in
            // Long done, a command has only what it started still to come.
            let isDone = launch.finishedAt.map { arrival.now.timeIntervalSince($0) > Self.afterwards } ?? false
            return !launch.needsNewApp && !isDone && Self.isMeant(launch, arrival)
        }
        guard let latest = meant.last else {
            settled[arrival.windowID] = arrival.now
            return nil
        }
        return meant.first { latest.at.timeIntervalSince($0.at) < Self.succession }
    }

    /// Served already, a launch ends once the user goes on to something else.
    private static func isOver(_ launch: Launch, _ arrival: Arrival) -> Bool {
        launch.isServed && launch.picks != arrival.picks && arrival.now.timeIntervalSince(launch.at) > succession
    }

    private static func isMeant(_ launch: Launch, _ arrival: Arrival) -> Bool {
        let changed = arrival.selectionChangedAt > launch.at && arrival.selectedID != arrival.windowID
            && arrival.selectedID != launch.focus.selectedID
            && !(arrival.selectedID.map(launch.focus.launched.contains) ?? false)
        return LaunchPlacement.isMeant(isNewProcess: false,
                                       sinceSelection: changed ? arrival.now.timeIntervalSince(arrival.selectionChangedAt) : nil,
                                       sinceLaunch: arrival.now.timeIntervalSince(launch.at),
                                       // In a launcher the user is yet to pick, which can look the same.
                                       wentElsewhere: changed && launch.focus.isDirect && launch.picks != arrival.picks)
    }

    /// The window is the launch's. The others still wait for theirs.
    mutating func opened(_ window: CGWindowID, pid: pid_t? = nil, for launch: Launch, at now: Date = Date()) {
        settled[window] = now
        // A second window of an app served already can be that app's own doing, and what this launch
        // is for yet to start. From a launcher one thing is opened.
        let isSecond = launch.focus.isDirect
            && pid.flatMap { served[$0] }.map { now.timeIntervalSince($0) < LaunchPlacement.patience } ?? false
        if let pid { served[pid] = now }
        for index in launches.indices {
            // One much older has opened nothing, unless its app is slow to start.
            let isOlder = launch.at.timeIntervalSince(launches[index].at) >= Self.succession
            let isKept = isSecond && launches[index].id == launch.id
            if isOlder || isKept { launches[index].needsNewApp = true }
            if isKept { launches[index].isServed = true }
            launches[index].focus.launched.insert(window)
        }
        if !isSecond { launches.removeAll { $0.id == launch.id } }
    }

    /// WindowQueue itself went to that window.
    mutating func broughtUp(_ window: CGWindowID, picks: Int) {
        for index in launches.indices {
            launches[index].focus.selectedID = window
            launches[index].focus.steeringTo = window
            launches[index].picks = picks
        }
    }

    // MARK: - A window in place of the launched one

    /// The last launched window brought up. An app may only ask something in it (Chrome's profiles) or show a
    /// splash, and then open the window the launch was for on the workspace it was last used on.
    private var follow: (window: CGWindowID, pid: pid_t, launch: Launch, at: Date)?
    /// How long such a window may be up. The user can take their time to answer it.
    private static let answering: TimeInterval = 60

    /// - Parameter shown: the desktop on show on each display, with the window where the user is.
    mutating func served(by window: CGWindowID, pid: pid_t, launch: Launch, shown: [String: UInt64], picks: Int, at now: Date) {
        let focus = LaunchFocus.Launch(selectedID: window, steeringTo: window, isDirect: launch.focus.isDirect)
        follow = (window, pid, Launch(id: launch.id, display: launch.display, at: now, shown: shown, focus: focus, picks: picks), now)
    }

    /// The launch a new window goes on with, if the one that served it is gone by now. While that is still
    /// there, the app is opening several, each where it belongs.
    /// - Parameters:
    ///   - selectedPID: the app of the window selected now. Another one's is where the user has gone.
    ///   - picks: the user's choices so far without clicks, as the first window is answered with one.
    func replacement(_ window: CGWindowID, pid: pid_t, selectedPID: pid_t?, picks: Int, now: Date) -> (replaced: CGWindowID, launch: Launch)? {
        guard let follow, follow.window != window, follow.pid == pid, follow.launch.picks == picks,
              selectedPID.map({ $0 == pid }) ?? true,
              now.timeIntervalSince(follow.at) < Self.answering else { return nil }
        return (follow.window, follow.launch)
    }

    /// A window of that app could be one.
    func isFollowed(by pid: pid_t) -> Bool { follow?.pid == pid }

    mutating func endFollowing() { follow = nil }
}
