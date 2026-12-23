import AppKit

/// Takes a window along to another desktop without the pointer. The Dock is told that the window is
/// being dragged, and carries it when it changes the desktop, as it does with one held by hand.
final class DockCarry {
    /// What the Dock is told about a drag, by number.
    enum Message: Int32 { case begin = 1, end = 2 }

    private let send: ((Message, CGWindowID) -> Void)?
    private let goTo: (UInt64) -> Bool
    private let isShowing: (UInt64) -> Bool
    private let spaceOf: (CGWindowID) -> UInt64?
    private let isButtonDown: () -> Bool
    /// Whether the user has gone somewhere else since.
    private let isCalledOff: () -> Bool
    private let later: (TimeInterval, @escaping () -> Void) -> Void
    private var record = WindowSpaceMover.SingleMoves()
    /// The window the Dock holds for us.
    private(set) var held: CGWindowID?

    init(send: ((Message, CGWindowID) -> Void)?, goTo: @escaping (UInt64) -> Bool,
         isShowing: @escaping (UInt64) -> Bool, spaceOf: @escaping (CGWindowID) -> UInt64?,
         isButtonDown: @escaping () -> Bool, isCalledOff: @escaping () -> Bool,
         later: @escaping (TimeInterval, @escaping () -> Void) -> Void) {
        self.send = send
        self.goTo = goTo
        self.isShowing = isShowing
        self.spaceOf = spaceOf
        self.isButtonDown = isButtonDown
        self.isCalledOff = isCalledOff
        self.later = later
    }

    /// Not to a desktop already on show, since the Dock carries only while it changes desktops, nor
    /// while the user holds a mouse button, which may be a drag of their own.
    func canCarry(to target: UInt64) -> Bool {
        send != nil && held == nil && record.isWorthTrying && !isShowing(target) && !isButtonDown()
    }

    /// Takes the window and the user to a desktop of the same monitor.
    /// - Parameter done: told whether the window is there. The Dock has let go by then.
    func carry(_ window: CGWindowID, to target: UInt64, done: @escaping (Bool) -> Void) {
        guard canCarry(to: target) else { return done(false) }
        release()
        held = window
        send?(.begin, window)
        later(Self.grip) { [self] in
            guard held == window, !isCalledOff(), goTo(target) else {
                release(window)
                return done(false)
            }
            look(within: Self.slideLimit, until: { [self] in held != window || isShowing(target) || isCalledOff() }) { [self] _ in
                release(window)
                guard isShowing(target) else { return done(false) }
                look(within: Self.landingLimit, until: { [self] in spaceOf(window) == target }) { [self] landed in
                    // One that closed on the way was not refused.
                    if spaceOf(window) != nil { record.note(asked: 1, arrived: landed ? 1 : 0) }
                    done(landed)
                }
            }
        }
    }

    /// Has the Dock let go of whatever it holds. Harmless when that is nothing.
    func release() {
        send?(.end, held ?? 0)
        held = nil
    }

    private func release(_ window: CGWindowID) {
        if held == window { release() }
    }

    /// How long the Dock gets to take hold of the window.
    private static let grip: TimeInterval = 0.05
    private static let slideLimit: TimeInterval = 1.5
    private static let landingLimit: TimeInterval = 0.3

    private func look(within limit: TimeInterval, until isDone: @escaping () -> Bool, then: @escaping (Bool) -> Void) {
        if isDone() { return then(true) }
        guard limit > 0 else { return then(false) }
        later(Self.pause) { [self] in look(within: limit - Self.pause, until: isDone, then: then) }
    }

    private static let pause: TimeInterval = 0.01
}

extension DockCarry {
    static let shared = DockCarry(
        send: message.map { message in { message($0.rawValue, $1) } },
        goTo: { space in
            // The Dock's own shortcut, because it is the Dock that has to change the desktop.
            guard let index = SpacesBridge.shared.userSpaceIDs.firstIndex(of: space) else { return false }
            return SpaceSwitcher.sendSystemShortcut(index: index + 1, toSpace: space)
        },
        isShowing: { SpacesBridge.shared.isShowing($0) },
        spaceOf: { SpacesBridge.shared.spaces(forWindows: [$0])[$0] },
        isButtonDown: {
            [CGMouseButton.left, .right, .center].contains { CGEventSource.buttonState(.hidSystemState, button: $0) }
        },
        isCalledOff: { WindowDragMover.isCalledOff },
        later: { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) })

    private typealias MessageFn = @convention(c) (Int32, CGWindowID) -> Void
    private static let message: MessageFn? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
        return dlsym(dlopen(path, RTLD_LAZY), "CoreDockSendDragWindowMessage").map { unsafeBitCast($0, to: MessageFn.self) }
    }()
}
