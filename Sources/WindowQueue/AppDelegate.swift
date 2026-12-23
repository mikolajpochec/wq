import AppKit
import ApplicationServices
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = PreferencesStore()
    private let commandStore = CustomCommandStore()
    let model = WindowQueueModel()
    private let permissions = Permissions()
    private let hotkeys = HotkeyManager()
    private let modifierTaps = ModifierTapMonitor()
    private let aimingKeys = AimingKeyCapture()
    private lazy var actionPanel = ActionPanelController(store: store)
    private let aimHighlight = AimHighlightOverlay()
    private let monitorFrame = MonitorFrameOverlay()
    /// When aiming mode last opened, for telling a double tap of the super key from two separate ones.
    private var aimingOpenedAt = Date.distantPast
    /// When the super key was last tapped with no windows to aim at, so a second tap can still be a double tap.
    private var emptyTapAt = Date.distantPast
    /// Aiming was opened with the mouse, so it offers its actions as tiles to click.
    private var aimStartedWithPointer = false
    /// Watches for a click anywhere outside WindowQueue's own panels while aiming.
    var aimClickMonitor: Any?
    /// Shows the mode once it is clear the tap was not the first half of a double tap.
    private var aimingReveal: DispatchWorkItem?
    private var dimOverlay: DimOverlay?
    private let orderStore = QueueOrderStore()
    private var search: SearchController?
    private var hoverFocus: FocusFollowsMouse?

    private var enumerator: WindowEnumerator?
    private var strip: StripController?
    private var toast: ToastController?
    private let quickMarks = QuickMarkStore.shared
    /// Waits for the key after a bind or jump shortcut.
    private let quickMarkGrabber = KeyboardGrabber()
    private lazy var tilingMenu = TilingMenuController(store: store)
    private lazy var groupPanel = GroupPanelController(store: store)
    /// Borders and name tags round the windows the user has coloured or named.
    private let windowBorders = WindowBorderController()
    private let tilePreview = TilePreviewOverlay()
    /// A group the pointer is resting on, shown without stepping into it.
    private let spaceMover = WindowSpaceMover()
    private var settingsWindow: SettingsWindowController?
    private var tour: TourWindowController?
    /// The "What's new" showcase, for features added since the user's last version.
    private var whatsNew: WhatsNewWindowController?
    /// The tour's window has the keyboard: the shortcuts and the super key tap go to its pretend
    /// desktop rather than to the real windows.
    private var tourHasKeyboard = false
    private let updates = UpdateChecker()
    private let updater = Updater()
    private var updateWindow: UpdateWindowController?
    /// Up at the top of the menu once a newer release is out, until this copy is updated.
    private let updateItem = NSMenuItem(title: "", action: #selector(showUpdate), keyEquivalent: "")
    /// Accessibility is granted, so the shortcuts can do what they promise.
    private var accessGranted = false
    private var edgeGuard: ScreenEdgeGuard?
    private let grantAccessItem = NSMenuItem(title: "Grant Accessibility Access…",
                                             action: #selector(grantAccessibility), keyEquivalent: "")
    var scrollFocusWork: DispatchWorkItem?
    /// The desktop each display had on show when the workspace last changed.
    private var shownDesktops = SpacesBridge.shared.shownSpaceByDisplay
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    private lazy var dockReservation = DockReservation(store: store)
    private var terminationSources: [DispatchSourceSignal] = []
    private var debugCommands: DebugCommands?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AXPrivate.boundAllCalls()
        HangWatchdog.start()
        DockReservation.shared = dockReservation
        dockReservation.start()
        restoreDockOnSignals()
        // A run that was killed on the way may have left the Dock holding a window.
        DockCarry.shared.release()
        Diagnostics.note("launch: trusted=\(AXIsProcessTrusted()) windowIDs=\(AXPrivate.supportsWindowNumbers) spaces=\(SpacesBridge.shared.isAvailable)")
        setUpStatusItem()

        model.scope = store.prefs.effectiveScope
        model.monitorScopeByWorkspace = store.prefs.monitorScopeByWorkspace
        model.queuePerMonitor = store.prefs.multiMonitorMode
        model.autoSortByWorkspace = store.prefs.autoSortByWorkspace
        model.onManualReorder = { [weak self] in
            self?.store.prefs.autoSortByWorkspace = false
        }
        // A tab that came to the front is the same window to the user: whatever was remembered
        // about the tab it replaced — its layout, its frame before fullscreen — is its now.
        model.onHandoff = { [weak self] old, new in
            guard let self else { return }
            self.resizeTracker.renamed(old, to: new)
            WindowMarks.shared.renamed(old, to: new)
            PreferredSizes.shared.renamed(old, to: new)
            self.quickMarks.renamed(old, to: new)
            if let frame = self.framesBeforeMaximize.removeValue(forKey: old) { self.framesBeforeMaximize[new] = frame }
            for (group, order) in self.tiledOrders where order.contains(old) {
                self.tiledOrders[group] = order.map { $0 == old ? new : $0 }
            }
        }
        updates.onAvailable = { [weak self] release, announce in
            guard let self else { return }
            self.updateItem.title = "Update Available: \(release.version)…"
            self.updateItem.isHidden = false
            if announce { self.showUpdate() }
        }
        updates.onUpToDate = { [weak self] in
            self?.updateItem.isHidden = true
            self?.toast?.showCentred(title: "WindowQueue is up to date",
                                     subtitle: "Version \(UpdateChecker.currentVersion) is the latest")
        }
        updates.onFailure = { [weak self] reason in
            self?.toast?.showCentred(title: "Couldn't check for updates", subtitle: reason)
        }
        store.$prefs
            .receive(on: RunLoop.main)
            .sink { [weak self] prefs in
                guard let self else { return }
                if prefs.checkForUpdates { self.updates.start() } else { self.updates.stop() }
                if self.model.scope != prefs.effectiveScope { self.model.scope = prefs.effectiveScope }
                if self.model.monitorScopeByWorkspace != prefs.monitorScopeByWorkspace { self.model.monitorScopeByWorkspace = prefs.monitorScopeByWorkspace }
                if self.model.queuePerMonitor != prefs.multiMonitorMode { self.model.queuePerMonitor = prefs.multiMonitorMode }
                if self.model.autoSortByWorkspace != prefs.autoSortByWorkspace { self.model.autoSortByWorkspace = prefs.autoSortByWorkspace }
                self.model.wrapsAround = prefs.cycleWrapsAround
                self.modifierTaps.modifiers = prefs.superModifier.eventFlags
                self.syncHotkeys(prefs)
                WindowTiler.respectsSizeLimits = prefs.respectWindowSizeLimits
                WindowTiler.showsPlaceholders = prefs.tilePlaceholders
                // `@Published` fires before the new value lands; read it on the next turn.
                DispatchQueue.main.async { self.dockReservation.update() }
            }
            .store(in: &cancellables)

        // On its own, not with every setting: reading the login item asks another process.
        store.$prefs
            .map(\.launchAtLogin)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { LoginItem.apply(enabled: $0) }
            .store(in: &cancellables)

        commandStore.reload()
        commandStore.startWatching()
        commandStore.$commands
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncHotkeys() }
            .store(in: &cancellables)
        commandStore.$loadError
            .compactMap { $0 }
            .sink { error in Diagnostics.note("commands file not read: \(error)") }
            .store(in: &cancellables)

        let dimOverlay = DimOverlay(store: store)
        self.dimOverlay = dimOverlay
        search = SearchController(model: model, store: store, dim: dimOverlay) { [weak self] window in
            self?.model.selectWithinReach(id: window.id, announce: false)
            self?.focus(window)
        }

        let toast = ToastController(store: store)
        self.toast = toast
        model.announcement
            .receive(on: RunLoop.main)
            .sink { window in toast.show(window) }
            .store(in: &cancellables)

        // However focus gets to a tiled window — the strip, the keyboard, hovering, a click, ⌘Tab —
        // its layout comes up with it.
        model.$selectedID
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] id in
                self?.selectionChangedAt = Date()
                self?.raiseLayoutOnceFocused(id)
                if let id { self?.quickMarks.noteFocus(id) }
            }
            .store(in: &cancellables)
        model.onFocusFollowed = { [weak self] id in self?.focusFollowed(to: id) }
        // A selected window closed some other way (its app's ⌘W, its close button): the window the
        // selection passed to comes up, as with WindowQueue's own close. Only when the user was in
        // the closed window's app; one closing in the background must not take the keyboard.
        model.onSelectionInherited = { [weak self] successor, closed in
            guard let self, RunningApps.frontmostPID == closed.pid else { return }
            self.bringUpSuccessor(successor, of: closed)
        }
        setUpTilePlaceholders()
        ScreenCapture.shared.onEnded = { [weak self] url, reason in
            let name = url?.deletingPathExtension().lastPathComponent
            self?.toast?.showCentred(title: "Recording ended", subtitle: name.map { "\($0): \(reason)" } ?? reason)
        }
        model.onWindowsArrived = { [weak self] windows in
            DispatchQueue.main.async { self?.placeLaunched(windows) }
        }

        model.$windows
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.releaseTiledWindowsThatLeft()
                self?.retileIfOrderChanged()
                self?.keepAimCurrent()
            }
            .store(in: &cancellables)

        // With the queue kept to the workspace in view, going to another moves the aim, or ends it.
        model.$currentSpaceID
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.keepAimCurrent() }
            .store(in: &cancellables)

        // Whatever ended the aim in the queue ends the mode, which has the keyboard.
        model.$aimingID
            .removeDuplicates()
            .filter { $0 == nil }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.keepAimCurrent()
                self?.enumerator?.aimingEnded()
            }
            .store(in: &cancellables)

        // A layout out of sight behind a fullscreen window waited with fitting a changed display.
        model.$maximizedID
            .removeDuplicates()
            .filter { $0 == nil }
            .delay(for: .seconds(0.5), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.relayoutOutdated() }
            .store(in: &cancellables)

        let strip = StripController(
            model: model,
            store: store,
            onSelect: { [weak self] window in
                guard let self else { return }
                // Shift-clicking while aiming adds the icon's window to the aim, or takes it out.
                if self.model.aimingID != nil, NSEvent.modifierFlags.contains(.shift) {
                    self.model.toggleAim(window.id)
                    self.aimChanged()
                    return
                }
                // A click picks a window outright, so it also settles an aim in progress.
                self.endAiming(commit: false)
                // Clicking a row greyed out behind the fullscreen window asks for that window, so
                // the queue comes back to normal first — otherwise the window would be selected
                // while still out of reach and out of the cycle. (The collapsed tile hands over the
                // fullscreen window itself.)
                if self.model.isCovered(window) { self.model.endFocus() }
                self.model.select(id: window.id, announce: false)
                self.focus(window, warpCursor: false)
            },
            onHold: { [weak self] window in
                if let window {
                    toast.show(window, pinned: true)
                } else if self?.strip?.isDragging == true {
                    // Dropped mid-drag, so it goes at once rather than trailing the icon.
                    toast.hideNow()
                } else {
                    toast.endHold()
                }
            },
            onClose: { [weak self] window in self?.close(window) },
            onScroll: { [weak self] steps, monitor in self?.scrolled(by: steps, onStripOf: monitor) }
        )
        strip.onHiddenStackHold = { [weak self] hidden in
            guard let self else { return }
            guard let first = hidden.first else {
                toast.endHold()
                return
            }
            let combo = self.store.prefs.combo(for: .toggleMaximize).displayString
            // The fullscreen window is the one in front.
            let count = hidden.count - 1
            toast.show(title: "+\(count) window\(count == 1 ? "" : "s") hidden",
                       subtitle: "\(combo) restores the maximized window and brings them back",
                       beside: first.id, pinned: true)
        }
        self.strip = strip
        toast.anchorProvider = { [weak self, weak strip] id in
            // A window shown in the group's strip is named there; the group's entry in the main
            // strip is not where the user is looking.
            if let inGroup = self?.groupPanel.rowFrame(for: id) { return inGroup }
            guard let strip, let frame = strip.rowFrame(for: id) else { return nil }
            return (frame, strip.side)
        }
        toast.tiledMatesProvider = { [weak self] id in
            // Mates on the window's own workspace only: those are the ones laid out with it.
            guard let model = self?.model, let group = model.tiledGroup(of: id),
                  let window = model.windows.first(where: { $0.id == id }) else { return nil }
            return model.tiledWindowsInQueueOrder(group).filter { $0.spaceID == window.spaceID }
        }
        toast.everyAnchorProvider = { [weak self, weak strip] id in
            // Aiming shows the name on every strip, but a window listed in the group's strip lives
            // on that one only — the main strip holds the group's single entry, not the window.
            if let inGroup = self?.groupPanel.rowFrame(for: id) { return [inGroup.frame] }
            return strip?.rowFramesOnEveryStrip(for: id) ?? []
        }
        groupPanel.stripFrameProvider = { [weak strip] in strip?.contentFrame() }
        groupPanel.entryFrameProvider = { [weak strip] id in strip?.groupEntryFrame(for: id) }
        actionPanel.stripFrameProvider = { [weak strip] in strip?.contentFrame() }
        actionPanel.onPick = { [weak self] action in self?.pick(action) }
        groupPanel.onHover = { [weak self] window in
            guard self != nil else { return }
            if let window {
                toast.show(window, pinned: true)
            } else {
                toast.endHold()
            }
        }
        groupPanel.onClose = { [weak self] window in self?.close(window) }
        strip.onContextMenu = { [weak self] window, view, point in
            guard let self else { return }
            self.showMarkMenu(for: self.markTargets(around: window), in: view, at: point)
        }
        groupPanel.onContextMenu = { [weak self] window, view, point in
            guard let self else { return }
            self.showMarkMenu(for: self.markTargets(around: window), in: view, at: point)
        }
        model.$groups
            .receive(on: RunLoop.main)
            .sink { [weak self] groups in WindowMarks.shared.syncGroups(groups, away: self?.model.awayGroupIDs ?? []) }
            .store(in: &cancellables)
        model.$windows
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                // The queue as it is now, not as it was when this was sent.
                let live = Set(self.model.windows.map(\.id))
                // One out of the queue but not closed (its app hidden, say) keeps what it was given.
                let known = live.union(SpacesBridge.existing(self.model.absentIDs))
                WindowMarks.shared.prune(keeping: known)
                PreferredSizes.shared.prune(keeping: known)
                WindowTiler.prune(keeping: known)
                self.quickMarks.refresh(from: self.model.windows, known: known)
                self.edgeGuard?.prune(keeping: known)
                self.framesBeforeMaximize = self.framesBeforeMaximize.filter { known.contains($0.key) }
            }
            .store(in: &cancellables)
        groupPanel.onBack = { [weak self] in
            guard let self else { return }
            // While aiming, back out of the group the aim is in, as the key away from the screen does.
            if model.aimInsideGroupID != nil {
                model.leaveAimedGroup()
                aimChanged()
            } else {
                model.closeOpenGroup()
            }
        }
        groupPanel.onPick = { [weak self] window in
            // As on the main strip, a click picks a window outright and settles an aim in progress.
            self?.endAiming(commit: false)
            // One behind a fullscreen window ends that, as on the main strip.
            self?.model.selectWithinReach(id: window.id, announce: false)
            self?.focus(window, warpCursor: false)
        }
        // Dragging a window along the group's strip reorders the group, and a tiled group is laid
        // out again in the new order, as the move shortcuts do.
        groupPanel.onMove = { [weak self] window, place in
            self?.model.move(window.id, toPlaceInGroup: place)
        }
        groupPanel.onDragTarget = { [weak self] window, place in
            guard let self else { return }
            let order = window.flatMap { self.model.queueAfterMoving($0.id, toPlaceInGroup: place) }
            self.previewTilePlacement(of: window, in: order ?? self.model.windows)
        }
        strip.onDragTarget = { [weak self] window, target in
            self?.previewTilePlacement(of: window, at: target)
        }
        // The workspace badge stands for the workspace itself: clicking it opens aiming mode, which
        // is the keyboard-free way into everything the mode can do.
        strip.onBadgeTap = { [weak self] monitor in
            guard let self, self.model.aimingID == nil else { return }
            switch self.model.visit(stripOn: monitor) {
            case .stay: break
            case .nothing: return
            case .go(let monitor): self.enumerator?.goTo(monitor: monitor, for: .aim)
            }
            self.beginAiming(fromPointer: true)
        }
        // Hovering a group names it; opening it is a click, so the pointer can cross the strip
        // without strips unfolding under it.
        strip.onGroupHover = { [weak self] hovered in
            guard self != nil else { return }
            guard let hovered else {
                toast.endHold()
                return
            }
            let count = hovered.group.ids.count
            toast.show(title: "Group \(hovered.group.id), \(count) windows",
                       subtitle: "Click to open it in a strip of its own",
                       beside: hovered.row.id, pinned: true)
        }
        // A strip peeking out in invisible mode carries its open group's strip along.
        strip.onPeekChanged = { [weak self] in self?.syncGroupPanel() }
        // The group's strip goes by the queue, by the settings (the strip's side, the size of the
        // icons) and by where the strip is, so it follows the strip.
        strip.onSynced = { [weak self] in self?.syncGroupPanel() }

        modifierTaps.modifiers = store.prefs.superModifier.eventFlags
        KeyboardGrabber.onSwallow = { [weak self] in self?.modifierTaps.cancel(keyAt: $0) }
        modifierTaps.onTap = { [weak self] in
            // The tour watches its own window for the tap.
            guard let self, !self.tourHasKeyboard, !ShortcutRecording.shared.isActive else { return }
            self.toggleAiming(at: self.modifierTaps.lastTapAt)
        }

        // Hover focus never moves the pointer: the pointer is already where the user wants it.
        let hoverFocus = FocusFollowsMouse(model: model, store: store) { [weak self] window in
            guard let self else { return }
            // A focus waiting for the wheel to rest, or still being checked up on, would take the
            // keyboard back. One on its way to this very window needs no help.
            self.cancelScrollFocus()
            guard WindowFocuser.pendingTargetID != window.id else { return }
            if FocusFollowsMouse.callsOff(pending: WindowFocuser.pendingTargetID, hovering: window.id) {
                WindowFocuser.cancel()
            }
            let siblings = self.model.windows.count { $0.pid == window.pid }
            self.raiseLayoutOnceFocused(window.id)
            let frontBefore = RunningApps.frontmostPID
            guard !self.store.prefs.focusFollowsMouseRaises,
                  WindowFocuser.focusWithoutRaising(window)
            else {
                WindowFocuser.focus(window, siblingCount: siblings)
                self.followToMonitor(of: window, for: .focus(window.id))
                return
            }
            self.followToMonitor(of: window, for: .hover)
            // Some applications keep the keyboard on whichever of their windows had it, however
            // they are asked — Ghostty does. Typing where the pointer is matters more than leaving
            // the stacking order alone, so an attempt that did not land is followed by a real raise.
            let requests = WindowFocuser.requestCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                let isInFront = WindowFocuser.requestCount == requests && [window.pid, frontBefore].contains(RunningApps.frontmostPID)
                let next = FocusFollowsMouse.afterHover(
                    isNewerRequest: WindowFocuser.requestCount != requests,
                    canRaise: self.store.prefs.focusFollowsMouse && self.hoverFocus?.isSuspended() != true,
                    isAppInFront: isInFront, isStillSelected: self.model.selectedID == window.id,
                    hasLanded: { WindowFocuser.isFocused(window) },
                    isStillMeant: {
                        FocusFollowsMouse.windowUnderPointer(isKnown: { id in self.model.windows.contains { $0.id == id } }) == window.id
                            && !FocusFollowsMouse.launcherHasKeyboard()
                    })
                switch next {
                case .leave: break
                case .followFront: self.enumerator?.followFront()
                case .raise:
                    Diagnostics.note("hover focus did not land on \(window.id); raising it")
                    WindowFocuser.focus(window, siblingCount: siblings)
                    self.followToMonitor(of: window, for: .focus(window.id))
                }
            }
        }
        hoverFocus.isSuspended = { [weak self] in
            guard let self else { return false }
            // Nor while a jump to another desktop is under way: whatever slides under the pointer
            // on the way is not where the user is going, and focusing it would turn the jump back.
            return self.model.aimingID != nil || self.search?.isOpen == true || self.tourHasKeyboard
                || OwnWindows.justPresented || NSApp.modalWindow != nil
                || SpaceSwitcher.destination != nil || WindowDragMover.isCarrying
        }
        hoverFocus.start()
        self.hoverFocus = hoverFocus

        aimingKeys.onKey = { [weak self] press in
            // One still on its way when the mode ended was meant for the mode.
            guard let self, self.aimingKeys.isActive else { return }
            self.handleAimingPress(press)
        }
        aimingKeys.claimsKey = { [weak self] keyCode, flags in
            guard let self else { return false }
            return AimingKeyCapture.claimed(keyCode: keyCode, flags: flags, prefs: self.store.prefs,
                                            commands: self.commandStore.commands) != nil
        }
        aimingKeys.onShortcut = { [weak self] keyCode, flags, repeated in
            guard let self, self.aimingKeys.isActive else { return }
            let target = HotkeyManager.target(forAimingKey: keyCode, flags: flags, prefs: self.store.prefs,
                                              commands: self.commandStore.commands)
            guard !repeated || AimingKeyCapture.actsOnRepeat(target) else { return }
            switch target {
            case .action(let action): self.perform(action)
            case .command(let command): self.run(command)
            case nil: break
            }
        }
        tilingMenu.obstacleProvider = { [weak self] in self?.actionPanel.frame }
        tilingMenu.anchorProvider = { [weak self, weak strip] ids in
            guard let first = ids.first, let last = ids.last else { return nil }
            // Aimed inside a group, the windows are shown in the group's own strip; the menu belongs
            // beside those icons, not beside the group's single entry in the main strip.
            if let group = self?.groupPanel,
               let start = group.rowFrame(for: first), let end = group.rowFrame(for: last) {
                return (start.frame.union(end.frame), start.side)
            }
            guard let strip, let start = strip.rowFrame(for: first), let end = strip.rowFrame(for: last)
            else { return nil }
            return (start.union(end), strip.side)
        }
        aimingKeys.onDismiss = { [weak self] in self?.endAiming(commit: false) }
        tilingMenu.onPick = { [weak self] in self?.tileAimedWindows() }

        hotkeys.onAction = { [weak self] action in self?.perform(action) }
        hotkeys.onCommand = { [weak self] command in self?.run(command) }
        // While a grab reads keys as hot keys it needs every combo, WindowQueue's own included, as
        // its tap takes them; its shortcuts reach it from there.
        SecureInputKeyRouter.shared.onActiveChange = { [weak self] _ in self?.syncHotkeys() }
        ShortcutRecording.shared.$isActive
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main) // `@Published` fires before the value is in place
            .sink { [weak self] _ in self?.syncHotkeys() }
            .store(in: &cancellables)
        debugCommands = DebugCommands { [weak self] words in self?.runDebugCommand(words) }
        debugCommands?.start()
        // Until Accessibility is granted the shortcuts would swallow their keys and do nothing.
        syncHotkeys()

        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] note in
                guard let self, let window = note.object as? NSWindow,
                      window === self.settingsWindow?.window || window === self.tour?.window
                      || window === self.updateWindow?.window || window === self.whatsNew?.window else { return }
                // Back to living in the menu bar once none of our windows is left open.
                let others = [self.settingsWindow?.window, self.tour?.window, self.updateWindow?.window,
                              self.whatsNew?.window].compactMap { $0 }
                    .filter { $0 !== window && $0.isVisible }
                if others.isEmpty { NSApp.setActivationPolicy(.accessory) }
                self.enumerator?.refresh()
            }
            .store(in: &cancellables)

        // A new user meets the tour, which asks for Accessibility in its own words; the system's
        // prompt on top of it would only be a second dialog saying less.
        // One cut short by a restart, as when Screen Recording is granted, goes on where it was.
        let tourPage = TourProgress().pageAtLaunch(completed: store.prefs.onboardingCompleted)
        let unseen = ShowcasedFeature.unseen(in: store.prefs.seenNewFeatures)
            .filter(ShowcasedFeature.new(in: UpdateChecker.currentVersion).contains)
        if let tourPage {
            openTour(at: tourPage)
        } else if !unseen.isEmpty {
            // Someone updating from an older version: the new features they haven't seen yet.
            showWhatsNew(unseen)
        }
        permissions.requestAndWait(prompt: tourPage == nil) { [weak self] in
            guard let self else { return }
            Diagnostics.note("accessibility granted, starting enumeration")
            self.accessGranted = true
            self.grantAccessItem.isHidden = true
            self.syncHotkeys()
            self.modifierTaps.start()
            // The saved order can only be applied once there is something to apply it to.
            // `@Published` fires from `willSet`, so the model still holds the old value when a
            // subscriber runs. Hopping to the next turn of the run loop is what makes the queue
            // actually be there to reorder.
            self.model.$windows
                .filter { !$0.isEmpty }
                .prefix(1)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    self.orderStore.restore(into: self.model)
                    self.orderStore.startSaving(self.model)
                }
                .store(in: &self.cancellables)

            let enumerator = WindowEnumerator(model: self.model)
            let edgeGuard = ScreenEdgeGuard(store: self.store)
            self.edgeGuard = edgeGuard
            enumerator.onWindowResized = { element, id in edgeGuard.windowResized(element, id: id) }
            enumerator.onWindowSettled = { element, id in edgeGuard.windowSettled(element, id: id) }
            // Focus changes arrive as "settled" too, and focusing a window is not moving it.
            enumerator.onWindowFrameChanged = { [weak self] id in
                self?.windowBorders.noteActivity()
                self?.windowFrameChanged(id)
            }
            // A drag's last frame changes can be reported after the button is already up.
            self.mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                let isDown = event.type == .leftMouseDown
                WindowTiler.noteMouse(isDown: isDown, at: CGEvent(source: nil)?.location ?? .zero)
                if !isDown { self?.lastMouseUp = Date() } else { self?.clickedElsewhere() }
            }
            // The one above sees no clicks on our own strip and panels.
            self.ownMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
                WindowTiler.noteMouse(isDown: event.type == .leftMouseDown, at: nil)
                return event
            }
            enumerator.onFollowPutOff = { [weak self] in self?.isFollowDue = true }
            enumerator.onWindowNotice = { [weak self] in self?.windowBorders.noteActivity() }
            enumerator.onActiveSpaceChanged = { [weak self] in
                // Going to another monitor changes the workspace in use, but slides nothing.
                let shown = SpacesBridge.shared.shownSpaceByDisplay
                if let self, shown != self.shownDesktops {
                    self.shownDesktops = shown
                    SpaceSwitcher.noteTravel()
                }
                self?.keepHeldWorkspace()
                self?.relayoutOutdated()
            }
            enumerator.hasMovedOn = { [weak self] id in self?.hasMovedOn(from: id) ?? false }
            enumerator.onWindowCreated = { [weak self] element, id, pid in
                self?.launchedWindowCreated(element, id: id, pid: pid)
            }
            enumerator.awaitsNewWindow = { [weak self] in
                self?.pendingLaunches.isAwaiting(at: Date()) ?? false
            }
            self.enumerator = enumerator
            self.watchAccess()
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .sink { [weak self] _ in self?.displaysChanged() }
                .store(in: &self.cancellables)
            WindowFocuser.onGivenUp = { [weak self, weak enumerator] in
                // The wheel has picked a window that is about to get the focus.
                guard self?.scrollFocusWork == nil else { return }
                enumerator?.followFront()
            }
            enumerator.start()
            strip.start()
        }
    }

    /// A click in another app says where the user wants to be. A focus still being checked up on would
    /// take it away again. The window clicked may have had its app's focus all along, and gives no
    /// notice then, so it is asked for.
    func clickedElsewhere() {
        picks += 1
        clicks += 1
        // Whatever is clicked may lead to another desktop, a Dock icon for one.
        holdSpace = nil
        enumerator?.endMonitorHold()
        let wasScrolling = cancelScrollFocus()
        guard wasScrolling || WindowFocuser.pendingTargetID != nil, !WindowDragMover.isCarrying else { return }
        WindowFocuser.cancel()
        followFrontSoon()
    }

    /// A recording still running is finished first, or its file cannot be played.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        tour?.isQuitting = true
        if SettingsRelaunch.isAskedFor(by: SettingsRelaunch.quitSenderPath) { SettingsRelaunch.prepare() }
        guard ScreenCapture.shared.isUnfinished else { return .terminateNow }
        finishRecording { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    /// Ends the recording running, if any, then calls `then`: when the file is finished, or after 3 s.
    private func finishRecording(then: @escaping () -> Void) {
        let capture = ScreenCapture.shared
        guard capture.isUnfinished else { return then() }
        if capture.isRecording { capture.stopRecording() }
        Settling.wait(upTo: 3, until: { !capture.isUnfinished }, then: then)
    }

    /// Without Accessibility the shortcuts could only swallow keys and do nothing, ⌘Tab included,
    /// so they are let go of while access is switched off and taken up again with it.
    private func watchAccess() {
        permissions.watch { [weak self] granted in
            guard let self else { return }
            Diagnostics.note("accessibility \(granted ? "given back" : "taken away")")
            if !granted { self.endAiming(commit: false) }
            self.accessGranted = granted
            self.grantAccessItem.isHidden = granted
            self.syncHotkeys()
            if granted {
                self.modifierTaps.start()
                self.enumerator?.refresh()
            } else {
                self.modifierTaps.stop()
            }
        }
    }

    /// What is saved a while after it changes is saved now.
    private func saveBeforeQuitting() {
        orderStore.flush()
        quickMarks.flush()
    }

    func applicationWillTerminate(_ notification: Notification) {
        saveBeforeQuitting()
        DockCarry.shared.release()
        dockReservation.restore()
        SystemCommandTab.setTakenOver(false)
    }

    /// Quitting through `kill` — as `make install` does — skips `applicationWillTerminate`, and the
    /// Dock rect would outlive the app. Catch the usual signals and hand it back first.
    private func restoreDockOnSignals() {
        for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                guard let self else { exit(0) }
                self.saveBeforeQuitting()
                DockCarry.shared.release()
                self.finishRecording {
                    // Last of all: the reservation is kept up for as long as the app runs.
                    self.dockReservation.restore()
                    SystemCommandTab.setTakenOver(false)
                    exit(0)
                }
            }
            source.resume()
            terminationSources.append(source)
        }
    }

    // MARK: - Actions

    // MARK: - Aiming

    /// Aiming mode: move a highlight around the strip without focusing anything, then confirm.
    /// `time` is when the tap happened, which can be well before it is handled here when the main
    /// thread was busy; measuring the double tap by handling time made two unhurried taps (open,
    /// then leave) queued up behind a stall count as one double tap.
    private func toggleAiming(at time: Date = Date()) {
        // The finder has the keyboard; a second grab on top of it would leave it deaf to typing.
        guard store.prefs.aimingEnabled, search?.isOpen != true else { return }
        if model.aimingID != nil {
            // A second tap right on the heels of the first is a double tap, which can be bound to
            // an action of its own; later on it is the plain confirm, and a switch is one key twice.
            if store.prefs.superDoubleTapAction != nil, time.timeIntervalSince(aimingOpenedAt) < 1 {
                Diagnostics.note("aiming: tapped again after \(Int(time.timeIntervalSince(aimingOpenedAt) * 1000)) ms")
            }
            if let action = store.prefs.superDoubleTapAction,
               time.timeIntervalSince(aimingOpenedAt) < Self.doubleTapInterval {
                endAiming(commit: false)
                // Nothing of the mode should linger behind the action the double tap asked for.
                toast?.hideNow()
                perform(action)
                return
            }
            endAiming(commit: true)
        } else if let action = store.prefs.superDoubleTapAction, model.isNothingToAimAt,
                  time.timeIntervalSince(emptyTapAt) < Self.doubleTapInterval {
            // With nothing on the workspace the first tap opened no mode, but two quick taps are
            // still the double tap.
            emptyTapAt = .distantPast
            perform(action)
        } else {
            if model.isNothingToAimAt { emptyTapAt = time }
            beginAiming(at: time)
        }
    }

    /// A click anywhere that is not WindowQueue's own — the strip, a group's strip, the popups —
    /// leaves aiming mode. A global monitor sees exactly those clicks: the ones that land in our own
    /// panels are delivered to this app and never reach it, which is the distinction wanted here.
    func watchForClicksOutside() {
        guard aimClickMonitor == nil else { return }
        aimClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            guard let self, self.model.aimingID != nil else { return }
            self.endAiming(commit: false)
        }
    }

    private func stopWatchingForClicksOutside() {
        if let aimClickMonitor { NSEvent.removeMonitor(aimClickMonitor) }
        aimClickMonitor = nil
    }

    /// How long after opening aiming mode a second tap of the super key still counts as a double tap.
    private static let doubleTapInterval: TimeInterval = 0.4

    /// Aiming began while a focus was waiting for the wheel to rest.
    private var aimingCutScroll = false

    /// The mode is on screen, with its dimming, outlines and watch on clicks. A menu or a prompt can have
    /// the keyboard meanwhile, and the last window can go under it.
    var isAimingUp = false

    func beginAiming(fromPointer: Bool = false, at time: Date = Date()) {
        aimingCutScroll = cancelScrollFocus()
        endKeyPrompt()
        aimingOpenedAt = time
        aimStartedWithPointer = fromPointer
        guard !model.isNothingToAimAt else {
            Diagnostics.note("aiming: nothing to aim at")
            return
        }
        // Taking the keyboard with nothing to aim at would only swallow what is typed.
        guard let aimed = model.beginAiming() else {
            Diagnostics.note("aiming: nothing within reach")
            return
        }
        shownAim = model.aimedWindows.map(\.id)
        Diagnostics.note("aiming: begin at \(aimed.appName) \(aimed.id)")
        aimingKeys.begin()
        // Without the keyboard there is no mode, and it has ended already.
        guard aimingKeys.isActive else { return }
        isAimingUp = true
        watchForClicksOutside()

        // With a double tap bound to something, the first tap may only be the start of it: hold the
        // popup and the dimming back for as long as the second tap could still arrive, so the screen
        // does not flash the mode up and take it away again. The keys are grabbed from the off all
        // the same, so nothing typed in between reaches the app in front.
        // Whatever the aim is on when this runs, not what it was on when the mode opened: the user
        // can have stepped along the strip in the meantime, and naming the window they left would
        // undo the popup that step already put up.
        let show = { [weak self] in
            guard let self, self.model.aimingID != nil else { return }
            self.aimingReveal = nil
            self.syncActionPanel()
            self.syncAimHighlight()
            self.dimOverlay?.show()
            if let window = self.model.aimedWindow, self.model.aimedWindows.count == 1 {
                self.toast?.show(window, pinned: true, everywhere: true)
            }
        }
        aimingReveal?.cancel()
        guard store.prefs.superDoubleTapAction != nil, !fromPointer, !store.prefs.instantAiming else {
            show()
            return
        }
        let work = DispatchWorkItem(block: show)
        aimingReveal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapInterval, execute: work)
    }

    func endAiming(commit: Bool) {
        // With the last window gone there is nothing aimed at, but the mode still has the keyboard.
        guard model.aimingID != nil || aimingKeys.isActive || isAimingUp else { return }
        isAimingUp = false
        let aimed = model.aimedWindow
        model.endAiming()
        tilingMenu.hide()
        aimingKeys.end()
        stopWatchingForClicksOutside()
        aimingReveal?.cancel()
        aimingReveal = nil
        actionPanel.hide()
        aimHighlight.hide()
        dimOverlay?.hide()
        toast?.endHold()

        guard commit, let aimed else {
            // The window scrolled to never got the keyboard.
            if aimingCutScroll || isFollowDue { followFrontSoon() }
            isFollowDue = false
            return
        }
        isFollowDue = false
        model.select(id: aimed.id, announce: false)
        focus(aimed)
    }

    /// Keys while aiming. Along the strip, the arrows and [ ] move the aim; with Shift they grow a
    /// run of aimed windows, and with Option, Command or Control they carry the aimed windows along
    /// the queue. Once two or more are aimed, a menu of layouts sits beside them: Return or the arrow
    /// pointing into the screen enters it, and Return there tiles the windows.
    private func handleAimingPress(_ press: AimingKeyCapture.Press) {
        // Once the mode is in use, the next tap of the super key leaves it; it is no double tap.
        aimingOpenedAt = .distantPast
        if tilingMenu.state.isFocused {
            handleTilingMenuPress(press)
            return
        }

        let side = store.prefs.stripSide
        // A group aimed at as a whole covers several windows, but the arrow into the screen steps
        // into it rather than opening the layout menu; the menu is for a run the user built.
        let aimedGroup = model.aimedGroup
        let canTile = model.aimedWindows.count >= 2 && aimedGroup == nil

        if let step = step(for: press.key, side: side, canTile: canTile) {
            if press.moves {
                model.moveAimedGroup(by: step)
            } else if press.extends {
                model.extendAim(by: step)
            } else {
                model.moveAim(by: step)
            }
            aimChanged()
            return
        }

        switch press.key {
        // Into the screen steps into the group the aim is on; back towards the strip steps out.
        case Self.intoScreen(from: side) where aimedGroup != nil:
            model.enterAimedGroup()
            aimChanged()
        case Self.awayFromScreen(from: side) where model.aimInsideGroupID != nil:
            model.leaveAimedGroup()
            aimChanged()
        case .enter where aimedGroup != nil:
            model.enterAimedGroup()
            aimChanged()
        case .enter where canTile:
            tilingMenu.state.isFocused = true
        case _ where canTile && press.key == Self.intoScreen(from: side):
            tilingMenu.state.isFocused = true
        case .all:
            model.aimAll()
            aimChanged()
        case .enter, .space:
            endAiming(commit: true)
        case .cancel:
            endAiming(commit: false)
        default:
            break
        }
    }

    /// Which way a key moves along the strip, or nil when it does not.
    private func step(for key: AimingKeyCapture.Key, side: StripSide, canTile: Bool) -> Int? {
        switch key {
        case .back: return -1
        case .forward: return 1
        case .up, .down, .left, .right:
            let alongPrevious: AimingKeyCapture.Key = side.isVertical ? .up : .left
            let alongNext: AimingKeyCapture.Key = side.isVertical ? .down : .right
            if key == alongPrevious { return -1 }
            if key == alongNext { return 1 }
            // Across the strip the arrows lead into the menu when there is one; otherwise they
            // keep moving the aim, as they always have.
            if canTile { return nil }
            return key == .left || key == .up ? -1 : 1
        default:
            return nil
        }
    }

    /// The arrow pointing back at the strip, which steps out of a group.
    private static func awayFromScreen(from side: StripSide) -> AimingKeyCapture.Key {
        switch side {
        case .left: return .left
        case .right: return .right
        case .top: return .up
        case .bottom: return .down
        }
    }

    private static func intoScreen(from side: StripSide) -> AimingKeyCapture.Key {
        switch side {
        case .left: return .right
        case .right: return .left
        case .top: return .down
        case .bottom: return .up
        }
    }

    private func handleTilingMenuPress(_ press: AimingKeyCapture.Press) {
        let side = store.prefs.stripSide
        switch press.key {
        case .up, .back: tilingMenu.moveHighlight(by: -1)
        case .down, .forward: tilingMenu.moveHighlight(by: 1)
        case .left where side == .top || side == .bottom: tilingMenu.moveHighlight(by: -1)
        case .right where side == .top || side == .bottom: tilingMenu.moveHighlight(by: 1)
        case .enter, .space: tileAimedWindows()
        default:
            // Escape, or the arrow back towards the strip, returns to aiming.
            tilingMenu.state.isFocused = false
        }
    }

    /// Outlines the aimed windows where they actually are, for the ones on the workspace in view.
    private func syncAimHighlight() {
        guard model.aimingID != nil else {
            aimHighlight.hide()
            return
        }
        // What is on screen, on every display, as the WindowServer says — not the workspace the
        // model last read for each window, nor the one desktop of the main display.
        let onScreen = WindowTiler.onScreenWindowIDs()
        let here = model.aimedWindows.filter { onScreen.contains($0.id) }
        aimHighlight.show(here, cursor: model.aimingID,
                          animated: !store.prefs.instantAiming && store.prefs.animates(.aimCursor))
    }

    /// The tiles beside the strip, for aiming started with the mouse: what the mode's keys do, in a
    /// form a pointer can reach. What is offered follows the aim — a run of windows can be tiled and
    /// cannot be sent fullscreen, a single one is the other way round.
    private func syncActionPanel() {
        guard aimStartedWithPointer, model.aimingID != nil else {
            actionPanel.hide()
            return
        }
        let aimed = model.aimedWindows
        var actions: [AimAction] = []
        let ungroups = groupAimedAlone != nil
        if aimed.count > 1 {
            actions.append(AimAction(kind: .shortcut(.toggleGroup), title: ungroups ? "Ungroup" : "Group",
                                     symbol: ungroups ? "square.stack.3d.up.slash" : "square.stack.3d.up"))
            if model.aimedGroup == nil {
                actions.append(AimAction(kind: .confirm, title: "Tile", symbol: "square.grid.2x2"))
            }
        } else {
            actions.append(AimAction(kind: .confirm, title: "Focus", symbol: "scope"))
            actions.append(AimAction(kind: .shortcut(.toggleMaximize), title: "Fullscreen", symbol: "arrow.up.left.and.arrow.down.right"))
            if ungroups {
                actions.append(AimAction(kind: .shortcut(.toggleGroup), title: "Ungroup", symbol: "square.stack.3d.up.slash"))
            }
        }
        actions.append(AimAction(kind: .shortcut(.maximizeWindow), title: "Maximize", symbol: "rectangle.expand.vertical"))
        actions.append(AimAction(kind: .shortcut(.minimizeWindow), title: "Minimize", symbol: "minus.rectangle"))
        actions.append(AimAction(kind: .shortcut(.declutter), title: "Declutter", symbol: "rectangle.3.group"))
        actions.append(AimAction(kind: .shortcut(.closeWindow), title: "Close", symbol: "xmark"))
        actions.append(AimAction(kind: .shortcut(.labelWindow), title: "Colour", symbol: "paintpalette"))
        actions.append(AimAction(kind: .selectAll, title: "Select all", symbol: "checklist"))
        actions.append(AimAction(kind: .shortcut(.openLauncher), title: store.prefs.launcher.title,
                                 symbol: "magnifyingglass"))
        actions.append(AimAction(kind: .shortcut(.showOverview), title: "Overview", symbol: "square.grid.3x3"))
        actions.append(AimAction(kind: .shortcut(.screenshotWindow), title: "Screenshot", symbol: "camera"))
        actions.append(AimAction(kind: .shortcut(.toggleRecording),
                                 title: ScreenCapture.shared.isRecording ? "Stop" : "Record",
                                 symbol: ScreenCapture.shared.isRecording ? "stop.circle" : "record.circle"))
        actions.append(AimAction(kind: .shortcut(.toggleInvisibleStrip),
                                 title: store.prefs.invisibleStrip ? "Show strip" : "Hide strip",
                                 symbol: store.prefs.invisibleStrip ? "eye" : "eye.slash"))
        actions.append(AimAction(kind: .cancel, title: "Cancel", symbol: "escape"))
        actionPanel.show(actions)
    }

    /// A tile was clicked, which does exactly what its key does.
    private func pick(_ action: AimAction) {
        switch action.kind {
        case .shortcut(let shortcut):
            perform(shortcut)
        case .selectAll:
            model.aimAll()
            aimChanged()
        case .confirm:
            // A run of windows confirms into the tiling menu, one window into focusing it.
            if model.aimedWindows.count > 1, model.aimedGroup == nil {
                tilingMenu.state.isFocused = true
                syncActionPanel()
            } else {
                endAiming(commit: true)
            }
        case .cancel:
            endAiming(commit: false)
        }
    }

    /// Keeps the popup and the tiling menu in step with what is aimed.
    private func aimChanged() {
        // Moving the aim is the user showing their hand: the mode is theirs, so anything held back
        // for a possible double tap goes up now, in the state it is in.
        if let reveal = aimingReveal {
            reveal.cancel()
            aimingReveal = nil
            dimOverlay?.show()
        }
        shownAim = model.aimedWindows.map(\.id)
        syncGroupPanel()
        syncActionPanel()
        syncAimHighlight()
        let aimed = model.aimedWindows
        if model.aimedGroup != nil {
            // The popup would name one window of several; the group's own strip shows what is there.
            toast?.hideNow()
            tilingMenu.hide()
            return
        }
        if aimed.count >= 2 {
            toast?.hideNow()
            tilingMenu.update(for: aimed)
        } else {
            tilingMenu.hide()
            if let window = aimed.first { toast?.show(window, pinned: true, everywhere: true) }
        }
    }

    /// Windows can close or open while aiming; the outlines, the popup and the layout menu follow
    /// the aim to where it went, and the mode ends when no window is left to aim at.
    func keepAimCurrent() {
        guard aimingKeys.isActive || isAimingUp else { return shownAim = [] }
        guard model.aimingID != nil else { return endAiming(commit: false) }
        // A menu or a prompt has the keyboard, and shows the aim again when it closes.
        guard aimingKeys.isActive else { return shownAim = [] }
        let aim = model.aimedWindows.map(\.id)
        defer { shownAim = aim }
        // Not while the mode is still held back for a second tap: it goes up as it is by then.
        guard !shownAim.isEmpty, shownAim != aim, aimingReveal == nil else { return }
        aimChanged()
    }

    /// The windows the outlines and the popup are for.
    private var shownAim: [CGWindowID] = []

    private func tileAimedWindows() {
        let picked = model.aimedWindows
        guard let layout = tilingMenu.selectedLayout, picked.count >= 2 else { return }
        layoutRequest += 1
        let request = layoutRequest
        endAiming(commit: false)

        // One in macOS fullscreen has a desktop to itself, which it cannot leave and no other can join.
        let desktops = Set(SpacesBridge.shared.userSpaceIDs)
        let windows = picked.filter { BridgedWindowMove.canLeave($0.spaceID, desktops: desktops) }
        if windows.count < picked.count {
            let stranded = picked.count - windows.count
            toast?.showCentred(title: windows.count < 2 ? "Nothing to tile" : "Tiled \(windows.count) windows",
                               subtitle: "\(stranded) would not leave its workspace")
        }
        guard windows.count >= 2 else { return }

        // By default the layout goes where the first aimed window is, and the rest are carried
        // over to it. Optionally a layout wants a screen to itself: it fills the workspace, so
        // anything else living there would end up underneath it. Where it goes is then worked out
        // below; the windows that are not there yet are carried over.
        let separate = store.prefs.tileOnSeparateWorkspace
        let home = separate ? windows.last?.spaceID : windows.first?.spaceID
        var target = home
        let tiled = Set(windows.map(\.id))
        let strangersAtHome = separate && home.map { space in
            model.windows.contains { $0.spaceID == space && !$0.isMinimized && !tiled.contains($0.id) }
        } ?? false

        // Spanning workspaces is not itself a reason to go anywhere new: if the workspace the last
        // aimed window is on holds nothing but windows of this layout, the rest are carried over to
        // it. Only strangers there force the layout to look for a workspace of its own.
        if strangersAtHome {
            if let best = workspaceForLayout(of: windows, from: home) {
                // A workspace already holding nothing but windows of this layout is the cheapest
                // place for it: the rest are carried over to them. Failing that, the nearest one
                // with nothing on it — counted in the numbers the strip shows, which are the
                // numbers Mission Control shows.
                target = best.space
                Diagnostics.note("tiling on workspace \(model.workspaceNumber(ofSpace: best.space).map(String.init) ?? "?")"
                                 + " (space \(best.space)), which already holds \(best.holds) of them")
            } else {
                toast?.showCentred(title: "Tiled where they are",
                                   subtitle: "No workspace on this monitor is free for the layout, and macOS would not add one")
            }
        }

        guard let target else {
            finishTiling(windows, layout: layout)
            return
        }
        if !windows.contains(where: { $0.spaceID != target }), SpacesBridge.shared.isShowing(target) {
            finishTiling(windows, layout: layout, on: target)
            return
        }

        // The WindowServer moves what it is willing to move; a window of an application with
        // windows elsewhere is carried over by hand, as ⌥⇧N does, and the layout follows once it
        // is there.
        var stragglers: [ManagedWindow] = []
        if windows.contains(where: { $0.spaceID != target }) {
            let result = spaceMover.move(windows, to: target, queue: model.windows)
            model.relocate(result.arrived.map(\.id), toSpace: target)
            stragglers = result.leftBehind
        }
        guard stragglers.isEmpty || WindowDragMover.isCarrying else {
            let destination = target
            Diagnostics.note("tiling: carrying \(stragglers.count) window(s) to space \(destination) by hand")
            WindowDragMover.carry(stragglers, to: destination, place: { [weak self] in self?.place($0, on: $1) }) { [weak self] carried in
                guard let self else { return }
                self.model.relocate(carried.map(\.id), toSpace: destination)
                self.releaseTiledWindowsThatLeft()
                guard self.layoutRequest == request, !WindowDragMover.isCalledOff else { return }
                self.gatherAndTile(windows, on: destination, layout: layout)
            }
            return
        }
        gatherAndTile(windows, on: target, layout: layout)
    }

    /// Goes to the layout's workspace, waits for the windows to be reachable there, and lays out
    /// the ones that made it.
    private func gatherAndTile(_ windows: [ManagedWindow], on target: UInt64, layout: TileLayout) {
        let origin = SpacesBridge.shared.currentSpaceID
        // Go there, then give the windows time to show up in their apps' window lists: one that
        // arrived from, or still sits on, a workspace out of view has no accessibility element yet.
        // Focusing the last window that is there takes us along, as the model now has it, since the
        // move may just have carried it. One that stayed behind would take us to its own workspace.
        // With none there the carrier does it, which the Dock follows as it follows any activation.
        if let lead = model.last(of: windows.map(\.id), onSpace: target) {
            focus(lead, warpCursor: false)
        } else if !SpacesBridge.shared.isShowing(target) {
            // The Dock's own desktop shortcut is the quicker way there; the carrier covers the rest.
            let index = model.workspaceNumber(ofSpace: target)
            let quick = store.prefs.spaceSwitchMethod == .privateAPI
                && index.map { SpaceSwitcher.sendSystemShortcut(index: $0, toSpace: target) } == true
            if !quick, !SpaceSwitcher.jump(toSpace: target), let index {
                SpaceSwitcher.sendSystemShortcut(index: index, toSpace: target)
            }
        }
        let wanted = windows
        let destination = target
        let layoutRequest = self.layoutRequest, spaceRequest = self.spaceRequest
        // Over as soon as they are all there and can be reached, which is at once when they already
        // were; one that will not come takes the full wait.
        let unreachable = wanted.filter { $0.element == nil }
        let isGathered = {
            guard SpacesBridge.shared.isShowing(destination) else { return false }
            let spaces = SpacesBridge.shared.spaces(forWindows: wanted.map(\.id))
            return wanted.allSatisfy { spaces[$0.id] == destination }
                && unreachable.allSatisfy { WindowSpaceMover.element(for: $0) != nil }
        }
        Settling.wait(upTo: 0.9, until: isGathered) { [weak self] in
            guard let self else { return }
            // Getting there may have failed, and then the layout is made where the windows are; having
            // been there and left again is the user's doing.
            let arrived = SpacesBridge.shared.isShowing(destination)
            let isWanted = { [weak self] in
                guard let self, self.layoutRequest == layoutRequest,
                      self.spaceRequest == spaceRequest || self.requestedSpace == destination else { return false }
                let bridge = SpacesBridge.shared
                if bridge.isShowing(destination) { return true }
                guard !arrived, let current = bridge.currentSpaceID else { return false }
                // Neither still where it began nor on that monitor with its desktop yet to slide in:
                // the user went somewhere else.
                return current == origin || (origin.map(bridge.spacesSharingDisplay)?.contains(current) == false
                                             && bridge.spacesSharingDisplay(with: destination).contains(current))
            }
            // Whatever is still elsewhere is asked to come here the other way: with the workspace
            // now in view, activating a window's application brings that one window over (where
            // macOS is set up for that — the mover checks).
            var away: [ManagedWindow] = []
            if arrived {
                let before = SpacesBridge.shared.spaces(forWindows: wanted.map(\.id))
                away = wanted.filter { before[$0.id] != destination }
            }
            self.spaceMover.pullToCurrentSpace(away, while: isWanted) { [weak self] in
                self?.tileGathered(wanted, on: destination, layout: layout)
            }
        }
    }

    /// Counts the layouts asked for. One that has to gather its windows first takes a second or more,
    /// and gives way to anything asked for meanwhile.
    private var layoutRequest = 0

    /// Lays out the windows that made it to `destination`, or all of them where they are.
    private func tileGathered(_ wanted: [ManagedWindow], on destination: UInt64, layout: TileLayout) {
        let now = SpacesBridge.shared.spaces(forWindows: wanted.map(\.id))
        // A window whose workspace cannot be read at all is taken at its word and tiled: it is
        // on screen, which is what the layout needs of it.
        var gathered = wanted.filter { now[$0.id] == nil || now[$0.id] == destination }
        self.model.relocate(gathered.map(\.id), toSpace: destination)
        var tiledHere = true
        if gathered.count < 2 {
            // Nothing was gained by travelling; the layout happens where the windows are.
            Diagnostics.note("tiling in place: only \(gathered.count) of \(wanted.count) reached \(destination)")
            gathered = wanted
            tiledHere = false
        } else if gathered.count < wanted.count {
            let stranded = wanted.count - gathered.count
            Diagnostics.note("tiling without \(stranded) window(s) that would not move")
            self.toast?.showCentred(title: "Tiled \(gathered.count) windows",
                                    subtitle: "\(stranded) would not leave its workspace")
        }
        let ready = gathered.map { window -> ManagedWindow in
            var copy = window
            copy.element = WindowSpaceMover.element(for: window) ?? window.element
            return copy
        }
        self.enumerator?.refresh()
        self.finishTiling(ready, layout: layout, on: tiledHere ? destination : nil)
    }

    /// The best workspace on this monitor to put a layout on, and how many of its windows are there
    /// already.
    ///
    /// A workspace qualifies when everything on it is part of the layout: an empty one, or one that
    /// already holds some of these windows and nothing else. The more of them are there, the fewer
    /// have to travel, so that is what is preferred, and a tie goes to the nearest one. Each display
    /// owns its desktops, so only this monitor's are considered.
    private func workspaceForLayout(of windows: [ManagedWindow],
                                    from home: UInt64?) -> (space: UInt64, holds: Int)? {
        guard let home else { return nil }
        // This monitor's workspaces, in the order the user counts them — the strip's numbers and
        // Mission Control's are the same numbers, and "the next one along" has to mean that.
        let onThisDisplay = Set(SpacesBridge.shared.spacesSharingDisplay(with: home))
        let spaces = model.spaceOrder.filter { onThisDisplay.contains($0) }
        guard let origin = spaces.firstIndex(of: home) else { return nil }
        let tiled = Set(windows.map(\.id))

        var best: (space: UInt64, holds: Int, distance: Int)?
        for (index, space) in spaces.enumerated() where index != origin {
            let occupants = model.windows.filter { $0.spaceID == space && !$0.isMinimized }
            guard occupants.allSatisfy({ tiled.contains($0.id) }) else { continue }
            let candidate = (space: space, holds: occupants.count, distance: abs(index - origin))
            guard let current = best else {
                best = candidate
                continue
            }
            if candidate.holds > current.holds
                || (candidate.holds == current.holds && candidate.distance < current.distance) {
                best = candidate
            }
        }
        return best.map { (space: $0.space, holds: $0.holds) }
    }

    /// While a layout is being applied, the frame changes it causes are ours, not the user's.
    private var tilingSettledAt = Date.distantPast
    /// The order each group was last laid out in, to notice a reorder.
    private var tiledOrders: [Int: [CGWindowID]] = [:]
    private var mouseUpMonitor: Any?
    private var ownMouseMonitor: Any?
    private var lastMouseUp = Date.distantPast
    private let lateNudges = LateNudges { AnswerCheck.whenAnswering($0, every: 0.5, patience: LateNudges.patience, then: $1) }
    /// Tells a hand resize (the layout follows) from a move (the layout breaks).
    private lazy var resizeTracker: TiledResizeTracker = {
        let tracker = TiledResizeTracker()
        tracker.host = self
        return tracker
    }()
    /// The workspace each group was laid out on. A window that turns up on another one has left
    /// the layout, however it got there.
    private var tiledHomes: [Int: UInt64] = [:]

    /// Makes sure every window has a live accessibility element before it is laid out: one kept from
    /// earlier may belong to a window since replaced, and an app that lists nothing leaves none.
    /// The slow way of finding one runs off the main thread; the layout waits for it.
    private func withReachableElements(_ windows: [ManagedWindow],
                                       then: @escaping ([ManagedWindow]) -> Void) {
        let snapshot = windows
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var found: [CGWindowID: AXUIElement] = [:]
            let ready = snapshot.map { window -> ManagedWindow in
                var copy = window
                if let element = window.element, AXPrivate.windowID(of: element) == window.id { return copy }
                copy.element = AXPrivate.windowElement(pid: window.pid, id: window.id)
                if let element = copy.element {
                    found[window.id] = element
                } else if AnswerCheck.question(window.pid) == .cannotComplete {
                    // Its app is only busy: what is known of the window will do until it answers.
                    copy.element = window.element
                }
                return copy
            }
            DispatchQueue.main.async {
                if !found.isEmpty {
                    Diagnostics.note("tiling: found elements for \(found.count) window(s) the queue had none for")
                    self?.model.adoptElements(found)
                }
                then(ready)
            }
        }
    }

    /// - Parameter space: the workspace the windows are on, whose monitor gets the layout. Nil lays
    ///   them out on the monitor they are on.
    private func finishTiling(_ windows: [ManagedWindow], layout: TileLayout, on space: UInt64? = nil) {
        let request = layoutRequest
        withReachableElements(windows) { [weak self] ready in
            // Finding them can take a while, and another layout may have been asked for since.
            guard self?.layoutRequest == request else { return }
            self?.placeTiling(ready, layout: layout, on: space)
        }
    }

    /// A window laid out with others is no longer in fullscreen mode, which would keep the others folded
    /// away behind it. Leaving the mode moves it back to its place in the queue.
    /// - Returns: the windows, in queue order again.
    func leavingFullscreen(_ windows: [ManagedWindow]) -> [ManagedWindow] {
        guard let id = model.maximizedID, windows.contains(where: { $0.id == id }) else { return windows }
        model.endFocus()
        let order = Dictionary(uniqueKeysWithValues: model.windows.enumerated().map { ($1.id, $0) })
        return windows.sorted { order[$0.id] ?? .max < order[$1.id] ?? .max }
    }

    private func placeTiling(_ windows: [ManagedWindow], layout: TileLayout, on space: UInt64?) {
        dropFocusFlash()
        // Only windows with an element can be placed; the layout is picked for the ones that can,
        // so a window that could not be reached does not leave a hole — and the user is told.
        let unreachable = windows.filter { $0.element == nil }
        let windows = windows.filter { $0.element != nil }
        if !unreachable.isEmpty {
            Diagnostics.note("tiling without \(unreachable.map { "\($0.appName) \($0.id)" }.joined(separator: ", ")): no element")
            toast?.showCentred(title: "Tiled \(windows.count) of \(windows.count + unreachable.count) windows",
                               subtitle: "\(unreachable.map(\.appName).joined(separator: ", ")) could not be reached")
        }
        let layout = windows.count == layout.frames.count
            ? layout
            : TileLayout.options(for: windows.count).first { $0.kind == layout.kind }
                ?? TileLayout.options(for: windows.count).first
        guard let layout else { return }
        let inOrder = leavingFullscreen(windows)
        // Not the monitor with the keyboard: that can be another one than the windows are on.
        let screen = space.flatMap(SpacesBridge.shared.screen(ofSpace:))
        let area = screen.map { tilingArea(on: $0) } ?? tilingArea(of: inOrder)
        let gaps = WindowTiler.Gaps(prefs: store.prefs)
        let placed = WindowTiler.tile(inOrder, layout: layout, in: area, gaps: gaps)
        finishPlacing(placed, layout: layout)
    }

    private func finishPlacing(_ placed: [ManagedWindow], layout: TileLayout) {
        guard let first = placed.first else { return }
        WindowTiler.raise(placed)
        noteTiled(placed, layout: layout)
        model.select(id: first.id, announce: false)
        focus(first, warpCursor: false)
    }

    /// Remembers that these windows are holding a layout, and from when their frames are their own
    /// again — the tiler keeps correcting them for a moment after it places them.
    private func noteTiled(_ windows: [ManagedWindow], layout: TileLayout) {
        tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(2))
        // A window laid out in a group is no longer a maximized one: its place now comes from the
        // layout, and the size it had before it was ever maximized is no longer anything to go back
        // to — or, worse, to grow back into when the screen's room changes.
        for window in windows { framesBeforeMaximize.removeValue(forKey: window.id) }
        // Whichever layouts these windows came from are short of them now, and the windows still in
        // those layouts take the room the leavers gave up.
        let taken = Set(windows.map(\.id))
        let shorthanded = model.tiledGroups.filter { !$0.ids.filter(taken.contains).isEmpty }
        guard let group = model.setTiled(windows.map(\.id), layout: layout.name) else { return }
        relayout(shorthanded.map(\.id).filter { $0 != group.id })
        tiledOrders[group.id] = group.ids
        if displayRelayout == nil { outdatedLayouts.remove(group.id) }
        // Where the model has them now: the copies passed in can predate a move to this workspace.
        // A layout that could only be made across several workspaces has no home to leave, and is
        // not taken apart for being where it was made.
        let homes = Set(windows.compactMap { window in model.windows.first { $0.id == window.id }?.spaceID })
        tiledHomes[group.id] = homes.count == 1 ? homes.first : nil
        recordTiledFrames(windows)
    }

    /// Remembers where the windows came to rest, read once the tiler has finished its own
    /// corrections — anything else later is the user moving them.
    private func recordTiledFrames(_ windows: [ManagedWindow]) {
        resizeTracker.layoutApplied(windows.map(\.id))
    }

    /// A window of a layout sent to another workspace has left it: the ones still there close up
    /// and take its room, and a single one left takes the whole screen. A layout sent there whole
    /// stays one.
    private func releaseTiledWindowsThatLeft() {
        relayoutBackFromFullscreen()
        for group in model.tiledGroups {
            guard let home = tiledHomes[group.id] else { continue }
            let members = model.tiledWindowsInQueueOrder(group)
            let leavers: Set<CGWindowID>
            switch TiledDeparture.of(spaces: Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.spaceID) }),
                                     home: home, isCarrying: WindowDragMover.isCarrying,
                                     isWorkspace: { !self.isMacOSFullscreen($0) }) {
            case .nothing:
                continue
            case .moved(let space):
                // Another monitor has another shape, and the frames came along as they were.
                Diagnostics.note("tiled group \(group.id): moved to another workspace as a whole")
                tiledHomes[group.id] = space
                // With one of them fullscreen the layout is out of sight, and making it would drag that
                // one out.
                guard !group.ids.contains(where: { $0 == model.maximizedID }) else { continue }
                tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(2))
                relayout([group.id])
                continue
            case .left(let gone):
                leavers = gone
            }
            let staying = members.filter { !leavers.contains($0.id) }
            Diagnostics.note("tiled group \(group.id): \(leavers.count) window(s) left for another workspace, "
                             + "\(staying.count) stay")
            resizeTracker.forget(Array(leavers))
            model.releaseFromTiled(leavers)
            if staying.count > 1 {
                relayout([group.id])
            } else {
                tiledOrders[group.id] = nil
                tiledHomes[group.id] = nil
                for window in staying {
                    resizeTracker.forget([window.id])
                    tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(2))
                    // Left alone by the others, not asked for: it grows in place without taking focus.
                    // Filling a minimized one would bring it out of the Dock.
                    if !window.isMinimized { maximize(window, bringUp: false) }
                }
            }
        }
    }

    /// The space macOS makes for a fullscreen window, rather than a workspace.
    private func isMacOSFullscreen(_ space: UInt64) -> Bool {
        !model.spaceOrder.isEmpty && !model.spaceOrder.contains(space)
    }

    /// Laying the group out would pull at a window in macOS fullscreen. It waits until that is back.
    private func waitsForFullscreen(_ windows: [ManagedWindow], of group: Int) -> Bool {
        guard windows.contains(where: { $0.spaceID.map(isMacOSFullscreen) ?? false }) else { return false }
        outdatedLayouts.insert(group)
        waitingForFullscreen.insert(group)
        return true
    }

    /// The layouts not made again because of a window in macOS fullscreen.
    private var waitingForFullscreen: Set<Int> = []

    private func relayoutBackFromFullscreen() {
        let back = waitingForFullscreen.filter { id in
            guard let group = model.tiledGroups.first(where: { $0.id == id }) else { return true }
            return !model.tiledWindowsInQueueOrder(group).contains { $0.spaceID.map(isMacOSFullscreen) ?? false }
        }
        guard !back.isEmpty else { return }
        waitingForFullscreen.subtract(back)
        relayoutOutdated()
    }

    /// Lays these groups out again for however many windows they have left.
    private func relayout(_ groupIDs: [Int]) {
        guard !groupIDs.isEmpty else { return }
        // After the windows that left have been placed, so the two layouts do not fight over the
        // same corrections.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            for id in groupIDs {
                guard let group = self.model.tiledGroups.first(where: { $0.id == id }) else { continue }
                let windows = self.model.tiledWindowsInQueueOrder(group)
                guard windows.count > 1, !self.waitsForFullscreen(windows, of: id),
                      let layout = TileLayout.options(for: windows.count).first(where: { $0.name == group.layout })
                        ?? TileLayout.options(for: windows.count).first
                else { continue }
                let placed = WindowTiler.tile(windows, layout: layout, in: self.tilingArea(of: windows),
                                              gaps: WindowTiler.Gaps(prefs: self.store.prefs), restoresMinimized: false)
                guard !placed.isEmpty else { continue }
                self.tilingSettledAt = max(self.tilingSettledAt, Date().addingTimeInterval(2))
                self.tiledOrders[group.id] = placed.map(\.id)
                // One made while the displays are still changing is made again after that.
                if self.displayRelayout == nil { self.outdatedLayouts.remove(group.id) }
                // The frames they had are gone; without the new ones, the next notification about
                // any of them would read as the user moving it and break the layout.
                self.recordTiledFrames(placed)
            }
        }
    }

    /// A display came or went and macOS moved the windows, which is nobody taking a layout apart or
    /// leaving fullscreen. Every layout is made again, and the fullscreen window filled, once things
    /// have settled.
    private func displaysChanged() {
        let frames = NSScreen.screens.map(\.frame)
        guard frames != knownScreens else { return }
        knownScreens = frames
        WindowSizeLimits.displaysChanged()
        Diagnostics.note("displays changed; laying \(model.tiledGroups.count) tiled group(s) out again")
        tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(3.5))
        outdatedLayouts = Set(model.tiledGroups.map(\.id))
        displayRelayout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.displayRelayout = nil
            self?.refillFullscreen()
            self?.relayoutOutdated()
        }
        displayRelayout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// The layouts made for displays that have changed since.
    private var outdatedLayouts: Set<Int> = []

    /// Makes those again that can be: one on a desktop out of view waits until that comes into view,
    /// and one with a window in fullscreen is out of sight.
    private func relayoutOutdated() {
        // Not while macOS is still moving windows about.
        guard !outdatedLayouts.isEmpty, displayRelayout == nil else { return }
        outdatedLayouts.formIntersection(model.tiledGroups.map(\.id))
        let ready = model.tiledGroups.filter { group in
            if outdatedLayouts.contains(group.id), waitsForFullscreen(model.tiledWindowsInQueueOrder(group), of: group.id) { return false }
            let spaces = Set(model.tiledWindowsInQueueOrder(group).compactMap(\.spaceID))
            return outdatedLayouts.contains(group.id) && !group.ids.contains { $0 == model.maximizedID }
                && (spaces.isEmpty || spaces.contains(where: SpacesBridge.shared.isShowing))
        }.map(\.id)
        guard !ready.isEmpty else { return }
        tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(1.5))
        relayout(ready)
    }

    private var knownScreens = NSScreen.screens.map(\.frame)
    private var displayRelayout: DispatchWorkItem?

    /// A window was resized or moved: `TiledResizeTracker` keeps its layout together through a
    /// resize by hand and breaks it on a move.
    private func windowFrameChanged(_ id: CGWindowID) {
        // The news of a display can come after the moves it caused.
        displaysChanged()
        guard Date() > tilingSettledAt else { return resizeTracker.noteVisit(id) }
        // A fullscreen window is on a visit from its layout, which its moves are not about.
        if id == model.maximizedID {
            leaveFullscreenIfResized(id)
            return
        }
        if let group = model.tiledGroup(of: id), outdatedLayouts.contains(group.id) {
            // Moved by macOS to fit the displays there are now; its desktop may just have come into
            // view. By hand, the layout is the user's again as it is.
            guard isMouseDown else { return relayoutOutdated() }
            outdatedLayouts.remove(group.id)
        }
        resizeTracker.frameChanged(id)
    }

    /// Resized or moved by hand, a fullscreen window no longer covers the others, so they come back
    /// into the cycle. Looked at once the window has come to rest and the mouse is up.
    private func leaveFullscreenIfResized(_ id: CGWindowID) {
        fullscreenCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.model.maximizedID == id, Date() > self.tilingSettledAt,
                  let window = self.model.windows.first(where: { $0.id == id }) else { return }
            if NSEvent.pressedMouseButtons != 0 { return self.leaveFullscreenIfResized(id) }
            guard let frame = WindowTiler.frame(of: window),
                  !self.isFilled(window, at: frame, in: self.tilingArea(of: [window]), isFullscreen: false)
            else { return }
            Diagnostics.note("fullscreen of \(id) ended by hand")
            self.framesBeforeMaximize[id] = nil
            self.model.endFocus()
        }
        fullscreenCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: check)
    }

    private var fullscreenCheck: DispatchWorkItem?

    /// The layout is no more: its windows stay exactly where they are, simply free again.
    private func breakTiling(_ group: WindowQueueModel.TiledGroup) {
        if let first = group.ids.first { model.clearTiled(containing: first) }
        tiledOrders[group.id] = nil
        resizeTracker.groupBroken(group.id, members: group.ids)
    }

    /// The queue order of tiled windows decides their places in the layout, so moving one of them
    /// along the queue lays the group out again — the quickest way to say "this one is the main".
    private func retileIfOrderChanged() {
        // With part of a layout on its way elsewhere the order is only halfway changed.
        guard !WindowDragMover.isCarrying else { return }
        for group in model.tiledGroups {
            let windows = model.tiledWindowsInQueueOrder(group)
            let order = windows.map(\.id)
            guard order.count > 1, order != tiledOrders[group.id],
                  !waitsForFullscreen(windows, of: group.id) else { continue }
            // A window in fullscreen was put at the head of its workspace by the mode itself, not
            // by the user rearranging the queue; laying the group out again would drag it straight
            // back out of fullscreen. The new order is remembered for when it comes back.
            if let maximized = model.maximizedID, group.ids.contains(maximized) {
                tiledOrders[group.id] = order
                continue
            }
            guard let layout = TileLayout.options(for: windows.count).first(where: { $0.name == group.layout })
                ?? TileLayout.options(for: windows.count).first
            else { continue }
            let placed = WindowTiler.tile(windows, layout: layout, in: tilingArea(of: windows),
                                          gaps: WindowTiler.Gaps(prefs: store.prefs), restoresMinimized: false)
            guard !placed.isEmpty else { continue }
            noteTiled(placed, layout: layout)
        }
    }

    /// Starts recording this one window, or ends the recording running, and says which.
    private func toggleRecording(_ window: ManagedWindow?) {
        let capture = ScreenCapture.shared
        if !capture.isRecording {
            guard window != nil else { return }
            guard ScreenRecordingAccess.isGranted else {
                toast?.showCentred(title: "Screen Recording access needed",
                                   subtitle: "System Settings › Privacy & Security › Screen Recording")
                return
            }
        }
        let combo = store.prefs.combo(for: .toggleRecording).displayString
        capture.toggleRecording(window) { [weak self] started, url in
            guard let self else { return }
            if started {
                self.toast?.showCentred(title: "Recording \(window?.appName ?? "the window")",
                                        subtitle: "\(combo) stops it and saves the file")
            } else if let url {
                self.toast?.showCentred(title: "Recording saved",
                                        subtitle: url.deletingPathExtension().lastPathComponent)
            } else {
                self.toast?.showCentred(title: "Recording didn't start",
                                        subtitle: "The window could not be recorded")
            }
        }
    }

    /// The one window aiming mode points at: the one under the aim cursor, else the first aimed.
    private var aimedWindow: ManagedWindow? {
        let aimed = model.aimedWindows
        return aimed.first { $0.id == model.aimingID } ?? aimed.first
    }

    /// Takes a picture of this one window alone, and says whether it was written.
    private func screenshot(_ window: ManagedWindow?) {
        guard let window else { return }
        guard ScreenRecordingAccess.isGranted else {
            toast?.showCentred(title: "Screen Recording access needed",
                               subtitle: "System Settings › Privacy & Security › Screen Recording")
            return
        }
        // Brought forward first, so the picture shows it as it looks in front.
        window.element?.perform(kAXRaiseAction)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            ScreenCapture.shared.screenshot(window) { written in
                guard let self else { return }
                guard let written else {
                    self.toast?.showCentred(title: "Nothing captured",
                                            subtitle: "The window could not be photographed")
                    return
                }
                self.toast?.showCentred(title: "Screenshot saved",
                                        subtitle: written.deletingLastPathComponent().lastPathComponent)
            }
        }
    }

    /// Turns invisible mode on or off, says which it now is, and gives the windows the room back —
    /// or takes it away — since the strip's reservation has just changed.
    private func toggleInvisibleStrip() {
        store.prefs.invisibleStrip.toggle()
        let hidden = store.prefs.invisibleStrip
        let combo = store.prefs.combo(for: .toggleInvisibleStrip).displayString
        toast?.showCentred(title: hidden ? "Strip hidden" : "Strip shown",
                           subtitle: hidden
                               ? "\(combo) brings it back; aiming mode shows it meanwhile"
                               : "\(combo) hides it again")
        dockReservation.update()
        // The reservation reaches the WindowServer and comes back as a new visible frame a moment
        // later; laying the windows out before that would measure the screen as it just was.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.refitPlacedWindows()
        }
    }

    /// Lays out again everything WindowQueue placed — the tiled groups and a fullscreen window — so
    /// they match the room now on offer.
    private func refitPlacedWindows() {
        let gaps = WindowTiler.Gaps(prefs: store.prefs)
        for group in model.tiledGroups {
            let windows = model.tiledWindowsInQueueOrder(group)
            guard windows.count > 1, !waitsForFullscreen(windows, of: group.id),
                  let layout = TileLayout.options(for: windows.count).first(where: { $0.name == group.layout })
                    ?? TileLayout.options(for: windows.count).first
            else { continue }
            // A window held fullscreen fills the screen on its own; it is refitted below.
            if let maximized = model.maximizedID, group.ids.contains(maximized) { continue }
            let placed = WindowTiler.tile(windows, layout: layout, in: tilingArea(of: windows), gaps: gaps,
                                          restoresMinimized: false)
            guard !placed.isEmpty else { continue }
            noteTiled(placed, layout: layout)
        }
        refillFullscreen()

        // Windows that were maximized and have not been touched since are still where WindowQueue
        // put them, so they take the new room too. One the user has moved or resized is theirs
        // again, and is left exactly as they left it.
        let tiled = Set(model.tiledGroups.flatMap(\.ids))
        for window in model.windows where window.id != model.maximizedID {
            // Windows held in a layout were laid out above; filling one would break its group.
            // Filling a minimized one would bring it out of the Dock.
            guard !tiled.contains(window.id), !window.isMinimized,
                  framesBeforeMaximize[window.id] != nil,
                  let current = WindowTiler.frame(of: window)
            else { continue }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let inAX = CGRect(x: current.minX, y: primaryHeight - current.maxY,
                              width: current.width, height: current.height)
            guard WindowTiler.placed(window.id, at: inAX) else { continue }
            WindowTiler.fill(window, in: tilingArea(of: [window]), gaps: gaps)
        }
    }

    /// Fills the screen the fullscreen window is on with it again.
    private func refillFullscreen() {
        // Filling a minimized one would bring it out of the Dock.
        guard let id = model.maximizedID, let window = model.windows.first(where: { $0.id == id }),
              !window.isMinimized else { return }
        // Our own resize, not the user leaving fullscreen or moving the layout about.
        tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(2))
        WindowTiler.fill(window, in: tilingArea(of: [window]), gaps: WindowTiler.Gaps(prefs: store.prefs))
    }

    /// The screen being worked on, less the room the strip keeps for itself.
    private func tilingArea() -> NSRect {
        tilingArea(on: NSScreen.main ?? NSScreen.screens.first)
    }

    /// The room on the screen these windows are on (the first one's, for a group spread over
    /// several). Laying out windows already placed must keep them on their own monitor: the
    /// focused screen would pull a group or a maximized window on another one over to it.
    func tilingArea(of windows: [ManagedWindow]) -> NSRect {
        for window in windows {
            // Asked of the WindowServer first, which answers for a stuck app too.
            guard let frame = WindowTiler.serverFrame(of: window.id) ?? WindowTiler.frame(of: window),
                  let screen = Monitors.screen(containing: frame)
            else { continue }
            return tilingArea(on: screen)
        }
        return tilingArea()
    }

    /// That screen less the room the strip keeps for itself.
    private func tilingArea(on screen: NSScreen?) -> NSRect {
        let prefs = store.prefs
        // The room the strip keeps is taken off here, so the screen has to be measured without the
        // reservation that keeps it — otherwise it is subtracted twice.
        let area = screen.map { DockReservation.unreservedFrame(of: $0, prefs: prefs) } ?? .zero
        return MonitorPlanner.stripReduced(area, prefs: prefs)
    }

    /// Runs a custom command. It hands the keyboard to whatever it opens, so aiming mode ends first,
    /// and a window it opens goes to the monitor being worked on, as the launcher's do.
    private func run(_ command: CustomCommand) {
        modifierTaps.cancel()
        if model.aimingID != nil { endAiming(commit: false) }
        let launch = noteLaunch(direct: true)
        CommandRunner.run(command.run) { [weak self] status in
            guard status != 0 else {
                self?.pendingLaunches.finished(launch, at: Date())
                return
            }
            // Nothing will open, and the next window is one the user opened.
            self?.pendingLaunches.remove(launch)
            Diagnostics.note("command \"\(command.title)\" exited with \(status)")
            if CommandRunner.wasStopped(status) { return }
            let reason: String
            switch status {
            case CommandRunner.notStarted: reason = "The shell did not start"
            // The login shell reads .zprofile but not .zshrc, where a PATH often ends up.
            case 127: reason = "The shell could not find it. Try its full path"
            default: reason = "It exited with status \(status)"
            }
            self?.toast?.showCentred(title: "\(command.title) failed", subtitle: reason)
        }
    }

    func perform(_ action: HotkeyAction) {
        // Carbon consumes the key event, so the tap detector never sees what interrupted it.
        modifierTaps.cancel()

        if action.isBlockedOnTheWay, let headed = model.headedSpaceID, !SpacesBridge.shared.isShowing(headed) {
            Diagnostics.note("\(action.rawValue): still on the way to space \(headed)")
            return
        }

        if model.aimingID == nil,
           action.waitsForArrival(isRecording: ScreenCapture.shared.isRecording, isGroupLocked: model.lockedGroupID != nil),
           heldActions.hold(closes: action == .closeWindow, { [weak self] in self?.perform(action) }) { return }

        // While aiming, the cycle shortcuts move the aim rather than the focus.
        if model.aimingID != nil {
            switch action {
            case .cyclePrevious:
                handleAimingPress(.init(key: .back, extends: false, moves: false))
                return
            case .cycleNext:
                handleAimingPress(.init(key: .forward, extends: false, moves: false))
                return
            case .moveLeft:
                handleAimingPress(.init(key: .back, extends: false, moves: true))
                return
            case .moveRight:
                handleAimingPress(.init(key: .forward, extends: false, moves: true))
                return
            case _ where action.moveSpaceIndex != nil:
                moveWindows(toWorkspace: action.moveSpaceIndex!)
                return
            case .moveToEmptySpace:
                moveToEmptySpace()
                return
            case _ where action.isMoveToMonitor:
                moveWindows(toMonitor: action.moveMonitorIndex, step: action.monitorStep)
                return
            // Fullscreen hides every other window of its workspace, so several windows cannot each
            // be the one on top: the aim stays as it is and nothing happens.
            case .toggleMaximize where model.aimedWindows.count > 1:
                toast?.showCentred(title: "Fullscreen takes one window",
                                   subtitle: "Aim at a single window, or tile the group with Return")
                return
            // Anything that makes sense window by window is applied to every aimed window. (The
            // `where` would only bind to the last pattern, so the count is checked in the body.)
            case .toggleGroup:
                toggleGroup()
                return
            case .toggleGroupLock:
                toggleGroupLock()
                return
            // Naming or colouring while aiming labels every aimed window, and the aim stays as it
            // was: a run of aimed windows is still there to act on once the menu has closed.
            case .labelWindow:
                showMarkMenu(for: markTargets(around: nil))
                return
            // The aim stays: stepping through colours is easiest watching the strip.
            case .cycleWindowColour:
                cycleColour(of: markTargets(around: nil))
                return
            case .preferredSize:
                showSizeMenu(for: markTargets(around: nil))
                return
            // Binding while aiming binds the window aimed at.
            case .bindWindowKey, .bindAppKey:
                let window = aimedWindow
                endAiming(commit: false)
                beginQuickMark(action == .bindWindowKey ? .window : .app, window: window)
                return
            // Showing or hiding the strip is about the strip, not about the aimed window: the mode
            // stays open, with the strip appearing or folding away under the aim.
            case .toggleInvisibleStrip:
                toggleInvisibleStrip()
                return
            // Recording and pictures are of the one window aimed at, never the whole screen.
            case .toggleRecording:
                let window = aimedWindow
                endAiming(commit: false)
                toggleRecording(window)
                return
            case .screenshotWindow:
                let window = aimedWindow
                endAiming(commit: false)
                screenshot(window)
                return
            // A run of aimed windows is decluttered among themselves; a single aim means the lot.
            case .declutter:
                let aimed = model.aimedWindows
                endAiming(commit: false)
                declutter(aimed.count > 1 ? aimed : nil)
                return
            // Both hand the keyboard to something else, so the mode ends first and takes its grab
            // with it — a launcher that cannot be typed into is no launcher.
            case .openLauncher, .openRaycastCommand, .showOverview:
                endAiming(commit: false)
            case .toggleMaximize, .maximizeWindow, .minimizeWindow, .closeWindow, .moveToStart, .moveToEnd:
                if model.aimedWindows.count > 1 {
                    applyToAimedGroup(action)
                    return
                }
                // One window aimed at: the action is about that one, not about whatever happens to
                // be focused, so the aim becomes the selection before the mode ends. Not for an action
                // that leaves the keyboard where it is: the next close would go to the aimed window.
                let aimed = model.aimedWindows.first
                endAiming(commit: false)
                guard let aimed else { return }
                guard action.selectsAimed else {
                    switch action {
                    case .closeWindow: close(aimed)
                    case .moveToStart: model.moveToStart(aimed.id)
                    case .moveToEnd: model.moveToEnd(aimed.id)
                    default: minimize(aimed)
                    }
                    return
                }
                model.select(id: aimed.id, announce: false)
            default:
                endAiming(commit: false)
            }
        }

        if let index = action.moveSpaceIndex {
            moveWindows(toWorkspace: index)
            return
        }

        if let space = action.spaceIndex {
            switchToSpace(space)
            return
        }

        if action.isMoveToMonitor {
            moveWindows(toMonitor: action.moveMonitorIndex, step: action.monitorStep)
            return
        }

        if action.isMonitorAction {
            focusMonitor(action.focusMonitorIndex, step: action.monitorStep)
            return
        }

        switch action {
        case .cyclePrevious:
            cycleFocus(by: -1)
        case .cycleNext:
            cycleFocus(by: 1)
        case .moveLeft:
            model.move(by: -1)
        case .moveRight:
            model.move(by: 1)
        case .moveToStart:
            model.moveToStart()
        case .moveToEnd:
            model.moveToEnd()
        case .sortByWorkspace:
            sortByWorkspace()
        case .toggleMaximize:
            toggleMaximize()
        case .maximizeWindow:
            maximizeWindow()
        case .minimizeWindow:
            if let window = model.selectedWindow { minimize(window) }
        case .declutter:
            declutter(nil)
        case .toggleGroup:
            toggleGroup()
        case .toggleGroupLock:
            toggleGroupLock()
        case .labelWindow:
            showMarkMenu(for: markTargets(around: nil))
        case .cycleWindowColour:
            cycleColour(of: markTargets(around: nil))
        case .preferredSize:
            showSizeMenu(for: markTargets(around: nil))
        case .closeWindow:
            closeSelectedWindow()
        case .search:
            undoScroll()
            endKeyPrompt()
            search?.toggle()
        case .openLauncher:
            noteLaunch()
            SystemLaunchers.open(store.prefs.launcher)
        case .openRaycastCommand:
            noteLaunch()
            SystemLaunchers.openCommand(store.prefs.raycastCommand, fallback: store.prefs.launcher)
        case .goToEmptySpace:
            goToEmptySpace()
        case .moveToEmptySpace:
            moveToEmptySpace()
        case .showOverview:
            SystemLaunchers.showMissionControl()
        case .toggleInvisibleStrip:
            toggleInvisibleStrip()
        case .toggleRecording:
            toggleRecording(model.selectedWindow)
        case .screenshotWindow:
            screenshot(model.selectedWindow)
        case .bindWindowKey:
            beginQuickMark(.window, window: model.selectedWindow)
        case .bindAppKey:
            beginQuickMark(.app, window: model.selectedWindow)
        case .jumpToKey:
            beginQuickJump()
        default:
            break
        }
    }

    // MARK: - Quick marks

    /// Bind shortcut pressed: the next key binds the window (or its app) to that key.
    private func beginQuickMark(_ kind: QuickMark.Kind, window: ManagedWindow?) {
        guard let window else {
            toast?.showCentred(title: "Nothing to bind", subtitle: "Select a window first")
            return
        }
        let what = kind == .window ? "“\(window.displayTitle)”" : window.appName
        let bound = quickMarks.keys(for: window).map { KeyCombo.keyName(for: UInt32($0)) }
        var hints = quickMarks.marks.isEmpty ? "Esc cancels" : "⌫ unbinds a key · Esc cancels"
        if !bound.isEmpty { hints = "Already on \(bound.joined(separator: " ")) · " + hints }
        captureQuickMarkKey(.bind, title: "Press a key to bind \(what)", subtitle: hints) { [weak self] keyCode in
            guard let self else { return }
            let mark = QuickMark(kind: kind, window: window)
            self.quickMarks.set(mark, keyCode: keyCode)
            Diagnostics.note("quick mark \(kind.rawValue) \(window.appName) id=\(window.id) key=\(keyCode)")
            self.toast?.showCentred(title: "\(KeyCombo.keyName(for: UInt32(keyCode))) → \(mark.title)",
                                    subtitle: kind == .window ? "Window bound" : "App bound")
        }
    }

    /// Jump shortcut pressed: the next key goes to what it is bound to.
    private func beginQuickJump() {
        guard !quickMarks.marks.isEmpty else {
            toast?.showCentred(title: "No keys bound yet",
                               subtitle: "\(store.prefs.combo(for: .bindWindowKey).displayString) binds a window, \(store.prefs.combo(for: .bindAppKey).displayString) an app")
            return
        }
        captureQuickMarkKey(.jump, title: "Jump to…", subtitle: quickMarkList(hints: "⌫ unbinds a key · Esc cancels")) { [weak self] keyCode in
            self?.jumpToQuickMark(keyCode: keyCode)
        }
    }

    /// Delete pressed at either prompt: the next bound key is freed. Works from the list of keys
    /// rather than from a window, so one that is not open any more can be unbound too.
    private func beginQuickUnbind() {
        captureQuickMarkKey(.unbind, title: "Press a key to unbind it", subtitle: quickMarkList(hints: "Esc cancels")) { [weak self] keyCode in
            guard let self, let mark = self.quickMarks.unbind(keyCode: keyCode) else { return }
            Diagnostics.note("quick mark unbound key=\(keyCode) (\(mark.appName))")
            self.toast?.showCentred(title: "\(KeyCombo.keyName(for: UInt32(keyCode))) is free",
                                    subtitle: "“\(mark.title)” unbound")
        }
    }

    /// Every bound key on a line of its own, and what else can be pressed on the last.
    private func quickMarkList(hints: String) -> String {
        let lines = quickMarks.marks.sorted { $0.key < $1.key }.map { key, mark in
            let title = mark.title.count > 50 ? mark.title.prefix(49) + "…" : mark.title
            return "\(KeyCombo.keyName(for: UInt32(key)))  \(title)"
        }
        return (lines + [hints]).joined(separator: "\n")
    }

    /// A prompt waiting for a key makes way for a mode that takes the keyboard.
    private func endKeyPrompt() {
        guard quickMarkGrabber.isActive else { return }
        quickMarkGrabber.end()
        toast?.endPrompt()
    }

    /// The windows of the mark's app that come back once the app is shown again.
    private func hiddenWindows(of mark: QuickMark) -> Set<CGWindowID> {
        guard let id = mark.windowID, model.hiddenIDs.contains(id), Self.hiddenApp(of: mark) != nil else { return [] }
        return SpacesBridge.existing([id])
    }

    private static func hiddenApp(of mark: QuickMark) -> NSRunningApplication? {
        mark.bundleID.flatMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: \.isHidden)
        }
    }

    private func jumpToQuickMark(keyCode: Int) {
        guard let mark = quickMarks.marks[keyCode] else {
            toast?.showCentred(title: "Nothing on \(KeyCombo.keyName(for: UInt32(keyCode)))",
                               subtitle: "\(store.prefs.combo(for: .bindWindowKey).displayString) binds a window to a key")
            return
        }
        switch mark.target(in: model.windows, recent: quickMarks.recent, current: model.selectedID,
                           hidden: hiddenWindows(of: mark)) {
        case .window(let id):
            guard let window = model.windows.first(where: { $0.id == id }) else { return }
            Diagnostics.note("quick jump key=\(keyCode) -> \(window.appName) id=\(id)")
            model.selectWithinReach(id: id, announce: true)
            focus(window)
        case .hidden(let id):
            showHidden(id, of: mark)
        case .launch(let bundleID):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { fallthrough }
            Diagnostics.note("quick jump key=\(keyCode) launches \(bundleID)")
            noteLaunch(direct: true)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .gone:
            toast?.showCentred(title: "“\(mark.title)” is gone", subtitle: "Bind the key again to reuse it")
        }
    }

    /// Shows a hidden app again and goes to one window of it once that is back in the queue.
    private func showHidden(_ id: CGWindowID, of mark: QuickMark) {
        guard let app = Self.hiddenApp(of: mark) else { return }
        Diagnostics.note("quick jump shows \(mark.appName) again for id=\(id)")
        app.unhide()
        enumerator?.refresh()
        let request = WindowFocuser.requestCount, space = spaceRequest, picks = self.picks
        Settling.wait(upTo: 2, until: { [weak self] in self?.model.windows.contains { $0.id == id } != false }) { [weak self] in
            // Not over something else the user went to meanwhile.
            guard let self, WindowFocuser.requestCount == request, self.spaceRequest == space,
                  self.picks == picks, self.model.aimingID == nil,
                  let window = self.model.windows.first(where: { $0.id == id }) else { return }
            self.model.selectWithinReach(id: id, announce: true)
            self.focus(window)
        }
    }

    /// Hands the next key press to `done`, swallowing it; Escape (or a while with nothing) cancels.
    /// Shows the prompt and waits for the key that answers it: the prompt stays up until a key is
    /// bound (or jumped to) or Esc gives up. A key that can't be bound keeps it waiting, saying so.
    private func captureQuickMarkKey(_ prompt: QuickMarkPrompt, title: String, subtitle: String, _ done: @escaping (Int) -> Void) {
        let grabber = quickMarkGrabber
        grabber.end()
        toast?.showPrompt(title: title, subtitle: subtitle)
        // Only a safety net: the grab swallows every key, so it is not left on for ever if
        // something goes wrong, but the user is given all the time they need.
        grabber.idleTimeout = 600
        grabber.worksUnderSecureInput = true
        grabber.onDismiss = { [weak self] in
            grabber.end()
            self?.toast?.endPrompt()
        }
        grabber.onKeyDown = { [weak self] event in
            let keyCode = event.keyCode
            // A key still repeating from the shortcut itself is not the answer.
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
            DispatchQueue.main.async {
                // A press that was still on its way when the prompt got its answer.
                guard let self, grabber.isActive else { return }
                let answer = prompt.answer(keyCode: keyCode, marks: self.quickMarks.marks)
                if answer == .refused {
                    let pressed = KeyCombo.keyName(for: UInt32(keyCode))
                    self.toast?.showPrompt(title: title, subtitle: prompt == .unbind
                        ? "Nothing on \(pressed)\n" + subtitle
                        : "That key can't be bound: pick a letter, digit or symbol · Esc cancels")
                    return
                }
                grabber.end()
                self.toast?.endPrompt()
                switch answer {
                case .key(let keyCode): done(keyCode)
                case .startUnbinding: self.beginQuickUnbind()
                case .cancel, .refused: break
                }
            }
            return true
        }
        grabber.begin()
    }

    // MARK: - Window names and colours

    /// The windows a colour or name goes to: every aimed window while aiming (the one under a
    /// right-click joins them only if it is one of them), else the window itself.
    private func markTargets(around window: ManagedWindow?) -> [ManagedWindow] {
        if model.aimingID != nil {
            let aimed = model.aimedWindows
            if let window, !aimed.contains(where: { $0.id == window.id }) { return [window] }
            return aimed
        }
        if let window { return [window] }
        return model.selectedWindow.map { [$0] } ?? []
    }

    /// The menu that names and colours windows and their group, at a point in a strip's view, or
    /// by the first window's row on the strip when opened from the keyboard. Colours have number
    /// keys (1–9, 0 for none) and naming has N, so super+T then a digit colours without the mouse.
    private func showMarkMenu(for windows: [ManagedWindow], in view: NSView? = nil, at point: NSPoint? = nil) {
        guard let first = windows.first else { return }
        let marks = WindowMarks.shared
        let ids = windows.map(\.id)
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Section headers, not disabled items: the arrow keys (and `[` `]`) would stop on those.
        let title = first.displayTitle.count > 48 ? first.displayTitle.prefix(47) + "…" : first.displayTitle
        menu.addItem(.sectionHeader(title: windows.count == 1 ? title : "\(windows.count) windows"))

        let outcome = MenuOutcome()
        if windows.count == 1 {
            let name = MarkMenuItem(title: marks.name(for: first.id) == nil ? "Name Window…" : "Rename Window…") { [weak self] in
                outcome.prompts = true
                // After the menu has closed, so the alert is not run from inside its tracking loop.
                DispatchQueue.main.async { self?.promptForName(of: first) }
            }
            name.keyEquivalent = "n"
            name.keyEquivalentModifierMask = []
            menu.addItem(name)
            if marks.name(for: first.id) != nil {
                menu.addItem(MarkMenuItem(title: "Remove Name") { marks.setName(nil, for: first.id) })
            }
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: windows.count == 1 ? "Window Colour" : "Colour of All \(windows.count)"))
        let owned = Set(ids.map { marks.windowTints[$0] })
        // Ticked only when every target has the same colour (or none).
        let current: WindowTint?? = owned.count == 1 ? .some(owned.first!) : nil
        addColourItems(to: menu, current: current, numbered: true) { tint in
            for id in ids { marks.setTint(tint, for: id) }
            outcome.picked = true
            self.confirmColour(tint, of: windows)
        }
        // A group shared by every target can be coloured as a whole.
        let groups = Set(ids.map { model.group(of: $0)?.id })
        if groups.count == 1, let groupID = groups.first ?? nil {
            menu.addItem(.separator())
            let item = NSMenuItem(title: "Group \(groupID) Colour", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            addColourItems(to: submenu, current: .some(marks.groupTint(groupID)), numbered: false) { tint in
                marks.setTint(tint, forGroup: groupID)
                outcome.picked = true
                self.toastAfterMenu(title: tint.map { "Group \(groupID): \($0.title)" } ?? "Group \(groupID): no colour",
                                    subtitle: "Every window in the group")
            }
            item.submenu = submenu
            if let tint = marks.groupTint(groupID) { item.image = tint.swatch }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let size = NSMenuItem(title: "Preferred Size", action: nil, keyEquivalent: "")
        let sizes = NSMenu()
        sizes.autoenablesItems = false
        addSizeItems(to: sizes, for: windows, keys: false, outcome: outcome)
        size.submenu = sizes
        menu.addItem(size)

        Diagnostics.note("mark menu for \(ids)\(view == nil ? " (keyboard)" : "")")
        popUp(menu, beside: first, outcome: outcome, in: view, at: point)
    }

    /// Opens a menu about a window beside its icon on the strip, with aiming and the popups out of
    /// its way, and puts everything back once it closes.
    private func popUp(_ menu: NSMenu, beside first: ManagedWindow, outcome: MenuOutcome,
                       in view: NSView? = nil, at point: NSPoint? = nil) {
        // The popup (and its window picture, which aiming and hovering hold up) would cover the menu.
        toast?.isSuppressed = true
        // Aiming swallows every key; the menu needs them while it is open, and aiming gets them back
        // after, with its aim untouched.
        let pausedAiming = model.aimingID != nil && aimingKeys.isActive
        if pausedAiming { aimingKeys.end() }
        // Aiming's own panels (the layout menu beside a multi-selection, the action tiles) float
        // above menus: they go away while it is open and come back as they were.
        let wasAiming = model.aimingID != nil
        let layoutFocused = tilingMenu.state.isFocused
        if wasAiming {
            tilingMenu.hide()
            actionPanel.hide()
        }
        defer {
            toast?.isSuppressed = false
            if wasAiming, model.aimingID != nil, outcome.picked {
                // The selection stays where it was; nothing is focused.
                endAiming(commit: false)
            } else if wasAiming, model.aimingID != nil, outcome.prompts {
                // A prompt opens next and takes the keyboard; it resumes aiming itself.
            } else if wasAiming, model.aimingID != nil {
                if pausedAiming, !aimingKeys.isActive { aimingKeys.begin() }
                aimChanged()
                if layoutFocused { tilingMenu.state.isFocused = true }
            }
        }
        // Beside the window's icon, on the side of the strip facing the screen: the strip floats
        // above menus, so a menu opened over it (at the click, or pushed back by the screen edge)
        // is partly hidden behind it.
        let anchor = groupPanel.rowFrame(for: first.id)?.frame ?? strip?.rowFrame(for: first.id)
        if let view, let point, anchor == nil {
            MenuKeyMapper(prefs: store.prefs).whileOpen {
                menu.popUp(positioning: nil, at: point, in: view)
            }
            return
        }
        let screenPoint: NSPoint
        if let anchor {
            screenPoint = Self.markMenuOrigin(beside: anchor, side: store.prefs.stripSide, menuSize: menu.size)
        } else {
            let frame = NSScreen.main?.visibleFrame ?? .zero
            screenPoint = NSPoint(x: frame.midX, y: frame.midY)
        }
        if view != nil {
            // A right-click: WindowQueue is in front already as far as the menu needs.
            MenuKeyMapper(prefs: store.prefs).whileOpen {
                menu.popUp(positioning: nil, at: screenPoint, in: nil)
            }
            return
        }
        // A menu opened from the keyboard takes keys only while WindowQueue is active; whatever was
        // in front gets the keyboard back once it closes.
        let previous = NSWorkspace.shared.frontmostApplication
        // A window still getting the keyboard would take it from the menu. It gets it after.
        let isScrolling = cancelScrollFocus()
        let awaited = isScrolling ? model.selectedID : WindowFocuser.pendingTargetID
        if awaited != nil { WindowFocuser.cancel() }
        NSApp.activate()
        MenuKeyMapper(prefs: store.prefs).whileOpen {
            menu.popUp(positioning: nil, at: screenPoint, in: nil)
        }
        if !outcome.prompts, let window = model.windows.first(where: { $0.id == awaited }) {
            giveKeyboardBack(to: window)
        } else if !outcome.prompts, let previous, previous.processIdentifier != getpid() { previous.activate() }
    }

    /// Top-left corner (screen coordinates, as `NSMenu.popUp(…in: nil)` takes it) of a menu of
    /// `menuSize` set just off a strip row on `side`, level with the row.
    static func markMenuOrigin(beside row: NSRect, side: StripSide, menuSize: NSSize) -> NSPoint {
        let gap: CGFloat = 4
        switch side {
        case .left: return NSPoint(x: row.maxX + gap, y: row.maxY)
        case .right: return NSPoint(x: row.minX - gap - menuSize.width, y: row.maxY)
        case .top: return NSPoint(x: row.minX, y: row.minY - gap)
        case .bottom: return NSPoint(x: row.minX, y: row.maxY + gap + menuSize.height)
        }
    }

    /// "None" and the colours, ticked at `current` (nil: no tick, mixed selection).
    private func addColourItems(to menu: NSMenu, current: WindowTint??, numbered: Bool,
                                set: @escaping (WindowTint?) -> Void) {
        let none = MarkMenuItem(title: "No Colour") { set(nil) }
        none.state = current == .some(nil) ? .on : .off
        if numbered {
            none.keyEquivalent = "0"
            none.keyEquivalentModifierMask = []
        }
        menu.addItem(none)
        for (index, tint) in WindowTint.allCases.enumerated() {
            let entry = MarkMenuItem(title: tint.title) { set(tint) }
            entry.image = tint.swatch
            entry.state = current == .some(tint) ? .on : .off
            if numbered, index < 9 {
                entry.keyEquivalent = "\(index + 1)"
                entry.keyEquivalentModifierMask = []
            }
            menu.addItem(entry)
        }
    }

    /// Gives the windows the next colour along (after the first one's), wrapping to none.
    private func cycleColour(of windows: [ManagedWindow]) {
        guard let first = windows.first else { return }
        let marks = WindowMarks.shared
        let all = WindowTint.allCases
        let next: WindowTint?
        if let current = marks.windowTints[first.id], let index = all.firstIndex(of: current) {
            next = index + 1 < all.count ? all[index + 1] : nil
        } else {
            next = all.first
        }
        for window in windows { marks.setTint(next, for: window.id) }
        confirmColour(next, of: windows)
    }

    /// Says what was just coloured: an aimed or selected window shows its colour only faintly
    /// (or under the aim's own outline), so without this a change can pass unnoticed.
    private func confirmColour(_ tint: WindowTint?, of windows: [ManagedWindow]) {
        guard let first = windows.first else { return }
        toastAfterMenu(title: tint.map { "Colour: \($0.title)" } ?? "No colour",
                       subtitle: windows.count == 1 ? first.displayTitle : "\(windows.count) windows")
    }

    /// A popup once any open menu has closed and aiming has put its own popup back.
    private func toastAfterMenu(title: String, subtitle: String) {
        DispatchQueue.main.async { [weak self] in self?.toast?.showCentred(title: title, subtitle: subtitle) }
    }

    // MARK: - Preferred sizes

    /// The menu that sets the windows' preferred size, opened by its shortcut: W, H and R take the
    /// width, height or ratio a window has now, 1-5 pick a common ratio and 0 none.
    private func showSizeMenu(for windows: [ManagedWindow]) {
        guard let first = windows.first else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = first.displayTitle.count > 48 ? first.displayTitle.prefix(47) + "…" : first.displayTitle
        menu.addItem(.sectionHeader(title: windows.count == 1 ? title : "\(windows.count) windows"))
        let outcome = MenuOutcome()
        addSizeItems(to: menu, for: windows, keys: true, outcome: outcome)
        Diagnostics.note("size menu for \(windows.map(\.id))")
        popUp(menu, beside: first, outcome: outcome)
    }

    /// The choices of preferred size for these windows, then the same for all of their app's.
    private func addSizeItems(to menu: NSMenu, for windows: [ManagedWindow], keys: Bool, outcome: MenuOutcome) {
        guard let first = windows.first else { return }
        let sizes = PreferredSizes.shared
        func measure(_ window: ManagedWindow) -> CGSize? {
            (WindowTiler.frame(of: window) ?? WindowTiler.serverFrame(of: window.id))?.size
        }
        let own = Set(windows.map { sizes.size(for: $0) })
        addSizeChoices(to: menu, set: own.count == 1 ? .some(own.first!) : nil,
                       measured: windows.count == 1 ? measure(first) : nil, keys: keys, outcome: outcome) { [weak self] choice in
            // Several windows each keep the size they have themselves.
            var picked = Set<PreferredSize?>()
            for window in windows {
                let size = choice.applied(to: sizes.size(for: window), measured: measure(window))
                sizes.set(size, forWindow: window.id, app: PreferredSizes.app(of: window))
                picked.insert(size)
            }
            guard let self, let size = picked.first else { return }
            self.preferredSizeSet(size, for: windows, mixed: picked.count > 1,
                                  subtitle: windows.count == 1 ? first.displayTitle : "\(windows.count) windows")
        }
        let app = PreferredSizes.app(of: first)
        guard windows.allSatisfy({ PreferredSizes.app(of: $0) == app }) else { return }
        menu.addItem(.separator())
        let item = NSMenuItem(title: "All \(first.appName) Windows", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        addSizeChoices(to: submenu, set: .some(sizes.appSize(app)), measured: measure(first),
                       keys: false, outcome: outcome) { [weak self] choice in
            guard let self else { return }
            let size = choice.applied(to: sizes.appSize(app), measured: measure(first))
            let all = self.model.windows.filter { PreferredSizes.app(of: $0) == app }
            sizes.set(size, forApp: app, windows: all.map(\.id))
            self.preferredSizeSet(size, for: all, subtitle: "All \(first.appName) windows")
        }
        item.submenu = submenu
        menu.addItem(item)
    }

    /// - Parameters:
    ///   - set: the size in force, named at the top; nil when the windows' differ.
    ///   - measured: the window's size now, shown on the items that take it.
    private func addSizeChoices(to menu: NSMenu, set: PreferredSize??, measured: CGSize?, keys: Bool,
                                outcome: MenuOutcome, pick: @escaping (PreferredSize.Choice) -> Void) {
        let size = set ?? nil
        if let size { menu.addItem(.sectionHeader(title: "Preferred: \(size.label)")) }
        for (index, section) in PreferredSize.menu(for: size, measured: measured).enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for choice in section {
                let item = MarkMenuItem(title: choice.title) {
                    outcome.picked = true
                    pick(choice.choice)
                }
                if keys {
                    item.keyEquivalent = choice.key
                    item.keyEquivalentModifierMask = []
                }
                item.state = choice.ticked || choice.key == "0" && set == .some(nil) ? .on : .off
                menu.addItem(item)
            }
        }
    }

    /// A new preferred size takes effect at once, and is said in a popup.
    private func preferredSizeSet(_ size: PreferredSize?, for windows: [ManagedWindow], mixed: Bool = false,
                                  subtitle: String) {
        Diagnostics.note("preferred size \(size?.label ?? "none") for \(windows.map(\.id))")
        toastAfterMenu(title: size.map { mixed ? "Preferred size set" : "Preferred size: \($0.label)" } ?? "No preferred size",
                       subtitle: subtitle)
        refitToPreferredSizes(windows)
    }

    /// Gives those of the windows in view the size they prefer: one on its own is resized where it
    /// stands, one in a layout has the layout made again around it.
    private func refitToPreferredSizes(_ windows: [ManagedWindow]) {
        let onScreen = WindowTiler.onScreenWindowIDs()
        let outer = CGFloat(store.prefs.tileOuterGap)
        var layouts = Set<Int>()
        for var window in windows where onScreen.contains(window.id) && !window.isMinimized {
            if let group = model.tiledGroup(of: window.id) {
                // With one of them fullscreen the layout is out of sight; it waits.
                if !group.ids.contains(where: { $0 == model.maximizedID }) { layouts.insert(group.id) }
                continue
            }
            guard let size = PreferredSizes.shared.size(for: window) else { continue }
            window.element = window.element ?? WindowSpaceMover.element(for: window)
            guard window.element != nil, let frame = WindowTiler.frame(of: window) else { continue }
            let target = size.applied(to: frame, in: tilingArea(of: [window]).insetBy(dx: outer, dy: outer))
            guard !WindowTiler.matches(frame, target) else { continue }
            if model.maximizedID == window.id { model.endFocus() }
            framesBeforeMaximize.removeValue(forKey: window.id)
            WindowTiler.restore(window, to: target)
        }
        relayout(Array(layouts))
    }

    /// Focuses a window after a menu or a prompt. While aiming that leaves its monitor be, or the aim
    /// would go there too.
    private func giveKeyboardBack(to window: ManagedWindow) {
        guard model.aimingID != nil else { return focus(window, warpCursor: false) }
        WindowFocuser.focus(window, workspaceIndex: model.workspaceNumber(of: window),
                            siblingCount: model.windows.count { $0.pid == window.pid })
    }

    /// Asks for a window's name in a small alert, then hands the keyboard back to the window.
    private func promptForName(of window: ManagedWindow) {
        let marks = WindowMarks.shared
        let alert = NSAlert()
        alert.messageText = "Name this window"
        alert.informativeText = "\(window.appName): \(window.title.isEmpty ? "untitled" : window.title)\nShown on the strip and on the window. Leave empty to remove."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = marks.name(for: window.id) ?? ""
        field.placeholderString = window.title.isEmpty ? window.appName : window.title
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        // The alert needs the keyboard: aiming's grab is paused meanwhile, and the app in front
        // gets the keyboard back after.
        // (Coming from the mark menu, aiming's grab is already paused and stays so until here.)
        let pausedAiming = model.aimingID != nil
        if aimingKeys.isActive { aimingKeys.end() }
        if model.aimingID != nil {
            tilingMenu.hide()
            actionPanel.hide()
            toast?.hideNow()
        }
        let previous = NSWorkspace.shared.frontmostApplication
        alert.window.level = .floating
        OwnWindows.presentModal(alert.window, focusing: field)
        let saved = alert.runModal() == .alertFirstButtonReturn
        if saved {
            marks.setName(field.stringValue, for: window.id)
            Diagnostics.note("window \(window.id) named \(marks.name(for: window.id) ?? "(none)")")
        }
        if let previous, previous.processIdentifier != getpid() {
            previous.activate()
        } else if let window = model.aimingID != nil ? model.selectedWindow : window {
            // Aiming moves neither the selection nor the keyboard.
            giveKeyboardBack(to: window)
        }
        if saved, model.aimingID != nil {
            endAiming(commit: false)
        } else if pausedAiming, model.aimingID != nil, !aimingKeys.isActive {
            aimingKeys.begin()
            aimChanged()
        }
    }

    /// Steps the focus through the queue. While a workspace jump is still sliding, the desktop on
    /// show (and so the queue, and the selection) is still the one being left: a step taken then
    /// would land on a window back there and carry the user straight back. So the steps wait for
    /// the jump to land and are then taken from the window in front on the new workspace.
    private func cycleFocus(by delta: Int, warpCursor: Bool = true) {
        // Asked for after something else that waits, it takes its turn.
        if !heldActions.isEmpty,
           heldActions.hold({ [weak self] in self?.cycleFocus(by: delta, warpCursor: warpCursor) }) { return }
        if let target = heldActions.heading {
            pendingCycle += delta
            pendingCycleWarps = warpCursor
            if pendingCycleTarget == nil {
                Diagnostics.note("cycle \(delta) held until the jump to \(target) lands")
                pendingCycleTarget = target
                cycleOnArrival(until: Date().addingTimeInterval(1.5))
            } else {
                pendingCycleTarget = target
            }
            return
        }
        if let window = model.cycle(by: delta) { focus(window, warpCursor: warpCursor) }
    }

    private func cycleOnArrival(until deadline: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            // Where a window is being carried to, it is known to be only once that is over.
            if WindowDragMover.isCarrying || SpaceSwitcher.destination != nil && Date() < deadline {
                self.cycleOnArrival(until: deadline)
                return
            }
            let steps = self.pendingCycle
            let target = self.pendingCycleTarget
            self.pendingCycle = 0
            self.pendingCycleTarget = nil
            self.enumerator?.refreshSpaceState()
            // Aiming started meanwhile has the strip.
            guard self.model.aimingID == nil else { return }
            let hasArrived = target.map(SpacesBridge.shared.isShowing) ?? false
            if let target { self.workOnMonitor(ofSpace: target) }
            if let target, hasArrived,
               self.model.selectedWindow?.spaceID != target {
                // Start from the window on top over there, the one the user now sees in front.
                let candidates = self.model.visibleWindows.filter { $0.spaceID == target && !$0.isMinimized }
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] ?? []
                let topmost = list.lazy
                    .compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
                    .compactMap { id in candidates.first { $0.id == id } }
                    .first
                if let anchor = topmost ?? candidates.first {
                    self.model.select(id: anchor.id, announce: false)
                }
            }
            guard steps != 0, let window = self.model.cycle(by: steps) else { return }
            self.focus(window, warpCursor: self.pendingCycleWarps)
            self.heldActions.led(to: window.id, arrived: hasArrived)
        }
    }

    /// The desktop the user last set out for, by switching to it or to a window there.
    private(set) var headedSpace: UInt64?
    private var headingEnd: DispatchWorkItem?

    /// The user goes to a desktop. A window being carried to another one, and cycle steps waiting for
    /// another one, are not to take them there.
    func leaves(for space: UInt64) {
        headedSpace = space
        model.head(for: space, frontToBack: WindowTiler.frontToBackIDs())
        // Past the slide and a retry of it, the strip goes back to what is on show.
        headingEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.model.endHeading(for: space) }
        headingEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: end)
        WindowDragMover.userGoes(to: space)
        guard let steps = pendingCycleTarget, steps != space else { return }
        pendingCycle = 0
        pendingCycleTarget = space
    }

    /// macOS counts another screen as the main one only a moment after a desktop there was gone to.
    private func workOnMonitor(ofSpace space: UInt64) {
        guard SpacesBridge.shared.isShowing(space) else { return }
        enumerator?.goTo(monitor: model.monitors.first { $0.spaceIDs.contains(space) }?.id, for: .hover)
    }

    /// Actions on the selected window asked for while a workspace jump was still on its way. The
    /// selection is a window of the desktop being left until then.
    private lazy var heldActions = HeldActions(.init(
        destination: { SpaceSwitcher.destination },
        carryTarget: { WindowDragMover.target },
        isShowing: { SpacesBridge.shared.isShowing($0) },
        stepsTarget: { [unowned self] in pendingCycleTarget },
        arrive: { [unowned self] in arrive(on: $0, at: $1) },
        selected: { [unowned self] in model.selectedWindow.map { ($0.id, $0.pid, $0.spaceID) } },
        picks: { [unowned self] in picks },
        successor: { [unowned self] in model.selectedID.flatMap { model.successor(closing: $0)?.id } },
        exists: { [unowned self] id in model.windows.contains { $0.id == id } },
        later: { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }))

    /// Selects the window held actions are for. Not once the user has started aiming.
    private func arrive(on desktop: UInt64, at meant: CGWindowID?) -> Bool {
        enumerator?.refreshSpaceState()
        if meant == nil { workOnMonitor(ofSpace: desktop) }
        guard model.aimingID == nil,
              let window = meant.map({ id in model.windows.first { $0.id == id } })
                ?? model.windowInUse(on: desktop, frontToBack: WindowTiler.frontToBackIDs())
        else { return false }
        if model.selectedID != window.id { model.select(id: window.id, announce: false) }
        return true
    }

    /// Cycle steps asked for while a workspace jump was still on its way, and where it was going.
    private var pendingCycle = 0
    /// Not for the wheel: the pointer has to stay on the strip to go on scrolling it.
    private var pendingCycleWarps = true
    private var pendingCycleTarget: UInt64?

    /// The window that had the selection, and the keyboard, before the wheel moved the selection on.
    private var scrolledFrom: CGWindowID?

    /// - Returns: whether a focus was waiting for the wheel to rest.
    @discardableResult
    private func cancelScrollFocus() -> Bool {
        defer { scrollFocusWork = nil }
        scrollFocusWork?.cancel()
        return scrollFocusWork != nil
    }

    /// The selection has followed the keyboard to a window.
    func focusFollowed(to id: CGWindowID) {
        // With the wheel yet to rest, this is where its pick goes back to now.
        if scrollFocusWork != nil { scrolledFrom = id }
        raiseLayoutOnceFocused(id)
    }

    /// The selection goes back to where the keyboard stayed, when a focus was waiting for the wheel.
    func undoScroll() {
        guard cancelScrollFocus() else { return }
        guard let from = scrolledFrom, model.windows.contains(where: { $0.id == from }) else {
            // It began on an empty workspace.
            return model.updateEmptySlot(clearingSelection: true)
        }
        model.select(id: from, announce: false)
    }

    /// The user goes to a workspace. What the wheel picked and never focused is not where they are.
    /// - Parameter focusesSelected: the switch is made by focusing the selected window there.
    func endScroll(isShown: Bool, focusesSelected: Bool) {
        if focusesSelected, !isShown { cancelScrollFocus() } else { undoScroll() }
    }

    /// The selection was to go back to the window with the keyboard, while aiming.
    var isFollowDue = false

    /// How many times that was asked for.
    private(set) var frontFollows = 0

    /// The selection goes back to the window with the keyboard, unless something else is focused first.
    private func followFrontSoon() {
        frontFollows += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.enumerator?.followFront() }
    }

    /// Scrolling moves the selection immediately but defers focusing: spinning through the queue
    /// would otherwise fire a burst of app activations and workspace switches on the way past.
    /// - Parameter monitor: the display of the strip scrolled over, whose queue it goes through.
    func scrolled(by steps: Int, onStripOf monitor: CGDirectDisplayID?) {
        var steps = steps
        // Turning the wheel over the strip is moving on from the finder, as a click there is.
        if search?.isOpen == true { search?.close() }
        // The layout menu, once entered, has the wheel wherever the pointer is.
        switch tilingMenu.state.isFocused ? .stay : model.visit(stripOn: monitor) {
        case .stay: break
        case .nothing: return
        case .go(let monitor):
            let isAiming = model.aimingID != nil, before = model.currentMonitorID
            // A group stepped into is on the strip being left.
            if isAiming, monitor != before { model.leaveAimedGroup() }
            enumerator?.goTo(monitor: monitor, for: isAiming ? .aim : .wheel(focusDelay: store.prefs.scrollFocusDelay))
            if isAiming, model.currentMonitorID != before {
                // The aim is put on the first window there, which is the first step forward.
                if steps > 0 { steps -= 1 }
                aimChanged()
            }
        }
        // While aiming, the wheel moves the aim like the cycle shortcuts do, focusing nothing.
        if model.aimingID != nil {
            for _ in 0..<abs(steps) {
                handleAimingPress(.init(key: steps > 0 ? .forward : .back, extends: false, moves: false))
            }
            return
        }
        // Mid-jump the queue is still the old workspace's; see `cycleFocus`.
        if heldActions.heading != nil {
            cycleFocus(by: steps, warpCursor: false)
            return
        }
        let before = model.selectedID
        guard model.cycle(by: steps) != nil else { return }
        if !cancelScrollFocus() {
            scrolledFrom = before
            // The user had gone elsewhere since, and coming back to that window is no old news.
            if before != lastFocusedID { lastFocusedID = nil }
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scrollFocusWork = nil
            guard let window = self.model.selectedWindow else { return }
            // The pointer is on the strip because the user is using it there; leave it be.
            self.focus(window, warpCursor: false)
        }
        scrollFocusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + store.prefs.scrollFocusDelay,
                                      execute: work)
    }

    /// Frames windows had before they were maximized, so the same shortcut puts them back.
    var framesBeforeMaximize: [CGWindowID: NSRect] = [:]

    /// Whether a window still has the frame it got when it was filled, or fills the screen anyway.
    private func isFilled(_ window: ManagedWindow, at frame: NSRect, in area: NSRect, isFullscreen: Bool) -> Bool {
        MonitorPlanner.isFilled(frame, area: area, gaps: WindowTiler.Gaps(prefs: store.prefs),
                                given: WindowTiler.filledFrame(of: window.id), isFullscreen: isFullscreen)
    }

    /// The monitor `focusMonitor` or `goToShownSpace` last sent only the pointer to, and the selection then.
    private var pointerOnlyMonitor: (display: CGDirectDisplayID, selectedID: CGWindowID?)?

    /// The group the aim rests on alone: one aimed window's group, or a group's tile aimed at whole.
    private var groupAimedAlone: WindowQueueModel.WindowGroup? {
        let aimed = model.aimedWindows
        if aimed.count == 1 { return model.group(of: aimed[0].id) }
        return model.aimedGroup.flatMap { group in aimed.allSatisfy { group.ids.contains($0.id) } ? group : nil }
    }

    /// Groups the aimed windows, or breaks up the group the selection (or the lone aimed window) is in.
    private func toggleGroup() {
        if model.aimingID != nil {
            let aimed = model.aimedWindows
            // One thing aimed at (a single window, or a group's tile as a whole) has nothing to be
            // grouped with, so G breaks up the group it belongs to instead.
            if let soleGroup = groupAimedAlone, let target = aimed.first {
                endAiming(commit: false)
                let count = soleGroup.ids.count
                // The windows stay where they are, and so do the selection and the keyboard.
                model.ungroup(containing: target.id)
                announceGroup("Ungrouped \(count) windows")
                return
            }
            guard aimed.count > 1 else {
                toast?.showCentred(title: "Aim at two or more windows to group them",
                                   subtitle: "Or at a grouped window to ungroup it")
                return
            }
            endAiming(commit: false)
            guard let group = model.makeGroup(aimed.map(\.id)) else { return }
            // The selection stays with the keyboard, and opens the group if it is in it.
            if let selected = model.selectedID, group.ids.contains(selected) { model.select(id: selected, announce: false) }
            announceGroup("Grouped \(aimed.count) windows as group \(group.id)")
            return
        }
        guard let selected = model.selectedID, let group = model.group(of: selected) else {
            toast?.showCentred(title: "Nothing to ungroup",
                               subtitle: "Select a window in a group, or aim at several to make one")
            return
        }
        let count = group.ids.count
        model.ungroup(containing: selected)
        announceGroup("Ungrouped \(count) windows")
    }

    /// Locks cycling to the selected window's group — while aiming, the group the aim is on or in —
    /// or lifts the lock.
    private func toggleGroupLock() {
        if model.lockedGroupID == nil, model.aimingID != nil {
            let group = model.aimedGroup ?? model.aimInsideGroupID.flatMap { id in model.groups.first { $0.id == id } }
                ?? model.aimingID.flatMap { model.group(of: $0) }
            guard let group, let id = model.windowToLock(in: group),
                  let window = model.windows.first(where: { $0.id == id }) else {
                toast?.showCentred(title: "Nothing to lock", subtitle: "Aim at a group to lock cycling to it")
                return
            }
            endAiming(commit: false)
            // Selected without the keyboard, it would be the one the next close goes to.
            if model.selectedID != id {
                model.select(id: id, announce: false)
                focus(window)
            }
        }
        let wasLocked = model.lockedGroupID
        if let group = model.toggleGroupLock() {
            announceGroup("Cycling locked to group \(group.id)")
        } else if let wasLocked {
            announceGroup("Unlocked group \(wasLocked)")
        } else {
            toast?.showCentred(title: "Nothing to lock",
                               subtitle: "Select a window in a group to lock cycling to it")
        }
    }

    /// While a tiled window's icon is dragged along the strip, shows the cell it would take if it
    /// were dropped there: the group is laid out in queue order, so the drop decides the place.
    private func previewTilePlacement(of window: ManagedWindow?, at target: Int) {
        guard let window else {
            tilePreview.hide()
            return
        }
        // The queue as the drop would leave it.
        var order = model.stripWindows(onMonitor: model.monitorID(of: window))
        guard let origin = order.firstIndex(where: { $0.id == window.id }) else { return }
        let moved = order.remove(at: origin)
        order.insert(moved, at: min(max(target, 0), order.count))
        previewTilePlacement(of: window, in: order)
    }

    /// The same, for a queue in the order the drop would leave it.
    private func previewTilePlacement(of window: ManagedWindow?, in order: [ManagedWindow]) {
        guard let window, let group = model.tiledGroup(of: window.id) else {
            tilePreview.hide()
            return
        }
        let ids = Set(group.ids)
        let members = order.filter { ids.contains($0.id) }
        guard let place = members.firstIndex(where: { $0.id == window.id }),
              let layout = TileLayout.options(for: members.count).first(where: { $0.name == group.layout })
                ?? TileLayout.options(for: members.count).first,
              layout.frames.indices.contains(place)
        else {
            tilePreview.hide()
            return
        }
        let unit = layout.frames[place]
        let area = tilingArea(of: members).insetBy(dx: CGFloat(store.prefs.tileOuterGap), dy: CGFloat(store.prefs.tileOuterGap))
        let gap = CGFloat(store.prefs.tileInnerGap) / 2
        // Layout rects run from the top down; screen coordinates run from the bottom up.
        let cell = NSRect(x: area.minX + unit.minX * area.width,
                          y: area.maxY - (unit.minY + unit.height) * area.height,
                          width: unit.width * area.width,
                          height: unit.height * area.height)
        tilePreview.show(cell.insetBy(dx: gap, dy: gap), animated: store.prefs.animates(.windowOutlines))
    }

    /// Keeps the panel beside the strip in step: the open group, or the one the pointer rests on.
    private func syncGroupPanel() {
        // While aiming, the group the aim is on shows its windows too, so it is plain what stepping
        // into it would offer.
        let aimed = model.aimedGroup ?? model.aimInsideGroupID.flatMap { id in model.groups.first { $0.id == id } }
        // Invisible mode hides the strip outside aiming, and a group's strip on its own — with no
        // strip to carry on from — is not a thing to leave on screen.
        let hiddenUntilAiming = store.prefs.invisibleStrip && model.aimingID == nil && strip?.peekDisplay == nil
        let belongs = GroupPanelController.belongsOnScreen(hasStrip: strip?.contentFrame() != nil, isStripOff: store.prefs.stripDisplay == .hidden,
                                                           isAiming: model.aimingID != nil)
        guard !hiddenUntilAiming, belongs, let group = model.openGroup ?? aimed else {
            groupPanel.hide()
            strip?.companionLength = 0
            strip?.isReplacedByGroup = false
            return
        }
        let windows = model.members(of: group)
        let prefs = store.prefs
        let covered: Set<CGWindowID> = prefs.focusMaximizedWindow && prefs.collapseCoveredWindows
            ? Set(windows.filter { model.isCovered($0) }.map(\.id))
            : []
        // The main strip gives up the room first, so both are laid out in their final places.
        // Only the strip the aim is on grows, so this one follows the aim into the group.
        let aiming = model.aimingID != nil && model.aimInsideGroupID == group.id
        // Replacing the main strip is for being inside the group; a group the aim only rests on
        // opens over its entry instead, so the strip the aim is walking stays in view.
        let inside = model.aimingID != nil ? model.aimInsideGroupID == group.id : model.openGroupID == group.id
        let placement: GroupPanelController.Placement
        switch prefs.groupStripPlacement {
        case .automatic, .before, .after: placement = .beside
        case .replace where inside: placement = .replacing
        case .replace, .overGroup: placement = windows.first.map { .over($0.id) } ?? .beside
        }
        let replacing = placement == .replacing && windows.count > 1
        strip?.isReplacedByGroup = replacing
        // The step out lights its door, except while aiming, which moves the aim instead.
        let exits = model.aimingID == nil ? model.groupExitDirections : (false, false)
        let doors: (forward: Bool, backward: Bool)
        switch prefs.groupExitDoors {
        // Locked, cycling goes round the group and no step leaves it.
        case .always: doors = model.lockedGroupID == group.id ? (false, false) : (true, true)
        case .atEnds: doors = exits
        case .off: doors = (false, false)
        }
        strip?.companionLength = placement == .beside
            ? groupPanel.length(for: windows, covered: covered, maximized: model.maximizedID, aiming: aiming, doors: doors) : 0
        groupPanel.show(number: group.id, windows: windows, selected: model.selectedID,
                        peek: model.openGroup == nil,
                        aimingID: model.aimingID, aimedIDs: model.aimedIDs, coveredIDs: covered,
                        maximizedID: model.maximizedID,
                        tiledNumbers: tiledNumbers(for: windows),
                        showsTiledNumbers: model.tiledGroups.count > 1,
                        locked: model.lockedGroupID == group.id,
                        exits: exits, doors: doors,
                        aiming: aiming, placement: placement)
    }

    /// The layout each of those windows is held in, for the marks in the group's strip.
    private func tiledNumbers(for windows: [ManagedWindow]) -> [CGWindowID: Int] {
        var out: [CGWindowID: Int] = [:]
        for window in windows {
            if let group = model.tiledGroup(of: window.id) { out[window.id] = group.id }
        }
        return out
    }

    /// Runs an action over every aimed window at once, then leaves aiming mode.
    private func applyToAimedGroup(_ action: HotkeyAction) {
        let group = model.aimedWindows
        guard group.count > 1 else { return }
        // What was selected before aiming: the aim never moved it, and acting on a run of windows
        // is no reason to move it either.
        let selected = model.selectedWindow
        endAiming(commit: false)
        let count = group.count
        switch action {
        case .maximizeWindow:
            // One after another, so an app that snaps its own frame does not fight the next one.
            for window in group { maximize(window, bringUp: false) }
            // The selection stays where it was and comes up on top; bringing up the first aimed
            // window instead would hand it the focus, and the selection would follow.
            if let selected { bringUp(selected) }
            announceGroup("Maximized \(count) windows")
        case .minimizeWindow:
            for window in group { minimize(window) }
            announceGroup("Minimized \(count) windows")
        case .closeWindow:
            let closing = Set(group.map(\.id)), asked = whereTheUserIs
            let closeAll = { [weak self] (group: [ManagedWindow]) in
                for window in group { self?.close(window, along: closing, lookedUpSince: asked) }
                self?.announceGroup("Closed \(count) windows")
            }
            // Without its element a window is gone to first, and several of those would each cut the
            // way to the one before short.
            if group.contains(where: { $0.element == nil }) { withReachableElements(group, then: closeAll) } else { closeAll(group) }
        case .moveToStart:
            model.move(ids: group.map(\.id), toVisiblePosition: 0)
            announceGroup("Moved \(count) windows to the start of the queue")
        case .moveToEnd:
            model.move(ids: group.map(\.id), toVisiblePosition: model.visibleWindows.count)
            announceGroup("Moved \(count) windows to the end of the queue")
        default:
            break
        }
    }

    /// What a group action did, in the middle of the screen: it is about several windows at once,
    /// so there is no one icon for the popup to point at.
    private func announceGroup(_ title: String) {
        toast?.showCentred(title: title, subtitle: "WindowQueue")
    }

    func minimize(_ window: ManagedWindow) {
        // The wheel's focus, still to come, would take it out of the Dock again.
        // The keyboard is still with the window before.
        if cancelScrollFocus() { followFrontSoon() }
        guard let element = window.element ?? WindowSpaceMover.element(for: window) else {
            // On a desktop not visited yet, which the app does not list.
            return withReachableElements([window]) { $0.first?.element?.setAttribute(kAXMinimizedAttribute, value: kCFBooleanTrue) }
        }
        element.setAttribute(kAXMinimizedAttribute, value: kCFBooleanTrue)
    }

    /// Moves and, where it has to, shrinks windows so that none of them covers another, leaving
    /// each as close to where and how big it was as it can. With nil, every window on screen right
    /// now is decluttered, each screen on its own; otherwise just these, among themselves.
    private func declutter(_ chosen: [ManagedWindow]?) {
        let onScreen = WindowTiler.onScreenWindowIDs()
        let candidates = Declutter.candidates(chosen ?? model.windows, onScreen: onScreen, spaceOrder: model.spaceOrder)
        guard candidates.count > 1 else {
            toast?.showCentred(title: "Nothing to declutter", subtitle: "Fewer than two windows on screen")
            return
        }
        withReachableElements(candidates) { [weak self] ready in
            self?.placeDecluttered(ready.filter { $0.element != nil })
        }
    }

    private func placeDecluttered(_ windows: [ManagedWindow]) {
        dropFocusFlash()
        let gaps = WindowTiler.Gaps(prefs: store.prefs)
        var byScreen: [Int: [(window: ManagedWindow, frame: NSRect)]] = [:]
        for window in windows {
            guard let frame = WindowTiler.frame(of: window) ?? WindowTiler.serverFrame(of: window.id),
                  let screen = NSScreen.screens.indices.max(by: {
                      Self.overlapArea(NSScreen.screens[$0].frame, frame) < Self.overlapArea(NSScreen.screens[$1].frame, frame)
                  })
            else { continue }
            byScreen[screen, default: []].append((window, frame))
        }

        var moved = 0
        declutterRuns = []
        for (screen, entries) in byScreen {
            let area = tilingArea(on: NSScreen.screens[screen]).insetBy(dx: gaps.outer, dy: gaps.outer)
            let preferred = entries.map { PreferredSizes.shared.size(for: $0.window) }
            let starts = zip(entries, preferred).map { entry, size in
                let isFullscreen = model.maximizedID == entry.window.id
                return Declutter.start(entry.frame, preferred: size, isTiled: model.tiledGroup(of: entry.window.id) != nil,
                                       cell: isFullscreen ? framesBeforeMaximize[entry.window.id] ?? entry.frame : nil, in: area)
            }
            var run = DeclutterRun(windows: entries.map(\.window), starts: starts, places: entries.map(\.frame),
                                   area: area, gap: max(gaps.inner, 0), preferred: preferred)
            moved += settle(&run)
            declutterRuns.append(run)
        }
        Diagnostics.note("declutter: moved \(moved) of \(windows.count) windows")
        if moved == 0 {
            toast?.showCentred(title: "Nothing to declutter", subtitle: "Every window is already in view")
        } else {
            announceGroup("Decluttered \(moved) of \(windows.count) windows")
        }
    }

    /// The windows of one screen as they were last decluttered.
    private struct DeclutterRun {
        let windows: [ManagedWindow]
        let starts: [NSRect]
        /// Where each was told to go, or stood already.
        var places: [NSRect]
        let area: NSRect
        let gap: CGFloat
        let preferred: [PreferredSize?]
        let startedAt = Date()
        var repeats = 0
    }

    private var declutterRuns: [DeclutterRun] = []

    /// - Returns: how many windows were given another frame.
    private func settle(_ run: inout DeclutterRun) -> Int {
        let windows = run.windows, area = run.area
        let respectsLimits = WindowTiler.respectsSizeLimits
        // One whose app is stuck gets its frame once that answers, and says nothing until then.
        let silent = AnswerCheck.silent(among: windows.map(\.pid))
        func limits(of window: ManagedWindow) -> SizeLimits {
            guard respectsLimits, !silent.contains(window.pid), let element = window.element else { return .none }
            return WindowSizeLimits.limits(of: window, element: element)
        }
        var places = run.places
        let moved = Declutter.settle(places, starts: run.starts, in: area, gap: run.gap, preferred: run.preferred,
                                     limits: windows.map(limits), place: { index, target in
            let window = windows[index]
            // A window given a new place by hand is no longer the fullscreen or maximized one.
            if model.maximizedID == window.id { model.endFocus() }
            framesBeforeMaximize.removeValue(forKey: window.id)
            // Nor part of a layout. The group is freed where it stands, as a move by hand frees it.
            if let group = model.tiledGroup(of: window.id) {
                model.clearTiled(containing: window.id)
                tiledOrders[group.id] = nil
                resizeTracker.groupBroken(group.id, members: group.ids)
            }
            WindowTiler.restore(window, to: target)
            places[index] = target
            return silent.contains(window.pid) ? nil : WindowTiler.frame(of: window)
        }, learn: { index, asked, landed in
            let window = windows[index]
            guard respectsLimits, let element = window.element, !WindowTiler.isCrossingDisplays(window.id) else { return nil }
            if WindowSizeLimits.canProbe(window) {
                let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
                WindowSizeLimits.probe(window, element: element, area: CGRect(x: area.minX, y: primaryHeight - area.maxY,
                                                                              width: area.width, height: area.height))
                return limits(of: window)
            }
            let screen = NSScreen.screens.max { Self.overlapArea($0.frame, area) < Self.overlapArea($1.frame, area) }
            guard WindowSizeLimits.isReadable(window),
                  WindowSizeLimits.learn(window, asked: asked, landed: landed, usable: screen?.visibleFrame.size)
            else { return nil }
            return limits(of: window)
        })
        run.places = places
        return moved.count
    }

    /// An app that resizes late showed only now that a window just decluttered does not take its
    /// size. The arrangement is made again with that, unless its windows have gone elsewhere since.
    private func declutterAgain(for id: CGWindowID) {
        guard let index = declutterRuns.firstIndex(where: { $0.windows.contains { $0.id == id } }) else { return }
        var run = declutterRuns[index]
        guard run.repeats < 3, -run.startedAt.timeIntervalSinceNow < 10 else { return }
        for (place, window) in run.windows.enumerated() {
            // By the top left corner, which an app that takes another size keeps.
            guard model.tiledGroup(of: window.id) == nil, model.maximizedID != window.id,
                  WindowTiler.filledFrame(of: window.id) == nil,
                  model.windows.first(where: { $0.id == window.id })?.spaceID == window.spaceID,
                  let now = WindowTiler.frame(of: window),
                  abs(now.minX - run.places[place].minX) <= 2, abs(now.maxY - run.places[place].maxY) <= 2
            else { return }
            run.places[place] = now
        }
        run.repeats += 1
        Diagnostics.note("declutter: \(id) settled at another size, arranging again")
        _ = settle(&run)
        declutterRuns[index] = run
    }

    private static func overlapArea(_ a: NSRect, _ b: NSRect) -> CGFloat {
        let common = a.intersection(b)
        return common.isNull ? 0 : common.width * common.height
    }

    /// Fills the screen with the selected window, less the strip's room. Nothing else changes: no
    /// way back through the same shortcut, and the rest of the workspace stays where it is.
    private func maximizeWindow() {
        guard let window = model.selectedWindow else { return }
        maximize(window)
    }

    private func maximize(_ window: ManagedWindow, bringUp: Bool = true) {
        dropFocusFlash()
        var window = window
        window.element = window.element ?? WindowSpaceMover.element(for: window)
        if window.element == nil {
            // On a desktop not visited yet, which the app does not list.
            withReachableElements([window]) { [weak self] ready in
                if let window = ready.first, window.element != nil { self?.maximize(window, bringUp: false) }
            }
            if bringUp { self.bringUp(window) }
            return
        }
        let area = tilingArea(of: [window])
        // Its old frame is still worth keeping: the fullscreen shortcut can put it back later. The
        // latest one, unless the window fills the screen already.
        if let current = WindowTiler.frame(of: window) ?? WindowTiler.serverFrame(of: window.id), framesBeforeMaximize[window.id] == nil
            || !isFilled(window, at: current, in: area, isFullscreen: model.maximizedID == window.id) {
            framesBeforeMaximize[window.id] = current
        }
        // Maximizing takes the window out of its layout, as moving it by hand would. (Fullscreen
        // does not: that is a visit, and the window comes back to its place.)
        if let group = model.tiledGroup(of: window.id) {
            Diagnostics.note("tiling broken by maximizing window \(window.id)")
            breakTiling(group)
        }
        WindowTiler.fill(window, in: area, gaps: WindowTiler.Gaps(prefs: store.prefs))
        if bringUp { self.bringUp(window) }
    }

    /// Puts a window just filled to the screen in front with the keyboard: maximizing or sending
    /// fullscreen something left behind another window would change nothing anyone can see. No
    /// cursor warp or outline — the window now covers the screen, so there is nothing to point out.
    private func bringUp(_ window: ManagedWindow) {
        guard !WindowFocuser.isFocused(window) else { return }
        WindowFocuser.focus(window,
                            workspaceIndex: model.workspaceNumber(of: window),
                            siblingCount: model.windows.count { $0.pid == window.pid })
        followToMonitor(of: window, for: .focus(window.id))
    }

    /// Fills the screen with the selected window, less the strip's room; again restores it.
    private func toggleMaximize(isLookedFor: Bool = false) {
        guard var window = model.selectedWindow else { return }
        dropFocusFlash()
        window.element = window.element ?? WindowSpaceMover.element(for: window)
        if window.element == nil {
            // On a desktop not visited yet, which the app does not list. Fullscreen without it filling
            // the screen would only fold the others away behind it.
            guard !isLookedFor else { return }
            withReachableElements([window]) { [weak self] _ in
                guard self?.model.selectedID == window.id else { return }
                self?.toggleMaximize(isLookedFor: true)
            }
            // At once, which also keeps the selection from going back to the window in front meanwhile.
            return bringUp(window)
        }
        let area = tilingArea(of: [window])

        // Fullscreen is a toggle, not a new arrangement: a window in a layout keeps its place in
        // it, goes fullscreen over the top, and comes back to it. Neither step frees the group.
        tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(2))

        // Read once, since a stuck app takes a second to say nothing.
        let current = WindowTiler.frame(of: window) ?? WindowTiler.serverFrame(of: window.id)
        Diagnostics.note("fullscreen \(window.appName) id=\(window.id) element=\(window.element != nil) frame=\(current.map { "\($0)" } ?? "nil") area=\(area) stored=\(framesBeforeMaximize[window.id].map { "\($0)" } ?? "none")")

        if let stored = framesBeforeMaximize[window.id],
           let frame = current,
           isFilled(window, at: frame, in: area, isFullscreen: model.maximizedID == window.id) {
            framesBeforeMaximize[window.id] = nil
            // Kept from before the window went to another monitor (dragged there, say): restore it
            // at the same place on the screen it is on now, never back on the old one.
            let previous = MonitorPlanner.restoreFrame(stored, current: frame, area: area, displays: orderedDisplays())
            WindowTiler.restore(window, to: previous)
            // Another window can be the one in fullscreen mode, this one having only been maximized.
            if model.maximizedID == window.id { model.endFocus() }
            // Aimed at from another window, it is selected but does not have the keyboard yet.
            bringUp(window)
            return
        }
        framesBeforeMaximize[window.id] = current
        WindowTiler.fill(window, in: area, gaps: WindowTiler.Gaps(prefs: store.prefs))
        bringUp(window)
        if store.prefs.focusMaximizedWindow { model.beginFocus(on: window.id) }
    }

    /// The connected screens left to right, as `MonitorPlanner` takes them, each with its room.
    private func orderedDisplays() -> [MonitorPlanner.Display] {
        Monitors.orderedScreens.compactMap { screen in
            Monitors.displayID(of: screen).map {
                MonitorPlanner.Display(id: $0, frame: screen.frame, area: tilingArea(on: screen))
            }
        }
    }

    private func closeSelectedWindow() {
        guard let window = model.selectedWindow else { return }
        close(window)
    }

    /// Changes as soon as the user goes to another window or workspace.
    private struct UserPlace: Equatable {
        var picks: Int, spaceRequest: Date, selectedID: CGWindowID?
    }
    private var whereTheUserIs: UserPlace {
        .init(picks: picks, spaceRequest: lastSpaceRequest, selectedID: model.selectedID)
    }

    /// - Parameter along: every window closing in the same go; none of them can take over.
    /// - Parameter lookedUpSince: a missing element has been looked for already, and where the user was then.
    private func close(_ window: ManagedWindow, along: Set<CGWindowID> = [], lookedUpSince: UserPlace? = nil) {
        // A neighbour takes over from the window in use once that is really gone: one that asks to
        // save first may yet stay, and the next close must not hit the neighbour instead.
        let onCurrentSpace = window.spaceID != nil && window.spaceID == model.currentSpaceID
        let successor = model.successor(closing: window.id, along: along)
        let leavesEmpty = onCurrentSpace && window.spaceID.flatMap {
            model.nearestWindow(on: $0, to: window, in: model.windows.map(\.id), excluding: along)
        } == nil

        Diagnostics.note("close \(window.appName) id=\(window.id) space=\(window.spaceID.map(String.init) ?? "none") "
                         + "current=\(model.currentSpaceID.map(String.init) ?? "none") "
                         + "successor=\(successor.map { "\($0.appName) \($0.id)" } ?? "none")")
        // Checking up on a focus just given to it would fight for a window that is going.
        if WindowFocuser.pendingTargetID == window.id { WindowFocuser.cancel() }
        let index = model.workspaceNumber(of: window), siblings = model.windows.count { $0.pid == window.pid }
        let asked = lookedUpSince ?? whereTheUserIs
        let closeNow = { [weak self] (window: ManagedWindow) in
            WindowCloser.close(window, workspaceIndex: index, siblingCount: siblings) {
                guard let self else { return false }
                return WindowCloser.mayGo(exists: Self.windowExists(window.id), isMinimized: window.isMinimized,
                                          userMovedOn: self.whereTheUserIs != asked)
            }
        }
        if window.element != nil || lookedUpSince != nil {
            closeNow(window)
        } else {
            // On a desktop not visited yet, which the app does not list. Without looking for it the
            // window would have to be gone to first, and nothing would bring the user back.
            withReachableElements([window]) { closeNow($0.first ?? window) }
        }

        // One on the workspace in view is brought up; elsewhere that would travel, so it is only
        // selected.
        if let successor { handOver(to: successor.id, from: window, bringUp: onCurrentSpace) }
        // Closing the last window here leaves an empty workspace, and macOS likes to answer that by
        // activating some other application — which, with switching-on-activate off, can carry us
        // somewhere else entirely. The user closed a window; they did not ask to travel.
        // A fullscreen space goes with its window, so there is no staying on it.
        if leavesEmpty, let here = model.currentSpaceID, model.spaceOrder.contains(here) {
            holdSpace = (here, Date().addingTimeInterval(2))
            Diagnostics.note("holding workspace \(here) after closing its last window")
        }
        // Closing the last window of a workspace can make macOS move another one here, and that has
        // to show up in the queue rather than leaving the strip claiming the workspace is empty.
        for delay in [0.4, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.enumerator?.refresh()
            }
        }
    }

    /// Counts successor bring-ups asked for, so only the latest close's successor is brought up.
    private var successorRequest = 0

    /// Once `closed` is gone, focuses `successorID`, the window the selection passed to, unless macOS
    /// focused another window itself (the queue follows that, raising its layout) or the user moved
    /// on. Left to macOS, the keyboard stays with the closed window's app, often with no window at
    /// all, and a layout the successor belongs to never comes up: its raise waits for that app.
    private func bringUpSuccessor(_ successorID: CGWindowID, of closed: ManagedWindow) {
        handOver(to: successorID, from: closed, bringUp: true)
    }

    private func handOver(to successorID: CGWindowID, from closed: ManagedWindow, bringUp: Bool) {
        successorRequest &+= 1
        let request = successorRequest
        let start = Date()
        var goneAt: Date?
        func look() {
            guard request == successorRequest,
                  let successor = model.windows.first(where: { $0.id == successorID }) else { return }
            let now = Date()
            let onScreen = Self.windowExists(closed.id)
            // Back again. It was only out of sight for a moment, on its way into fullscreen, say.
            if onScreen { goneAt = nil }
            if !onScreen, goneAt == nil {
                goneAt = now
                if model.selectedID == closed.id { model.select(id: successorID, announce: false) }
                if !bringUp { return }
            }
            let front = RunningApps.frontmostPID
            let isDue = goneAt.map { now.timeIntervalSince($0) >= SuccessorBringUp.settle } ?? false
            let step = SuccessorBringUp.step(.init(
                selectedID: model.selectedID, closedID: closed.id, successorID: successorID, successorPID: successor.pid,
                closedOnScreen: onScreen, sinceGone: goneAt.map { now.timeIntervalSince($0) },
                elapsed: now.timeIntervalSince(start), frontmostPID: front,
                // Not asked before the window has gone. An app that hangs takes a quarter of a second to
                // say nothing, at every look.
                frontFocusedID: goneAt != nil && front == successor.pid && WindowFocuser.isFocused(successor) ? successorID : nil,
                userLeft: SpaceTravel.hasLeft(successor.spaceID, requested: requestedSpace, requestedAt: lastSpaceRequest, since: start,
                                              destination: SpaceSwitcher.destination,
                                              isShowing: successor.spaceID.map(SpacesBridge.shared.isShowing) ?? false),
                isFullscreen: isDue && ScreenEdgeGuard.isInFullscreen(closed.id)))
            switch step {
            case .wait:
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { look() }
            case .standDown:
                return
            case .bringUp:
                // On its way elsewhere with the user, the carry focuses it there.
                guard !WindowDragMover.isCarrying else { return }
                guard model.aimingID == nil else { return bringUpAfterAiming(successorID, request: request, picks: picks) }
                Diagnostics.note("bring up \(successor.appName) id=\(successorID) after \(closed.id) closed")
                focus(successor, warpCursor: false)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { look() }
    }

    /// The window that took over is focused once aiming ends, if it is still the one selected then.
    private func bringUpAfterAiming(_ id: CGWindowID, request: Int, picks: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, request == self.successorRequest, self.picks == picks, self.model.selectedID == id else { return }
            if self.model.aimingID != nil { return self.bringUpAfterAiming(id, request: request, picks: picks) }
            guard WindowFocuser.pendingTargetID == nil, SpaceSwitcher.destination == nil,
                  let window = self.model.windows.first(where: { $0.id == id }),
                  window.spaceID.map(SpacesBridge.shared.isShowing) == true else { return }
            self.focus(window, warpCursor: false)
        }
    }

    /// Counts what the user has picked, by a click or a shortcut.
    private var picks = 0

    /// Whether the window is still open, on any workspace. Apps can keep a closed window around, out
    /// of display (some Firefox-based browsers do), so being known to the WindowServer is not enough.
    private static func windowExists(_ id: CGWindowID) -> Bool {
        if let orderedIn = SpacesBridge.shared.isOrderedIn(id) { return orderedIn }
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id }
    }

    /// - Parameter warpCursor: false when the focus came from the mouse, which is already where the
    ///   user wants it; the pointer only follows focus changes made from the keyboard.
    /// The window last asked to be focused.
    var lastFocusedID: CGWindowID?

    /// The wheel has gone on from that window, and the next one gets its focus once it rests.
    func hasMovedOn(from id: CGWindowID) -> Bool {
        scrollFocusWork != nil && id == lastFocusedID && id != model.selectedID
    }

    private func focus(_ window: ManagedWindow, warpCursor: Bool = true) {
        // Going somewhere on purpose ends the hold on a workspace emptied a moment ago, and a focus
        // still waiting for the wheel to rest would take this one away again.
        holdSpace = nil
        cancelScrollFocus()
        lastFocusedID = window.id
        picks += 1
        if let space = window.spaceID { leaves(for: space) }
        let siblings = model.windows.count { $0.pid == window.pid }
        WindowFocuser.focus(window,
                            workspaceIndex: model.workspaceNumber(of: window),
                            siblingCount: siblings,
                            warpCursor: warpCursor && store.prefs.warpCursorToWindow)
        followToMonitor(of: window, for: .focus(window.id))
        raiseLayoutOnceFocused(window.id)
        flashFocus(window)
    }

    /// The monitor of a window just focused is the one worked on from now, before the focus has landed.
    private func followToMonitor(of window: ManagedWindow, for reason: MonitorHold.Reason) {
        enumerator?.goTo(monitor: model.monitorID(of: window), for: reason)
    }

    /// Counts layout raises asked for, so one still waiting for its focus to land stands down when
    /// focus has moved on meanwhile.
    private var layoutRaiseRequest = 0

    /// Brings a whole layout forward when one of its windows is focused: the windows were arranged
    /// to be looked at together, and picking one of them should not leave the rest behind another
    /// app. The focused window is raised last, so it stays the one on top.
    ///
    /// Waits for the focus to actually land — a jump to another workspace, or an app slow to
    /// answer, takes a moment, and windows raised before that are raised on a desktop not in view
    /// or buried again by the focus arriving after them.
    /// Placeholders stand in for tiled windows too big for their place; clicking one shows the
    /// window, and a window that changes its mind about its size late has its layout made again.
    private func setUpTilePlaceholders() {
        let placeholders = TilePlaceholders.shared
        placeholders.onReveal = { [weak self] id in
            guard let self, let window = self.model.windows.first(where: { $0.id == id }) else { return }
            self.model.select(id: id, announce: false)
            self.focus(window, warpCursor: false)
        }
        placeholders.isTiled = { [weak self] id in self?.model.tiledGroup(of: id) != nil }
        placeholders.isFocused = { [weak self] id in
            guard let self, self.model.selectedID == id,
                  let window = self.model.windows.first(where: { $0.id == id }) else { return false }
            return RunningApps.frontmostPID == window.pid
        }
        WindowTiler.onLateAnswer = { [weak self] id in
            guard let self, let group = self.model.tiledGroup(of: id),
                  !group.ids.contains(where: { $0 == self.model.maximizedID }) else { return }
            Diagnostics.note("tiling: the app of \(id) answers again; laying group \(group.id) out with it")
            self.relayout([group.id])
        }
        WindowTiler.onLateRefusal = { [weak self] id in
            guard let self else { return }
            guard let group = self.model.tiledGroup(of: id) else { return self.declutterAgain(for: id) }
            self.relayout([group.id])
        }
    }

    private func raiseLayoutOnceFocused(_ id: CGWindowID?) {
        layoutRaiseRequest &+= 1
        guard let id, model.tiledGroup(of: id) != nil else { return }
        raiseLayout(of: id, attempt: 0, raises: 0, request: layoutRaiseRequest)
    }

    private func raiseLayout(of id: CGWindowID, attempt: Int, raises: Int, request: Int) {
        guard request == layoutRaiseRequest, attempt < 40,
              let window = model.windows.first(where: { $0.id == id }),
              let group = model.tiledGroup(of: id)
        else { return }
        let retry = { [weak self] (delay: TimeInterval, raises: Int) in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                self?.raiseLayout(of: id, attempt: attempt + 1, raises: raises, request: request)
            }
        }
        let spaces = SpacesBridge.shared.allSpaces(forWindow: id)
        let spaceInView = spaces.isEmpty || spaces.contains { SpacesBridge.shared.isShowing($0) }
        guard spaceInView, SpaceSwitcher.destination == nil,
              RunningApps.frontmostPID == window.pid
        else { return retry(0.1, raises) }

        // Only the ones on the workspace in view: raising a window that lives elsewhere would drag
        // its workspace, or the window itself, into what the user is looking at.
        // A window a placeholder stands in for stays behind it, unless it is the one focused.
        let held = TilePlaceholders.shared.heldIDs.subtracting([id])
        let members = model.tiledWindowsInQueueOrder(group).filter {
            !$0.isMinimized && !held.contains($0.id)
                && ($0.id == id || ($0.spaceID != nil && $0.spaceID == window.spaceID))
        }
        guard members.count > 1, !WindowTiler.coveredWindowIDs(among: Set(members.map(\.id)),
                                                                ownPIDs: Set(members.map(\.pid)),
                                                                queued: Set(model.windows.map(\.id))).isEmpty else { return }
        // Some apps order a window forward only on a second ask, or a moment after the first one
        // has been answered: look again shortly, and ask again if the layout is still buried.
        guard raises < 3 else {
            Diagnostics.note("layout of \(id) still covered after \(raises) raises")
            return
        }
        Diagnostics.note("raise layout of \(window.appName) id=\(id) (\(members.count) windows)")
        WindowTiler.raise(members.filter { $0.id != id })
        (window.element ?? WindowSpaceMover.element(for: window))?.perform(kAXRaiseAction)
        TilePlaceholders.shared.cover(Array(held.filter(group.ids.contains)))
        retry(0.25, raises + 1)
    }

    /// Outlines the window focus just landed on, so it is plain which one took it — the same mark
    /// aiming uses, in the selection's colour, for a moment.
    private func flashFocus(_ window: ManagedWindow) {
        guard store.prefs.flashFocusedWindow, store.prefs.flashFocusedWindowDuration > 0 else { return }
        // A window already here is marked at once. One on another workspace is marked when the
        // travel is over — the switch animation takes as long as it takes, and an outline drawn
        // while it runs is spent before the window is even on screen. So: wait for the workspace to
        // actually be the one in view, and give up if it never is.
        focusMarkRequest &+= 1
        markFocus(window.id, attempt: 0, request: focusMarkRequest)
    }

    /// Counts focus outlines asked for, so one still waiting for its window's workspace to arrive
    /// stands down when the window is resized — or another outline is asked for — meanwhile.
    private var focusMarkRequest = 0

    /// Drops the focus outline, drawn or still waiting to be: the window's frame is about to change,
    /// and an outline of where it was is an outline of nothing.
    private func dropFocusFlash() {
        focusMarkRequest &+= 1
        aimHighlight.cancelFlash()
    }

    private func markFocus(_ id: CGWindowID, attempt: Int, request: Int) {
        guard request == focusMarkRequest, model.aimingID == nil, let window = model.windows.first(where: { $0.id == id }) else { return }
        // On screen is not enough: the window of the workspace being switched to is listed as on
        // screen from the first frame of the slide, and an outline drawn then stays put while the
        // desktops move underneath it. The workspace only counts as in view once it is the current
        // one, which the WindowServer makes it at the end of the slide.
        let spaces = SpacesBridge.shared.allSpaces(forWindow: id)
        let spaceInView = spaces.isEmpty || spaces.contains { SpacesBridge.shared.isShowing($0) }
        if spaceInView, WindowTiler.onScreenWindowIDs().contains(id) {
            // Arrived after a switch: let the last frame of the slide go by, so the outline lands
            // on the window where it rests rather than on the desktop still sliding in.
            if attempt > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.markFocus(id, attempt: 0, request: request)
                }
                return
            }
            aimHighlight.flash(window, for: store.prefs.flashFocusedWindowDuration,
                               fading: store.prefs.animates(.windowOutlines))
            return
        }
        guard attempt < 20 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.markFocus(id, attempt: attempt + 1, request: request)
        }
    }

    /// Sends the selected window — or every aimed window, while aiming — to a workspace, and takes
    /// the user there with it: the window is what they were working on. The WindowServer moves
    /// what it will; a window it would only move along with the rest of its app, while that app has
    /// windows elsewhere, is carried along by the Dock while the desktop changes, or held by its title bar.
    private func moveWindows(toWorkspace index: Int) {
        let windows = model.aimingID != nil ? model.aimedWindows : model.selectedWindow.map { [$0] } ?? []
        if model.aimingID != nil { endAiming(commit: false) }
        let spaces = SpacesBridge.shared.userSpaceIDs
        guard !windows.isEmpty, spaces.indices.contains(index - 1), spaceMover.isAvailable,
              !WindowDragMover.isCarrying
        else { return }

        let target = spaces[index - 1]
        headedSpace = target
        let result = spaceMover.move(windows, to: target, queue: model.windows)
        model.arrived(result.arrived.map(\.id), onSpace: target)

        let done = { [weak self] (moved: [ManagedWindow], stayed: [ManagedWindow]) in
            guard let self else { return }
            // Follow the windows: the first of them, as the model now has it, is focused there —
            // which is also what takes the user to the workspace, if the carry has not already.
            let movedIDs = Set(moved.map(\.id))
            if let lead = windows.first(where: { movedIDs.contains($0.id) })
                .flatMap({ lead in self.model.windows.first { $0.id == lead.id } }) {
                self.model.select(id: lead.id, announce: false)
                self.focus(lead, warpCursor: MonitorPlanner.pointerGoesAlong(
                    from: NSEvent.mouseLocation, toScreen: SpacesBridge.shared.screen(ofSpace: target)?.frame))
            }
            if let kept = stayed.first {
                let others = stayed.count > 1 ? " and \(stayed.count - 1) more" : ""
                self.toast?.show(title: "\(kept.appName) stayed where it was\(others)",
                                 subtitle: "It could not be moved to workspace \(index)", beside: kept.id)
            } else if let first = moved.first {
                self.toast?.show(title: moved.count == 1 ? first.displayTitle : "\(moved.count) windows",
                                 subtitle: "Moved to workspace \(index)", beside: first.id)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.enumerator?.refresh()
            }
        }

        guard !result.leftBehind.isEmpty else {
            done(result.arrived, [])
            return
        }
        Diagnostics.note("moving \(result.leftBehind.count) window(s) to workspace \(index) by holding it through the switch")
        WindowDragMover.carry(result.leftBehind, to: target, place: { [weak self] in self?.place($0, on: $1) }) { [weak self] carried in
            guard let self else { return }
            self.model.relocate(carried.map(\.id), toSpace: target)
            // Held back while the windows were on their way one at a time.
            self.releaseTiledWindowsThatLeft()
            self.retileIfOrderChanged()
            // The user went elsewhere on the way, and is not to be fetched back.
            if WindowDragMover.isCalledOff {
                self.enumerator?.refresh()
                return
            }
            let carriedIDs = Set(carried.map(\.id))
            done(result.arrived + carried, WindowDragMover.stayed(
                result.leftBehind, arrived: carriedIDs,
                spaces: SpacesBridge.shared.spaces(forWindows: result.leftBehind.map(\.id))))
        }
    }

    /// Sends the selected window — or every aimed window — to monitor `number` (counted left to
    /// right), or with nil to the monitor after the one it is on, going round all of them. Each
    /// keeps its place and size relative to the room the screen has, so a half stays a half and a
    /// maximized window fills the other screen; focus follows it there.
    private func moveWindows(toMonitor number: Int?, step: Int = 1) {
        let desktops = Set(SpacesBridge.shared.userSpaceIDs)
        let picked = model.aimingID != nil ? model.aimedWindows : model.selectedWindow.map { [$0] } ?? []
        // One in macOS fullscreen stays on its monitor, whatever frame it is given.
        let windows = picked.filter { BridgedWindowMove.canLeave($0.spaceID, desktops: desktops) }
        if model.aimingID != nil { endAiming(commit: false) }
        if store.prefs.multiMonitorMode, windows.isEmpty, let kept = picked.first {
            toast?.show(title: "\(kept.appName) stayed where it was",
                        subtitle: "It could not be moved to another monitor", beside: kept.id)
        }
        guard store.prefs.multiMonitorMode, !windows.isEmpty, !WindowDragMover.isCarrying else { return }
        let screens = Monitors.orderedScreens
        let displays = orderedDisplays()
        var measured: [(id: CGWindowID, frame: NSRect?)] = []
        var byID: [CGWindowID: ManagedWindow] = [:]
        for var window in windows {
            window.element = window.element ?? WindowSpaceMover.element(for: window)
            byID[window.id] = window
            measured.append((window.id, window.element == nil ? nil
                : WindowTiler.frame(of: window) ?? WindowTiler.serverFrame(of: window.id)))
        }
        let plan = MonitorPlanner.planMove(measured, toMonitor: number, step: step, displays: displays,
                                           gaps: WindowTiler.Gaps(prefs: store.prefs))
        let targetIndex: Int
        let moves: [MonitorPlanner.Move]
        switch plan {
        case .onlyOne:
            toast?.showCentred(title: "Only one monitor", subtitle: "There is nowhere else to move the window")
            return
        case .missing(let number, let count):
            toast?.showCentred(title: "No monitor \(number)", subtitle: "Monitors are counted left to right; there are \(count)")
            return
        case .nothing:
            return
        case .alreadyThere(let target):
            Diagnostics.note("moved 0 window(s) to monitor \(target + 1)")
            toast?.showCentred(title: "Already on monitor \(target + 1)", subtitle: windows[0].displayTitle)
            return
        case .move(let target, let lead, let planned):
            targetIndex = target
            moves = planned
            if displays[target].id != displays[lead].id, screens.indices.contains(target) { markMonitor(screens[target]) }
        }
        let targetArea = displays[targetIndex].area
        var moved: [ManagedWindow] = []
        for move in moves {
            guard let window = byID[move.id] else { continue }
            relocate(window, move.landing, from: displays[move.from].area, toArea: targetArea)
            moved.append(window)
        }
        Diagnostics.note("moved \(moved.count) window(s) to monitor \(targetIndex + 1)")
        guard var first = moved.first else { return }
        model.noteMoved(moved.map(\.id), toMonitor: displays[targetIndex].id)
        if let noted = model.windows.first(where: { $0.id == first.id }) {
            first.spaceID = noted.spaceID
            first.frame = noted.frame
        }
        model.select(id: first.id, announce: false)
        focus(first)
        toast?.show(title: moved.count == 1 ? first.displayTitle : "\(moved.count) windows",
                    subtitle: "Moved to monitor \(targetIndex + 1)", beside: first.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.enumerator?.refresh()
        }
    }

    /// Takes a window to another monitor's screen, to the same place as moving it there would.
    private func place(_ window: ManagedWindow, on screen: NSScreen) {
        guard let index = Monitors.orderedScreens.firstIndex(of: screen) else { return }
        // Its news of having moved is not the user taking it out of its layout.
        tilingSettledAt = max(tilingSettledAt, Date().addingTimeInterval(2))
        var window = window
        window.element = window.element ?? WindowSpaceMover.element(for: window)
        let displays = orderedDisplays()
        guard case .move(let target, _, let moves) = MonitorPlanner.planMove(
            [(window.id, WindowTiler.serverFrame(of: window.id))], toMonitor: index + 1, displays: displays,
            gaps: WindowTiler.Gaps(prefs: store.prefs)), let move = moves.first
        else { return }
        relocate(window, move.landing, from: displays[move.from].area, toArea: displays[target].area)
    }

    /// Puts a window where `MonitorPlanner.relocate` lands it on another screen's room.
    private func relocate(_ window: ManagedWindow, _ landing: MonitorPlanner.Landing,
                          from sourceArea: NSRect, toArea targetArea: NSRect) {
        // The frame the fullscreen shortcut puts back moves along, or undoing a maximize on the
        // new screen would carry the window back to the old one.
        if let carried = MonitorPlanner.carried(framesBeforeMaximize[window.id], from: sourceArea, to: targetArea) {
            framesBeforeMaximize[window.id] = carried
        }
        // One too small to fill the screen it was on is filled again too, or undoing it would stop working.
        let isFilled = WindowTiler.filledFrame(of: window.id).map { filled in
            WindowTiler.frame(of: window).map { WindowTiler.matches($0, filled) } == true
        } == true
        if landing.fills || isFilled {
            WindowTiler.fill(window, in: targetArea, gaps: WindowTiler.Gaps(prefs: store.prefs))
        } else {
            let size = PreferredSizes.shared.size(for: window)
            WindowTiler.restore(window, to: size?.applied(to: landing.frame, in: targetArea) ?? landing.frame)
        }
    }

    /// The monitor worked on: the selected window's, as the key screen lags behind (or never
    /// follows) focus that is slow to land — or the one the pointer was last sent to empty-handed.
    private func workedOnDisplay() -> CGDirectDisplayID? {
        let pointer = NSEvent.mouseLocation
        let under = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }.flatMap(Monitors.displayID(of:))
        if let pointed = MonitorPlanner.pointed(pointerOnlyMonitor, selectedID: model.selectedID, pointerOn: under) {
            return pointed
        }
        return model.selectedWindow.flatMap(model.monitorID(of:)) ?? NSScreen.main.flatMap(Monitors.displayID(of:))
    }

    // MARK: - Launching onto the monitor worked on

    private(set) var pendingLaunches = PendingLaunches()

    /// When the selection last went to another window.
    private var selectionChangedAt = Date.distantPast

    /// - Parameter direct: the shortcut opens the app itself, rather than a launcher to pick one in.
    @discardableResult
    func noteLaunch(direct: Bool = false) -> Int {
        undoScroll()
        picks += 1
        // The app may be open on another desktop, and going there is what was asked for. A launcher only
        // opens for now.
        // macOS makes its move right after the close, well before anything is picked.
        holdSpace = direct ? nil : holdSpace.map { ($0.id, min($0.until, Date().addingTimeInterval(0.5))) }
        // On the way to a desktop, that is where the user will be.
        let focusing = model.windows.first { $0.id == WindowFocuser.pendingTargetID }?.spaceID
        let heading = LaunchPlacement.heading(SpaceSwitcher.destination, requested: requestedSpace,
                                              sinceRequest: Date().timeIntervalSince(lastSpaceRequest), focusing: focusing,
                                              selected: model.selectedWindow?.spaceID,
                                              isPointed: pointerOnlyMonitor.map { $0.selectedID == model.selectedID } ?? false)
        let headingScreen = heading.flatMap(SpacesBridge.shared.screen(ofSpace:))
        let shown = LaunchPlacement.shown(SpacesBridge.shared.shownSpaceByDisplay, headingTo: heading,
                                          on: headingScreen.flatMap(SpacesBridge.displayUUID(of:)))
        return pendingLaunches.add(
            display: headingScreen.flatMap(Monitors.displayID(of:)) ?? workedOnDisplay(), at: Date(), shown: shown,
            focus: LaunchFocus.Launch(selectedID: model.selectedID, steeringTo: WindowFocuser.pendingTargetID, isDirect: direct),
            picks: picks + spaceRequest)
    }

    /// Gives a launched window the keyboard and the selection. It is fronted at once and selected
    /// as soon as the queue lists it, which takes an enumeration.
    /// - Parameter screen: the one it was taken to.
    private func bringUpLaunched(_ window: ManagedWindow, for target: PendingLaunches.Launch, on screen: NSScreen) {
        let launchedAt = target.at, launch = target.focus
        let arrived = Date()
        let launchDate = NSRunningApplication(processIdentifier: window.pid)?.launchDate
        var fronted = false
        func look() {
            let now = Date()
            // A window that never makes it into the queue (a splash screen, say) is let go.
            guard now.timeIntervalSince(arrived) < 5, !pendingLaunches.isWaitingOnLauncher else { return }
            let step = LaunchFocus.step(.init(
                windowID: window.id, windowPID: window.pid,
                isNewProcess: launchDate.map { $0 >= launchedAt } ?? false,
                frontmostPID: RunningApps.frontmostPID,
                selectedID: model.selectedID, selectedPID: model.selectedWindow?.pid,
                steeringTo: WindowFocuser.pendingTargetID, isAiming: model.aimingID != nil,
                sinceLaunch: now.timeIntervalSince(launchedAt), sinceArrival: now.timeIntervalSince(arrived)),
                                        launch: launch)
            switch step {
            case .standDown:
                Diagnostics.note("launched \(window.appName) id=\(window.id) left without focus")
                return
            case .bringUp:
                if var listed = model.windows.first(where: { $0.id == window.id }) {
                    // The enumeration may have read its desktop before it was moved to this one.
                    listed.spaceID = SpacesBridge.shared.allSpaces(forWindow: window.id).first ?? listed.spaceID
                    // Not known at its creation, or its app put it there since. Going to it would take the user along.
                    listed.spaceID = bringToUsersWorkspace(listed, for: target, on: screen) ?? listed.spaceID
                    Diagnostics.note("bring up launched \(window.appName) id=\(window.id)")
                    model.select(id: listed.id, announce: false)
                    focus(listed)
                    // Our own doing, not the user going elsewhere while another is waited for.
                    pendingLaunches.broughtUp(listed.id, picks: picks + spaceRequest)
                    var shown = SpacesBridge.shared.shownSpaceByDisplay
                    if let space = listed.spaceID, let display = SpacesBridge.displayUUID(of: screen) { shown[display] = space }
                    noteServed(listed, by: target, shown: shown)
                    return
                }
                if !fronted {
                    fronted = true
                    // A focus asked for before would be checked up on and take the keyboard back.
                    if let steering = WindowFocuser.pendingTargetID, steering != window.id { WindowFocuser.cancel() }
                    WindowFocuser.bringToFront(pid: window.pid, windowID: window.id)
                    enumerator?.refresh()
                }
            case .wait:
                break
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { look() }
        }
        look()
    }

    /// Brings a launched window that opened on another workspace of that screen to the one the user is on.
    /// - Returns: that workspace, if the window is there now.
    private func bringToUsersWorkspace(_ window: ManagedWindow, for target: PendingLaunches.Launch, on screen: NSScreen) -> UInt64? {
        let bridge = SpacesBridge.shared, spaces = bridge.allSpaces(forWindow: window.id)
        // One on every workspace is on the user's too.
        guard spaces.count == 1, spaceMover.isAvailable, let display = SpacesBridge.displayUUID(of: screen) else { return nil }
        let own = bridge.userSpaceIDs(onDisplay: display)
        guard let home = LaunchPlacement.home(opened: spaces[0], before: target.shown, now: bridge.shownSpaceByDisplay, target: display,
                                              hasMovedOn: target.picks != picks + spaceRequest, heading: SpaceSwitcher.destination,
                                              desktops: own.isEmpty ? Set(bridge.userSpaceIDs) : own) else { return nil }
        var moving = window
        moving.spaceID = spaces[0]
        let arrived = !spaceMover.move([moving], to: home, queue: model.windows).arrived.isEmpty
        Diagnostics.note("launched \(window.appName) id=\(window.id) opened on space \(spaces[0]), "
                         + (arrived ? "brought to \(home)" : "could not be brought to \(home)"))
        return arrived ? home : nil
    }

    /// An app made a window while a launch is pending: it is taken to the monitor worked on right
    /// away, before it has been drawn for long where macOS put it. If it cannot be read yet, the
    /// enumeration's arrival path tries again.
    private func launchedWindowCreated(_ element: AXUIElement, id: CGWindowID, pid: pid_t) {
        guard pid != getpid(), pendingLaunches.isAwaiting(at: Date())
                || pendingLaunches.isFollowed(by: pid) else { return }
        let app = NSRunningApplication(processIdentifier: pid)
        let window = ManagedWindow(id: id, element: element, pid: pid,
                                   appName: app?.localizedName ?? "pid \(pid)",
                                   bundleID: app?.bundleIdentifier, title: "", isMinimized: false,
                                   spaceID: nil)
        // Palettes and other small helper windows come and go with their app; only real windows count.
        guard let frame = WindowTiler.frame(of: window), frame.width >= 120, frame.height >= 80 else { return }
        placeLaunched([window], early: true)
    }

    private func placeLaunched(_ arrived: [ManagedWindow], attempt: Int = 0, early: Bool = false) {
        for window in arrived where !window.isMinimized { placeLaunched(window, attempt: attempt, early: early) }
    }

    private func placeLaunched(_ arrival: ManagedWindow, attempt: Int, early: Bool) {
        guard pendingLaunches.isAwaiting(at: Date()) else {
            placeReplacement(arrival)
            return
        }
        guard let target = pendingLaunches.match(.init(
            windowID: arrival.id, appStarted: NSRunningApplication(processIdentifier: arrival.pid)?.launchDate,
            selectedID: model.selectedID, selectionChangedAt: selectionChangedAt, picks: picks + spaceRequest, now: Date()))
        else {
            Diagnostics.note("window \(arrival.id) of \(arrival.appName) is not a launch's; left where it is")
            return
        }
        placeLaunched(arrival, for: target, attempt: attempt, early: early)
    }

    /// The user's choices of a window or workspace so far.
    var choicesMade: Int { picks + spaceRequest }
    /// How many of those were clicks in other apps, which can as well be in the window just launched.
    private var clicks = 0

    /// A launched window has been brought up.
    func noteServed(_ window: ManagedWindow, by launch: PendingLaunches.Launch, shown: [String: UInt64]) {
        pendingLaunches.served(by: window.id, pid: window.pid, launch: launch, shown: shown, picks: choicesMade - clicks, at: Date())
    }

    func replacement(for window: ManagedWindow) -> (replaced: CGWindowID, launch: PendingLaunches.Launch)? {
        guard var found = pendingLaunches.replacement(window.id, pid: window.pid, selectedPID: model.selectedWindow?.pid,
                                                      picks: choicesMade - clicks, now: Date()) else { return nil }
        // Nothing the user did up to now was going elsewhere.
        found.launch.picks = choicesMade
        return found
    }

    /// The window that opens in place of the one a launch opened goes where that one was. The app can make
    /// it a moment before closing the first.
    private func placeReplacement(_ window: ManagedWindow, since start: Date = Date()) {
        guard pendingLaunches.isFollowed(by: window.pid) else { return }
        guard let found = replacement(for: window) else {
            Diagnostics.note("window \(window.id) of \(window.appName) does not go on with the launch "
                             + "(selected \(model.selectedID.map(String.init) ?? "none"), choices \(choicesMade), clicks \(clicks))")
            return
        }
        guard Date().timeIntervalSince(start) < 5 else {
            Diagnostics.note("window \(window.id) of \(window.appName) opened beside the launched \(found.replaced); left where it is")
            return
        }
        guard isGone(found.replaced), WindowTiler.serverFrame(of: window.id) != nil else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.placeReplacement(window, since: start)
            }
            return
        }
        pendingLaunches.endFollowing()
        Diagnostics.note("window \(window.id) of \(window.appName) is in place of the launched \(found.replaced)")
        placeLaunched(window, for: found.launch, attempt: 0, early: false)
    }

    /// Closed, or hidden by its app, rather than on a desktop that is not on show.
    private func isGone(_ id: CGWindowID) -> Bool {
        guard WindowTiler.serverFrame(of: id) != nil else { return true }
        guard !WindowTiler.onScreenWindowIDs().contains(id) else { return false }
        return SpacesBridge.shared.allSpaces(forWindow: id).allSatisfy(SpacesBridge.shared.isShowing)
    }

    private func placeLaunched(_ arrival: ManagedWindow, for target: PendingLaunches.Launch, attempt: Int, early: Bool) {
        var window = arrival
        let isWaitedFor = pendingLaunches.launches.contains { $0.id == target.id }
        window.element = window.element ?? WindowSpaceMover.element(for: window)
        guard window.element != nil,
              let frame = WindowTiler.frame(of: window) ?? WindowTiler.serverFrame(of: window.id),
              let source = Monitors.screen(containing: frame),
              let screen = NSScreen.screens.first(where: { Monitors.displayID(of: $0) == target.display })
        else {
            // Left for the enumeration to pick up when it sees the window.
            if early { return }
            // A window just made may not answer yet; give it a moment once.
            if attempt == 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    // Another look may have placed one waited for by then.
                    if isWaitedFor {
                        self?.placeLaunched([window], attempt: 1)
                    } else {
                        self?.placeLaunched(window, for: target, attempt: 1, early: false)
                    }
                }
            } else {
                pendingLaunches.remove(target.id)
            }
            return
        }
        pendingLaunches.opened(window.id, pid: window.pid, for: target)
        // Read before the move: once on the target display the window is on its desktop instead.
        let opened = SpacesBridge.shared.allSpaces(forWindow: window.id).first.flatMap { space in
            SpacesBridge.displayUUID(of: source).map { LaunchPlacement.Opened(display: $0, space: space) }
        }
        let restore = SpacesBridge.displayUUID(of: screen).map {
            LaunchPlacement.spacesToRestore(before: target.shown, now: SpacesBridge.shared.shownSpaceByDisplay,
                                            target: $0, opened: opened)
        } ?? [:]
        if source != screen {
            Diagnostics.note("launched \(window.appName) id=\(window.id) opened on \(source.localizedName), "
                             + "moving to \(screen.localizedName)\(early ? " at creation" : "")")
            move(window, from: source, to: screen)
            // An app can still put its new window where it remembers having one; take it back once.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, let frame = WindowTiler.frame(of: window),
                      let now = Monitors.screen(containing: frame), now != screen else { return }
                Diagnostics.note("launched \(window.appName) id=\(window.id) went back to \(now.localizedName)")
                self.move(window, from: now, to: screen)
            }
        }
        if source == screen { _ = bringToUsersWorkspace(window, for: target, on: screen) }
        if !restore.isEmpty { restoreDesktops(restore, keeping: window) }
        bringUpLaunched(window, for: target, on: screen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.enumerator?.refresh()
        }
    }

    private func move(_ window: ManagedWindow, from source: NSScreen, to screen: NSScreen) {
        guard let frame = WindowTiler.frame(of: window) ?? WindowTiler.serverFrame(of: window.id) else { return }
        let sourceArea = tilingArea(on: source), targetArea = tilingArea(on: screen)
        relocate(window, MonitorPlanner.relocate(frame, from: sourceArea, to: targetArea,
                                                 gaps: WindowTiler.Gaps(prefs: store.prefs)),
                 from: sourceArea, toArea: targetArea)
    }

    /// Puts back the desktops a launch slid other monitors to. Activating an app whose windows are
    /// all on hidden desktops makes macOS go to one of them, which nobody asked for; the slide is
    /// let finish first, then each display is switched back, and the launched window gets the
    /// keyboard again, since switching a desktop hands it to that monitor.
    private func restoreDesktops(_ restore: [String: UInt64], keeping window: ManagedWindow, waited: Int = 0,
                                 since start: (request: Int, selected: CGWindowID?)? = nil) {
        let start = start ?? (spaceRequest, model.selectedID)
        let shown = SpacesBridge.shared.shownSpaceByDisplay
        let sliding = restore.contains { display, space in shown[display] == space }
        // The slide only shows once it is over; switching mid-slide can be lost.
        if sliding, waited < 8 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.restoreDesktops(restore, keeping: window, waited: waited + 1, since: start)
            }
            return
        }
        let desktops = SpacesBridge.shared.userSpaceIDs
        // It all takes a second or so, and the user may be off somewhere else before it is over.
        let isWanted = { [weak self] in
            guard let self, self.spaceRequest == start.request, self.model.aimingID == nil else { return false }
            guard let selected = self.model.selectedWindow, selected.id != start.selected else { return true }
            // Putting a desktop back hands the keyboard to a window there, which is not the user leaving.
            return selected.pid == window.pid || selected.spaceID.map(restore.values.contains) == true
        }
        var delay = 0.0
        for (display, space) in restore.sorted(by: { $0.key < $1.key }) where shown[display] != space {
            guard let index = desktops.firstIndex(of: space) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard isWanted() else { return }
                Diagnostics.note("launch slid \(display) to \(shown[display].map(String.init) ?? "?"), "
                                 + "putting back desktop \(index + 1)")
                if !SpaceSwitcher.sendSystemShortcut(index: index + 1, toSpace: space) {
                    SpaceSwitcher.jump(toSpace: space)
                }
            }
            delay += 0.35
        }
        guard delay > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.25) {
            guard isWanted() else { return }
            WindowFocuser.bringToFront(pid: window.pid, windowID: window.id)
        }
    }

    /// Goes to monitor `number` (counted left to right), or with nil to the one after the focused
    /// one: focus lands on the window on top there, so that monitor's strip is the one worked on.
    /// A monitor with nothing on show gets the pointer instead.
    private func focusMonitor(_ number: Int?, step: Int = 1) {
        guard store.prefs.multiMonitorMode else { return }
        let screens = Monitors.orderedScreens
        let currentDisplay = workedOnDisplay()
        let current = screens.firstIndex { Monitors.displayID(of: $0) == currentDisplay } ?? 0
        let targetIndex: Int
        switch MonitorPlanner.target(number: number, after: current, count: screens.count, step: step) {
        case .onlyOne:
            toast?.showCentred(title: "Only one monitor", subtitle: "There is no other monitor to go to")
            return
        case .missing(let number, let count):
            toast?.showCentred(title: "No monitor \(number)", subtitle: "Monitors are counted left to right; there are \(count)")
            return
        case .index(let index):
            targetIndex = index
        }
        pointerOnlyMonitor = nil
        holdSpace = nil
        let target = screens[targetIndex]
        guard let display = Monitors.displayID(of: target) else { return }
        if display != currentDisplay { markMonitor(target) }

        let onShow = WindowTiler.onScreenWindowIDs()
        // A window of the desktop being left would turn the slide back.
        let heading = SpaceSwitcher.destination.flatMap { SpacesBridge.shared.screen(ofSpace: $0) == target ? $0 : nil }
        let windows = MonitorPlanner.staying(model.windows.filter {
            !$0.isMinimized && model.monitorID(of: $0) == display
        }, headingTo: heading, onShow: onShow)
        // Front to back, so the window last on top there is the one landed on.
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        let frontToBack = list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        if let landed = MonitorPlanner.landing(among: windows.map(\.id), frontToBack: frontToBack),
           let window = windows.first(where: { $0.id == landed }) {
            Diagnostics.note("monitor \(targetIndex + 1): focusing \(window.appName) id=\(window.id)")
            model.select(id: window.id, announce: true)
            focus(window)
            return
        }
        Diagnostics.note("monitor \(targetIndex + 1): nothing on show, pointer to \(target.localizedName)")
        endScroll(isShown: true, focusesSelected: false)
        enumerator?.endMonitorHold()
        WindowFocuser.cancel()
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(MonitorPlanner.warpPoint(for: target.frame, primaryHeight: primaryHeight))
        // Only the pointer moved, so until the selection changes "next" goes on from there, or it
        // would land there again.
        pointerOnlyMonitor = (display, model.selectedID)
    }

    /// Lights up the edges of the monitor the work just moved over to.
    private func markMonitor(_ screen: NSScreen) {
        guard store.prefs.flashMonitorOnSwitch, NSScreen.screens.count > 1 else { return }
        Diagnostics.note("monitor frame on \(screen.localizedName)")
        monitorFrame.flash(screen, for: 0.35, fading: store.prefs.animates(.windowOutlines))
    }

    /// A frame at the same place relative to another area, scaled to it and kept inside it.
    static func map(_ frame: NSRect, from source: NSRect, to target: NSRect) -> NSRect {
        MonitorPlanner.map(frame, from: source, to: target)
    }

    /// Goes to the empty workspace nearest the one in view on this monitor, the way `⌥N` goes to
    /// workspace N. WindowQueue does not make desktops, so with none empty it says so instead.
    private func goToEmptySpace() {
        let monitor = workedOnDisplay()
        guard let current = model.monitors.first(where: { $0.id == monitor })?.shownSpaceID
                ?? model.currentSpaceID ?? SpacesBridge.shared.currentSpaceID else { return }
        let onThisDisplay = Set(SpacesBridge.shared.spacesSharingDisplay(with: current))
        let candidates = model.spaceOrder.filter { onThisDisplay.contains($0) }
        // On the way to another desktop, that is the one to measure from.
        let origin = SpaceSwitcher.destination.flatMap { onThisDisplay.contains($0) ? $0 : nil } ?? current
        guard let empty = model.nearestEmptySpace(to: origin, among: candidates) else {
            toast?.showCentred(title: "No empty workspace",
                               subtitle: "Every workspace on this monitor has windows; Mission Control adds more")
            return
        }
        guard empty != origin, let index = model.workspaceNumber(ofSpace: empty) else {
            toast?.showCentred(title: "This workspace is empty", subtitle: "WindowQueue")
            return
        }
        Diagnostics.note("nearest empty workspace: \(index) (space \(empty))")
        switchToSpace(index)
    }

    /// Sends the selected window — or every aimed window — to the empty workspace nearest the one in
    /// view on this monitor, and goes there with it, as `⌥⇧N` does for workspace N.
    private func moveToEmptySpace() {
        let windows = model.aimingID != nil ? model.aimedWindows : model.selectedWindow.map { [$0] } ?? []
        guard !windows.isEmpty, let current = windows[0].spaceID.flatMap(SpacesBridge.shared.spaceOnShow(onDisplayOf:))
                ?? model.currentSpaceID ?? SpacesBridge.shared.currentSpaceID else { return }
        let onThisDisplay = Set(SpacesBridge.shared.spacesSharingDisplay(with: current))
        let candidates = model.spaceOrder.filter { onThisDisplay.contains($0) }
        // The workspace being left is no destination, even when the windows leaving are all it has.
        guard let empty = model.nearestEmptySpace(to: current, among: candidates,
                                                  ignoring: Set(windows.map(\.id)), includingOrigin: false),
              let index = model.workspaceNumber(ofSpace: empty)
        else {
            if model.aimingID != nil { endAiming(commit: false) }
            toast?.showCentred(title: "No empty workspace",
                               subtitle: "Every other workspace on this monitor has windows; Mission Control adds more")
            return
        }
        Diagnostics.note("moving to the nearest empty workspace: \(index) (space \(empty))")
        moveWindows(toWorkspace: index)
    }

    /// Changes workspace using the configured strategy, falling back through the others.
    private func switchToSpace(_ index: Int) {
        let target = SpacesBridge.shared.userSpaceID(atIndex: index)
        let travel = self.travel
        lastSpaceRequest = Date()
        holdSpace = nil
        // Desktops are known and this one is not among them: the system shortcut below would only
        // hand ⌃N to the frontmost app (Mission Control's own shortcuts are off out of the box).
        let known = SpacesBridge.shared.userSpaceIDs.count
        if target == nil, known > 0, store.prefs.spaceSwitchMethod != .systemShortcut {
            toast?.showCentred(title: "No workspace \(index)",
                               subtitle: known == 1 ? "There is 1 workspace" : "There are \(known) workspaces")
            return
        }
        // A newer request, even for the desktop already on show, retires the retries of an older one.
        spaceRequest &+= 1
        requestedSpace = target
        if let target { leaves(for: target) }
        // A focus just made looks once more whether it held, and would bring its window back. So
        // would one still waiting for the wheel to rest.
        endScroll(isShown: target.map { travel.isThere($0, isShowing: SpacesBridge.shared.isShowing($0)) } ?? false,
                  focusesSelected: store.prefs.spaceSwitchMethod == .focusWindow)
        enumerator?.endMonitorHold()
        WindowFocuser.cancel()
        // A workspace already on show — on another monitor, each having its own desktops — needs
        // no switch, and none of the ways below does anything visible for it. Going there means
        // moving over to that monitor.
        if let target, travel.isThere(target, isShowing: SpacesBridge.shared.isShowing(target)) {
            goToShownSpace(target, index: index)
            return
        }
        // What the target's own monitor shows: with several, the strip's display says nothing
        // about whether the switch happened.
        let shown = target.flatMap { SpacesBridge.shared.spaceOnShow(onDisplayOf: $0) }
        let origin = shown == travel.shown ? travel.origin : shown
        switch store.prefs.spaceSwitchMethod {
        case .focusWindow:
            if focusWindow(onSpaceIndex: index) { break }
            // Nothing to focus there: carry a window of our own over instead, and only fall back to
            // the system shortcut if that is unavailable.
            if let target, SpaceSwitcher.jump(toSpace: target) { break }
            SpaceSwitcher.sendSystemShortcut(index: index)
        case .systemShortcut:
            SpaceSwitcher.sendSystemShortcut(index: index, toSpace: target)
        case .privateAPI:
            // The Dock's own shortcut starts the slide on the press; the carrier only after it has
            // landed and WindowQueue has been activated, which is a noticeable beat later.
            guard let target else {
                SpaceSwitcher.sendSystemShortcut(index: index)
                break
            }
            if SpaceSwitcher.sendSystemShortcut(index: index, toSpace: target) { break }
            if SpaceSwitcher.jump(toSpace: target) { break }
        }
        // Every one of these can quietly do nothing — an empty workspace has no window to focus,
        // and the WindowServer call is refused often enough that it cannot be taken on trust. The
        // user asked to be somewhere, so check they got there and try the other ways if not.
        guard let target else { return }
        ensureArrived(at: target, from: origin, index: index, request: spaceRequest, attempt: 0)
    }

    /// Checks the workspace switch actually happened, and tries the next way of doing it if not.
    ///
    /// Only while nothing else has happened since: a newer request, or the user having gone
    /// somewhere else in the meantime, ends it — a retry landing then would drag them back.
    /// The retries are the ways the Dock takes part in; the WindowServer-only switch would leave it
    /// believing the old desktop is current.
    private func ensureArrived(at target: UInt64, from origin: UInt64?, index: Int, request: Int,
                               attempt: Int) {
        // The slide between desktops takes about half a second, and the desktop on show only
        // changes once it is over; looking sooner mistakes a switch under way for one refused.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.arrivalCheckDelay) { [weak self] in
            guard let self, request == self.spaceRequest else { return }
            self.enumerator?.refreshSpaceState()
            if SpacesBridge.shared.isShowing(target) { return }
            let current = SpacesBridge.shared.spaceOnShow(onDisplayOf: target)
            guard current == origin else {
                Diagnostics.note("workspace \(index): went to \(current.map(String.init) ?? "none") instead; leaving it")
                return
            }
            guard SpaceSwitcher.isWorthRetrying(to: target, from: origin, current: current, headed: self.headedSpace) else {
                Diagnostics.note("workspace \(index): the user has set out for \(self.headedSpace.map(String.init) ?? "none") since; leaving it")
                return
            }
            guard attempt < 2 else {
                Diagnostics.note("workspace \(index): could not switch")
                return
            }
            Diagnostics.note("workspace \(index): still on \(current.map(String.init) ?? "none"), trying again")
            switch attempt {
            case 0:
                if !SpaceSwitcher.jump(toSpace: target) { SpaceSwitcher.sendSystemShortcut(index: index, toSpace: target) }
            default:
                SpaceSwitcher.sendSystemShortcut(index: index, toSpace: target)
            }
            self.ensureArrived(at: target, from: origin, index: index, request: request, attempt: attempt + 1)
        }
    }

    private static let arrivalCheckDelay: TimeInterval = 0.8

    /// When the user last asked to change workspace, so a switch macOS makes on its own can be told
    /// from one they asked for.
    private var lastSpaceRequest = Date.distantPast
    /// Counts workspace requests, so a retry left over from an earlier one stands down.
    private var spaceRequest = 0
    /// Where the latest of them goes.
    private var requestedSpace: UInt64?
    /// The switch last set off, by a shortcut or by going to a window, which may still be sliding.
    private var travel: SpaceTravel {
        let destination = SpaceSwitcher.destination
        let requested = destination ?? requestedSpace
        return SpaceTravel(requested: requested,
                           sinceRequest: destination == nil ? Date().timeIntervalSince(lastSpaceRequest) : 0,
                           shown: requested.flatMap { SpacesBridge.shared.spaceOnShow(onDisplayOf: $0) })
    }
    /// The workspace to stay on: emptied by closing its last window, and left only when the user
    /// says so.
    var holdSpace: (id: UInt64, until: Date)?

    /// Moves focus to a workspace that is already on show, on whichever monitor shows it: to the
    /// window on top there, or — with none — the pointer to the middle of that screen.
    private func goToShownSpace(_ space: UInt64, index: Int) {
        let windows = model.windows.filter { $0.spaceID == space && !$0.isMinimized }
        let frontPID = RunningApps.frontmostPID
        if let selected = model.selectedWindow, selected.spaceID == space, selected.pid == frontPID {
            pointerOnlyMonitor = nil
            Diagnostics.note("workspace \(index): already there")
            return
        }
        if let screen = SpacesBridge.shared.screen(ofSpace: space),
           Monitors.displayID(of: screen) != workedOnDisplay() {
            markMonitor(screen)
        }
        pointerOnlyMonitor = nil
        // Front to back, so the window last on top there is the one landed on.
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        let topmost = list.lazy
            .compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
            .compactMap { id in windows.first { $0.id == id } }
            .first
        if let window = topmost ?? windows.first {
            Diagnostics.note("workspace \(index): on show, focusing \(window.appName) id=\(window.id)")
            model.select(id: window.id, announce: false)
            focus(window)
            return
        }
        guard let screen = SpacesBridge.shared.screen(ofSpace: space) else { return }
        Diagnostics.note("workspace \(index): on show and empty, pointer to \(screen.localizedName)")
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: screen.frame.midX, y: primaryHeight - screen.frame.midY))
        pointerOnlyMonitor = Monitors.displayID(of: screen).map { ($0, model.selectedID) }
    }

    /// Activating a window that already lives on a workspace makes macOS animate over to it.
    private func focusWindow(onSpaceIndex index: Int) -> Bool {
        // Counted across displays, like the numbers the strip shows and the move shortcuts use.
        guard let target = SpacesBridge.shared.userSpaceID(atIndex: index) else { return false }
        let candidates = model.windows.filter { $0.spaceID == target && !$0.isMinimized }
        guard let window = candidates.first(where: { $0.id == model.selectedID }) ?? candidates.first
        else { return false }
        model.select(id: window.id, announce: false)
        focus(window)
        return true
    }

    /// Takes us back to the workspace emptied by a close, if macOS moved us off it by itself.
    /// Runs whenever the desktop on show changes.
    private func keepHeldWorkspace() {
        guard let hold = holdSpace else { return }
        guard Date() < hold.until else {
            holdSpace = nil
            return
        }
        // A switch the user asked for wins: this is only for the ones nobody asked for. So does one
        // of our own jumps, which is travelling on the user's behalf.
        guard lastSpaceRequest < Date().addingTimeInterval(-0.5), SpaceSwitcher.destination == nil else {
            holdSpace = nil
            return
        }
        let current = SpacesBridge.shared.currentSpaceID
        guard let current, current != hold.id, !SpacesBridge.shared.isShowing(hold.id) else { return }
        holdSpace = nil
        Diagnostics.note("macOS moved us to \(current) after a close; going back to \(hold.id)")
        if !SpaceSwitcher.jump(toSpace: hold.id), let index = model.workspaceNumber(ofSpace: hold.id) {
            SpaceSwitcher.sendSystemShortcut(index: index)
        }
    }

    // MARK: - Debug commands

    private func runDebugCommand(_ words: [String]) {
        guard let verb = words.first else { return }
        Diagnostics.note("debug command: \(words.joined(separator: " "))")
        switch verb {
        case "action":
            if let name = words.dropFirst().first, let action = HotkeyAction(rawValue: name) { perform(action) }
        case "aim":
            toggleAiming()
        case "aimkey":
            let keys: [String: AimingKeyCapture.Key] = [
                "up": .up, "down": .down, "left": .left, "right": .right, "back": .back,
                "forward": .forward, "enter": .enter, "space": .space, "cancel": .cancel,
            ]
            guard let name = words.dropFirst().first, let key = keys[name], model.aimingID != nil else { return }
            handleAimingPress(.init(key: key, extends: words.contains("shift"), moves: words.contains("move")))
        case "focus":
            guard let id = words.dropFirst().first.flatMap({ CGWindowID($0) }),
                  let window = model.windows.first(where: { $0.id == id }) else { return }
            model.select(id: id, announce: true)
            focus(window)
        case "tile":
            // `tile <id> <id> …`: lays these windows out as aiming would, in the first layout offered.
            let windows = words.dropFirst().compactMap { CGWindowID($0) }
                .compactMap { id in model.windows.first { $0.id == id } }
            guard let layout = TileLayout.options(for: windows.count).first(where: { $0.kind == "Columns" }) else { return }
            placeTiling(windows, layout: layout, on: nil)
        case "mark":
            // `mark <id> <colour|none> [name…]`: colours and names a window as the menu would.
            guard words.count >= 3, let id = CGWindowID(words[1]) else { return }
            WindowMarks.shared.setTint(WindowTint(rawValue: String(words[2])), for: id)
            WindowMarks.shared.setName(words.dropFirst(3).joined(separator: " "), for: id)
        case "size":
            // `size <id> <width|height|ratio|none> [value] [app]`: the preferred size of a window, or
            // of all its app's.
            guard words.count >= 3, let id = CGWindowID(words[1]),
                  let window = model.windows.first(where: { $0.id == id }) else { return }
            let kind = PreferredSize.Kind.allCases.first { $0.title.lowercased() == words[2] }
            let given = kind.flatMap { PreferredSize.parse(words.count > 3 ? String(words[3]) : "", as: $0) }
            guard given != nil || words[2] == "none" else { return }
            let choice = given.map(PreferredSize.Choice.with) ?? .clear
            let app = PreferredSizes.app(of: window)
            if words.last == "app" {
                let all = model.windows.filter { PreferredSizes.app(of: $0) == app }
                let size = choice.applied(to: PreferredSizes.shared.appSize(app), measured: nil)
                PreferredSizes.shared.set(size, forApp: app, windows: all.map(\.id))
                preferredSizeSet(size, for: all, subtitle: window.appName)
            } else {
                let size = choice.applied(to: PreferredSizes.shared.size(for: window), measured: nil)
                PreferredSizes.shared.set(size, forWindow: id, app: app)
                preferredSizeSet(size, for: [window], subtitle: window.displayTitle)
            }
        case "stall":
            // `stall <seconds>`: blocks the main thread on purpose, to check `HangWatchdog`.
            Thread.sleep(forTimeInterval: min(Double(words.dropFirst().first ?? "") ?? 2, 10))
        case "marks":
            let marks = WindowMarks.shared
            Diagnostics.note("marks tints=\(marks.windowTints.mapValues(\.rawValue)) groups=\(marks.groupTints.mapValues(\.rawValue)) names=\(marks.names)")
        case "markgroup":
            // `markgroup <group number> <colour|none>`.
            guard words.count >= 3, let group = Int(words[1]) else { return }
            WindowMarks.shared.setTint(WindowTint(rawValue: String(words[2])), forGroup: group)
        case "refresh":
            enumerator?.refresh()
        case "dump":
            DebugCommands.writeState(model)
        case "tour":
            showTour()
        case "whats-new":
            // Every showcased feature, seen or not, new or not, for trying the window out.
            showWhatsNew(ShowcasedFeature.allCases)
        case "reset-whats-new":
            // As if updating from a version before these features: the window comes at next launch.
            store.prefs.seenNewFeatures = [:]
        case "install-update":
            // Installs the release the last check found, without the window.
            if let release = updates.available { updater.install(release) }
            else { Diagnostics.note("install-update: no update found yet; run Check for Updates first") }
        case "check-update":
            updates.check(userAsked: false)
        default:
            break
        }
    }

    // MARK: - Status item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.stack",
                                     accessibilityDescription: "WindowQueue")
        let menu = NSMenu()
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)
        grantAccessItem.target = self
        grantAccessItem.isHidden = AXIsProcessTrusted()
        menu.addItem(grantAccessItem)
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
            .target = self
        menu.addItem(withTitle: "Show the Tour…", action: #selector(showTour), keyEquivalent: "")
            .target = self
        if !ShowcasedFeature.new(in: UpdateChecker.currentVersion).isEmpty {
            menu.addItem(withTitle: "What's New…", action: #selector(showAllWhatsNew), keyEquivalent: "")
                .target = self
        }
        menu.addItem(withTitle: "Sort queue by workspace", action: #selector(sortByWorkspace),
                     keyEquivalent: "s")
            .target = self
        menu.addItem(withTitle: "Refresh windows", action: #selector(refreshWindows), keyEquivalent: "r")
            .target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "About WindowQueue", action: #selector(showAbout), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "Quit WindowQueue", action: #selector(quit), keyEquivalent: "q")
            .target = self
        item.menu = menu
        statusItem = item
    }

    /// Opening WindowQueue again — from Spotlight, Launchpad or Finder — while it is already running
    /// has nothing to show but its settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                store: store,
                commands: commandStore,
                failures: hotkeys.failures,
                spacesAvailable: SpacesBridge.shared.isAvailable,
                showTour: { [weak self] in self?.showTour() },
                checkForUpdates: { [weak self] in self?.checkForUpdates() }
            )
        }
        settingsWindow?.present()
        // Our own window is discovered like any other, just not instantly by the poll timer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.enumerator?.refresh()
        }
    }

    /// The welcome tour: a pretend desktop to watch and try everything in, then the few settings
    /// that matter most. Closing it, finished or not, counts as having seen it.
    @objc private func showTour() { openTour(at: .welcome) }

    private func openTour(at page: TourPage) {
        if tour == nil {
            let tour = TourWindowController(store: store)
            tour.onKeyboardChange = { [weak self] hasKeyboard in
                guard let self else { return }
                self.tourHasKeyboard = hasKeyboard
                if hasKeyboard { self.endAiming(commit: false) }
                self.syncHotkeys()
            }
            tour.onClose = { [weak self] in
                self?.store.prefs.onboardingCompleted = true
            }
            self.tour = tour
        }
        tour?.present(at: page)
    }

    @objc private func showAllWhatsNew() {
        showWhatsNew(ShowcasedFeature.new(in: UpdateChecker.currentVersion))
    }

    /// The new features, one at a time on the tour's pretend desktop. Closing it counts them as seen.
    private func showWhatsNew(_ features: [ShowcasedFeature]) {
        guard !features.isEmpty else { return }
        if let open = whatsNew, open.features != features {
            open.close()
            whatsNew = nil
        }
        if whatsNew == nil {
            let controller = WhatsNewWindowController(store: store, features: features)
            controller.onKeyboardChange = { [weak self] hasKeyboard in
                guard let self else { return }
                self.tourHasKeyboard = hasKeyboard
                if hasKeyboard { self.endAiming(commit: false) }
                self.syncHotkeys()
            }
            controller.onClose = { [weak self] shown in
                guard let self else { return }
                for feature in shown { self.store.prefs.seenNewFeatures[feature.rawValue] = true }
                Diagnostics.note("whats new: seen \(shown.map(\.rawValue))")
            }
            whatsNew = controller
        }
        Diagnostics.note("whats new: showing \(features.map(\.rawValue))")
        whatsNew?.present()
    }

    /// The standard panel: icon, version and copyright come from Info.plist. Living in the menu bar,
    /// the app has no main menu to hold it, and the panel would open under the app in front.
    @objc private func showAbout() {
        let credits = NSAttributedString(
            string: "A keyboard-driven window queue for macOS.\nFree software under the GNU GPL, version 3.",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                         .foregroundColor: NSColor.secondaryLabelColor,
                         .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }()]
        )
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.windows.filter { $0.isVisible && $0.className.contains("About") }.forEach { $0.orderFrontRegardless() }
    }

    /// The newer release found, with the way to download it.
    @objc private func showUpdate() {
        guard let release = updates.available else { return }
        if UpdateWindowController.isOutdated(shown: updateWindow?.version,
                                             isVisible: updateWindow?.window.isVisible == true,
                                             available: release.version, isBusy: updater.isBusy) {
            updateWindow?.window.close()
            updateWindow = UpdateWindowController(release: release, updater: updater)
        }
        updateWindow?.present()
    }

    @objc private func checkForUpdates() {
        updates.check(userAsked: true)
    }

    @objc private func grantAccessibility() {
        Permissions.prompt()
        Permissions.openAccessibilitySettings()
    }

    /// The shortcuts are live only once they can work, and not while the tour is trying them out.
    private func syncHotkeys(_ prefs: Preferences? = nil) {
        hotkeys.isSuspended = !accessGranted || tourHasKeyboard || SecureInputKeyRouter.shared.isActive
            || ShortcutRecording.shared.isActive
        hotkeys.apply(prefs ?? store.prefs, commands: commandStore.commands)
    }

    /// Sorting by hand also re-arms automatic sorting, which a manual reorder had switched off.
    @objc private func sortByWorkspace() {
        store.prefs.autoSortByWorkspace = true
        model.autoSortByWorkspace = true
        model.sortByWorkspace()
    }

    @objc private func refreshWindows() {
        enumerator?.refresh()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

/// A menu item that runs a closure, so a menu can be built inline.
/// What came of a window's menu, which decides how aiming goes on once it has closed.
private final class MenuOutcome {
    /// A prompt opens next; it takes the keyboard and resumes aiming itself.
    var prompts = false
    /// Something was picked, which is the end of the job: aiming closes after it, rather than
    /// coming back with its layout menu or popup as it does when the menu is dismissed.
    var picked = false
}

private final class MarkMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        isEnabled = true
    }

    required init(coder: NSCoder) { fatalError("unsupported") }

    @objc private func run() { handler() }
}

extension AppDelegate: TiledResizeHost {
    func tiledGroup(of id: CGWindowID) -> (id: Int, members: [CGWindowID])? {
        model.tiledGroup(of: id).map { (id: $0.id, members: $0.ids) }
    }

    func frame(of id: CGWindowID) -> NSRect? {
        guard let window = model.windows.first(where: { $0.id == id }), !lateNudges.isStuck(window.pid) else { return nil }
        return WindowTiler.frame(of: window)
    }

    func isInMacOSFullscreen(_ id: CGWindowID) -> Bool { ScreenEdgeGuard.isInFullscreen(id) || hasFullscreenShape(id) }

    /// The frame can get there before the window has its own space.
    private func hasFullscreenShape(_ id: CGWindowID) -> Bool {
        guard let frame = WindowTiler.serverFrame(of: id), let screen = Monitors.screen(containing: frame) else { return false }
        return ScreenEdgeGuard.coversScreen(frame, of: screen, prefs: store.prefs)
    }

    func placedFrame(of id: CGWindowID) -> NSRect? { WindowTiler.placedFrame(of: id) }
    func layoutRoom(of id: CGWindowID) -> NSRect? { WindowTiler.placedRoom(of: id) }

    @discardableResult
    func nudge(_ id: CGWindowID, to frame: NSRect) -> NSRect? {
        guard var window = model.windows.first(where: { $0.id == id }) else { return nil }
        window.element = window.element ?? WindowSpaceMover.element(for: window)
        WindowTiler.expect(id, at: frame)
        var isLate = false
        defer { isLate = true }
        return lateNudges.nudge(id, of: window.pid, to: frame) { [weak self] frame in
            if isLate {
                // Placed otherwise in the meantime, or out of its layout.
                guard let self, WindowTiler.placedFrame(of: id) == frame, self.model.tiledGroup(of: id) != nil
                else { return (nil, true) }
                self.resizeTracker.placedLate(id)
            } else if AnswerCheck.question(window.pid) == .cannotComplete {
                return (nil, false)
            }
            return (WindowTiler.nudge(window, to: frame), true)
        }
    }

    func breakTiling(groupID: Int) {
        guard let group = model.tiledGroups.first(where: { $0.id == groupID }) else { return }
        breakTiling(group)
    }

    var isMouseDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }
    var mouseReleasedAt: Date { lastMouseUp }
    var mousePressedAt: NSPoint? {
        WindowTiler.lastPress.map { NSPoint(x: $0.x, y: (NSScreen.screens.first?.frame.height ?? 0) - $0.y) }
    }
    var now: Date { Date() }

    func after(_ delay: TimeInterval, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
    }

    var innerGap: CGFloat { WindowTiler.Gaps(prefs: store.prefs).inner }

    func note(_ text: String) { Diagnostics.note(text) }
}
