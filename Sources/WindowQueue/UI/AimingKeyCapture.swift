import AppKit
import CoreGraphics

/// Keyboard handling for aiming mode: move the aim, confirm it, or back out.
///
/// Focus must not move until the user confirms, so the keys are taken with a `KeyboardGrabber`
/// rather than by giving a panel key focus.
final class AimingKeyCapture {
    enum Key {
        case up, down, left, right
        /// `[` and `]`.
        case back, forward
        /// Return or keypad Enter.
        case enter
        case space
        /// `A`: take in everything the aim can reach.
        case all
        case cancel
    }

    struct Press {
        let key: Key
        /// Shift was held: grow the aimed run instead of moving the aim.
        let extends: Bool
        /// Option, Command or Control was held: move the aimed windows along the queue.
        let moves: Bool
    }

    var onKey: ((Press) -> Void)?
    /// A key press that is not one of the aiming keys, so it can be matched against WindowQueue's
    /// own shortcuts: the tap swallows everything, and they would otherwise never fire.
    var onShortcut: ((Int, CGEventFlags) -> Void)?
    /// Fires when the mode should end without the user having confirmed anything.
    var onDismiss: (() -> Void)? {
        didSet { grabber.onDismiss = onDismiss }
    }

    /// Asked on the main thread for an aiming key pressed with modifiers: true when the press is
    /// one of WindowQueue's own shortcuts instead, so it goes to `onShortcut`.
    var claimsKey: ((Int, CGEventFlags) -> Bool)?

    private let grabber = KeyboardGrabber()

    /// The shortcut a press of an aiming key (Space, Return, the arrows, [ ], A, Escape) stands
    /// for, when it is held with modifiers that make it one, e.g. super-Control-Shift-Space sending
    /// the aimed windows to the next monitor. Nil leaves the key to aiming: bare keys, and the
    /// queue shortcuts, which already mean the same thing in the mode.
    static func shortcut(keyCode: Int, flags: CGEventFlags, prefs: Preferences) -> HotkeyAction? {
        let held = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        guard !held.isEmpty, held != .maskShift else { return nil }
        let alongQueue: Set<HotkeyAction> = [.cyclePrevious, .cycleNext, .moveLeft, .moveRight]
        return HotkeyAction.allCases.first {
            !alongQueue.contains($0) && prefs.combo(for: $0).matches(keyCode: keyCode, flags: flags)
        }
    }

    init() {
        grabber.worksUnderSecureInput = true
        grabber.onKeyDown = { [weak self] event in
            self?.handle(event) ?? false
        }
    }

    var isActive: Bool { grabber.isActive }

    func begin() {
        grabber.begin()
    }

    func end() {
        grabber.end()
    }

    private func handle(_ event: CGEvent) -> Bool {
        let key: Key?
        switch event.keyCode {
        case 36, 76: key = .enter
        case 49: key = .space
        case 53: key = .cancel
        case 126: key = .up
        case 125: key = .down
        case 123: key = .left
        case 124: key = .right
        case 33: key = .back
        case 30: key = .forward
        case 0: key = .all
        default: key = nil
        }

        if Diagnostics.isEnabled {
            Diagnostics.note("aiming key code=\(event.keyCode) mapped=\(key.map(String.init(describing:)) ?? "none")")
        }

        // Acting inside the callback would hold up event delivery, and a slow tap gets disabled.
        if key == nil {
            let code = event.keyCode
            let flags = event.flags
            DispatchQueue.main.async { [weak self] in self?.onShortcut?(code, flags) }
        }
        if let key {
            let code = event.keyCode
            let flags = event.flags
            let press = Press(key: key,
                              extends: flags.contains(.maskShift),
                              moves: !flags.intersection([.maskAlternate, .maskCommand, .maskControl]).isEmpty)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // Held with a shortcut's modifiers, an aiming key is that shortcut: super-Control-
                // Shift-Space sends the aimed windows to the next monitor rather than committing.
                if press.moves, self.claimsKey?(code, flags) == true {
                    self.onShortcut?(code, flags)
                } else {
                    self.onKey?(press)
                }
            }
        }

        // Every key press is swallowed: while aiming, none of them belong to the app in front.
        return true
    }
}
