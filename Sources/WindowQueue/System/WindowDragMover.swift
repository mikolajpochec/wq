import AppKit

/// Carries single windows to another workspace the way a person does, by holding the window while the
/// desktop changes. The Dock is asked to hold it first (`DockCarry`), which needs no pointer. When it
/// does not, the window is held by its title bar.
///
/// macOS 26 turns down every WindowServer call that moves another process's window between spaces,
/// assigning the application moves all of its windows at once, and a minimized window is restored
/// to the desktop it came from. A window held down with the mouse, though, goes wherever the desktop
/// goes, whoever owns it. So the window's title bar is pressed and nudged, the carrier takes the
/// desktop to the target — it answers to no keyboard state, unlike `⌃N` pressed while the user is
/// still holding the shortcut that asked for this — and the window is let go on arrival.
///
/// The user travels along, which is what moving a window to a workspace does anyway. For the title
/// bar the pointer is borrowed, only for the moment it takes to grab the title bar and the moment it lets go. The button
/// stays down without it there, so it is back in its place while the desktop changes.
enum WindowDragMover {
    /// A carry is under way: the pointer is ours until it ends, and nothing may act on where it is.
    private(set) static var isCarrying = false
    /// The user has gone to another desktop on the way. Set until the next carry.
    private(set) static var isCalledOff = false
    private static var goal: UInt64?
    /// Where windows are being carried to, with the user going along.
    static var target: UInt64? { isCarrying && !isCalledOff ? goal : nil }

    /// The user asked for a desktop. A carry to another one lets go, and leaves them alone.
    static func userGoes(to space: UInt64) {
        guard isCarrying, space != goal, !isCalledOff else { return }
        isCalledOff = true
        Diagnostics.note("drag mover: called off, the user goes to \(space)")
    }

    /// Carries the windows one after another to `target`. A window that does not make it leaves the
    /// user back on the desktop they started from rather than on one without it.
    ///
    /// A held window stays on its monitor whatever the desktops of another do, so one that goes to
    /// another monitor's is placed there instead, once that desktop is on show.
    /// - Parameters:
    ///   - place: puts a window on another monitor's screen.
    ///   - completion: the windows that arrived.
    static func carry(_ windows: [ManagedWindow], to target: UInt64,
                      place: @escaping (ManagedWindow, NSScreen) -> Void,
                      completion: @escaping ([ManagedWindow]) -> Void) {
        guard !isCarrying, !windows.isEmpty else {
            completion([])
            return
        }
        isCarrying = true
        isCalledOff = false
        goal = target
        let origin = SpacesBridge.shared.spaceOnShow(onDisplayOf: target) ?? SpacesBridge.shared.currentSpaceID
        var remaining = windows
        var arrived: [ManagedWindow] = []

        func next() {
            guard !remaining.isEmpty, !isCalledOff else { return finish() }
            let window = remaining.removeFirst()
            carryOne(window, to: target, place: place) { ok in
                if ok { arrived.append(window) }
                next()
            }
        }

        func finish() {
            let end = { (_: Bool) in
                isCarrying = false
                completion(arrived)
            }
            guard let origin = wayBack(to: origin, anyArrived: !arrived.isEmpty, isCalledOff: isCalledOff) else { return end(true) }
            travel(to: origin, then: end)
        }

        next()
    }

    /// The desktop to go back to once a carry is over.
    static func wayBack(to origin: UInt64?, anyArrived: Bool, isCalledOff: Bool) -> UInt64? {
        // Also when that is where the windows were to go. One on another desktop is visited there first.
        anyArrived || isCalledOff ? nil : origin
    }

    /// The windows that did not come along, without those that closed on the way.
    static func stayed(_ windows: [ManagedWindow], arrived: Set<CGWindowID>, spaces: [CGWindowID: UInt64]) -> [ManagedWindow] {
        windows.filter { !arrived.contains($0.id) && (spaces[$0.id] != nil || $0.isMinimized) }
    }

    /// How a window gets to a desktop.
    enum Route { case there, stays, place, dock, titleBar }

    static func route(from space: UInt64?, to target: UInt64, desktops: Set<UInt64>, otherMonitor: Bool,
                      isMinimized: Bool, isButtonDown: Bool, triedDock: Bool) -> Route {
        // It closed.
        guard let space else { return .stays }
        if space == target { return .there }
        guard BridgedWindowMove.canLeave(space, desktops: desktops) else { return .stays }
        if otherMonitor { return .place }
        // The user's own drag, which a press and a release of ours would end.
        if isButtonDown { return .stays }
        return triedDock || isMinimized ? .titleBar : .dock
    }

    private static func carryOne(_ window: ManagedWindow, to target: UInt64,
                                 place: @escaping (ManagedWindow, NSScreen) -> Void, done: @escaping (Bool) -> Void) {
        let space = SpacesBridge.shared.spaces(forWindows: [window.id])[window.id]
        let screen = SpacesBridge.shared.screen(ofSpace: target)
        let source = space.flatMap { SpacesBridge.shared.screen(ofSpace: $0) }
        let isElsewhere = screen != nil && source != nil && source != screen
        let route = route(from: space, to: target, desktops: Set(SpacesBridge.shared.userSpaceIDs), otherMonitor: isElsewhere,
                          isMinimized: window.isMinimized, isButtonDown: NSEvent.pressedMouseButtons != 0, triedDock: false)
        guard let space, route != .stays else {
            Diagnostics.note("drag mover: \(window.appName) \(window.id) cannot be carried now")
            return done(false)
        }
        if route == .there { return done(true) }
        if route == .place, let screen {
            return travel(to: target) { there in
                guard there else { return done(false) }
                place(window, screen)
                let arrived = { SpacesBridge.shared.spaces(forWindows: [window.id])[window.id] == target }
                wait(until: arrived, timeout: 1) { ok in
                    Diagnostics.note("drag mover: \(window.appName) \(window.id) "
                                     + (ok ? "placed on \(target)" : "did not go to the other monitor"))
                    done(ok)
                }
            }
        }
        guard route == .dock else { return holdTitleBar(of: window, while: target, done: done) }
        let byDock = {
            guard DockCarry.shared.canCarry(to: target) else {
                return holdTitleBar(of: window, while: target, done: done)
            }
            DockCarry.shared.carry(window.id, to: target) { ok in
                Diagnostics.note("drag mover: \(window.appName) \(window.id) "
                                 + (ok ? "carried to \(target) by the Dock" : "not carried by the Dock"))
                if ok || isCalledOff { return done(ok) }
                holdTitleBar(of: window, while: target, done: done)
            }
        }
        // The Dock carries on the way to a desktop, so one already in view is left first.
        guard SpacesBridge.shared.isShowing(target) else { return byDock() }
        travel(to: space) { $0 ? byDock() : done(false) }
    }

    /// Whether the title bar is the way left. When it is not, the window is there by now or stays.
    private static func routeByNow(_ window: ManagedWindow, to target: UInt64) -> (route: Route, space: UInt64?) {
        let space = SpacesBridge.shared.spaces(forWindows: [window.id])[window.id]
        return (route(from: space, to: target, desktops: Set(SpacesBridge.shared.userSpaceIDs), otherMonitor: false,
                      isMinimized: window.isMinimized, isButtonDown: NSEvent.pressedMouseButtons != 0, triedDock: true), space)
    }

    private static func holdTitleBar(of window: ManagedWindow, while target: UInt64, done: @escaping (Bool) -> Void) {
        // The Dock may have delivered it late, or it may have closed.
        let (route, now) = routeByNow(window, to: target)
        guard route == .titleBar, let space = now else { return done(route == .there) }
        // The window has to be on screen to be held; one on another desktop is visited first.
        travel(to: space) { there in
            guard there, !isCalledOff else {
                Diagnostics.note("drag mover: could not reach \(window.appName) \(window.id) on space \(space)")
                return done(false)
            }
            // In front, so the point pressed is this window's title bar and nobody else's.
            WindowFocuser.bringToFront(pid: window.pid, windowID: window.id)
            (window.element ?? WindowSpaceMover.element(for: window))?.perform(kAXRaiseAction)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                hold(window, while: target, done: done)
            }
        }
    }

    private static func hold(_ window: ManagedWindow, while target: UInt64, done: @escaping (Bool) -> Void) {
        guard !isCalledOff, let frame = serverFrame(of: window.id) else { return done(false) }
        let route = routeByNow(window, to: target).route
        guard route == .titleBar else { return done(route == .there) }
        // Just inside the top edge: the title bar on every window with one, above a browser's
        // tabs, and clear of the buttons at either end.
        let grip = CGPoint(x: frame.midX, y: frame.minY + 5)
        guard topWindow(at: grip) == window.id else {
            Diagnostics.note("drag mover: \(window.appName) \(window.id) is not the window at its own title bar")
            return done(false)
        }
        let pointer = CGEvent(source: nil)?.location
        let putPointerBack = {
            guard let pointer else { return }
            CGWarpMouseCursorPosition(pointer)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        post(.mouseMoved, at: grip)
        post(.leftMouseDown, at: grip)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            // A press that has not moved is a click; the window only counts as held once dragged.
            let held = CGPoint(x: grip.x + 1, y: grip.y)
            post(.leftMouseDragged, at: held)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                putPointerBack()
                travel(to: target) { _ in
                    post(.leftMouseUp, at: held)
                    // Once the release is through: a warp ahead of it would be undone by it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                        putPointerBack()
                        settle(window, at: frame)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        let now = SpacesBridge.shared.spaces(forWindows: [window.id])[window.id]
                        Diagnostics.note("drag mover: \(window.appName) \(window.id) "
                                         + (now == target ? "carried to \(target)" : "stayed on \(now.map(String.init) ?? "?")"))
                        done(now == target)
                    }
                }
            }
        }
    }

    /// The nudge that got hold of the window, or the user moving the mouse on the way, may have
    /// shifted it; it arrives where it stood.
    private static func settle(_ window: ManagedWindow, at frame: CGRect) {
        guard let now = serverFrame(of: window.id), now.origin != frame.origin,
              let element = window.element ?? WindowSpaceMover.element(for: window) else { return }
        var origin = frame.origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return }
        element.setAttribute(kAXPositionAttribute, value: value)
    }

    /// Goes to a desktop and calls back once it is on show, or once it is clear it will not be.
    private static func travel(to space: UInt64, then: @escaping (Bool) -> Void) {
        if SpacesBridge.shared.isShowing(space) { return then(true) }
        // The user's own way elsewhere is not to be crossed.
        guard !isCalledOff, SpaceSwitcher.jump(toSpace: space) else { return then(false) }
        wait(until: { SpacesBridge.shared.isShowing(space) || isCalledOff }, timeout: 2.0) { _ in
            let arrived = SpacesBridge.shared.isShowing(space)
            // What is on show changes as the slide ends; letting go in that same instant can still
            // leave the window on the desktop being left.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { then(arrived) }
        }
    }

    private static func wait(until condition: @escaping () -> Bool, timeout: TimeInterval,
                             then: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func check() {
            if condition() { return then(true) }
            if Date() >= deadline { return then(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
        }
        check()
    }

    private static func post(_ type: CGEventType, at point: CGPoint) {
        let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                            mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        // The shortcut that asked for this may still be held; the press is a plain one all the same.
        event?.flags = []
        event?.post(tap: .cghidEventTap)
    }

    private static func serverFrame(of id: CGWindowID) -> CGRect? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? [String: Any]
        else { return nil }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }

    /// The ordinary window in front at a point, in the same top-left coordinates as the frames.
    private static func topWindow(at point: CGPoint) -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for info in list where (info[kCGWindowLayer as String] as? Int) == 0 {
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.contains(point)
            else { continue }
            return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
        return nil
    }
}
