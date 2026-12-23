import ApplicationServices
import Foundation

/// Tells an app's popups (a find bar, a tab's hover card, a menu, a download bubble) from its real
/// windows. The WindowServer lists both as ordinary windows, so each got an entry in the queue.
enum PopupFilter {
    struct Window: Equatable {
        var id: CGWindowID
        var pid: pid_t
        var spaceID: UInt64?
        var frame: CGRect
        /// Empty without Screen Recording access.
        var title: String
        /// The window this one is attached to, when the WindowServer knows of one.
        var parentID: CGWindowID?
    }

    /// Windows their apps have called standard ones at any time. An app stops listing a window once
    /// its desktop is out of view, or when it is too busy to answer, which makes it no popup.
    struct Vouched {
        private(set) var ids: Set<CGWindowID> = []

        /// - Parameter existing: every window there is now, the ones on other desktops included.
        mutating func add(_ standard: Set<CGWindowID>, existing: Set<CGWindowID>) {
            ids = ids.union(standard).intersection(existing)
        }
    }

    /// Windows filtered out as popups so far. The evidence comes and goes (an app too busy to list
    /// its windows is not judged by geometry), and a popup must not get into the queue in a gap.
    struct Remembered {
        /// Everything to keep out right now.
        private(set) var ids: Set<CGWindowID> = []
        private var certain: Set<CGWindowID> = []

        /// - Parameters:
        ///   - popups: what was filtered out just now.
        ///   - guesses: those of them with nothing but their place to go by, which hold for now only.
        ///   - vouched: windows their apps have called standard ones, which lets one back in.
        ///   - existing: every window there is now, the ones on other desktops included.
        mutating func update(with popups: Set<CGWindowID>, guesses: Set<CGWindowID>, vouched: Set<CGWindowID>, existing: Set<CGWindowID>) {
            certain = certain.union(popups.subtracting(guesses)).subtracting(vouched).intersection(existing)
            ids = certain.union(popups.subtracting(vouched).intersection(existing))
        }

        /// One look at the windows there are, start to finish.
        /// - Parameters:
        ///   - listed: windows their apps list as standard ones right now, or do not say about.
        ///   - vouched: windows their apps have called standard ones at any time.
        /// - Returns: the windows to keep out.
        mutating func look(at windows: [Window], listed: Set<CGWindowID>, vouched: Set<CGWindowID>, listing: Set<pid_t>,
                           everListed: Set<pid_t>, shownSpaces: Set<UInt64>, existing: Set<CGWindowID>) -> Set<CGWindowID> {
            let popups = PopupFilter.popups(in: windows, standard: vouched.union(listed), listing: listing,
                                            everListed: everListed, shownSpaces: shownSpaces)
            update(with: popups, guesses: PopupFilter.guesses(among: popups, in: windows, everListed: everListed.union(listing)),
                   vouched: vouched, existing: existing)
            ids.subtract(listed)
            return ids
        }
    }

    /// Popups taken for one only because of where they lie, in an app that has not listed a window yet.
    /// Just after launch that can be a real window on a desktop out of view.
    static func guesses(among popups: Set<CGWindowID>, in windows: [Window], everListed: Set<pid_t>) -> Set<CGWindowID> {
        let pids = Dictionary(windows.map { ($0.id, $0.pid) }, uniquingKeysWith: { first, _ in first })
        return Set(windows.filter { window in
            popups.contains(window.id) && !everListed.contains(window.pid)
                && window.parentID.flatMap { $0 == window.id ? nil : pids[$0] } != window.pid
        }.map(\.id))
    }

    /// - Parameters:
    ///   - standard: windows the accessibility API vouches for as standard ones; never popups.
    ///   - listing: apps that listed a standard window just now.
    ///   - everListed: apps that have done so at any time.
    ///   - shownSpaces: the desktops in view, where an app's own window list is complete.
    static func popups(in windows: [Window], standard: Set<CGWindowID>, listing: Set<pid_t>,
                       everListed: Set<pid_t>, shownSpaces: Set<UInt64>) -> Set<CGWindowID> {
        let byID = Dictionary(windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byApp = Dictionary(grouping: windows, by: \.pid)
        var popups: Set<CGWindowID> = []
        for window in windows where !standard.contains(window.id) {
            if let parentID = window.parentID, parentID != window.id, byID[parentID]?.pid == window.pid {
                popups.insert(window.id)
                continue
            }
            // Without a parent only geometry is left, which can take a small real window lying over
            // a big one for a popup. So it only counts where the app's own list backs it up: the app
            // lists its windows on this desktop and leaves this one out, or never lists any at all.
            let leftOut = listing.contains(window.pid) && window.spaceID.map(shownSpaces.contains) == true
            let neverLists = !listing.contains(window.pid) && !everListed.contains(window.pid)
            if leftOut || neverLists, sitsInside(window, siblings: byApp[window.pid] ?? []) {
                popups.insert(window.id)
            }
        }
        return popups
    }

    /// An untitled window almost entirely inside a much larger one of its app, on the same desktop.
    /// One with a title is somebody's real window, however it happens to be placed.
    private static func sitsInside(_ child: Window, siblings: [Window]) -> Bool {
        guard child.title.isEmpty else { return false }
        let childArea = child.frame.width * child.frame.height
        return siblings.contains { parent in
            guard parent.id != child.id, parent.spaceID == child.spaceID,
                  childArea * 2 <= parent.frame.width * parent.frame.height else { return false }
            let overlap = parent.frame.intersection(child.frame)
            // Mostly inside, not strictly: a tooltip near the edge can poke out a little.
            return !overlap.isNull && overlap.width * overlap.height >= childArea * 0.85
        }
    }
}

/// What to make of the answers an app gave while its accessibility observer was being set up.
enum ObserverRegistration {
    /// Whether the observer is worth keeping: one the app never answered for would stay deaf, and
    /// with it in place nobody would try again.
    static func isUsable(_ results: [AXError]) -> Bool {
        results.contains { $0 == .success || $0 == .notificationAlreadyRegistered }
            && !results.contains(.cannotComplete)
    }
}
