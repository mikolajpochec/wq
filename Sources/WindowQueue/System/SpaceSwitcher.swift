import AppKit
import Carbon.HIToolbox

/// Ways to change the active Mission Control workspace, none of which macOS offers publicly.
enum SpaceSwitchMethod: String, Codable, CaseIterable, Identifiable {
    /// Focus a window that already lives on the target workspace and let macOS follow it.
    case focusWindow
    /// Synthesise the built-in ⌃1…⌃9 Mission Control shortcut.
    case systemShortcut
    /// The quickest way that works: Mission Control's own desktop shortcut for workspaces 1…9,
    /// else carry a window of our own to the workspace through SkyLight and bring it forward, which
    /// the Dock follows. The name is from when this asked the WindowServer to switch outright; it
    /// stays so saved settings still read.
    case privateAPI

    var id: String { rawValue }

    var title: String {
        switch self {
        case .focusWindow: return "Focus a window on that workspace"
        case .systemShortcut: return "Send macOS ⌃1…⌃9 shortcut"
        case .privateAPI: return "Fastest available (recommended)"
        }
    }

    var explanation: String {
        switch self {
        case .focusWindow:
            return "Activates the first queued window on the target workspace, which makes macOS animate to it. Workspaces with no windows are reached by carrying an invisible window there."
        case .systemShortcut:
            return "Presses Mission Control's “Switch to Desktop N” shortcut (switched on for the press if it is off in System Settings). Workspaces 1–9 only."
        case .privateAPI:
            return "Presses Mission Control's “Switch to Desktop N” shortcut, which macOS acts on straight away, for workspaces 1–9. Past 9, or if that fails, moves an invisible window of WindowQueue's to the workspace and brings it forward."
        }
    }
}

/// The press that makes the Dock switch to desktop N itself, through Mission Control's own
/// "Switch to Desktop N" shortcut (symbolic hot keys 118…126 for desktops 1…9).
struct DesktopShortcut: Equatable {
    let hotKey: Int32
    let keyCode: CGKeyCode
    let flags: CGEventFlags
    /// The shortcut is off in System Settings, so it has to be switched on for this one press.
    let enableForPress: Bool

    static func hotKey(forDesktop index: Int) -> Int32? {
        (1...9).contains(index) ? 117 + Int32(index) : nil
    }

    /// - Parameters:
    ///   - bound: the key and modifiers the shortcut is bound to, nil when unknown.
    ///   - enabled: whether it is on, nil when that cannot be read.
    static func resolve(desktop index: Int, bound: (CGKeyCode, CGEventFlags)?, enabled: Bool?) -> DesktopShortcut? {
        guard let hotKey = hotKey(forDesktop: index) else { return nil }
        let (keyCode, flags) = bound ?? (digitKeyCodes[index - 1], .maskControl)
        return DesktopShortcut(hotKey: hotKey, keyCode: keyCode, flags: flags, enableForPress: enabled == false)
    }

    static let digitKeyCodes: [CGKeyCode] = [
        CGKeyCode(kVK_ANSI_1), CGKeyCode(kVK_ANSI_2), CGKeyCode(kVK_ANSI_3),
        CGKeyCode(kVK_ANSI_4), CGKeyCode(kVK_ANSI_5), CGKeyCode(kVK_ANSI_6),
        CGKeyCode(kVK_ANSI_7), CGKeyCode(kVK_ANSI_8), CGKeyCode(kVK_ANSI_9),
    ]
}

enum SpaceSwitcher {
    /// Whether a switch that has not happened is still wanted.
    /// - Parameters:
    ///   - origin: what was on show when it was asked for.
    ///   - headed: where the user has set out for since, or that same desktop.
    static func isWorthRetrying(to target: UInt64, from origin: UInt64?, current: UInt64?, headed: UInt64?) -> Bool {
        current == origin && headed == target
    }

    /// Goes to a workspace that has no windows to focus, by putting a window of our own there.
    ///
    /// A process may place its *own* windows on any space, and activating an application makes macOS
    /// animate to a space where one of its windows is. So a one-pixel transparent panel, moved onto
    /// the target workspace and brought forward, is a workspace switch — animation included, and
    /// without the `⌃N` shortcut, which the user has to have enabled for desktops 5 and up.
    ///
    /// The panel is ordered out again straight away, and WindowQueue steps back so the workspace is
    /// left the way arriving there by hand leaves it.
    ///
    /// Only the latest jump counts: one asked for while another is still on its way takes over, and
    /// the earlier one neither activates nor calls back. There is a single carrier, so two jumps
    /// running side by side would leave it on two workspaces and macOS free to pick either.
    /// - Parameter arrived: called once the switch has been set off, in place of stepping back —
    ///   whoever is being focused there takes over from the carrier.
    @discardableResult
    static func jump(toSpace spaceID: UInt64, then arrived: (() -> Void)? = nil) -> Bool {
        guard let addWindows, let removeWindows, connectionID != 0 else { return false }
        let panel = carrier
        // On the target's own monitor: a desktop of another display is not where a window sitting
        // on this one can be brought forward.
        if let screen = SpacesBridge.shared.screen(ofSpace: spaceID) {
            panel.setFrameOrigin(NSPoint(x: screen.frame.midX, y: screen.frame.midY))
        }
        panel.orderFront(nil)
        guard panel.windowNumber > 0 else { return false }

        generation &+= 1
        let token = generation
        heading = (spaceID, Date().addingTimeInterval(headingLifetime))
        noteTravel()
        carrierIsUp = true

        // The carrier keeps every space it was ever put on — ordering it out does not take it off
        // them — so whatever it is on besides the target goes, not just the desktop in view. The
        // desktops on show are named outright: the one it was just ordered in on may not be listed
        // for it yet, and a carrier left there too gives macOS no reason to go anywhere.
        let windows = [NSNumber(value: panel.windowNumber)] as CFArray
        let bridge = SpacesBridge.shared
        let stale = Set(bridge.allSpaces(forWindow: CGWindowID(panel.windowNumber)))
            .union(bridge.spacesOnShow)
            .subtracting([spaceID])
        addWindows(connectionID, windows, [NSNumber(value: spaceID)] as CFArray)
        if !stale.isEmpty {
            removeWindows(connectionID, windows, stale.map { NSNumber(value: $0) } as CFArray)
        }

        // The WindowServer needs the window to be on the target space before the activation, and an
        // accessory app has to ask for activation explicitly to be followed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard token == generation else { return }
            if Diagnostics.isEnabled {
                let on = SpacesBridge.shared.allSpaces(forWindow: CGWindowID(panel.windowNumber))
                Diagnostics.note("space jump: carrier on \(on) at activation, active=\(NSApp.isActive)")
            }
            NSApp.activate(ignoringOtherApps: true)
            carrierHasKeyboard = true
            panel.makeKeyAndOrderFront(nil)
            // The request above is only a request, and none at all while WindowQueue is already in
            // front — as it is when this jump took over from one that had not stepped back yet.
            WindowFocuser.bringToFront(pid: getpid(), windowID: CGWindowID(panel.windowNumber))
            if let arrived {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    guard token == generation else { return }
                    arrived()
                    panel.orderOut(nil)
                    carrierIsUp = false
                    carrierHasKeyboard = false
                }
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard token == generation else { return }
                panel.orderOut(nil)
                NSApp.deactivate()
                carrierIsUp = false
                carrierHasKeyboard = false
            }
        }
        Diagnostics.note("space jump: carrier window to space \(spaceID)")
        return true
    }

    /// Calls off a jump that is still under way: the user is going somewhere else.
    static func cancelJump() {
        guard carrierIsUp else { return }
        generation &+= 1
        // Once WindowQueue is active the slide is under way and cannot be stopped, so `destination`
        // goes on saying where it leads, and a focus made meanwhile takes over from it.
        if !carrierHasKeyboard { heading = nil }
        takeCarrierDown()
    }

    /// A jump that has been taken over skips its own way out, and the carrier would go on holding
    /// the keyboard on the desktop it was on.
    private static func takeCarrierDown() {
        guard carrierIsUp else { return }
        carrier.orderOut(nil)
        if carrierHasKeyboard { NSApp.deactivate() }
        carrierIsUp = false
        carrierHasKeyboard = false
    }

    /// The workspace a jump is on its way to, while it may still be travelling. What is on show can
    /// lag behind for the length of the animation, so "is this window here already?" has to be
    /// answered against where we are going, not where we still are.
    static var destination: UInt64? {
        guard let heading, Date() < heading.until else { return nil }
        if SpacesBridge.shared.isShowing(heading.space) {
            self.heading = nil
            return nil
        }
        return heading.space
    }

    private static var generation: UInt64 = 0
    /// Whether macOS may still be bringing an app forward by itself on the desktop just arrived at.
    static func isSettlingIn(sinceTravel: TimeInterval?) -> Bool { sinceTravel.map { $0 < 1.5 } ?? false }

    static var isSettlingIn: Bool {
        destination != nil || isSettlingIn(sinceTravel: travelledAt.map { ProcessInfo.processInfo.systemUptime - $0 })
    }

    /// A switch of desktop has begun or ended, whoever asked for it.
    static func noteTravel() { travelledAt = ProcessInfo.processInfo.systemUptime }
    private static var travelledAt: TimeInterval?

    private static var heading: (space: UInt64, until: Date)?
    /// Long enough for the activation delay and the slide between desktops.
    private static let headingLifetime: TimeInterval = 1.2

    /// Whether a jump has the carrier on screen, and whether it has made WindowQueue the active app.
    private static var carrierIsUp = false
    private static var carrierHasKeyboard = false

    private static let carrier: NSPanel = {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                            styleMask: [.nonactivatingPanel, .titled],
                            backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.alphaValue = 0.01
        panel.hasShadow = false
        panel.level = .normal
        // No collection behaviour at all: `.stationary` in particular keeps the WindowServer from
        // treating the window as a reason to change space, which is the whole point of it.
        panel.animationBehavior = .none
        return panel
    }()

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias WindowsSpacesFn = @convention(c) (Int32, CFArray, CFArray) -> Void

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let skyLight, let pointer = dlsym(skyLight, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
    private static let connectionID = symbol("CGSMainConnectionID", as: ConnectionFn.self)?() ?? 0
    private static let addWindows = symbol("CGSAddWindowsToSpaces", as: WindowsSpacesFn.self)
    private static let removeWindows = symbol("CGSRemoveWindowsFromSpaces", as: WindowsSpacesFn.self)

    /// Has the Dock switch to the 1-based desktop through Mission Control's own "Switch to Desktop N"
    /// shortcut, which is the quickest way there: the Dock starts the slide on the key press, while
    /// the carrier has to land on the target, wait and get WindowQueue activated before the Dock
    /// follows. A shortcut switched off in System Settings is switched on for the one press.
    /// - Parameter spaceID: the desktop's space, so `destination` knows where the slide is going.
    @discardableResult
    static func sendSystemShortcut(index: Int, toSpace spaceID: UInt64? = nil) -> Bool {
        guard let hotKey = DesktopShortcut.hotKey(forDesktop: index),
              let shortcut = DesktopShortcut.resolve(desktop: index, bound: SymbolicHotKeys.value(of: hotKey),
                                                     enabled: SymbolicHotKeys.isEnabled(hotKey)),
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: false)
        else { return false }
        if shortcut.enableForPress, !SymbolicHotKeys.setEnabled(hotKey, true) {
            Diagnostics.note("desktop \(index) shortcut is off and could not be switched on")
            return false
        }
        down.flags = shortcut.flags
        up.flags = shortcut.flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        if shortcut.enableForPress {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                SymbolicHotKeys.setEnabled(hotKey, false)
            }
        }
        if let spaceID {
            // Retires a carrier jump still on its way, which would otherwise pull back to its target.
            generation &+= 1
            heading = (spaceID, Date().addingTimeInterval(headingLifetime))
            noteTravel()
            takeCarrierDown()
        }
        Diagnostics.note("space switch: desktop \(index) shortcut\(shortcut.enableForPress ? " (switched on for the press)" : "")")
        return true
    }
}
