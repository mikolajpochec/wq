import AppKit
import CoreGraphics

/// Lets a menu WindowQueue pops up be walked with the app's own keys: while it is open, `[` and `]`
/// (with any modifiers, as aiming takes them) and whatever the cycle shortcuts are bound to step the
/// highlight up and down, and Space picks like Return. Each such press is swallowed and replayed as
/// the arrow or Return key the menu understands; every other key goes through untouched.
final class MenuKeyMapper {
    private let grabber = KeyboardGrabber()
    private let upCodes: Set<Int>
    private let downCodes: Set<Int>

    init(prefs: Preferences) {
        upCodes = [33, Int(prefs.combo(for: .cyclePrevious).keyCode)]
        downCodes = [30, Int(prefs.combo(for: .cycleNext).keyCode)]
        grabber.idleTimeout = 120
        grabber.onDismiss = { [weak self] in self?.end() }
        grabber.onKeyDown = { [weak self] event in self?.handle(event) ?? false }
    }

    /// Runs `body` (the blocking `popUp`) with the keys mapped.
    func whileOpen(_ body: () -> Void) {
        grabber.begin()
        body()
        end()
    }

    func end() {
        grabber.end()
    }

    /// Tells the replayed presses from the user's own.
    private static let replayMark: Int64 = 0x5751_4D4B // 'WQMK'

    private static let upArrow: CGKeyCode = 126
    private static let downArrow: CGKeyCode = 125
    private static let returnKey: CGKeyCode = 36

    /// The key a press stands for in the menu, or nil for one to leave alone.
    func replacement(for event: CGEvent) -> CGKeyCode? {
        // One of the presses replayed below, on its way back through the tap to the menu.
        guard event.getIntegerValueField(.eventSourceUserData) != Self.replayMark else { return nil }
        let code = event.keyCode
        // Up wins when both shortcuts share a key (they differ only by modifiers in some setups).
        if upCodes.contains(code) { return Self.upArrow }
        if downCodes.contains(code) { return Self.downArrow }
        return code == 49 ? Self.returnKey : nil
    }

    static func replay(_ key: CGKeyCode, down: Bool) -> CGEvent? {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
        // Bare arrows: with the super key still held, an arrow would mean something else.
        event?.flags = []
        event?.setIntegerValueField(.eventSourceUserData, value: replayMark)
        return event
    }

    private func handle(_ event: CGEvent) -> Bool {
        guard let key = replacement(for: event) else { return false }
        for down in [true, false] {
            Self.replay(key, down: down)?.post(tap: .cgSessionEventTap)
        }
        return true
    }
}
