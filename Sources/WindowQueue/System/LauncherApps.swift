import AppKit
import Carbon.HIToolbox

/// The finder opened by the launcher shortcut. Spotlight is on every Mac; the others are only
/// worth choosing when they are installed, which the settings list says.
enum LauncherApp: String, Codable, CaseIterable, Identifiable {
    case spotlight, raycast, alfred

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotlight: return "Spotlight"
        case .raycast: return "Raycast"
        case .alfred: return "Alfred"
        }
    }

    /// Where the app lives, for telling the user whether the choice will work.
    var applicationURL: URL? {
        switch self {
        case .spotlight: return nil
        case .raycast: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.raycast.macos")
        case .alfred: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.runningwithcrayons.Alfred")
        }
    }

    var isAvailable: Bool { self == .spotlight || applicationURL != nil }

    /// What a fresh install starts with: Raycast, else Alfred, else Spotlight, which every Mac has.
    static var firstInstalled: LauncherApp {
        [.raycast, .alfred].first(where: \.isAvailable) ?? .spotlight
    }
}

extension LauncherApp {
    /// The apps whose panel takes the keyboard without coming to the front, and closes without it.
    static let bundleIDs: Set<String> = ["com.apple.Spotlight", "com.raycast.macos", "com.runningwithcrayons.Alfred"]
}

/// Opening the things macOS has no API for: the launcher and Mission Control.
enum SystemLaunchers {
    /// Opens the chosen launcher, falling back to Spotlight when the app is not installed.
    static func open(_ launcher: LauncherApp) {
        switch launcher {
        case .spotlight:
            openSpotlight()
        case .raycast, .alfred:
            guard let url = launcher.applicationURL else {
                Diagnostics.note("launcher \(launcher.rawValue) is not installed, opening Spotlight")
                openSpotlight()
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                if let error {
                    Diagnostics.note("launcher \(launcher.rawValue) failed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Runs the user's launcher command: any URL an installed app handles — a Raycast deeplink
    /// (`raycast://extensions/<author>/<extension>/<command>`), an Alfred trigger
    /// (`alfred://runtrigger/…`), a Shortcut (`shortcuts://run-shortcut?name=…`). Nothing set, or
    /// nothing on this Mac to open it, opens the chosen launcher instead, so the shortcut keeps
    /// working on a machine without the app or extension the command was copied from.
    static func openCommand(_ command: String, fallback launcher: LauncherApp) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            open(launcher)
            return
        }
        guard let url = URL(string: trimmed), url.scheme != nil,
              NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
            Diagnostics.note("launcher command \"\(trimmed)\" has no app to open it, opening \(launcher.rawValue)")
            open(launcher)
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// Mission Control is an app, so it opens like one — no key press to synthesize.
    static func showMissionControl() {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error { Diagnostics.note("Mission Control failed: \(error.localizedDescription)") }
        }
    }

    /// Spotlight has neither a URL scheme nor an app to open: its own system shortcut ("Show
    /// Spotlight search", symbolic hot key 64) is the only door, so that key press is posted, with
    /// whatever combination the user gave it. When Raycast or Alfred took over `⌘Space`, that
    /// shortcut is switched off and the same press would open them instead; so it is switched on
    /// just for the press and off again right after, which reaches Spotlight and nothing else.
    private static func openSpotlight() {
        let hotKey = SymbolicHotKeys.spotlight
        let (keyCode, flags) = SymbolicHotKeys.value(of: hotKey)
            ?? (CGKeyCode(kVK_Space), CGEventFlags.maskCommand)
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        let wasOff = SymbolicHotKeys.isEnabled(hotKey) == false
        if wasOff {
            guard SymbolicHotKeys.setEnabled(hotKey, true) else {
                Diagnostics.note("Spotlight's shortcut is off and could not be switched on, not posting it")
                return
            }
            Diagnostics.note("Spotlight's shortcut is off, switching it on for one press")
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        if wasOff {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                SymbolicHotKeys.setEnabled(hotKey, false)
            }
        }
    }
}

/// The system keyboard shortcuts (System Settings › Keyboard › Keyboard Shortcuts), read and
/// toggled through the private CoreGraphics calls that settings pane uses.
enum SymbolicHotKeys {
    static let spotlight: Int32 = 64

    private typealias IsEnabledFn = @convention(c) (Int32) -> Bool
    private typealias SetEnabledFn = @convention(c) (Int32, Bool) -> Int32
    private typealias GetValueFn = @convention(c) (Int32, UnsafeMutablePointer<UInt16>,
                                                   UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt32>) -> Int32

    private static let coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
    private static let isEnabledFn: IsEnabledFn? = coreGraphics
        .flatMap { dlsym($0, "CGSIsSymbolicHotKeyEnabled") }.map { unsafeBitCast($0, to: IsEnabledFn.self) }
    private static let setEnabledFn: SetEnabledFn? = coreGraphics
        .flatMap { dlsym($0, "CGSSetSymbolicHotKeyEnabled") }.map { unsafeBitCast($0, to: SetEnabledFn.self) }
    private static let getValueFn: GetValueFn? = coreGraphics
        .flatMap { dlsym($0, "CGSGetSymbolicHotKeyValue") }.map { unsafeBitCast($0, to: GetValueFn.self) }

    /// nil when the call is missing.
    static func isEnabled(_ hotKey: Int32) -> Bool? { isEnabledFn?(hotKey) }

    @discardableResult
    static func setEnabled(_ hotKey: Int32, _ enabled: Bool) -> Bool {
        setEnabledFn?(hotKey, enabled) == 0
    }

    /// The key and modifiers bound to it (the modifiers share `CGEventFlags`' bits), or nil when
    /// unknown or bound to no key.
    static func value(of hotKey: Int32) -> (CGKeyCode, CGEventFlags)? {
        var character: UInt16 = 0, keyCode: UInt16 = 0, modifiers: UInt32 = 0
        guard let getValueFn, getValueFn(hotKey, &character, &keyCode, &modifiers) == 0,
              keyCode != 0xFFFF else { return nil }
        return (CGKeyCode(keyCode), CGEventFlags(rawValue: UInt64(modifiers)))
    }
}
