import AppKit
import ApplicationServices

/// Discovers standard windows of every regular application and keeps the queue in sync.
///
/// Accessibility notifications drive updates; a slow timer reconciles anything the notifications
/// miss (some apps are sloppy about posting them).
final class WindowEnumerator {
    private let model: WindowQueueModel
    private var observers: [pid_t: AXObserver] = [:]
    private lazy var refreshes = RefreshSchedule { [weak self] in self?.refresh() }
    private var timer: Timer?
    private var spaceTimer: Timer?
    /// Told when the desktop on show changes, however it came to change.
    var onActiveSpaceChanged: (() -> Void)?
    /// Enumeration runs here rather than on the main thread: an accessibility call to a busy or
    /// wedged application blocks until it times out, which on the main thread freezes the strip.
    private let enumerationQueue = DispatchQueue(label: "com.mpochec.windowqueue.enumeration")
    /// Kept apart from the enumeration, which can take seconds, so a focus answer is not queued behind it.
    private let focusQueue = DispatchQueue(label: "com.mpochec.windowqueue.focus", qos: .userInitiated)
    private var isRefreshing = false
    /// A refresh asked for while one was running: it may have started before the change it is
    /// about, so it runs again once that one is done rather than waiting for the timer.
    private var refreshAgain = false
    /// Told about every window resize, which the queue itself does not care about.
    var onWindowResized: ((AXUIElement, CGWindowID) -> Void)?
    /// Told when a window moves or takes focus.
    var onWindowSettled: ((AXUIElement, CGWindowID) -> Void)?
    /// Told when a window's frame changed by hand: a move or a resize, never a focus change.
    var onWindowFrameChanged: ((CGWindowID) -> Void)?
    /// A window took focus, opened, closed or was minimized or restored.
    var onWindowNotice: (() -> Void)?
    /// Told the moment an app makes a new standard window, before any enumeration has seen it, so
    /// it can be put where it belongs before it has been on show anywhere else for long.
    var onWindowCreated: ((AXUIElement, CGWindowID, pid_t) -> Void)?
    /// Whether `onWindowCreated` is waiting for a window. A freshly launched app's notifications do
    /// not arrive at first, so while this holds its window list is watched instead.
    var awaitsNewWindow: () -> Bool = { false }

    /// A window that took focus before we had it in the queue, adopted once it appears.
    var pendingExternalFocusID: CGWindowID?
    /// The app of that window, when it was found by asking the one in front.
    private var pendingFocusPID: pid_t?
    /// Apps that have listed a real window through accessibility at least once. Their windows never
    /// have to be guessed at from geometry, even at a moment when the list comes back empty.
    private var everListedPIDs: Set<pid_t> = []
    /// Apps we have already asked to expose their accessibility tree.
    private var accessibilityEnabledPIDs: Set<pid_t> = []
    /// Apps we have additionally switched into enhanced accessibility mode.
    private var accessibilityEscalatedPIDs: Set<pid_t> = []

    private static let observedNotifications = [
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXFocusedWindowChangedNotification,
        kAXTitleChangedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXWindowResizedNotification,
        kAXWindowMovedNotification,
    ]

    init(model: WindowQueueModel) {
        self.model = model
    }

    deinit {
        timer?.invalidate()
        spaceTimer?.invalidate()
    }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(appLaunched(_:)),
                           name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(appTerminated(_:)),
                           name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(activeSpaceChanged),
                           name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(appActivated(_:)),
                           name: NSWorkspace.didActivateApplicationNotification, object: nil)

        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        spaceTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.pollSpaceState()
        }

        refreshSpaceState()
        refresh()
    }

    // MARK: - Enumeration

    /// Applications whose windows can belong in the queue.
    ///
    /// Accessory apps are included alongside regular ones: a menu-bar app has no Dock icon but its
    /// settings window is a real window the user wants to reach — including WindowQueue's own. The
    /// strip and the title popup are never picked up, because they sit above the normal window
    /// level and the enumeration only considers layer 0.
    ///
    /// Paired with each app's real process id (`RunningApps.pid(of:)`): the iOS Simulator in Xcode 27
    /// is listed with -1, and its windows would otherwise never match an app.
    private func candidateApplications() -> [(pid: pid_t, app: NSRunningApplication)] {
        RunningApps.windowOwners()
    }

    /// Rebuilds the window set.
    ///
    /// The WindowServer is the only source that sees every Space, but it exposes no titles without
    /// Screen Recording access. The Accessibility API has titles and is what we need for focusing,
    /// but it only lists an app's windows while they are on the active Space. So: seed the set from
    /// the WindowServer, enrich whatever AX can currently see, and keep previously enriched entries
    /// until the WindowServer says the window is really gone.
    func refresh() {
        guard !isRefreshing else {
            refreshAgain = true
            return
        }
        isRefreshing = true

        // Cheap, and the Space a window reports has to be compared against a current value.
        refreshSpaceState()
        let currentSpaceID = model.currentSpaceID

        // Snapshot what the main thread owns, then do the slow work off it: listing the running
        // applications too, since every property of every one of them is a round trip to
        // LaunchServices (NSWorkspace and NSRunningApplication may be used from any thread).
        let enabled = accessibilityEnabledPIDs
        let escalatedBefore = accessibilityEscalatedPIDs
        let everListed = everListedPIDs
        let observed = Set(observers.keys)
        let queued = Set(model.windows.map(\.pid))
        let minimized = model.windows.filter(\.isMinimized)
        let isFirstLook = model.windows.isEmpty

        enumerationQueue.async { [weak self] in
            guard let self else { return }
            let candidates = self.candidateApplications()
            let names = Dictionary(candidates.map {
                ($0.pid, AppInfo(name: $0.app.localizedName ?? "Unknown", bundleID: $0.app.bundleIdentifier))
            }, uniquingKeysWith: { first, _ in first })
            let regular = Set(candidates.filter { RunningApps.policy(of: $0.app) == .regular }.map(\.pid))
            // Read once for everything below: with hundreds of windows it takes several milliseconds.
            let everyWindow = Self.everyWindow()
            // The menu bar alone is a window. None at all is a failed answer, not a queue to empty.
            guard !everyWindow.isEmpty else {
                Diagnostics.note("no window list, looking again")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self.isRefreshing = false
                    self.refresh()
                }
                return
            }
            let owners = Self.windowOwnerPIDs(in: everyWindow)
            let server = self.serverWindows(in: everyWindow)
            let watched = AppsToAsk.toWatch(Set(names.keys), regular: regular,
                                            realWindows: Set(server.map(\.pid)).union(isFirstLook ? Self.sizedOwners(in: everyWindow) : []),
                                            queued: queued)
            // Before the windows are read, which takes a while with many apps running.
            DispatchQueue.main.async {
                for pid in watched { self.registerObserver(for: pid) }
            }
            // One whose quit went unnoticed (it was known only by -1 then) loses its observer. Only
            // the ones no longer listed are looked up: each lookup asks LaunchServices.
            let gone = observed.filter { !names.keys.contains($0) && NSRunningApplication(processIdentifier: $0) == nil }
            let needsAccessibility = watched.subtracting(enabled)
            let result = self.enumerate(names: names,
                                        everyWindow: everyWindow,
                                        server: server,
                                        // One without a single window, minimized ones included, has
                                        // none to tell about.
                                        ask: watched.intersection(owners),
                                        queued: queued, minimized: minimized,
                                        enable: needsAccessibility,
                                        mayEscalate: Set(names.keys.filter { !escalatedBefore.contains($0) }),
                                        currentSpaceID: currentSpaceID,
                                        everListed: everListed)

            DispatchQueue.main.async {
                self.isRefreshing = false
                for pid in gone { self.unregisterObserver(for: pid) }
                self.accessibilityEnabledPIDs.formUnion(needsAccessibility)
                self.accessibilityEscalatedPIDs.formUnion(result.escalated)
                self.everListedPIDs.formUnion(result.listed)
                // Process ids are used again, and a new process has not answered for itself yet.
                let running = Set(names.keys)
                self.accessibilityEnabledPIDs.formIntersection(running)
                self.accessibilityEscalatedPIDs.formIntersection(running)
                self.everListedPIDs.formIntersection(running)
                self.model.reconcile(with: result.windows)
                self.adoptPendingFocus()
                if Diagnostics.isEnabled { Diagnostics.dump(model: self.model) }
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.scheduleRefresh()
                }
            }
        }
    }

    /// What the main thread knows about an application, snapshotted for the enumeration queue.
    private struct AppInfo {
        let name: String
        let bundleID: String?
    }

    private struct EnumerationResult {
        let windows: [ManagedWindow]
        let escalated: Set<pid_t>
        /// Apps that listed a real window this time round.
        let listed: Set<pid_t>
    }

    /// Rebuilds the window set.
    ///
    /// The WindowServer is the only source that sees every Space, but it exposes no titles without
    /// Screen Recording access. The Accessibility API has titles and is what we need for focusing,
    /// but it only lists an app's windows while they are on the active Space. So: seed the set from
    /// the WindowServer, enrich whatever AX can currently see, and keep previously enriched entries
    /// until the WindowServer says the window is really gone.
    private func enumerate(names: [pid_t: AppInfo],
                           everyWindow: [[String: Any]],
                           server: [ServerWindow],
                           ask: Set<pid_t>,
                           queued: Set<pid_t>, minimized: [ManagedWindow],
                           enable: Set<pid_t>,
                           mayEscalate: Set<pid_t>,
                           currentSpaceID: UInt64?,
                           everListed: Set<pid_t>) -> EnumerationResult {
        var discovered: [CGWindowID: ManagedWindow] = [:]
        var escalated: Set<pid_t> = []

        let shownBefore = Set(SpacesBridge.shared.spacesOnShow)
        // 1. Every real window, on every Space.
        /// Windows the accessibility API vouches for as real, standard ones.
        var standardIDs: Set<CGWindowID> = []
        var vouchedNow: Set<CGWindowID> = []
        for candidate in server {
            guard let app = names[candidate.pid] else { continue }
            discovered[candidate.id] = ManagedWindow(
                id: candidate.id,
                element: nil,
                pid: candidate.pid,
                appName: app.name,
                bundleID: app.bundleID,
                title: candidate.title,
                isMinimized: false,
                spaceID: candidate.spaceID,
                frame: candidate.frame
            )
        }

        // Requests to the many apps without a window to show for them used to fill the log.
        let logged = queued.union(discovered.values.map(\.pid))

        // 2. Anything AX can see right now: real titles, elements and minimised state.
        var axCapablePIDs: Set<pid_t> = []
        var silent: Set<pid_t> = []
        /// Apps whose accessibility tree lists real windows, so geometry never has to guess for them.
        var axListedPIDs: Set<pid_t> = []
        for (pid, app) in names {
            let appElement = AXPrivate.application(pid)
            if enable.contains(pid) {
                enableAccessibility(pid: pid, appElement: appElement, log: logged.contains(pid))
            }

            guard ask.contains(pid) else { continue }
            guard var windows = appElement.attribute(kAXWindowsAttribute, as: [AXUIElement].self) else {
                silent.insert(pid)
                continue
            }
            if windows.isEmpty, mayEscalate.contains(pid) {
                escalated.insert(pid)
                if escalateAccessibility(pid: pid, appElement: appElement, log: logged.contains(pid)) {
                    windows = appElement.attribute(kAXWindowsAttribute, as: [AXUIElement].self) ?? []
                }
            }
            axCapablePIDs.insert(pid)

            // Some applications (Chrome among them) never populate AXWindows but still answer
            // AXFocusedWindow, so grab that element while we can: it is the only handle we will
            // ever get on that window.
            if let focused = appElement.attribute(kAXFocusedWindowAttribute, as: AXUIElement.self),
               let focusedID = AXPrivate.windowID(of: focused),
               discovered[focusedID] != nil {
                discovered[focusedID]?.element = focused
                if let title = focused.attribute(kAXTitleAttribute, as: String.self), !title.isEmpty {
                    discovered[focusedID]?.title = title
                }
            }
            for element in windows {
                guard isStandardWindow(element), let id = AXPrivate.windowID(of: element) else { continue }
                standardIDs.insert(id)
                // Said in so many words; no answer, from a busy app, passes for standard only this once.
                if element.attribute(kAXSubroleAttribute, as: String.self) == kAXStandardWindowSubrole {
                    vouchedNow.insert(id)
                }
                axListedPIDs.insert(pid)
                let minimized = element.boolAttribute(kAXMinimizedAttribute) ?? false
                if !minimized && discovered[id] == nil { continue }
                discovered[id] = ManagedWindow(
                    id: id,
                    element: element,
                    pid: pid,
                    appName: app.name,
                    bundleID: app.bundleID,
                    title: element.attribute(kAXTitleAttribute, as: String.self) ?? "",
                    isMinimized: minimized,
                    spaceID: discovered[id]?.spaceID,
                    frame: discovered[id]?.frame
                )
            }
        }

        // 3. Popups: a find bar, a hover card or a menu is a window like any other to the WindowServer.
        let existing = Self.windowIDs(in: everyWindow)
        vouched.add(vouchedNow, existing: existing)
        let parents = SpacesBridge.shared.parents(ofWindows: server.map(\.id))
        let popupsBefore = self.popups.ids
        let popups = self.popups.look(
            at: server.map { .init(id: $0.id, pid: $0.pid, spaceID: $0.spaceID, frame: $0.frame,
                                   title: $0.title, parentID: parents[$0.id]) },
            listed: standardIDs, vouched: vouched.ids, listing: axListedPIDs, everListed: everListed,
            // Only a desktop in view all along was in view when its app was asked.
            shownSpaces: shownBefore.intersection(SpacesBridge.shared.spacesOnShow), existing: existing)
        for id in popups {
            guard let window = discovered.removeValue(forKey: id), Diagnostics.isEnabled else { continue }
            if !popupsBefore.contains(id) {
                Diagnostics.note("popup, not queued: id=\(id) \(window.appName) parent=\(parents[id].map(String.init) ?? "none")")
            }
        }

        // 4. Fallback ghost filter for systems where the WindowServer cannot be asked whether a
        // window is ordered in: on the active Space the Accessibility API is authoritative, so
        // anything an AX-capable app did not list there is not a window the user can see.
        if SpacesBridge.shared.isOrderedIn(CGWindowID(1)) == nil, let current = currentSpaceID {
            for (id, window) in discovered
            where window.element == nil && window.spaceID == current && axCapablePIDs.contains(window.pid) {
                discovered.removeValue(forKey: id)
            }
        }

        for window in Self.unmentioned(minimized, silent: silent, existing: existing) where discovered[window.id] == nil {
            discovered[window.id] = window
        }

        // Deterministic first population: grouped by Space, then by creation order.
        let ordered = discovered.values.sorted {
            ($0.spaceID ?? .max, $0.id) < ($1.spaceID ?? .max, $1.id)
        }
        noteUnreadableApps(discovered: discovered, names: names, currentSpaceID: currentSpaceID)
        return EnumerationResult(windows: ordered, escalated: escalated, listed: axListedPIDs)
    }

    /// Minimized windows to go on listing although nobody mentioned them. Only their app tells of those,
    /// and one too busy to answer has not closed them.
    /// - Parameters:
    ///   - minimized: the ones in the queue.
    ///   - silent: apps that did not answer.
    ///   - existing: every window there is, minimized ones included.
    static func unmentioned(_ minimized: [ManagedWindow], silent: Set<pid_t>, existing: Set<CGWindowID>) -> [ManagedWindow] {
        minimized.filter { silent.contains($0.pid) && existing.contains($0.id) }
    }

    /// Turns on enhanced accessibility for an app that reports no windows at all.
    ///
    /// Chrome is the case that needs this: it answers `AXFocusedWindow` but keeps `AXWindows`
    /// empty, so only the window that already has focus can ever be raised. It does advertise
    /// `AXEnhancedUserInterface` — the attribute VoiceOver sets — and switches its full tree on
    /// when that is set. It is applied only to apps showing this symptom, because some
    /// applications change how their windows animate and resize while it is on.
    ///
    /// - Returns: true when the request was accepted and the window list is worth re-reading.
    private func escalateAccessibility(pid: pid_t, appElement: AXUIElement, log: Bool) -> Bool {
        let ok = appElement.setAttribute("AXEnhancedUserInterface", value: kCFBooleanTrue)
        if log, Diagnostics.isEnabled {
            Diagnostics.note("AXEnhancedUserInterface pid=\(pid) ok=\(ok)")
        }
        return ok
    }

    /// Logs apps that have a window on the active Space which AX still cannot see; without an
    /// element we can activate such an app but not raise one specific window of it.
    private func noteUnreadableApps(discovered: [CGWindowID: ManagedWindow],
                                    names: [pid_t: AppInfo],
                                    currentSpaceID: UInt64?) {
        guard Diagnostics.isEnabled, let current = currentSpaceID else { return }
        var offenders: Set<pid_t> = []
        for window in discovered.values where window.spaceID == current && window.element == nil {
            offenders.insert(window.pid)
        }
        // Said once per change, not on every refresh: the same few apps filled the log otherwise.
        guard offenders != lastUnreadablePIDs else { return }
        lastUnreadablePIDs = offenders
        for pid in offenders {
            Diagnostics.note("AX blind on active space: \(names[pid]?.name ?? "?") pid=\(pid)")
        }
    }

    /// Apps last reported as unreadable; only touched on `enumerationQueue`.
    private var lastUnreadablePIDs: Set<pid_t> = []

    /// Windows known to be real ones; only touched on `enumerationQueue`.
    private var vouched = PopupFilter.Vouched()

    /// Windows filtered out as popups; only touched on `enumerationQueue`.
    private var popups = PopupFilter.Remembered()

    /// Everything the WindowServer has, minimized windows and other desktops included.
    private static func everyWindow() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    private static func windowIDs(in everyWindow: [[String: Any]]) -> Set<CGWindowID> {
        Set(everyWindow.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    /// The processes with an ordinary window of any size.
    private static func windowOwnerPIDs(in everyWindow: [[String: Any]]) -> Set<pid_t> {
        Set(everyWindow.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0 else { return nil }
            return (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        })
    }

    private static func sizedOwners(in everyWindow: [[String: Any]]) -> Set<pid_t> {
        AppsToAsk.owners(in: everyWindow.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return (pid, frame.size)
        })
    }

    private struct ServerWindow {
        let id: CGWindowID
        let pid: pid_t
        let spaceID: UInt64?
        let frame: CGRect
        /// Only populated when Screen Recording access has been granted.
        let title: String
    }

    /// Real windows as the WindowServer sees them, filtered down from the many tiny helper and
    /// shadow windows every application also owns.
    private func serverWindows(in raw: [[String: Any]]) -> [ServerWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidates: [(id: CGWindowID, pid: pid_t, frame: CGRect, title: String)] = raw.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 120, frame.height >= 80
            else { return nil }
            let title = (info[kCGWindowName as String] as? String) ?? ""
            // A placeholder standing in for a tiled window is not one to queue.
            if pid == ownPID, title == TilePlaceholders.title { return nil }
            // Nor is the border drawn round a coloured window.
            if pid == ownPID, WindowBorderController.ownWindowNumbers.contains(id) { return nil }
            return (id, pid, frame, title)
        }

        // A real window is placed on a Space *and* ordered into the WindowServer's display list.
        // Applications keep plenty of full-size windows around that satisfy neither: closed
        // documents they have not released, off-screen scratch windows, and so on.
        let spaces = SpacesBridge.shared.spaces(forWindows: candidates.map(\.id))
        return candidates.compactMap { candidate in
            guard let space = spaces[candidate.id] else { return nil }
            guard SpacesBridge.shared.isOrderedIn(candidate.id) != false else { return nil }
            return ServerWindow(id: candidate.id, pid: candidate.pid, spaceID: space,
                                frame: candidate.frame, title: candidate.title)
        }
    }

    /// Chromium and Electron applications keep their accessibility tree switched off until a client
    /// asks for it, which is why Chrome, Slack and friends otherwise report zero windows — and why
    /// focusing one of them could only ever raise whichever window happened to be in front.
    private func enableAccessibility(pid: pid_t, appElement: AXUIElement, log: Bool) {
        let manual = appElement.setAttribute("AXManualAccessibility", value: kCFBooleanTrue)
        if log, Diagnostics.isEnabled {
            Diagnostics.note("AXManualAccessibility pid=\(pid) ok=\(manual)")
        }
    }

    private func isStandardWindow(_ element: AXUIElement) -> Bool {
        let subrole = element.attribute(kAXSubroleAttribute, as: String.self)
        guard subrole == nil || subrole == kAXStandardWindowSubrole else { return false }
        let role = element.attribute(kAXRoleAttribute, as: String.self)
        return role == nil || role == kAXWindowRole
    }

    private func refreshWindowSpaces() {
        guard SpacesBridge.shared.isAvailable else { return }
        let ids = model.windows.map(\.id)
        let mapping = SpacesBridge.shared.spaces(forWindows: ids)
        model.updateSpaces(mapping)
    }

    /// Reads which desktop is on show and how the desktops are ordered, and tells the model only
    /// what changed: every assignment to a published property redraws the strip, changed or not.
    /// - Returns: whether anything did change.
    @discardableResult
    func refreshSpaceState() -> Bool {
        let main = NSScreen.main.flatMap(Monitors.displayID(of:))
        if let held = monitorHold.held, !model.monitors.contains(where: { $0.id == held }) { monitorHold.end() }
        let monitor = monitorHold.monitor(main: main, steeringTo: WindowFocuser.pendingTargetID,
                                          isAiming: model.aimingID != nil, now: Date())
        return readSpaceState(on: monitor)
    }

    /// The monitor gone to, until macOS has caught up; see `MonitorHold`.
    private var monitorHold = MonitorHold()

    /// Makes a monitor WindowQueue has just gone to the one worked on at once, rather than from the
    /// next poll after macOS has followed. A shortcut pressed meanwhile would act on the old one.
    func goTo(monitor: CGDirectDisplayID?, for reason: MonitorHold.Reason) {
        guard model.monitors.count > 1, let monitor, model.monitors.contains(where: { $0.id == monitor }) else { return }
        monitorHold.go(to: monitor, for: reason, main: NSScreen.main.flatMap(Monitors.displayID(of:)), now: Date())
        guard monitor != model.currentMonitorID else {
            if model.heldMonitorID != monitorHold.held { model.heldMonitorID = monitorHold.held }
            return
        }
        let selected = model.selectedID
        readSpaceState(on: monitor)
        // A window on a desktop out of sight there is selected all the same, the one on show being empty.
        if model.selectedID == nil, let selected { model.select(id: selected, announce: false) }
    }

    /// The user went somewhere without WindowQueue, so the main screen says where they are.
    func endMonitorHold() {
        monitorHold.end()
    }

    /// Aiming is over. A monitor gone to only for it is let go of without waiting for the poll.
    func aimingEnded() {
        if monitorHold.held != nil { refreshSpaceState() }
    }

    @discardableResult
    private func readSpaceState(on monitor: CGDirectDisplayID?) -> Bool {
        let bridge = SpacesBridge.shared
        var (current, index, fullscreen, order, monitors) = bridge.reading {
            (bridge.currentSpaceID, bridge.currentSpaceIndex, bridge.isCurrentSpaceFullscreen,
             bridge.userSpaceIDs, Monitors.current())
        }
        // The bridge answers for the main screen. Without separate Spaces that holds for every one.
        if let held = monitorHold.held, let shown = monitors.first(where: { $0.id == held })?.shownSpaceID {
            current = shown
            index = order.firstIndex(of: shown).map { $0 + 1 }
            fullscreen = !order.isEmpty && index == nil
        }
        let arrived = current != model.currentSpaceID
        var changed = arrived
        // The order first: the empty slot is worked out from it when the current space changes.
        if model.spaceOrder != order { model.spaceOrder = order; changed = true }
        model.changeView {
            if arrived { model.currentSpaceID = current }
            if model.currentSpaceIndex != index { model.currentSpaceIndex = index; changed = true }
            if model.currentSpaceIsFullscreen != fullscreen { model.currentSpaceIsFullscreen = fullscreen; changed = true }
            if model.monitors != monitors { model.monitors = monitors; changed = true }
            if model.currentMonitorID != monitor { model.currentMonitorID = monitor; changed = true }
            if model.heldMonitorID != monitorHold.held { model.heldMonitorID = monitorHold.held }
        }
        if arrived {
            onActiveSpaceChanged?()
            // The window in front is still the old monitor's while the new one is held.
            if monitorHold.held == nil { followFront() }
        }
        return changed
    }

    /// Looks for a change of desktop the notification did not bring. A switch made through the
    /// WindowServer alone posts nothing, and neither does adding, removing or reordering desktops in
    /// Mission Control — the strip's number and the queue's workspace labels would otherwise wait
    /// for the next full refresh to catch up.
    private func pollSpaceState() {
        // Another monitor's desktop is not in the model, but its strip shows its number all the same.
        let screens = SpacesBridge.shared.screenSpaces()
        let screensChanged = screens != lastScreenSpaces
        lastScreenSpaces = screens
        if refreshSpaceState() {
            scheduleRefresh()
        } else if screensChanged {
            model.objectWillChange.send()
        }
    }

    private var lastScreenSpaces: [String: SpacesBridge.ScreenSpace] = [:]

    private func scheduleRefresh(after delay: TimeInterval = 0.15) {
        refreshes.request(after: delay)
    }

    // MARK: - Accessibility observers

    /// Registering is eight round trips to the app, each lasting until it answers or times out. On
    /// the main thread, for every running app, that froze a launch for as long as 12 seconds.
    private let observerQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.mpochec.windowqueue.observers"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// Registrations under way; one that is no longer the latest for its app is thrown away.
    private var registering: [pid_t: UInt64] = [:]
    private var registrationCount: UInt64 = 0

    /// - Parameter replacing: register anew even with an observer in place, which goes once the new
    ///   one is ready.
    private func registerObserver(for pid: pid_t, replacing: Bool = false) {
        guard pid != ProcessInfo.processInfo.processIdentifier,
              replacing || (observers[pid] == nil && registering[pid] == nil) else { return }
        registrationCount &+= 1
        let token = registrationCount
        registering[pid] = token

        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let enumerator = Unmanaged<WindowEnumerator>.fromOpaque(refcon).takeUnretainedValue()
            enumerator.handle(notification: notification as String, element: element)
        }
        observerQueue.addOperation { [weak self] in
            guard let self else { return }
            var observer: AXObserver?
            var results: [AXError] = []
            if AXObserverCreate(pid, callback, &observer) == .success, let observer {
                let appElement = AXPrivate.application(pid)
                let refcon = Unmanaged.passUnretained(self).toOpaque()
                for notification in Self.observedNotifications {
                    let result = AXObserverAddNotification(observer, appElement, notification as CFString, refcon)
                    results.append(result)
                    // An app that does not answer one will not answer the other seven either.
                    if result == .cannotComplete { break }
                }
            }
            // One that failed is left out, so the next refresh tries again.
            let ready = ObserverRegistration.isUsable(results) ? observer : nil
            DispatchQueue.main.async {
                guard self.registering[pid] == token else { return }
                self.unregisterObserver(for: pid)
                guard let ready else { return }
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(ready), .defaultMode)
                self.observers[pid] = ready
            }
        }
    }

    private func unregisterObserver(for pid: pid_t) {
        registering[pid] = nil
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func handle(notification: String, element: AXUIElement) {
        switch notification {
        case kAXWindowResizedNotification, kAXWindowMovedNotification:
            // Dragging a window brings a stream of these, and every id is a round trip to its app.
            guard let id = AXPrivate.windowID(of: element) else { return }
            if notification == kAXWindowResizedNotification {
                onWindowResized?(element, id)
            } else {
                onWindowSettled?(element, id)
            }
            onWindowFrameChanged?(id)
            return
        case kAXFocusedWindowChangedNotification:
            adoptFocusIfFrontmost(element)
        case kAXWindowCreatedNotification:
            noteWindowOpening(element)
            reportCreated(element)
        case kAXTitleChangedNotification:
            // A spinner in a title changes it many times a second, and moves nothing.
            return scheduleRefresh(after: 0.5)
        default:
            break
        }
        onWindowNotice?()
        scheduleRefresh()
    }

    private func reportCreated(_ element: AXUIElement) {
        guard onWindowCreated != nil else { return }
        focusQueue.async { [weak self] in
            var pid: pid_t = 0
            guard let self, self.isStandardWindow(element), let id = AXPrivate.windowID(of: element),
                  AXUIElementGetPid(element, &pid) == .success else { return }
            DispatchQueue.main.async { self.onWindowCreated?(element, id, pid) }
        }
    }

    /// Only the frontmost app's focus is the user's. Apps in the background (Android Studio, for
    /// one) move focus between their own windows while another app is in use, and following that
    /// pulled the selection off the window just picked — so ⌥M maximized the wrong one. The
    /// activation notice can trail the app's own focus notice, so a background app gets one more
    /// look a moment later; activating it also adopts its focused window through `appActivated`.
    ///
    /// The app is asked which window it is in rather than taking the one in the notice, which can be
    /// a dialog, a find bar, or a window that has closed (see `FocusedWindow`).
    private func adoptFocusIfFrontmost(_ element: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        let isFront = { RunningApps.frontmostPID == pid }
        let appElement = AXPrivate.application(pid)
        if isFront() {
            adoptFocusedWindow(of: pid, appElement: appElement, triesLeft: 3, noticed: element)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            guard isFront() else {
                Diagnostics.note("ignored focus of background pid=\(pid)")
                return
            }
            self.adoptFocusedWindow(of: pid, appElement: appElement, triesLeft: 3, noticed: element)
        }
    }

    /// Follows focus changes the user made themselves, but not the ones an application reports
    /// while we are still steering it towards a different window — otherwise an app that briefly
    /// re-focuses its previous window drags the selection back there.
    ///
    /// A brand new window takes focus before the enumeration has seen it, so an id we do not know
    /// yet is remembered and adopted on the next refresh instead of being dropped.
    func adoptExternalFocus(_ id: CGWindowID, element: AXUIElement) {
        if let pending = WindowFocuser.pendingTargetID, pending != id { return }
        if hasMovedOn(id) { return }
        guard model.windows.contains(where: { $0.id == id }) else {
            pendingExternalFocusID = id
            pendingFocusPID = nil
            noteWindowOpening(element)
            return
        }
        pendingExternalFocusID = nil
        // A window just sent away from an empty workspace can still hold its app's focus; that
        // must not pull the selection off the empty slot the user is looking at.
        // The news of the focus can come before that of the desktop it is on.
        // Nor is a monitor the user has just clicked on known yet.
        if model.emptySlot != nil || model.monitors.count > 1 { refreshSpaceState() }
        if let slot = model.emptySlot,
           model.windows.first(where: { $0.id == id })?.spaceID != slot.spaceID {
            Diagnostics.note("ignored focus of \(id), on another workspace than the empty one in view")
            return
        }
        model.followFocus(to: id)
    }

    /// Whether the user has gone on from a window WindowQueue focused, with the wheel, to one that gets its
    /// focus in a moment. The notice of the first is old news then.
    var hasMovedOn: (CGWindowID) -> Bool = { _ in false }

    /// The window to select in an app that names none of its windows, the one of it in front. None
    /// when one of them in view is selected already. The pointer focuses windows without raising them.
    static func front(of pid: pid_t, among windows: [ManagedWindow], frontToBack: [CGWindowID], selected: CGWindowID?) -> CGWindowID? {
        if let selected, frontToBack.contains(selected), windows.contains(where: { $0.id == selected && $0.pid == pid }) { return nil }
        let its = Set(windows.filter { $0.pid == pid && !$0.isMinimized }.map(\.id))
        return frontToBack.first(where: its.contains)
    }

    /// What to do about the window found to have the keyboard.
    enum FrontWindow { case select, remember, ignore }

    /// - Parameters:
    ///   - isShown: whether it is on a desktop in view, nil for a window that is not in the queue.
    ///   - slotIsElsewhere: an empty workspace is in view, and the window is not on it.
    static func frontWindow(isShown: Bool?, slotIsElsewhere: Bool) -> FrontWindow {
        guard let isShown else { return .remember }
        return isShown && !slotIsElsewhere ? .select : .ignore
    }

    /// The selection was to go to the window with the keyboard, but an aim is up.
    var onFollowPutOff: () -> Void = {}

    /// Selects the window that has the keyboard, for when its app gives no notice of it. It had the
    /// focus before the user went to an empty workspace and has it still on the way back, say. One on a
    /// desktop out of sight is not where the user is.
    func followFront() {
        guard WindowFocuser.pendingTargetID == nil, SpaceSwitcher.destination == nil,
              let pid = RunningApps.frontmostPID, pid != getpid() else { return }
        let queued = Set(model.windows.map(\.id)), requests = WindowFocuser.requestCount
        let selected = model.selectedID
        focusQueue.async { [weak self] in
            guard let id = FocusedWindow.of(pid: pid, isQueued: queued.contains) else { return }
            DispatchQueue.main.async {
                // Not over a choice made while the app was answering.
                guard let self, RunningApps.frontmostPID == pid, WindowFocuser.requestCount == requests,
                      self.model.selectedID == selected, selected != id else { return }
                guard self.model.aimingID == nil else {
                    self.onFollowPutOff()
                    return
                }
                let window = self.model.windows.first { $0.id == id }
                switch Self.frontWindow(isShown: window.map { $0.spaceID.map(SpacesBridge.shared.isShowing) ?? false },
                                        slotIsElsewhere: self.model.emptySlot.map { $0.spaceID != window?.spaceID } ?? false) {
                case .select:
                    self.model.followFocus(to: id)
                case .remember:
                    self.pendingExternalFocusID = id
                    self.pendingFocusPID = pid
                    self.scheduleRefresh()
                case .ignore: break
                }
            }
        }
    }

    /// Remembers where a window an app is opening should go, before the enumeration sees it.
    private func noteWindowOpening(_ element: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        model.noteWindowOpening(pid: pid)
    }

    /// Picks up a focus change that arrived before its window was in the queue.
    func adoptPendingFocus() {
        guard let id = pendingExternalFocusID else { return }
        guard model.windows.contains(where: { $0.id == id }) else { return }
        let pid = pendingFocusPID
        pendingExternalFocusID = nil
        pendingFocusPID = nil
        // Found by asking rather than by its app's notice, it may have lost the keyboard since.
        if let pid, RunningApps.frontmostPID != pid { return }
        if let target = WindowFocuser.pendingTargetID, target != id { return }
        // The user may have gone to an empty workspace while the window was being listed.
        if let slot = model.emptySlot, model.windows.first(where: { $0.id == id })?.spaceID != slot.spaceID { return }
        if hasMovedOn(id) { return }
        model.select(id: id, announce: false)
    }

    // MARK: - Workspace notifications

    /// Looks at a just-launched app's windows every 50 ms (for up to 5 s) and reports the first
    /// standard one, which its own created notification would come too early to be heard for.
    private func watchForFirstWindow(of pid: pid_t, app: NSRunningApplication, tries: Int = 0) {
        guard tries < 100, !app.isTerminated, awaitsNewWindow() else { return }
        focusQueue.async { [weak self] in
            guard let self else { return }
            let window = AXPrivate.application(pid)
                .attribute(kAXWindowsAttribute, as: [AXUIElement].self)?
                .first { self.isStandardWindow($0) && AXPrivate.windowID(of: $0) != nil }
            let id = window.flatMap(AXPrivate.windowID(of:))
            DispatchQueue.main.async {
                if let window, let id {
                    self.onWindowCreated?(window, id, pid)
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.watchForFirstWindow(of: pid, app: app, tries: tries + 1)
                }
            }
        }
    }

    @objc private func appLaunched(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        RunningApps.forgetPolicy(of: app)
        guard app.activationPolicy == .regular else { return }
        scheduleRefresh()
        guard let pid = RunningApps.pid(of: app) else { return }
        registerObserver(for: pid)
        if awaitsNewWindow() { watchForFirstWindow(of: pid, app: app) }
        // An app that has only just launched accepts the registration but never delivers: its
        // accessibility side is not up yet. Register again once it has had time to start.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !app.isTerminated else { return }
            self.registerObserver(for: pid, replacing: true)
            // The window it opened with was focused before anyone was listening.
            self.focusQueue.async {
                guard let focused = FocusedWindow.of(AXPrivate.application(pid)) else { return }
                DispatchQueue.main.async { self.onWindowSettled?(focused.element, focused.id) }
            }
        }
    }

    @objc private func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else { return }
        let pid = app.processIdentifier
        // Helpers come and go all the time; one that had no window changes nothing.
        if AppsToAsk.quitMatters(pid: pid, bundleID: app.bundleIdentifier,
                                 queued: model.windows.map { ($0.pid, $0.bundleID) }) {
            scheduleRefresh()
        }
        guard pid > 0 else { return }
        accessibilityEnabledPIDs.remove(pid)
        accessibilityEscalatedPIDs.remove(pid)
        unregisterObserver(for: pid)
    }

    @objc private func appActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let pid = RunningApps.pid(of: app)
        else { return }
        registerObserver(for: pid)
        let appElement = AXPrivate.application(pid)
        // Some applications only honour the request while they are frontmost; the next refresh
        // asks again, off the main thread.
        accessibilityEnabledPIDs.remove(pid)
        // An app just started is activated before it has a window, and its focus notice comes before
        // it can be heard, so its first window is asked for until it is there.
        let isNew = app.launchDate.map { Date().timeIntervalSince($0) < 10 } ?? false
        adoptFocusedWindow(of: pid, appElement: appElement, triesLeft: isNew ? 30 : 5)
        scheduleRefresh()
    }

    /// Follows the focus to the window an activated app has focused. With `triesLeft` an app that
    /// has none yet, or is too busy to say, is asked again every 0.1 s for as long as it stays in
    /// front; after that the window it gave notice of is taken at its word.
    private func adoptFocusedWindow(of pid: pid_t, appElement: AXUIElement, triesLeft: Int,
                                    noticed: AXUIElement? = nil, since: (selected: CGWindowID?, requests: UInt64)? = nil) {
        let since = since ?? (model.selectedID, WindowFocuser.requestCount)
        // Asked off the main thread: activation comes with every Space switch, while the app is
        // still busy drawing it, and waiting on its answer here holds up the strip's redraw.
        let queued = Set(model.windows.map(\.id))
        focusQueue.async { [weak self] in
            var focused = FocusedWindow.of(appElement, isQueued: queued.contains)
            if focused == nil, triesLeft == 0, let noticed {
                focused = AXPrivate.windowID(of: noticed).map { (id: $0, element: noticed) }
            }
            // Some apps name no window at all, focused or not. The one of theirs in front has the keyboard.
            var frontToBack: [CGWindowID] = []
            if focused == nil, triesLeft == 0, noticed == nil,
               appElement.attribute(kAXWindowsAttribute, as: [AXUIElement].self)?.isEmpty ?? true {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
                frontToBack = (list ?? []).compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
            }
            DispatchQueue.main.async { [focused, frontToBack] in
                guard let self else { return }
                // It can have answered late, with another app in front by now.
                guard RunningApps.frontmostPID == pid else { return }
                if let focused {
                    self.onWindowSettled?(focused.element, focused.id)
                    self.adoptExternalFocus(focused.id, element: focused.element)
                } else if triesLeft > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                        guard RunningApps.frontmostPID == pid else { return }
                        self?.adoptFocusedWindow(of: pid, appElement: appElement, triesLeft: triesLeft - 1,
                                                 noticed: noticed, since: since)
                    }
                } else if pid != getpid(), SpaceSwitcher.destination == nil,
                          // Not over a choice made while it was being asked.
                          since == (self.model.selectedID, WindowFocuser.requestCount), let id = Self.front(of: pid, among: self.model.windows, frontToBack: frontToBack, selected: self.model.selectedID) {
                    self.adoptExternalFocus(id, element: appElement)
                }
            }
        }
    }

    @objc private func activeSpaceChanged() {
        refreshSpaceState()
        scheduleRefresh()
    }
}
