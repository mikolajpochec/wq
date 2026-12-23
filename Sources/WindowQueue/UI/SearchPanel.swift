import AppKit
import Combine
import SwiftUI

/// The window finder: type to narrow the queue, Return to focus.
///
/// Like aiming mode, it never takes focus. The panel is only there to be looked at; the typing
/// arrives through a `KeyboardGrabber`, so nothing is activated and the window the user is about to
/// leave keeps its focus until they choose another.
final class SearchController {
    private let model: WindowQueueModel
    private let store: PreferencesStore
    private let dim: DimOverlay?
    private let onAccept: (ManagedWindow) -> Void

    private let grabber = KeyboardGrabber()
    /// Set on the main thread, read on the keyboard's too.
    private var state: SearchState? {
        get { stateLock.withLock { lockedState } }
        set { stateLock.withLock { lockedState = newValue } }
    }
    private var lockedState: SearchState?
    private let stateLock = NSLock()
    private var panel: OverlayPanel?
    private var cancellable: AnyCancellable?
    private var clickMonitors: [Any] = []

    init(model: WindowQueueModel,
         store: PreferencesStore,
         dim: DimOverlay?,
         onAccept: @escaping (ManagedWindow) -> Void) {
        self.model = model
        self.store = store
        self.dim = dim
        self.onAccept = onAccept

        grabber.worksUnderSecureInput = true
        grabber.onKeyDown = { [weak self] event in self?.handle(event) ?? false }
        grabber.onDismiss = { [weak self] in self?.close() }
        // Typing is slower than picking with the arrows, so the finder waits longer before it
        // decides it has been abandoned.
        grabber.idleTimeout = 30
    }

    var isOpen: Bool { panel != nil }

    func toggle() {
        isOpen ? close() : open()
    }

    func open() {
        guard panel == nil, !model.windows.isEmpty else { return }

        let state = SearchState(model: model)
        self.state = state

        let view = SearchView(state: state) { [weak self] window in
            self?.accept(window)
        }
        let hosting = NSHostingView(rootView: view)
        let size = SearchView.size(forResultCount: state.results.count)

        let panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: size))
        panel.contentView = hosting
        panel.setFrame(NSRect(origin: origin(for: size), size: size), display: true)
        panel.orderFrontRegardless()
        self.panel = panel

        // The list grows and shrinks as the query narrows, so the panel has to follow it.
        cancellable = state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.resize() }

        dim?.show()
        grabber.begin()
        // Without the keyboard it has closed already.
        guard grabber.isActive else { return }
        // A click on anything but the finder is the user moving on; the keyboard goes with them.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        clickMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.close() },
            // The one above sees no clicks on our own strip and panels.
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                if let self, event.window !== self.panel { self.close() }
                return event
            },
        ].compactMap { $0 }
    }

    func close() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        grabber.end()
        dim?.hide()
        cancellable = nil
        panel?.orderOut(nil)
        panel = nil
        state = nil
    }

    private func accept(_ window: ManagedWindow) {
        close()
        onAccept(window)
    }

    private func origin(for size: NSSize) -> NSPoint {
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        return NSPoint(x: screen.midX - size.width / 2,
                       y: screen.maxY - size.height - screen.height * 0.22)
    }

    /// `objectWillChange` fires before the change lands, so the new size is worked out on the next
    /// turn of the run loop, once the query and its results are current.
    private func resize() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, let state = self.state else { return }
            let size = SearchView.size(forResultCount: state.results.count)
            guard size != panel.frame.size else { return }
            panel.setFrame(NSRect(origin: self.origin(for: size), size: size), display: true)
        }
    }

    enum Press: Equatable {
        case close, accept, up, down, delete, type
        /// A shortcut of some app: not text, and nothing the finder does.
        case ignore
    }

    /// - Parameter combo: the finder's own shortcut, which closes it again.
    static func meaning(ofKey keyCode: Int, flags: CGEventFlags, combo: KeyCombo,
                        isRepeat: Bool = false) -> Press {
        switch keyCode {
        case 53: return .close
        case 36, 76: return .accept
        case 126: return .up
        case 125: return .down
        case 48: return flags.contains(.maskShift) ? .up : .down
        case 51: return .delete
        default:
            // The shortcut that opens it closes it. Option on its own types letters of many languages.
            // Still held from opening it, it is no second press.
            if combo.matches(keyCode: keyCode, flags: flags) { return isRepeat ? .ignore : .close }
            return flags.intersection([.maskCommand, .maskControl]).isEmpty ? .type : .ignore
        }
    }

    private func handle(_ event: CGEvent) -> Bool {
        guard let state else { return false }

        switch Self.meaning(ofKey: event.keyCode, flags: event.flags, combo: store.prefs.combo(for: .search),
                             isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0) {
        case .close:
            DispatchQueue.main.async { [weak self] in self?.close() }
        case .accept:
            DispatchQueue.main.async { [weak self] in
                // Closed by a key just before it, there is nothing to pick from.
                guard self?.isOpen == true, let window = state.highlightedWindow else { return }
                self?.accept(window)
            }
        case .up:
            DispatchQueue.main.async { state.moveHighlight(by: -1) }
        case .down:                               // Tab walks the list too, ⇧Tab back
            DispatchQueue.main.async { state.moveHighlight(by: 1) }
        case .delete:
            DispatchQueue.main.async {
                if !state.query.isEmpty { state.query.removeLast() }
            }
        case .ignore:
            break
        case .type:
            let typed = event.typedCharacters
            // Control characters would otherwise end up in the query as invisible junk.
            guard !typed.isEmpty, typed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
            else { return true }
            DispatchQueue.main.async { state.query.append(typed) }
        }

        // Everything is swallowed: while the finder is open the keys belong to it.
        return true
    }
}
