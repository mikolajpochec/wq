import AppKit

/// Detects a clean tap of the super modifier: pressed and released on its own, quickly, with
/// nothing else in between.
///
/// Carbon hotkeys cannot express a modifier-only shortcut, so this watches `flagsChanged` events
/// instead. A tap only counts when no key, click or scroll happened while the modifier was down,
/// and when it was not held for long — otherwise every `⌥]` and every pause mid-typing would open
/// aiming mode. Carbon consumes the key events of our own shortcuts before a monitor sees them, so
/// the hotkey dispatcher calls `cancel()` as well.
final class ModifierTapMonitor {
    var onTap: (() -> Void)?
    /// When the tap that `onTap` is reporting was released, by the event's own clock. The main
    /// thread can be busy for a while before it gets to the events, so the time they are handled
    /// says little about how far apart two taps really were.
    private(set) var lastTapAt = Date.distantPast
    /// The modifier combination that counts as the super key.
    var modifiers: NSEvent.ModifierFlags = .option

    private static let maxHold: TimeInterval = 0.4

    private var monitors: [Any] = []
    private var pressedAt: Date?
    /// The super key is currently held on its own, having been pressed from nothing.
    private var armed = false
    /// Something during this press ruled it out as a tap. Cleared only by releasing everything.
    private var invalidated = false
    /// The modifiers held as of the last `flagsChanged`.
    private var lastFlags: NSEvent.ModifierFlags = []
    /// Since everything was last released, only keys of the super combination went down and none
    /// came up: a press from nothing, as opposed to the tail of some other combination.
    private var climbing = false

    /// With `includingOtherApps` off only WindowQueue's own windows are watched — what the tour
    /// needs, and all that works before Accessibility is granted.
    func start(includingOtherApps: Bool = true) {
        let flags: NSEvent.EventTypeMask = [.flagsChanged]
        let interruptions: NSEvent.EventTypeMask = [
            .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
        ]

        // Global monitors see other apps' events; local ones see our own panels', which matters
        // once the aiming panel has taken key focus.
        if includingOtherApps, let monitor = NSEvent.addGlobalMonitorForEvents(matching: flags, handler: { [weak self] in
            self?.handle($0)
        }) { monitors.append(monitor) }

        if includingOtherApps, let monitor = NSEvent.addGlobalMonitorForEvents(matching: interruptions, handler: { [weak self] in
            self?.interrupt(with: $0)
        }) { monitors.append(monitor) }

        if let monitor = NSEvent.addLocalMonitorForEvents(matching: flags, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) { monitors.append(monitor) }

        if let monitor = NSEvent.addLocalMonitorForEvents(matching: interruptions, handler: { [weak self] event in
            self?.interrupt(with: event)
            return event
        }) { monitors.append(monitor) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    /// Whether an event during the press means it is no tap. A trackpad goes on scrolling by itself
    /// for a while after the fingers have left it, which is nothing the user is doing.
    static func interrupts(_ type: NSEvent.EventType, momentum: NSEvent.Phase) -> Bool {
        type != .scrollWheel || momentum.isEmpty
    }

    private func interrupt(with event: NSEvent) {
        // Only scroll events have a momentum phase; asking another kind for it raises.
        let momentum = event.type == .scrollWheel ? event.momentumPhase : []
        if Self.interrupts(event.type, momentum: momentum) { cancel() }
    }

    /// Abandons a tap in progress. Called when a shortcut fires, because Carbon swallows the key
    /// event that would otherwise have interrupted it.
    func cancel() {
        invalidated = true
    }

    /// The same for a key that was pressed at that time, which can be before super went down.
    func cancel(keyAt time: Date) {
        if let pressedAt, time < pressedAt { return }
        cancel()
    }

    private func handle(_ event: NSEvent) {
        // `timestamp` is uptime; carried over to a wall-clock date so it compares with `Date()`.
        let at = Date(timeIntervalSinceNow: event.timestamp - ProcessInfo.processInfo.systemUptime)
        handle(flags: event.modifierFlags, at: at)
    }

    /// One `flagsChanged`: the modifiers held from now on.
    func handle(flags rawFlags: NSEvent.ModifierFlags, at now: Date = Date()) {
        // Caps Lock is a state, not a key held down: left on, it must not rule out every tap.
        let flags = rawFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        let previous = lastFlags
        lastFlags = flags
        // A change is one key. One that both lets go and presses means a release was never seen, as
        // when the login window had the keyboard.
        let missedRelease = !previous.isSubset(of: flags) && !flags.isSubset(of: previous)
        if previous.isEmpty || missedRelease {
            climbing = true
            armed = false
            invalidated = false
        }
        if !flags.isSubset(of: modifiers) || !missedRelease && !previous.isSubset(of: flags) { climbing = false }

        if flags.isEmpty {
            let held = pressedAt.map { now.timeIntervalSince($0) } ?? .greatestFiniteMagnitude
            let wasTap = armed && !invalidated && held <= Self.maxHold
            armed = false
            invalidated = false
            climbing = false
            pressedAt = nil
            if wasTap {
                lastTapAt = now
                onTap?()
            }
            return
        }

        // Arming happens only on the way up from nothing. Letting a return to the bare super key
        // arm would turn the tail of every combination into a tap: releasing Control first after
        // `⌃⌥Space` (next monitor) leaves exactly the super key held, and the release that follows
        // would look identical to a deliberate tap. That holds even when the super key went down
        // last, so `armed` alone is not enough: the press must climb straight up from nothing.
        if flags == modifiers, climbing, !armed {
            armed = true
            invalidated = false
            pressedAt = now
            return
        }

        if !flags.isSubset(of: modifiers) {
            // Another modifier joined in: this is a combination, not a tap. Letting go of the
            // super keys one at a time (⌃⌥ as super) is still the tap.
            invalidated = true
        }
    }
}
