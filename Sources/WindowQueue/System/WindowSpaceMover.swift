import AppKit
import ApplicationServices

/// Carries windows of other apps onto one workspace.
///
/// Each window is moved on its own where macOS lets it (`SingleWindowMover`). What every version still
/// allows besides is assigning a whole application to a workspace (the Dock's "Assign To" option), which
/// moves every window the app has there at once. Clearing the assignment straight away leaves the
/// windows where they landed and lets the app open new windows wherever the user is, as before.
///
/// That move is per application, so a window is only carried over when every other window of its
/// app is going along or is already there; otherwise it would drag unrelated windows with it.
final class WindowSpaceMover {
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias AssignFn = @convention(c) (Int32, pid_t, UInt64) -> Int32
    private typealias MoveWindowsFn = @convention(c) (Int32, CFArray, UInt64) -> Void
    private typealias SpaceWindowsFn = @convention(c) (Int32, CFArray, CFArray) -> Void
    private typealias SwapSpacesFn = @convention(c) (Int32, CFArray, CFArray, CFArray) -> Void

    private let connectionID: Int32
    private let assign: AssignFn?
    private let moveWindows: MoveWindowsFn?
    private let addWindowsToSpaces: SpaceWindowsFn?
    private let removeWindowsFromSpaces: SpaceWindowsFn?
    private let swapSpaces: SwapSpacesFn?

    init() {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let skyLight, let pointer = dlsym(skyLight, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        connectionID = symbol("CGSMainConnectionID", as: ConnectionFn.self)?() ?? 0
        assign = symbol("SLSProcessAssignToSpace", as: AssignFn.self)
        moveWindows = symbol("SLSMoveWindowsToManagedSpace", as: MoveWindowsFn.self)
            ?? symbol("CGSMoveWindowsToManagedSpace", as: MoveWindowsFn.self)
        addWindowsToSpaces = symbol("CGSAddWindowsToSpaces", as: SpaceWindowsFn.self)
        removeWindowsFromSpaces = symbol("CGSRemoveWindowsFromSpaces", as: SpaceWindowsFn.self)
        swapSpaces = symbol("SLSSpaceAddWindowsAndRemoveFromSpaces", as: SwapSpacesFn.self)
    }

    var isAvailable: Bool { connectionID != 0 && (assign != nil || !singles.ways.isEmpty) }

    /// Whether a way of moving single windows is worth the wait. A macOS that refuses one ignores it
    /// every time, and only waiting and looking shows that.
    struct SingleMoves {
        private var refusals = 0
        private var works = false
        var isWorthTrying: Bool { works || refusals < 2 }

        /// - Parameters:
        ///   - asked: how many windows were asked to move.
        ///   - arrived: how many did.
        mutating func note(asked: Int, arrived: Int) {
            if arrived > 0 { works = true } else if asked > 0 { refusals += 1 }
        }
    }

    private lazy var singles = SingleWindowMover(ways: [BridgedWindowMove.way, olderWay].compactMap { $0 })

    /// The calls that did it before macOS 26. Three ways of saying the same thing, because which of
    /// them a plain application is allowed to use is not documented and has changed between releases.
    private var olderWay: SingleWindowMover.Way? {
        guard connectionID != 0, let moveWindows else { return nil }
        return .init(name: "one by one", takes: { window, _ in
            BridgedWindowMove.canLeave(window.spaceID, desktops: Set(SpacesBridge.shared.userSpaceIDs))
        }) { [connectionID, addWindowsToSpaces, removeWindowsFromSpaces, swapSpaces] windows, target in
            let ids = windows.map { NSNumber(value: $0.id) } as CFArray
            let targets = [NSNumber(value: target)] as CFArray
            let sources = Set(windows.compactMap(\.spaceID)).map { NSNumber(value: $0) } as CFArray
            moveWindows(connectionID, ids, target)
            addWindowsToSpaces?(connectionID, ids, targets)
            removeWindowsFromSpaces?(connectionID, ids, sources)
            swapSpaces?(connectionID, ids, targets, sources)
            return nil
        }
    }

    struct Result {
        /// Windows now on the target workspace, the ones already there included.
        var arrived: [ManagedWindow]
        /// Windows left behind because moving them would have moved other windows of their app.
        var leftBehind: [ManagedWindow]
    }

    /// - Parameters:
    ///   - windows: the windows to gather, in queue order.
    ///   - queue: every window in the queue, to tell whether an app has windows outside the group.
    func move(_ windows: [ManagedWindow], to target: UInt64, queue: [ManagedWindow]) -> Result {
        var result = Result(arrived: [], leftBehind: [])
        let selected = Set(windows.map(\.id))

        // Anything macOS will not move on its own falls through to moving its application.
        let stragglers = singles.move(windows, to: target)
        let desktops = Set(SpacesBridge.shared.userSpaceIDs)

        for (pid, group) in Dictionary(grouping: stragglers, by: \.pid) {
            let away = group.filter { $0.spaceID != target && BridgedWindowMove.canLeave($0.spaceID, desktops: desktops) }
            guard !away.isEmpty else { continue }

            let bystanders = queue.filter {
                $0.pid == pid && !selected.contains($0.id) && !$0.isMinimized && $0.spaceID != target
            }
            guard bystanders.isEmpty, let assign else {
                Diagnostics.note("space mover: \(group.first?.appName ?? "?") has other windows elsewhere; not moving")
                result.leftBehind.append(contentsOf: away)
                continue
            }

            _ = assign(connectionID, pid, target)
            // Zero clears the assignment: the windows stay put, new ones open where the user is.
            _ = assign(connectionID, pid, 0)
            Diagnostics.note("space mover: moved \(away.count) window(s) of \(group.first?.appName ?? "?")")
        }

        let current = SpacesBridge.shared.spaces(forWindows: windows.map(\.id))
        let leftIDs = Set(result.leftBehind.map(\.id))
        for window in windows where !leftIDs.contains(window.id) {
            var updated = window
            updated.spaceID = current[window.id] ?? window.spaceID
            if updated.spaceID == target {
                result.arrived.append(updated)
            } else {
                result.leftBehind.append(window)
            }
        }
        return result
    }

    /// Brings one window onto the workspace in view, without its application's other windows.
    ///
    /// This is a trick, not an interface. With "switch to a Space with open windows for the
    /// application" turned off — which WindowQueue needs anyway to do its own travelling — macOS
    /// answers an application being activated by bringing its focused window to where the user is,
    /// rather than taking the user to the window. So: focus the one window we want through the
    /// accessibility API, activate its application, and macOS carries that window here. Its other
    /// windows are not focused and stay where they are.
    ///
    /// It is worth exactly as much as that setting and that behaviour, so the result is read back
    /// from the WindowServer before the next one is asked for. `completion` runs on the main queue once
    /// all have come or been given up on.
    /// - Parameter isWanted: asked before each window; false ends it there, without `completion`. The
    ///   user may have gone elsewhere or asked for another layout meanwhile.
    func pullToCurrentSpace(_ windows: [ManagedWindow], while isWanted: @escaping () -> Bool,
                            completion: @escaping () -> Void) {
        guard isWanted() else { return }
        guard let window = windows.first else { return completion() }
        let rest = Array(windows.dropFirst())
        let next = { [weak self] in
            guard let self else { return completion() }
            self.pullToCurrentSpace(rest, while: isWanted, completion: completion)
        }
        guard !Self.activationFollowsApp,
              let current = SpacesBridge.shared.currentSpaceID,
              let app = NSRunningApplication(processIdentifier: window.pid)
        else { return next() }
        if SpacesBridge.shared.spaces(forWindows: [window.id])[window.id] == current { return next() }

        let element = Self.element(for: window) ?? window.element
        if let element {
            _ = element.setAttribute(kAXMainAttribute, value: kCFBooleanTrue)
            _ = element.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue)
            _ = AXPrivate.application(window.pid).setAttribute(kAXFocusedWindowAttribute, value: element)
        }
        app.activate()

        waitForArrival(of: window, on: current, looksLeft: 10, then: next)
    }

    private func waitForArrival(of window: ManagedWindow, on space: UInt64, looksLeft: Int,
                                then next: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            if SpacesBridge.shared.spaces(forWindows: [window.id])[window.id] == space {
                Diagnostics.note("space mover: pulled \(window.appName) \(window.id) here by activating it")
                next()
            } else if looksLeft > 1 {
                self?.waitForArrival(of: window, on: space, looksLeft: looksLeft - 1, then: next)
            } else {
                Diagnostics.note("space mover: \(window.appName) \(window.id) would not come here")
                next()
            }
        }
    }

    /// Whether macOS answers an app's activation by going to a desktop where it has windows —
    /// "When switching to an application, switch to a Space with open windows for the application",
    /// on unless the user turned it off. While it is on, `pullToCurrentSpace` would move the user
    /// rather than the window.
    static var activationFollowsApp: Bool {
        UserDefaults(suiteName: "com.apple.dock")?.object(forKey: "workspaces-auto-swoosh") as? Bool ?? true
    }

    /// The window's accessibility element as its app lists it now. A window that arrived from a
    /// workspace we never visited has no element until its app is asked again.
    static func element(for window: ManagedWindow) -> AXUIElement? {
        AXPrivate.application(window.pid)
            .attribute(kAXWindowsAttribute, as: [AXUIElement].self)?
            .first { AXPrivate.windowID(of: $0) == window.id }
    }
}
