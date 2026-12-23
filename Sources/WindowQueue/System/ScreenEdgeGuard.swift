import AppKit
import ApplicationServices

/// Pushes windows out from under the strip after the system lays them against the screen edge.
///
/// Only the Dock and menu bar can shrink `NSScreen.visibleFrame`, which is what zoom (double-clicking
/// a title bar), Fill and the built-in tiling all size windows to. There is no way to take part in
/// that calculation, so instead this watches for a window that has just been resized flush against
/// the strip's edge and trims it to start beside the strip — the same result, one frame later.
///
/// Only resizes are corrected, never plain moves, and never while a mouse button is down, so a window
/// the user is dragging around is left alone.
final class ScreenEdgeGuard {
    private let store: PreferencesStore
    /// Windows that may need trimming, waiting to stand still, and the next look at each.
    private var waits: [CGWindowID: EdgeTrimWait] = [:]
    private var pending: [CGWindowID: DispatchWorkItem] = [:]
    /// Windows left in fullscreen when the wait for them ran out. The next sign of life starts a new
    /// one. Not pruned, since a window in fullscreen may be off the list for as long as it is there.
    private var leftInFullscreen: Set<CGWindowID> = []
    /// The last settled frame of each window we have heard from, so a zoom can be undone.
    private var knownFrames: [CGWindowID: CGRect] = [:]
    /// Windows we trimmed after a zoom. The frame we gave them, the one they had before, and the one
    /// they had zoomed to.
    private var trimmed: [CGWindowID: (applied: CGRect, previous: CGRect?, zoomed: CGRect)] = [:]
    private var settling: [CGWindowID: DispatchWorkItem] = [:]
    /// While our own frame changes land, the move notifications they cause are not the user's.
    private var applyingUntil: [CGWindowID: Date] = [:]

    /// How close to the screen edge counts as laid against it.
    private static let tolerance: CGFloat = 2

    /// A frame change being seen through.
    private struct Change {
        let number: Int
        var checks: EdgeTrimChecks
        /// The window has been seen in place.
        var hasLanded = false
    }

    /// The frame change each window is following. One asked for since takes over from the checks of
    /// the one before, which would put the window back. Not pruned, since a window on its way out of
    /// fullscreen may be off the list for a moment, and each ends by itself within seconds.
    private var changes: [CGWindowID: Change] = [:]
    private var lastChange = 0

    init(store: PreferencesStore) {
        self.store = store
    }

    /// Drops what is remembered about windows that are gone.
    func prune(keeping live: Set<CGWindowID>) {
        knownFrames = knownFrames.filter { live.contains($0.key) }
        trimmed = trimmed.filter { live.contains($0.key) }
        applyingUntil = applyingUntil.filter { live.contains($0.key) }
    }

    /// A window moved or took focus: remember where it is, so zooming it can be reversed later.
    ///
    /// Recorded only once the window has been still for a moment. A zoom animation moves the window
    /// before it reports a resize, and its halfway frames are not somewhere to go back to.
    func windowSettled(_ element: AXUIElement, id: CGWindowID) {
        guard isEnabled, !isApplying(id) else { return }
        if waits[id] != nil || leftInFullscreen.contains(id) { return waitForStillness(element, id: id) }
        settling[id]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            // A frame in fullscreen is not somewhere to go back to either.
            guard let self, self.waits[id] == nil, !self.isApplying(id), !Self.isInFullscreen(id),
                  let frame = Self.frame(of: element)
            else { return }
            self.settling[id] = nil
            self.settle(id, at: frame)
        }
        settling[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func isApplying(_ id: CGWindowID) -> Bool {
        (applyingUntil[id] ?? .distantPast) > Date()
    }

    func windowResized(_ element: AXUIElement, id: CGWindowID) {
        // Our own frame changes, and an app pushing back against them, are handled by the checks
        // that follow each change; reading them as the user zooming would undo the correction.
        guard isEnabled, !isApplying(id) else { return }
        waitForStillness(element, id: id)
    }

    /// Starts the wait before a trim, or starts it over when the window has given a new sign of life.
    private func waitForStillness(_ element: AXUIElement, id: CGWindowID) {
        settling[id]?.cancel()
        settling[id] = nil
        leftInFullscreen.remove(id)
        let now = ProcessInfo.processInfo.systemUptime
        if waits[id]?.noticed(at: now) == nil { waits[id] = EdgeTrimWait(at: now) }
        scheduleLook(element, id: id, after: EdgeTrimWait.firstLook)
    }

    private func scheduleLook(_ element: AXUIElement, id: CGWindowID, after delay: TimeInterval) {
        pending[id]?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.look(at: element, id: id) }
        pending[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func look(at element: AXUIElement, id: CGWindowID) {
        guard isEnabled, var wait = waits[id] else { return stopWaiting(id) }
        let now = ProcessInfo.processInfo.systemUptime
        let step: EdgeTrimWait.Step
        var isFullscreen = false
        if NSEvent.pressedMouseButtons != 0 {
            // The user is still dragging an edge; look again once they let go.
            step = wait.heldByMouse(at: now)
        } else {
            guard let frame = Self.frame(of: element) else { return stopWaiting(id) }
            isFullscreen = Self.isInFullscreen(id)
            let looksFullscreen = Self.screen(containing: frame).map { screen in
                Self.looksFullscreen(frame, screen: Self.axRect(fromCocoa: screen.frame),
                                     visible: Self.axRect(fromCocoa: DockReservation.unreservedFrame(of: screen, prefs: store.prefs)))
            } ?? false
            step = wait.look(frame: frame, isFullscreen: isFullscreen, looksFullscreen: looksFullscreen, at: now)
        }
        switch step {
        case .look(let delay):
            waits[id] = wait
            scheduleLook(element, id: id, after: delay)
        case .ready:
            stopWaiting(id)
            correct(element, id: id)
        case .giveUp:
            stopWaiting(id)
            if isFullscreen { leftInFullscreen.insert(id) }
        }
    }

    private func stopWaiting(_ id: CGWindowID) {
        pending[id] = nil
        waits[id] = nil
    }

    private var isEnabled: Bool {
        store.prefs.reserveScreenSpace && store.prefs.trimWindowsOutsideReservation
            && store.prefs.stripDisplay != .hidden
            // An invisible strip takes no room, so there is nothing to trim windows out of.
            && StripMetrics.reservedWidth(for: store.prefs) > 0
    }

    private func correct(_ element: AXUIElement, id: CGWindowID) {
        // `AXFullScreen` cannot tell the two apart: a zoomed window reports it too. A window in real
        // fullscreen covers the whole screen, menu bar included; a zoomed one stops below it.
        guard element.attribute(kAXSubroleAttribute, as: String.self) == kAXStandardWindowSubrole,
              let frame = Self.frame(of: element),
              let screen = Self.screen(containing: frame),
              !Self.approximatelyEqual(frame, Self.axRect(fromCocoa: screen.frame))
        else { return }

        // A window WindowQueue itself placed — tiled, maximized, fullscreen — is already where it
        // is meant to be; trimming it again only starts a fight between the two.
        if WindowTiler.placed(id, at: frame) { return settle(id, at: frame) }

        let visible = Self.axRect(fromCocoa: DockReservation.unreservedFrame(of: screen, prefs: store.prefs))
        let gap = CGFloat(StripMetrics.reservedWidth(for: store.prefs))
        var target = frame

        // Accessibility coordinates grow downwards, so "top" is the smaller y.
        switch store.prefs.stripSide {
        case .left:
            let edge = visible.minX + gap
            guard abs(frame.minX - visible.minX) <= Self.tolerance, frame.maxX > edge + gap else {
                return settle(id, at: frame)
            }
            target.origin.x = edge
            target.size.width = frame.maxX - edge
        case .right:
            let edge = visible.maxX - gap
            guard abs(frame.maxX - visible.maxX) <= Self.tolerance, frame.minX < edge - gap else {
                return settle(id, at: frame)
            }
            target.size.width = edge - frame.minX
        case .top:
            let edge = visible.minY + gap
            guard abs(frame.minY - visible.minY) <= Self.tolerance, frame.maxY > edge + gap else {
                return settle(id, at: frame)
            }
            target.origin.y = edge
            target.size.height = frame.maxY - edge
        case .bottom:
            let edge = visible.maxY - gap
            guard abs(frame.maxY - visible.maxY) <= Self.tolerance, frame.minY < edge - gap else {
                return settle(id, at: frame)
            }
            target.size.height = edge - frame.minY
        }

        // The app does not know its zoomed frame was trimmed, so zooming again — to get back out —
        // makes it zoom in once more. A zoom straight from the frame we trimmed it to is that
        // second zoom: put back the frame it had before the first one.
        if let record = trimmed[id], let previous = record.previous,
           Self.isSecondZoom(frame, from: knownFrames[id], trimmed: record.applied, zoomed: record.zoomed) {
            Diagnostics.note("edge guard: \(id) zoomed back out to \(previous)")
            trimmed[id] = nil
            knownFrames[id] = previous
            apply(previous, to: element, id: id)
            return
        }

        Diagnostics.note("edge guard: \(id) \(frame) -> \(target)")
        trimmed[id] = (applied: target, previous: knownFrames[id], zoomed: frame)
        knownFrames[id] = target
        apply(target, to: element, id: id)
    }

    private func settle(_ id: CGWindowID, at frame: CGRect) {
        knownFrames[id] = frame
        if let record = trimmed[id], !Self.approximatelyEqual(record.applied, frame) {
            trimmed[id] = nil
        }
    }

    /// Whether a zoom came from the frame the last one was trimmed to, and asks for the same again.
    static func isSecondZoom(_ frame: CGRect, from known: CGRect?, trimmed: CGRect, zoomed: CGRect) -> Bool {
        known.map { approximatelyEqual($0, trimmed) } ?? false && approximatelyEqual(frame, zoomed)
    }

    private static func approximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    enum Landing: Equatable { case inPlace, drifted, takenOver }

    /// What a look at a trimmed window says.
    /// - Parameter isPlaced: it is where WindowQueue put it since, by tiling or filling it.
    static func landing(_ frame: CGRect, target: CGRect, isPlaced: Bool) -> Landing {
        if approximatelyEqual(frame, target) { return .inPlace }
        if isPlaced { return .takenOver }
        // Short of the size only by its app keeping to whole rows and columns of text.
        let isRounded = abs(frame.minX - target.minX) <= tolerance && abs(frame.minY - target.minY) <= tolerance
            && !SizeLimits.isRefusal(asked: target.size, landed: frame.size)
        return isRounded ? .inPlace : .drifted
    }

    /// Sets size, then position, then size again — the order Rectangle uses. Many apps clamp a
    /// resize against their current position, so shrinking first and moving second leaves a window
    /// the right size in the wrong place, or moved but still full width and hanging off the screen.
    /// The whole frame is then checked a few times and re-applied when it has drifted.
    private func apply(_ target: CGRect, to element: AXUIElement, id: CGWindowID) {
        lastChange += 1
        let checks = EdgeTrimChecks(target: target, landed: nil)
        changes[id] = Change(number: lastChange, checks: checks)
        // Before the frame is set, so that no notice of it is taken for the user's.
        ignoreNotices(of: id, for: checks.ignoreNotices)
        let landed = set(target, on: element)
        changes[id]?.checks.applied(landed: landed)
        scheduleCheck(target, element: element, id: id, after: checks.firstLook)
    }

    private func ignoreNotices(of id: CGWindowID, for duration: TimeInterval) {
        applyingUntil[id] = Date().addingTimeInterval(duration)
    }

    /// - Returns: where the window is right after.
    private func set(_ target: CGRect, on element: AXUIElement) -> CGRect? {
        var size = target.size
        var origin = target.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let originValue = AXValueCreate(.cgPoint, &origin)
        else { return nil }
        // Setting a frame while the app is in enhanced accessibility mode makes AppKit animate it,
        // so the trim would crawl into place; see `WindowTiler.withoutAnimation`.
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let app = AXPrivate.application(pid)
        let wasEnhanced = app.boolAttribute("AXEnhancedUserInterface") ?? false
        if wasEnhanced { app.setAttribute("AXEnhancedUserInterface", value: kCFBooleanFalse) }
        // Move, then resize: a window drawn at the new size in the old place reads as a flicker.
        // Only an app that clamps the resize against its old position needs the other order.
        _ = element.setAttribute(kAXPositionAttribute, value: originValue)
        _ = element.setAttribute(kAXSizeAttribute, value: sizeValue)
        var landed = Self.frame(of: element)
        if let first = landed, !Self.approximatelyEqual(first, target) {
            _ = element.setAttribute(kAXSizeAttribute, value: sizeValue)
            _ = element.setAttribute(kAXPositionAttribute, value: originValue)
            _ = element.setAttribute(kAXSizeAttribute, value: sizeValue)
            landed = Self.frame(of: element)
        }
        if wasEnhanced { app.setAttribute("AXEnhancedUserInterface", value: kCFBooleanTrue) }
        return landed
    }

    private func scheduleCheck(_ target: CGRect, element: AXUIElement, id: CGWindowID, after delay: TimeInterval) {
        guard let number = changes[id]?.number else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, var change = self.changes[id], change.number == number else { return }
            // The user has taken hold of the window; it is theirs now.
            guard NSEvent.pressedMouseButtons == 0, let frame = Self.frame(of: element) else {
                self.changes[id] = nil
                return
            }
            let step = change.checks.look(frame: frame, isFullscreen: Self.isInFullscreen(id),
                                          isPlaced: WindowTiler.placed(id, at: frame))
            if case .inPlace = step { change.hasLanded = true }
            self.changes[id] = change
            switch step {
            case .takenOver:
                self.changes[id] = nil
                self.applyingUntil[id] = nil
                self.settle(id, at: frame)
            case .inPlace(let next):
                // The frame it took is the one a second zoom starts from.
                self.knownFrames[id] = frame
                if self.trimmed[id] != nil { self.trimmed[id]?.applied = frame }
                guard let next else {
                    self.changes[id] = nil
                    return
                }
                self.scheduleCheck(target, element: element, id: id, after: next)
            case .wait(let next):
                self.ignoreNotices(of: id, for: change.checks.ignoreNotices)
                self.scheduleCheck(target, element: element, id: id, after: next)
            case .reapply(let next):
                Diagnostics.note("edge guard: \(id) drifted to \(frame), re-applying \(target)")
                self.ignoreNotices(of: id, for: change.checks.ignoreNotices)
                let landed = self.set(target, on: element)
                self.changes[id]?.checks.applied(landed: landed)
                self.scheduleCheck(target, element: element, id: id, after: next)
            case .fullscreen:
                Diagnostics.note("edge guard: \(id) is in fullscreen, waiting until it is out")
                self.changes[id] = nil
                self.applyingUntil[id] = nil
                // A trim that never took is not one a second zoom undoes.
                if !change.hasLanded, let record = self.trimmed[id] {
                    self.trimmed[id] = nil
                    self.knownFrames[id] = record.previous
                }
                self.waitForStillness(element, id: id)
            case .giveUp:
                Diagnostics.note("edge guard: \(id) stays at \(frame), giving up on \(target)")
                self.changes[id] = nil
                self.applyingUntil[id] = nil
                self.settle(id, at: frame)
            }
        }
    }

    // MARK: - Fullscreen

    static func isInFullscreen(_ id: CGWindowID) -> Bool {
        let bridge = SpacesBridge.shared
        return bridge.reading { isInFullscreen(spaces: bridge.allSpaces(forWindow: id), desktops: bridge.userSpaceIDs) }
    }

    /// Whether a window is in native fullscreen, or not all the way out of it yet. Fullscreen has a
    /// space of its own, which is not one of the desktops. False when either cannot be read.
    static func isInFullscreen(spaces: [UInt64], desktops: [UInt64]) -> Bool {
        !spaces.isEmpty && !desktops.isEmpty && !spaces.contains(where: desktops.contains)
    }

    /// Whether the frame has the shape of fullscreen beside a notch, which starts right under the
    /// camera and so a little above where the menu bar ends and a zoomed window starts. All
    /// rectangles are in accessibility coordinates.
    static func looksFullscreen(_ frame: CGRect, screen: CGRect, visible: CGRect) -> Bool {
        abs(frame.minX - screen.minX) <= tolerance && abs(frame.maxX - screen.maxX) <= tolerance
            && abs(frame.maxY - screen.maxY) <= tolerance && frame.minY <= visible.minY - 1
    }

    /// Whether a frame, in Cocoa coordinates, covers the screen as macOS fullscreen does.
    static func coversScreen(_ frame: NSRect, of screen: NSScreen, prefs: Preferences) -> Bool {
        let inAX = axRect(fromCocoa: frame), whole = axRect(fromCocoa: screen.frame)
        // With the menu bar hidden a tiled or zoomed window can cover it all too.
        let visible = axRect(fromCocoa: DockReservation.unreservedFrame(of: screen, prefs: prefs))
        return visible.minY > whole.minY + 1
            && (approximatelyEqual(inAX, whole) || looksFullscreen(inAX, screen: whole, visible: visible))
    }

    // MARK: - Geometry

    /// Window frame in accessibility coordinates: origin at the top left of the primary screen,
    /// y growing downwards.
    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionRef = element.attribute(kAXPositionAttribute, as: AXValue.self),
              let sizeRef = element.attribute(kAXSizeAttribute, as: AXValue.self)
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionRef, .cgPoint, &position),
              AXValueGetValue(sizeRef, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func axRect(fromCocoa rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func screen(containing frame: CGRect) -> NSScreen? {
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { axRect(fromCocoa: $0.frame).contains(centre) }
            ?? NSScreen.screens.max { a, b in
                area(axRect(fromCocoa: a.frame).intersection(frame)) < area(axRect(fromCocoa: b.frame).intersection(frame))
            }
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }
}

// MARK: - Timing

/// The wait before a trim, fed with what each look at the window finds. The window has to be out of
/// native fullscreen and in one place for a moment. Zoom animations report several frames on the
/// way, not all of them with a notice, and a window leaving fullscreen can report its last one from
/// the start and drop every frame set until it is out.
struct EdgeTrimWait {
    enum Step: Equatable { case look(after: TimeInterval), ready, giveUp }

    static let firstLook: TimeInterval = 0.05
    private static let interval: TimeInterval = 0.1
    private static let slowInterval: TimeInterval = 0.25
    private static let stillFor: TimeInterval = 0.3
    /// Shaped like fullscreen but on a desktop already, it may still be animating.
    private static let stillForInFullscreenShape: TimeInterval = 2
    /// How long after the last notice to go on looking. A window that leaves fullscreen later than
    /// that sends a new one.
    private static let patience: TimeInterval = 10

    private var lastNotice: TimeInterval
    private var still: (frame: CGRect, since: TimeInterval)?

    init(at now: TimeInterval) { lastNotice = now }

    /// The window moved, was resized or took focus.
    mutating func noticed(at now: TimeInterval) {
        lastNotice = now
        still = nil
    }

    /// The user may hold on for as long as they like.
    mutating func heldByMouse(at now: TimeInterval) -> Step {
        noticed(at: now)
        return .look(after: Self.interval)
    }

    mutating func look(frame: CGRect, isFullscreen: Bool, looksFullscreen: Bool, at now: TimeInterval) -> Step {
        if isFullscreen {
            still = nil
        } else if let still, still.frame == frame {
            let needed = looksFullscreen ? Self.stillForInFullscreenShape : Self.stillFor
            // A hair less, for the rounding of the clock.
            if now - still.since >= needed - 0.001 { return .ready }
        } else {
            still = (frame, now)
        }
        guard now - lastNotice < Self.patience else { return .giveUp }
        return .look(after: isFullscreen ? Self.slowInterval : Self.interval)
    }
}

/// The looks at a window after a trim. Apps that animate their own zoom, or snap to a character grid
/// like terminals do, can overwrite the frame a while after accepting it.
struct EdgeTrimChecks {
    enum Step: Equatable {
        /// Where it belongs, with nothing left to check when there is no next look.
        case inPlace(next: TimeInterval?)
        /// Still moving, so setting the frame now would only make it jerk.
        case wait(TimeInterval)
        case reapply(next: TimeInterval)
        case takenOver, fullscreen, giveUp
    }

    /// When to look, counted from the first attempt. The late looks are only for a window that was
    /// not in place at the last regular one, and the very last only verifies.
    private static let looks: [TimeInterval] = [0.15, 0.35, 0.7, 1.2, 2.2, 3.0]
    private static let lastRegular = 3

    private let target: CGRect
    /// The look that comes next.
    private var index = 0
    /// Where the window was last seen, to tell whether it is moving.
    private var seen: CGRect?

    init(target: CGRect, landed: CGRect?) {
        self.target = target
        seen = landed
    }

    var firstLook: TimeInterval { Self.looks[0] }

    /// How long from now the window's own notices are put down to the frame being set. Lasts until
    /// the regular looks are over, and past the next look when that is a late one.
    var ignoreNotices: TimeInterval {
        let now = index == 0 ? 0 : Self.looks[index - 1]
        let end = max(Self.looks[Self.lastRegular], Self.looks[min(index, Self.looks.count - 1)])
        return end - now + 0.5
    }

    /// The frame was set, again or for the first time.
    mutating func applied(landed: CGRect?) {
        if let landed { seen = landed }
    }

    /// - Parameter isPlaced: it is where WindowQueue put it since, by tiling or filling it.
    mutating func look(frame: CGRect, isFullscreen: Bool, isPlaced: Bool) -> Step {
        let current = index
        index += 1
        let isMoving = seen.map { $0 != frame } ?? false
        seen = frame
        let next = Self.looks.indices.contains(index) ? Self.looks[index] - Self.looks[current] : nil

        switch ScreenEdgeGuard.landing(frame, target: target, isPlaced: isPlaced) {
        case .takenOver: return .takenOver
        case _ where isFullscreen: return .fullscreen
        case .inPlace: return .inPlace(next: current < Self.lastRegular ? next : nil)
        case .drifted:
            guard let next else { return .giveUp }
            // The last chance to set it is taken even so.
            let isLastAttempt = current == Self.looks.count - 2
            return isMoving && !isLastAttempt ? .wait(next) : .reapply(next: next)
        }
    }
}
