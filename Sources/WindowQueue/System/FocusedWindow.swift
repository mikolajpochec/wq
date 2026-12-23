import ApplicationServices
import CoreGraphics

/// Which of an app's windows the user is really in.
///
/// `AXFocusedWindow` alone cannot be trusted. Firefox-based browsers can go on naming a window that
/// was closed long ago, and a dialog or a find bar that took the keyboard is no window of the queue,
/// while the window it belongs to is. In both cases the app's main window is the one in use.
enum FocusedWindow {
    struct Candidate: Equatable {
        var id: CGWindowID
        /// A normal document window, as opposed to a dialog, a panel or a popup.
        var isStandard: Bool
        /// Whether the WindowServer has it on display at all, nil when it cannot say.
        var isOrderedIn: Bool?
    }

    /// - Parameter isQueued: whether a window has an entry of its own in the queue.
    static func resolve(focused: Candidate?, main: Candidate?,
                        isQueued: (CGWindowID) -> Bool = { _ in false }) -> CGWindowID? {
        guard let focused else { return nil }
        guard let main, main.id != focused.id, main.isOrderedIn != false else { return focused.id }
        if focused.isOrderedIn == false { return main.id }
        return focused.isStandard || isQueued(focused.id) ? focused.id : main.id
    }

    /// The window key presses go to: the focused one even if it is only a dialog or a panel, and the
    /// main one just when the focused one is long closed.
    static func keyboardTarget(focused: Candidate?, main: Candidate?) -> CGWindowID? {
        resolve(focused: focused, main: main, isQueued: { _ in true })
    }

    /// Asks the app which of its windows a key press would reach.
    static func keyboardTarget(of app: AXUIElement) -> CGWindowID? {
        func window(_ attribute: String) -> Candidate? {
            app.attribute(attribute, as: AXUIElement.self).flatMap(candidate)
        }
        return keyboardTarget(focused: window(kAXFocusedWindowAttribute), main: window(kAXMainWindowAttribute))
    }

    /// Asks the app. The main window is only looked up when the focused one is in doubt, so the
    /// usual case costs no extra round trip to the app beyond the focused window's kind.
    static func of(_ app: AXUIElement,
                   isQueued: (CGWindowID) -> Bool = { _ in false }) -> (id: CGWindowID, element: AXUIElement)? {
        guard let element = app.attribute(kAXFocusedWindowAttribute, as: AXUIElement.self),
              let focused = candidate(element) else { return nil }
        if focused.isOrderedIn != false, focused.isStandard || isQueued(focused.id) { return (focused.id, element) }
        let mainElement = app.attribute(kAXMainWindowAttribute, as: AXUIElement.self)
        let main = mainElement.flatMap(candidate)
        let id = resolve(focused: focused, main: main, isQueued: isQueued)
        if let mainElement, let main, id == main.id { return (main.id, mainElement) }
        return (focused.id, element)
    }

    static func of(pid: pid_t, isQueued: (CGWindowID) -> Bool = { _ in false }) -> CGWindowID? {
        of(AXPrivate.application(pid), isQueued: isQueued)?.id
    }

    private static func candidate(_ element: AXUIElement) -> Candidate? {
        // Windows copied out of an app do not inherit its timeout.
        AXUIElementSetMessagingTimeout(element, AXPrivate.messagingTimeout)
        guard let id = AXPrivate.windowID(of: element) else { return nil }
        let subrole = element.attribute(kAXSubroleAttribute, as: String.self)
        return Candidate(id: id, isStandard: subrole == nil || subrole == kAXStandardWindowSubrole,
                         isOrderedIn: SpacesBridge.shared.isOrderedIn(id))
    }
}
