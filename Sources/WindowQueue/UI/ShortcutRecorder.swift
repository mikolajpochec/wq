import AppKit
import SwiftUI

/// Click-to-record view for a single shortcut. Captures the next key press with modifiers.
struct ShortcutRecorder: NSViewRepresentable {
    let combo: KeyCombo?
    /// What the shortcut is for, as VoiceOver says it.
    var title = ""
    /// Aiming mode has the keyboard to itself, so its own keys are bare ones; a global shortcut
    /// cannot be, and there a bare key is refused.
    var allowsBareKey = false
    let onChange: (KeyCombo) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.title = title
        view.onChange = onChange
        view.combo = combo
        view.allowsBareKey = allowsBareKey
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.title = title
        view.onChange = onChange
        view.combo = combo
        view.allowsBareKey = allowsBareKey
    }

    final class RecorderView: NSView {
        var onChange: ((KeyCombo) -> Void)?
        var combo: KeyCombo? { didSet { needsDisplay = true } }
        var title = ""
        var allowsBareKey = false
        private var isRecording = false {
            didSet {
                guard isRecording != oldValue else { return }
                ShortcutRecording.shared.isActive = isRecording
                needsDisplay = true
            }
        }
        private var resignKeyObserver: NSObjectProtocol?

        deinit {
            stopWatchingWindow()
            if isRecording { ShortcutRecording.shared.isActive = false }
        }

        private func stopWatchingWindow() {
            resignKeyObserver.map(NotificationCenter.default.removeObserver)
            resignKeyObserver = nil
        }

        /// Recording holds back every WindowQueue shortcut, so it must not outlast the user's
        /// attention: it ends when they turn to another window, or the row goes away.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            isRecording = false
            stopWatchingWindow()
            guard let newWindow else { return }
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: newWindow, queue: nil
            ) { [weak self] _ in self?.isRecording = false }
        }

        /// ⌘ shortcuts are offered to the menus before `keyDown`, where ⌘W would close Settings.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard isRecording else { return super.performKeyEquivalent(with: event) }
            keyDown(with: event)
            return true
        }

        override var acceptsFirstResponder: Bool { true }
        override var intrinsicContentSize: NSSize { NSSize(width: 130, height: 24) }

        override func mouseDown(with event: NSEvent) {
            startRecording()
        }

        private func startRecording() {
            window?.makeFirstResponder(self)
            isRecording = true
        }

        // Drawn by hand, the box says nothing of itself.
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityLabel() -> String? { title.isEmpty ? "Shortcut" : "\(title), shortcut" }
        override func accessibilityValue() -> Any? { text }
        override func accessibilityHelp() -> String? { "Press, then type the new keys. Escape cancels." }
        override func accessibilityPerformPress() -> Bool {
            startRecording()
            return true
        }

        override var focusRingMaskBounds: NSRect { bounds }
        override func drawFocusRingMask() {
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }

        private var text: String {
            isRecording ? "Press keys…" : (combo?.displayString ?? "Unset")
        }

        override func resignFirstResponder() -> Bool {
            isRecording = false
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                // Reached with Tab, it starts as any button does.
                guard event.keyCode == 49 else { return super.keyDown(with: event) }
                return startRecording()
            }
            if event.keyCode == 53, KeyCombo.carbonModifiers(from: event.modifierFlags) == 0 { // Escape cancels
                isRecording = false
                window?.makeFirstResponder(nil)
                return
            }
            guard let recorded = KeyCombo(event: event)
                ?? (allowsBareKey ? KeyCombo(keyCode: UInt32(event.keyCode), modifiers: 0) : nil),
                allowsBareKey || !recorded.isTyping
            else {
                NSSound.beep() // keys that type cannot be global shortcuts
                return
            }
            combo = recorded
            onChange?(recorded)
            isRecording = false
            window?.makeFirstResponder(nil)
        }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
            (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.15)
                         : NSColor.controlBackgroundColor).setFill()
            path.fill()
            (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            path.stroke()

            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: isRecording ? NSColor.controlAccentColor : NSColor.labelColor,
            ]
            let size = (text as NSString).size(withAttributes: attributes)
            let origin = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }
    }
}
