import AppKit
import ApplicationServices

/// Discovers standard windows of every regular application and keeps the queue in sync.
///
/// Accessibility notifications drive updates; a slow timer reconciles anything the notifications
/// miss (some apps are sloppy about posting them).
final class WindowEnumerator {
    private let model: WindowQueueModel
    private var observers: [pid_t: AXObserver] = [:]
    private var refreshWorkItem: DispatchWorkItem?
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
    var onWindowResized: ((AXUIElement) -> Void)?
    /// Told when a window moves or takes focus.
    var onWindowSettled: ((AXUIElement) -> Void)?
    /// Told when a window's frame changed by hand: a move or a resize, never a focus change.
    var onWindowFrameChanged: ((AXUIElement) -> Void)?
    /// Told the moment an app makes a new standard window, before any enumeration has seen it, so
    /// it can be put where it belongs before it has been on show anywhere else for long.
    var onWindowCreated: ((AXUIElement, CGWindowID, pid_t) -> Void)?
    /// Whether `onWindowCreated` is waiting for a window. A freshly launched app's notifications do
    /// not arrive at first, so while this holds its window list is watched instead.
    var awaitsNewWindow: () -> Bool = { false }

    /// A window that took focus before we had it in the queue, adopted once it appears.
    private var pendingExternalFocusID: CGWindowID?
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

        for (pid, _) in candidateApplications() {
            registerObserver(for: pid)
        }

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

        enumerationQueue.async { [weak self] in
            guard let self else { return }
            let candidates = self.candidateApplications()
            let names = Dictionary(candidates.map {
                ($0.pid, AppInfo(name: $0.app.localizedName ?? "Unknown", bundleID: $0.app.bundleIdentifier))
            }, uniquingKeysWith: { first, _ in first })
            // One whose quit went unnoticed (it was known only by -1 then) loses its observer. Only
            // the ones no longer listed are looked up: each lookup asks LaunchServices.
            let gone = observed.filter { !names.keys.contains($0) && NSRunningApplication(processIdentifier: $0) == nil }
            let needsAccessibility = Set(names.keys.filter { !enabled.contains($0) })
            let result = self.enumerate(names: names,
                                        enable: needsAccessibility,
                                        mayEscalate: Set(names.keys.filter { !escalatedBefore.contains($0) }),
                                        currentSpaceID: currentSpaceID,
                                        everListed: everListed)

            DispatchQueue.main.async {
                self.isRefreshing = false
                // An app missed at launch (its process id was not known yet) gets its observer here.
                for pid in names.keys { self.registerObserver(for: pid) }
                for pid in gone { self.unregisterObserver(for: pid) }
                self.accessibilityEnabledPIDs.formUnion(needsAccessibility)
                self.accessibilityEscalatedPIDs.formUnion(result.escalated)
                self.everListedPIDs.formUnion(result.listed)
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
                           enable: Set<pid_t>,
                           mayEscalate: Set<pid_t>,
                           currentSpaceID: UInt64?,
                           everListed: Set<pid_t>) -> EnumerationResult {
        var discovered: [CGWindowID: ManagedWindow] = [:]
        var escalated: Set<pid_t> = []

        // 1. Every real window, on every Space.
        let server = serverWindows()
        var suspectedPopups = Self.popupSuspects(in: server)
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

        // 2. Anything AX can see right now: real titles, elements and minimised state.
        var axCapablePIDs: Set<pid_t> = []
        /// Apps whose accessibility tree lists real windows, so geometry never has to guess for them.
        var axListedPIDs: Set<pid_t> = []
        for (pid, app) in names {
            let appElement = AXPrivate.application(pid)
            if enable.contains(pid) { enableAccessibility(pid: pid, appElement: appElement) }

            guard var windows = appElement.attribute(kAXWindowsAttribute, as: [AXUIElement].self) else {
                continue
            }
            if windows.isEmpty, mayEscalate.contains(pid) {
                escalated.insert(pid)
                if escalateAccessibility(pid: pid, appElement: appElement) {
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
                // The accessibility API vouches for this one as a real, standard window.
                suspectedPopups.remove(id)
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

        // 3. Whatever still looks like a popup and nothing vouched for is one — but only from an app
        // that shows no windows through accessibility at all. An app that does list them, like a
        // terminal, has simply left the windows on another Space out of that list, and guessing from
        // geometry there drops real windows: a small terminal sitting inside a big one is not a
        // popup, and it would come and go from the strip as the user moves between workspaces.
        for id in suspectedPopups {
            guard let window = discovered[id],
                  !axListedPIDs.contains(window.pid), !everListed.contains(window.pid)
            else { continue }
            Diagnostics.note("dropping suspected popup id=\(id) \(window.appName) — \(window.title)")
            discovered.removeValue(forKey: id)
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

        // Deterministic first population: grouped by Space, then by creation order.
        let ordered = discovered.values.sorted {
            ($0.spaceID ?? .max, $0.id) < ($1.spaceID ?? .max, $1.id)
        }
        noteUnreadableApps(discovered: discovered, names: names, currentSpaceID: currentSpaceID)
        return EnumerationResult(windows: ordered, escalated: escalated, listed: axListedPIDs)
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
    private func escalateAccessibility(pid: pid_t, appElement: AXUIElement) -> Bool {
        let ok = appElement.setAttribute("AXEnhancedUserInterface", value: kCFBooleanTrue)
        if Diagnostics.isEnabled {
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

    /// Windows that sit almost entirely inside a much larger window of the same application.
    ///
    /// Tab hover cards, menus, download bubbles and tooltips are ordinary layer-0 windows as far as
    /// the WindowServer is concerned, and for an application that hides its accessibility tree —
    /// Chrome, precisely the one that draws most of them — there is nothing else to tell them apart
    /// from real windows. Geometry does: a popup belongs to the window it pops out of. These are
    /// only suspects; the accessibility API gets the final word where it can see the window.
    private static func popupSuspects(in windows: [ServerWindow]) -> Set<CGWindowID> {
        let byApp = Dictionary(grouping: windows, by: \.pid)
        var suspects: Set<CGWindowID> = []

        for siblings in byApp.values where siblings.count > 1 {
            for child in siblings {
                // A popup has no title of its own; a window with one is somebody's real window,
                // however it happens to be placed. (Without Screen Recording access no window has a
                // title here, and the geometry alone has to do.)
                guard child.title.isEmpty else { continue }
                let childArea = child.frame.width * child.frame.height
                let isInsideSibling = siblings.contains { parent in
                    // Two windows on different workspaces can occupy the same coordinates without
                    // having anything to do with each other.
                    guard parent.id != child.id, parent.spaceID == child.spaceID else { return false }
                    let parentArea = parent.frame.width * parent.frame.height
                    guard childArea * 2 <= parentArea else { return false }
                    let overlap = parent.frame.intersection(child.frame)
                    guard !overlap.isNull else { return false }
                    // Mostly inside, not strictly: a tooltip near the edge can poke out a little.
                    return overlap.width * overlap.height >= childArea * 0.85
                }
                if isInsideSibling { suspects.insert(child.id) }
            }
        }
        return suspects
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
    private func serverWindows() -> [ServerWindow] {
        let raw = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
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
    private func enableAccessibility(pid: pid_t, appElement: AXUIElement) {
        let manual = appElement.setAttribute("AXManualAccessibility", value: kCFBooleanTrue)
        if Diagnostics.isEnabled {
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
        let bridge = SpacesBridge.shared
        let current = bridge.currentSpaceID
        let index = bridge.currentSpaceIndex
        let fullscreen = bridge.isCurrentSpaceFullscreen
        let order = bridge.userSpaceIDs
        let arrived = current != model.currentSpaceID
        var changed = arrived
        // The order first: the empty slot is worked out from it when the current space changes.
        if model.spaceOrder != order { model.spaceOrder = order; changed = true }
        if arrived { model.currentSpaceID = current }
        if model.currentSpaceIndex != index { model.currentSpaceIndex = index; changed = true }
        if model.currentSpaceIsFullscreen != fullscreen { model.currentSpaceIsFullscreen = fullscreen; changed = true }
        let monitors = Monitors.current()
        if model.monitors != monitors { model.monitors = monitors; changed = true }
        let monitor = NSScreen.main.flatMap(Monitors.displayID(of:))
        if model.currentMonitorID != monitor { model.currentMonitorID = monitor; changed = true }
        if arrived { onActiveSpaceChanged?() }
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

    private func scheduleRefresh() {
        refreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    // MARK: - Accessibility observers

    private func registerObserver(for pid: pid_t) {
        guard pid != ProcessInfo.processInfo.processIdentifier, observers[pid] == nil else { return }

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, refcon in
            guard let refcon else { return }
            let enumerator = Unmanaged<WindowEnumerator>.fromOpaque(refcon).takeUnretainedValue()
            enumerator.handle(notification: notification as String, element: element)
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }

        let appElement = AXPrivate.application(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for notification in Self.observedNotifications {
            AXObserverAddNotification(observer, appElement, notification as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func unregisterObserver(for pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func handle(notification: String, element: AXUIElement) {
        if notification == kAXWindowResizedNotification {
            onWindowResized?(element)
            onWindowFrameChanged?(element)
            return
        }
        if notification == kAXWindowMovedNotification {
            onWindowSettled?(element)
            onWindowFrameChanged?(element)
            return
        }
        if notification == kAXFocusedWindowChangedNotification {
            onWindowSettled?(element)
        }
        if notification == kAXWindowCreatedNotification {
            noteWindowOpening(element)
            var pid: pid_t = 0
            if let onWindowCreated, isStandardWindow(element),
               let id = AXPrivate.windowID(of: element), AXUIElementGetPid(element, &pid) == .success {
                onWindowCreated(element, id, pid)
            }
        }
        if notification == kAXFocusedWindowChangedNotification,
           let id = AXPrivate.windowID(of: element) {
            adoptFocusIfFrontmost(id, element: element)
        }
        scheduleRefresh()
    }

    /// Only the frontmost app's focus is the user's. Apps in the background (Android Studio, for
    /// one) move focus between their own windows while another app is in use, and following that
    /// pulled the selection off the window just picked — so ⌥M maximized the wrong one. The
    /// activation notice can trail the app's own focus notice, so a background app gets one more
    /// look a moment later; activating it also adopts its focused window through `appActivated`.
    private func adoptFocusIfFrontmost(_ id: CGWindowID, element: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        let isFront = { RunningApps.frontmostPID == pid }
        if isFront() {
            adoptExternalFocus(id, element: element)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            guard isFront() else {
                Diagnostics.note("ignored focus of background pid=\(pid) id=\(id)")
                return
            }
            self.adoptExternalFocus(id, element: element)
        }
    }

    /// Follows focus changes the user made themselves, but not the ones an application reports
    /// while we are still steering it towards a different window — otherwise an app that briefly
    /// re-focuses its previous window drags the selection back there.
    ///
    /// A brand new window takes focus before the enumeration has seen it, so an id we do not know
    /// yet is remembered and adopted on the next refresh instead of being dropped.
    private func adoptExternalFocus(_ id: CGWindowID, element: AXUIElement) {
        if let pending = WindowFocuser.pendingTargetID, pending != id { return }
        guard model.windows.contains(where: { $0.id == id }) else {
            pendingExternalFocusID = id
            noteWindowOpening(element)
            return
        }
        pendingExternalFocusID = nil
        // A window just sent away from an empty workspace can still hold its app's focus; that
        // must not pull the selection off the empty slot the user is looking at.
        if let slot = model.emptySlot,
           model.windows.first(where: { $0.id == id })?.spaceID != slot.spaceID {
            return
        }
        model.followFocus(to: id)
    }

    /// Remembers where a window an app is opening should go, before the enumeration sees it.
    private func noteWindowOpening(_ element: AXUIElement) {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        model.noteWindowOpening(pid: pid)
    }

    /// Picks up a focus change that arrived before its window was in the queue.
    private func adoptPendingFocus() {
        guard let id = pendingExternalFocusID else { return }
        guard model.windows.contains(where: { $0.id == id }) else { return }
        pendingExternalFocusID = nil
        if let target = WindowFocuser.pendingTargetID, target != id { return }
        model.select(id: id, announce: false)
    }

    // MARK: - Workspace notifications

    /// Looks at a just-launched app's windows every 50 ms (for up to 5 s) and reports the first
    /// standard one, which its own created notification would come too early to be heard for.
    private func watchForFirstWindow(of pid: pid_t, app: NSRunningApplication, tries: Int = 0) {
        guard tries < 100, !app.isTerminated, awaitsNewWindow() else { return }
        let window = AXPrivate.application(pid)
            .attribute(kAXWindowsAttribute, as: [AXUIElement].self)?
            .first { isStandardWindow($0) && AXPrivate.windowID(of: $0) != nil }
        if let window, let id = AXPrivate.windowID(of: window) {
            onWindowCreated?(window, id, pid)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.watchForFirstWindow(of: pid, app: app, tries: tries + 1)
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
            self.unregisterObserver(for: pid)
            self.registerObserver(for: pid)
            // The window it opened with was focused before anyone was listening.
            if let focused = AXPrivate.application(pid).attribute(kAXFocusedWindowAttribute, as: AXUIElement.self) {
                self.onWindowSettled?(focused)
            }
        }
    }

    @objc private func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        else { return }
        scheduleRefresh()
        let pid = app.processIdentifier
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
        adoptFocusedWindow(of: pid, appElement: appElement, triesLeft: isNew ? 30 : 0)
        scheduleRefresh()
    }

    /// Follows the focus to the window an activated app has focused. With `triesLeft` an app that
    /// has none yet is asked again every 0.1 s, for as long as it stays in front.
    private func adoptFocusedWindow(of pid: pid_t, appElement: AXUIElement, triesLeft: Int) {
        // Asked off the main thread: activation comes with every Space switch, while the app is
        // still busy drawing it, and waiting on its answer here holds up the strip's redraw.
        focusQueue.async { [weak self] in
            let focused = appElement.attribute(kAXFocusedWindowAttribute, as: AXUIElement.self)
            let id = focused.flatMap(AXPrivate.windowID(of:))
            DispatchQueue.main.async {
                guard let self else { return }
                if let focused { self.onWindowSettled?(focused) }
                if let focused, let id {
                    self.adoptExternalFocus(id, element: focused)
                } else if triesLeft > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                        guard RunningApps.frontmostPID == pid else { return }
                        self?.adoptFocusedWindow(of: pid, appElement: appElement, triesLeft: triesLeft - 1)
                    }
                }
            }
        }
    }

    @objc private func activeSpaceChanged() {
        refreshSpaceState()
        scheduleRefresh()
    }
}
