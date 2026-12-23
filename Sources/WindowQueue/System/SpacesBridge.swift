import AppKit

/// Thin facade over the private SkyLight (CGS) Spaces API.
///
/// macOS exposes no public way to read or switch Mission Control Spaces, so every symbol here is
/// resolved at runtime with `dlsym`. Nothing else in the app touches these symbols: if a future
/// macOS release removes them, `isAvailable` turns false and this file is the only thing to fix.
final class SpacesBridge {
    static let shared = SpacesBridge()

    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias WindowBoolQueryFn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Bool>) -> Int32

    private typealias QueryWindowsFn = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
    private typealias QueryResultFn = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private typealias IteratorAdvanceFn = @convention(c) (CFTypeRef) -> Bool
    private typealias IteratorIDFn = @convention(c) (CFTypeRef) -> UInt32

    /// `kCGSSpaceIncludesCurrent | kCGSSpaceIncludesOthers | kCGSSpaceIncludesUser`
    private static let allSpacesMask: Int32 = 7
    /// Space "type" value for a normal user desktop; 4 is a fullscreen space.
    private static let userSpaceType = 0

    private let connectionID: Int32
    private let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn?
    private let copySpacesForWindows: CopySpacesForWindowsFn?
    private let windowIsOrderedIn: WindowBoolQueryFn?
    private let queryWindows: QueryWindowsFn?
    private let queryResult: QueryResultFn?
    private let iteratorAdvance: IteratorAdvanceFn?
    private let iteratorWindowID: IteratorIDFn?
    private let iteratorParentID: IteratorIDFn?

    private init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let handle, let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }

        let mainConnection = symbol("CGSMainConnectionID", as: MainConnectionIDFn.self)
        connectionID = mainConnection?() ?? 0
        copyManagedDisplaySpaces = symbol("CGSCopyManagedDisplaySpaces", as: CopyManagedDisplaySpacesFn.self)
        copySpacesForWindows = symbol("CGSCopySpacesForWindows", as: CopySpacesForWindowsFn.self)
        windowIsOrderedIn = symbol("SLSWindowIsOrderedIn", as: WindowBoolQueryFn.self)
        queryWindows = symbol("SLSWindowQueryWindows", as: QueryWindowsFn.self)
        queryResult = symbol("SLSWindowQueryResultCopyWindows", as: QueryResultFn.self)
        iteratorAdvance = symbol("SLSWindowIteratorAdvance", as: IteratorAdvanceFn.self)
        iteratorWindowID = symbol("SLSWindowIteratorGetWindowID", as: IteratorIDFn.self)
        iteratorParentID = symbol("SLSWindowIteratorGetParentID", as: IteratorIDFn.self)
    }

    var isAvailable: Bool {
        connectionID != 0 && copyManagedDisplaySpaces != nil
    }

    // MARK: - Making a workspace

    // WindowQueue does not create desktops. The WindowServer will make a space readily enough, but
    // one the Dock knows nothing about is not a workspace: it is not in Mission Control, the user
    // cannot switch to it, and it makes the strip's numbering disagree with the system's. The
    // symbols are deliberately not bound.

    /// The workspaces of the display a workspace lives on, in Mission Control order.
    ///
    /// Each display owns its own desktops, so a workspace to put a layout on has to come from the
    /// same monitor — a desktop on the other screen is not somewhere the windows can go.
    func spacesSharingDisplay(with space: UInt64) -> [UInt64] {
        guard let display = displays().first(where: { $0.userSpaces.contains { $0.id == space } })
        else { return [] }
        return display.userSpaces.map(\.id)
    }

    /// The screen a workspace belongs to, or nil when displays do not have separate Spaces.
    func screen(ofSpace space: UInt64) -> NSScreen? {
        guard let display = displays().first(where: { $0.userSpaces.contains { $0.id == space } })
        else { return nil }
        return NSScreen.screens.first { Self.displayUUID(of: $0) == display.identifier }
    }

    /// The desktops of one display, by display UUID — empty when displays do not have separate Spaces.
    func userSpaceIDs(onDisplay uuid: String) -> Set<UInt64> {
        let all = displays()
        guard all.count > 1, let display = all.first(where: { $0.identifier == uuid }) else { return [] }
        return Set(display.userSpaces.map(\.id))
    }

    /// The desktop on show on the display with this UUID — nil when displays do not have separate Spaces.
    func shownSpaceID(onDisplay uuid: String) -> UInt64? {
        let all = displays()
        guard all.count > 1 else { return nil }
        return all.first { $0.identifier == uuid }?.currentSpaceID
    }

    /// The space on show on the display a workspace lives on.
    func spaceOnShow(onDisplayOf space: UInt64) -> UInt64? {
        displays().first { $0.userSpaces.contains { $0.id == space } }?.currentSpaceID
    }

    // MARK: - Topology

    private struct DisplaySpaces {
        let identifier: String
        /// User desktops only, in Mission Control order.
        let userSpaces: [(id: UInt64, uuid: String)]
        let currentSpaceID: UInt64?
    }

    /// Set for the length of `reading`, on the main thread only.
    private var snapshot: [DisplaySpaces]?

    /// Runs `body` with every question about desktops answered from one reading of them. Each
    /// property here asks the WindowServer anew, which a caller wanting several of them at once
    /// (the desktop poll, a few times a second) paid for a dozen times over.
    func reading<T>(_ body: () -> T) -> T {
        guard Thread.isMainThread, snapshot == nil else { return body() }
        snapshot = readDisplays()
        defer { snapshot = nil }
        return body()
    }

    private func displays() -> [DisplaySpaces] {
        if Thread.isMainThread, let snapshot { return snapshot }
        return readDisplays()
    }

    private func readDisplays() -> [DisplaySpaces] {
        guard let copyManagedDisplaySpaces,
              let raw = copyManagedDisplaySpaces(connectionID)?.takeRetainedValue() as? [[String: Any]]
        else { return [] }

        return raw.compactMap { display in
            guard let identifier = display["Display Identifier"] as? String else { return nil }
            let spaces = (display["Spaces"] as? [[String: Any]]) ?? []
            let userSpaces: [(UInt64, String)] = spaces.compactMap { space in
                guard (space["type"] as? Int) == Self.userSpaceType,
                      let id = (space["id64"] as? NSNumber)?.uint64Value
                else { return nil }
                return (id, (space["uuid"] as? String) ?? "")
            }
            let current = (display["Current Space"] as? [String: Any])
                .flatMap { ($0["id64"] as? NSNumber)?.uint64Value }
            return DisplaySpaces(identifier: identifier, userSpaces: userSpaces, currentSpaceID: current)
        }
    }

    /// Every user desktop across every display, in the order the WindowServer reports them.
    ///
    /// Each display owns its own set of Spaces, so numbering only the current display's would leave
    /// every window on a second monitor without a workspace number at all. Mission Control counts
    /// desktops across displays, and so does this.
    private func allUserSpaces() -> [(id: UInt64, display: String)] {
        displays().flatMap { display in
            display.userSpaces.map { (id: $0.id, display: display.identifier) }
        }
    }

    /// The display the strip lives on: the one matching the main screen, else the first.
    private func primaryDisplay() -> DisplaySpaces? {
        let all = displays()
        guard all.count > 1, let uuid = Self.mainScreenDisplayUUID() else { return all.first }
        return all.first { $0.identifier == uuid } ?? all.first
    }

    private static func mainScreenDisplayUUID() -> String? {
        guard let screen = NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    static func displayUUID(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// What one screen is showing: its desktop number, or that it is in fullscreen.
    struct ScreenSpace: Equatable {
        var index: Int?
        var isFullscreen: Bool
    }

    /// The space on show on every screen, keyed by display UUID. When displays do not have
    /// separate Spaces there is a single entry, which applies to every screen.
    func screenSpaces() -> [String: ScreenSpace] {
        let all = displays()
        let desktops = all.flatMap { $0.userSpaces.map(\.id) }
        var result: [String: ScreenSpace] = [:]
        for display in all {
            guard let current = display.currentSpaceID else { continue }
            let index = desktops.firstIndex(of: current).map { $0 + 1 }
            result[display.identifier] = ScreenSpace(index: index,
                                                     isFullscreen: !desktops.isEmpty && index == nil)
        }
        return result
    }

    // MARK: - Queries

    var currentSpaceID: UInt64? {
        primaryDisplay()?.currentSpaceID
    }

    /// 1-based index of the desktop showing on the display the strip is on, or nil when that
    /// display is showing a fullscreen space.
    var currentSpaceIndex: Int? {
        guard let current = currentSpaceID,
              let index = allUserSpaces().firstIndex(where: { $0.id == current })
        else { return nil }
        return index + 1
    }

    /// Space id of the 1-based desktop index counted across every display, which is how the queue
    /// numbers workspaces.
    func userSpaceID(atIndex index: Int) -> UInt64? {
        let all = allUserSpaces()
        guard all.indices.contains(index - 1) else { return nil }
        return all[index - 1].id
    }

    /// Space ids of every desktop, in Mission Control order.
    var userSpaceIDs: [UInt64] {
        allUserSpaces().map(\.id)
    }

    /// Whether the space is the one on show on its display — on any display, not just the one the
    /// strip is on. A window on a second monitor's visible desktop needs no travelling to.
    func isShowing(_ space: UInt64) -> Bool {
        displays().contains { $0.currentSpaceID == space }
    }

    /// The space on show on each display, keyed by display UUID.
    var shownSpaceByDisplay: [String: UInt64] {
        var result: [String: UInt64] = [:]
        for display in displays() { result[display.identifier] = display.currentSpaceID }
        return result
    }

    /// The space on show on each display, desktops and fullscreen spaces alike.
    var spacesOnShow: [UInt64] {
        displays().compactMap(\.currentSpaceID)
    }

    /// Every space the window belongs to. A window can sit on several at once, which is how one of
    /// our own is left behind on a desktop it was carried away from.
    func allSpaces(forWindow windowID: CGWindowID) -> [UInt64] {
        guard let copySpacesForWindows else { return [] }
        let argument = [NSNumber(value: windowID)] as CFArray
        let spaces = copySpacesForWindows(connectionID, Self.allSpacesMask, argument)?
            .takeRetainedValue() as? [NSNumber]
        return spaces?.map(\.uint64Value) ?? []
    }

    /// Whether the display the strip is on is showing a fullscreen window rather than a desktop.
    ///
    /// Fullscreen spaces are a different type from user desktops, so a current space that is not in
    /// the desktop list is a fullscreen one. Returns false when the topology cannot be read, so an
    /// unknown state never hides the strip.
    var isCurrentSpaceFullscreen: Bool {
        guard let current = currentSpaceID else { return false }
        let desktops = allUserSpaces()
        guard !desktops.isEmpty else { return false }
        return !desktops.contains { $0.id == current }
    }

    var spaceCount: Int {
        allUserSpaces().count
    }

    /// Resolves which Space each of the given windows belongs to.
    func spaces(forWindows windowIDs: [CGWindowID]) -> [CGWindowID: UInt64] {
        guard let copySpacesForWindows, !windowIDs.isEmpty else { return [:] }
        var result: [CGWindowID: UInt64] = [:]
        for id in windowIDs {
            let argument = [NSNumber(value: id)] as CFArray
            guard let spaces = copySpacesForWindows(connectionID, Self.allSpacesMask, argument)?
                .takeRetainedValue() as? [NSNumber],
                let first = spaces.first
            else { continue }
            result[id] = first.uint64Value
        }
        return result
    }

    /// Whether the WindowServer actually has the window ordered into its display list.
    ///
    /// This is what separates a window the user can see from one an application merely keeps
    /// around after it was closed — and unlike the Accessibility API it answers for windows on
    /// every Space, not just the active one. Returns nil when the symbol is unavailable.
    func isOrderedIn(_ windowID: CGWindowID) -> Bool? {
        guard let windowIsOrderedIn else { return nil }
        var result = false
        guard windowIsOrderedIn(connectionID, windowID, &result) == 0 else { return nil }
        return result
    }

    /// Those of these windows the WindowServer still has, on display or not.
    static func existing(_ ids: Set<CGWindowID>) -> Set<CGWindowID> {
        guard !ids.isEmpty else { return [] }
        // The array holds the bare numbers, not objects.
        var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &values, values.count, nil),
              let list = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] else { return [] }
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    /// `CGWindowListCreate`, which Swift hides, for the bare ids, much quicker than every window's details.
    private static let listWindows = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreate")
        .map { unsafeBitCast($0, to: (@convention(c) (UInt32, CGWindowID) -> Unmanaged<CFArray>?).self) }

    /// The highest window id given out so far. They only ever go up.
    static func newestWindowID() -> CGWindowID {
        guard let array = listWindows?(0, kCGNullWindowID)?.takeRetainedValue() else { return .max }
        return (0..<CFArrayGetCount(array)).reduce(0) { newest, index in
            max(newest, CGWindowID(UInt(bitPattern: CFArrayGetValueAtIndex(array, index))))
        }
    }

    /// The window each of these is attached to, for the ones attached to any: a find bar or a hover
    /// card to its browser window. Works for windows on every desktop.
    func parents(ofWindows windowIDs: [CGWindowID]) -> [CGWindowID: CGWindowID] {
        guard let queryWindows, let queryResult, let iteratorAdvance, let iteratorWindowID,
              let iteratorParentID, !windowIDs.isEmpty,
              let query = queryWindows(connectionID, windowIDs.map { NSNumber(value: $0) } as CFArray,
                                       Int32(windowIDs.count))?.takeRetainedValue(),
              let iterator = queryResult(query)?.takeRetainedValue()
        else { return [:] }
        var result: [CGWindowID: CGWindowID] = [:]
        while iteratorAdvance(iterator) {
            let parent = iteratorParentID(iterator)
            if parent != 0 { result[iteratorWindowID(iterator)] = parent }
        }
        return result
    }

    // MARK: - Switching

    // WindowQueue does not switch desktops through the WindowServer directly. The call exists, but
    // the Dock is not told: the WindowServer reports the new desktop as current while the screen
    // stays where it was, and the Dock goes on from the desktop it believes in. Switching goes
    // through the Dock instead — see `SpaceSwitcher`.
}
