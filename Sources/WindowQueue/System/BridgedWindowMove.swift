import AppKit

/// The request macOS's own window manager takes for moving windows between workspaces. The window
/// arrives in a few milliseconds, and nothing else moves, not its app's other windows, the desktop in
/// view, the focus or the pointer. macOS 26.4 to 27.2 carry it out for any app; 27.3 refuses it.
enum BridgedWindowMove {
    static let way: SingleWindowMover.Way? = {
        // The class is SkyLight's, so that has to be loaded for it to be found.
        guard dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) != nil,
              let type = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation"),
              type.instancesRespond(to: make), type.instancesRespond(to: perform),
              let send = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend") else { return nil }
        let allocate = unsafeBitCast(send, to: Allocate.self), initialise = unsafeBitCast(send, to: Initialise.self)
        let run = unsafeBitCast(send, to: Perform.self)
        return .init(name: "bridged", takes: { window, target in
            let bridge = SpacesBridge.shared
            return suits(from: window.spaceID, to: target, desktops: Set(bridge.userSpaceIDs),
                         sharingDisplay: Set(bridge.spacesSharingDisplay(with: target)))
        }, ask: { windows, target in
            let ids = windows.map { NSNumber(value: $0.id) } as NSArray
            guard let raw = allocate(type, NSSelectorFromString("alloc")),
                  let operation = initialise(raw, make, ids, target)?.takeRetainedValue() else { return nil }
            run(operation, perform)
            return operation
        })
    }()

    /// - Parameters:
    ///   - desktops: every ordinary desktop.
    ///   - sharingDisplay: the ones on the target's monitor.
    static func suits(from space: UInt64?, to target: UInt64, desktops: Set<UInt64>, sharingDisplay: Set<UInt64>) -> Bool {
        // One in macOS fullscreen has a space to itself and stays in it. One going to another monitor
        // has to be placed there as well, which only works once that desktop is on show.
        space.map { desktops.contains($0) && sharingDisplay.contains($0) } ?? false
    }

    /// Whether a window can leave its space at all. One in macOS fullscreen cannot.
    static func canLeave(_ space: UInt64?, desktops: Set<UInt64>) -> Bool {
        space.map { desktops.contains($0) } ?? true
    }

    private static let make = NSSelectorFromString("initWithWindows:spaceID:")
    private static let perform = NSSelectorFromString("performWithWMBridgeDelegate")
    private typealias Allocate = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
    private typealias Initialise = @convention(c) (Unmanaged<AnyObject>, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>?
    private typealias Perform = @convention(c) (AnyObject, Selector) -> Void
}
