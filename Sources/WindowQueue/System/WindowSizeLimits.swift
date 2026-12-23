import AppKit
import ApplicationServices

/// The sizes a window accepts: a minimum, a maximum, and for windows that keep their proportions
/// (the iOS Simulator) an aspect ratio. A fixed-size window has the minimum equal to the maximum.
struct SizeLimits: Equatable {
    var min: CGSize = .zero
    var max = CGSize(width: CGFloat.infinity, height: .infinity)
    /// Width over height of the part of the window that keeps its proportions: the frame less
    /// `chrome` points of title bar or toolbar on top.
    var aspect: CGFloat?
    var chrome: CGFloat = 0

    static let none = SizeLimits()

    static func fixed(_ size: CGSize) -> SizeLimits {
        SizeLimits(min: size, max: size)
    }

    var isFixed: Bool { min == max }
    var isNone: Bool { self == .none }

    /// The biggest size the window takes inside `box`. It comes out bigger than the box only when
    /// the window's minimum is.
    func fitted(in box: CGSize) -> CGSize {
        var width = clamp(box.width, min.width, max.width)
        var height = clamp(box.height, min.height, max.height)
        if let aspect, !isFixed, height > chrome {
            if width / (height - chrome) > aspect {
                width = Swift.max((height - chrome) * aspect, min.width)
            } else {
                height = Swift.max(width / aspect + chrome, min.height)
            }
        }
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    /// The extents the window can take along one axis, given how much room it has along the other.
    func range(horizontal: Bool, across: CGFloat) -> ClosedRange<CGFloat> {
        let low = horizontal ? min.width : min.height
        var high = horizontal ? max.width : max.height
        if let aspect, !isFixed {
            let fit = horizontal ? Swift.max(across - chrome, 0) * aspect : across / aspect + chrome
            high = Swift.min(high, fit)
        }
        return low...Swift.max(low, high)
    }

    /// These limits, tightened by what a window showed by landing at `landed` when asked for
    /// `asked`: bigger than asked is as small as it goes, smaller as big.
    /// - Parameter usable: the room on the window's screen. A size that does not go beyond it says
    ///   how big the screen is, not the window.
    func learning(asked: CGSize, landed: CGSize, usable: CGSize? = nil) -> SizeLimits {
        var limits = self
        if landed.width > asked.width + 2 {
            limits.min.width = Swift.max(limits.min.width, landed.width)
        } else if landed.width < asked.width - Self.rounding, landed.width < (usable?.width ?? .infinity) - 2 {
            limits.max.width = Swift.min(limits.max.width, landed.width)
        }
        if landed.height > asked.height + 2 {
            limits.min.height = Swift.max(limits.min.height, landed.height)
        } else if landed.height < asked.height - Self.rounding, landed.height < (usable?.height ?? .infinity) - 2 {
            limits.max.height = Swift.min(limits.max.height, landed.height)
        }
        limits.max.width = Swift.max(limits.max.width, limits.min.width)
        limits.max.height = Swift.max(limits.max.height, limits.min.height)
        return limits
    }

    /// Whether landing at `landed` is the app refusing the size, rather than rounding it down.
    static func isRefusal(asked: CGSize, landed: CGSize) -> Bool {
        let over = CGSize(width: landed.width - asked.width, height: landed.height - asked.height)
        return Swift.max(over.width, over.height) > 2 || Swift.min(over.width, over.height) < -rounding
    }

    /// How far below the size asked for an app may stay by keeping to whole rows and columns of text.
    static let rounding: CGFloat = 40

    private func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        Swift.min(Swift.max(value, low), high)
    }

    /// Reads the limits off where the window landed when asked for a few sizes, all within `area`:
    /// the smallest possible, the whole area, and a wide and a tall half of it.
    ///
    /// Nil when the window moved for none of them — its app resizes later, if at all, so nothing can
    /// be read from it.
    static func infer(tiny: CGSize, full: CGSize, wide: CGSize, tall: CGSize, area: CGSize) -> SizeLimits? {
        if tiny.approximatelyEquals(full) && wide.approximatelyEquals(tall) && tiny.approximatelyEquals(wide) {
            return nil
        }
        var limits = SizeLimits(min: tiny)

        // Two shapes that both lost space, at one proportion once a fixed height is taken off, and
        // the full-area answer at that proportion too: the window keeps its aspect ratio.
        if abs(wide.width - tall.width) > 2 {
            let chrome = (tall.width * wide.height - wide.width * tall.height) / (tall.width - wide.width)
            if chrome >= -1, chrome <= 150, wide.height - chrome > 1, full.height - chrome > 1 {
                let aspect = wide.width / (wide.height - chrome)
                let check = full.width / (full.height - chrome)
                let shrunk = !wide.approximatelyEquals(CGSize(width: area.width, height: area.height / 2))
                    && !tall.approximatelyEquals(CGSize(width: area.width / 2, height: area.height))
                if shrunk, abs(check - aspect) / aspect < 0.03 {
                    limits.aspect = aspect
                    limits.chrome = Swift.max(chrome, 0).rounded()
                    return limits
                }
            }
        }
        if full.width < area.width - rounding { limits.max.width = full.width }
        if full.height < area.height - rounding { limits.max.height = full.height }
        return limits
    }
}

extension CGSize {
    func approximatelyEquals(_ other: CGSize) -> Bool {
        abs(width - other.width) <= 2 && abs(height - other.height) <= 2
    }
}

/// Limits read off sizes that a window took instead of the ones asked for.
///
/// Such a size can be the moment's doing: a sheet that is open, a screen the app has not caught up
/// with. So a guess serves the layout being made, and is not held against the window for good.
struct SizeGuesses {
    private var guesses: [CGWindowID: (limits: SizeLimits, until: Date)] = [:]

    /// - Parameter isProbed: the window showed its real limits when probed; the guess goes sooner.
    mutating func note(_ limits: SizeLimits, for id: CGWindowID, isProbed: Bool, now: Date) {
        guesses[id] = (limits, now.addingTimeInterval(isProbed ? 60 : 600))
    }

    func limits(of id: CGWindowID, now: Date) -> SizeLimits? {
        guesses[id].flatMap { $0.until > now ? $0.limits : nil }
    }

    mutating func forget(_ id: CGWindowID) { guesses[id] = nil }
    mutating func prune(keeping live: Set<CGWindowID>) { guesses = guesses.filter { live.contains($0.key) } }
    mutating func forgetAll() { guesses = [:] }
}

/// Learns and remembers each window's `SizeLimits`.
///
/// The Accessibility API has no attribute for a window's minimum, maximum or aspect ratio, but
/// AppKit enforces all three the moment a size is set through it, so a window asked for a few sizes
/// shows them by where it lands. That flickers, so it is done only for windows that already refused
/// a frame WindowQueue gave them, and remembered. A window whose size cannot be set at all is
/// fixed at the size it has.
enum WindowSizeLimits {
    /// Read off by probing.
    private static var known: [CGWindowID: SizeLimits] = [:]
    private static var guesses = SizeGuesses()
    /// Windows that answered no probe: their apps resize later, so they cannot be read.
    private static var unreadable: Set<CGWindowID> = []
    /// When each window was last probed. A window that refuses a frame again soon after has limits
    /// the probe cannot describe; asking again would only flicker it on every tiling.
    private static var probedAt: [CGWindowID: Date] = [:]

    /// Drops what is remembered about windows that are gone.
    static func prune(keeping live: Set<CGWindowID>) {
        known = known.filter { live.contains($0.key) }
        guesses.prune(keeping: live)
        unreadable.formIntersection(live)
        probedAt = probedAt.filter { live.contains($0.key) }
    }

    /// What is known about the window without resizing it.
    static func limits(of window: ManagedWindow, element: AXUIElement) -> SizeLimits {
        var settable = DarwinBoolean(true)
        if AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success,
           !settable.boolValue, let size = size(of: element) {
            return .fixed(size)
        }
        return current(window.id)
    }

    private static func current(_ id: CGWindowID) -> SizeLimits {
        guesses.limits(of: id, now: Date()) ?? known[id] ?? .none
    }

    /// The displays changed, and what windows took on the old ones says little now.
    static func displaysChanged() { guesses.forgetAll() }

    /// Whether the window answered when probed, or was never probed: where it lands straight
    /// after a frame is set is where it stays.
    static func isReadable(_ window: ManagedWindow) -> Bool {
        !unreadable.contains(window.id)
    }

    static func canProbe(_ window: ManagedWindow) -> Bool {
        guard !unreadable.contains(window.id) else { return false }
        return probedAt[window.id].map { Date().timeIntervalSince($0) > 60 } ?? true
    }

    /// Asks the window for sizes within `area` (accessibility coordinates) and remembers the limits
    /// that shows. Runs inside the caller's frame change, which puts the window where it belongs next.
    @discardableResult
    static func probe(_ window: ManagedWindow, element: AXUIElement, area: CGRect) -> SizeLimits? {
        var origin = area.origin
        if let value = AXValueCreate(.cgPoint, &origin) {
            element.setAttribute(kAXPositionAttribute, value: value)
        }
        func landing(_ asked: CGSize) -> CGSize? {
            var size = asked
            guard let value = AXValueCreate(.cgSize, &size) else { return nil }
            element.setAttribute(kAXSizeAttribute, value: value)
            return self.size(of: element)
        }
        probedAt[window.id] = Date()
        let whole = area.size
        guard let tiny = landing(CGSize(width: 1, height: 1)),
              let full = landing(whole),
              let wide = landing(CGSize(width: whole.width, height: (whole.height / 2).rounded())),
              let tall = landing(CGSize(width: (whole.width / 2).rounded(), height: whole.height))
        else { return nil }
        guard let limits = SizeLimits.infer(tiny: tiny, full: full, wide: wide, tall: tall, area: whole) else {
            unreadable.insert(window.id)
            Diagnostics.note("size limits: \(window.appName) id=\(window.id) did not resize while probed")
            return nil
        }
        known[window.id] = limits
        guesses.forget(window.id)
        Diagnostics.note("size limits: \(window.appName) id=\(window.id) min=\(limits.min) max=\(limits.max)"
            + (limits.aspect.map { " aspect=\($0) chrome=\(limits.chrome)" } ?? ""))
        return limits
    }

    /// Takes in a size the window settled at instead of the one it was asked for, when probing it
    /// is not possible: an app that resizes late, or one probed moments ago.
    ///
    /// - Returns: whether that told anything new.
    @discardableResult
    static func learn(_ window: ManagedWindow, asked: CGSize, landed: CGSize, usable: CGSize?) -> Bool {
        let before = current(window.id)
        let limits = before.learning(asked: asked, landed: landed, usable: usable)
        guard limits != before else { return false }
        guesses.note(limits, for: window.id, isProbed: known[window.id] != nil, now: Date())
        Diagnostics.note("size limits: \(window.appName) id=\(window.id) settled at \(landed) for \(asked): "
            + "min=\(limits.min) max=\(limits.max)")
        return true
    }

    private static func size(of element: AXUIElement) -> CGSize? {
        guard let value = element.attribute(kAXSizeAttribute, as: AXValue.self) else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value, .cgSize, &size) ? size : nil
    }
}

/// Shares a tiling area out among windows with size limits: a window that cannot grow gives its
/// room to its neighbours, one that cannot shrink takes it from them, and each window is centred in
/// what it gets.
///
/// Works on layouts made of straight cuts across the whole area — columns, rows, main and stack,
/// grid — by splitting them back into those cuts; any other layout keeps its cells as they are.
enum TileSolver {
    private indirect enum Node {
        case leaf(Int)
        case split(horizontal: Bool, children: [Node], weights: [CGFloat])
    }

    /// - Parameters:
    ///   - units: the layout's unit rects, origin top left.
    ///   - area: the room to share, in the same coordinates as the result.
    ///   - inset: room each cell leaves on every side, the half gap between windows.
    ///   - preferred: the size each window should have where the others can make room for it. It only
    ///     moves the cuts: every window still fills its cell, so that together they cover the area.
    /// - Returns: each window's frame.
    static func frames(units: [CGRect], limits: [SizeLimits], in area: CGRect, inset: CGFloat,
                       preferred: [PreferredSize?] = []) -> [CGRect] {
        let rooms = rooms(units: units, limits: limits, in: area, inset: inset, preferred: preferred)
        return rooms.indices.map { i in
            centred(limits[i].fitted(in: rooms[i].size), in: rooms[i])
        }
    }

    /// A layout where some windows may be held out of it.
    struct Plan: Equatable {
        /// The room each window gets, gaps taken off.
        var rooms: [CGRect]
        var frames: [CGRect]
        /// The windows that cannot be made to fit their room.
        var held: Set<Int> = []
    }

    /// How far past its room a window may reach before it counts as not fitting.
    static let overreach: CGFloat = 12

    /// Lays out as `frames` does, but first lets the others give up all the room they can; a window
    /// that still cannot fit is then held out of the layout, the furthest from fitting first. The rest share the area as if it took
    /// any size at all, and it is centred over the room it is left, kept inside the area, for a
    /// placeholder to stand in for it there.
    ///
    /// One window always stays in: with all of them too big there is nothing to make room for.
    static func plan(units: [CGRect], limits: [SizeLimits], in area: CGRect, inset: CGFloat,
                     holdOversized: Bool, preferred: [PreferredSize?] = []) -> Plan {
        var held = Set<Int>()
        while true {
            let effective = limits.indices.map { held.contains($0) ? SizeLimits.none : limits[$0] }
            let aims = limits.indices.map { held.contains($0) ? nil : preferred[safe: $0] ?? nil }
            let rooms = self.rooms(units: units, limits: effective, in: area, inset: inset, preferred: aims)
            let sizes = rooms.indices.map { limits[$0].fitted(in: rooms[$0].size) }
            // One at a time, the one reaching furthest past its room first: with that one out of
            // the way, the others may well fit.
            let reach = { (i: Int) in max(sizes[i].width - rooms[i].width, sizes[i].height - rooms[i].height) }
            let worst = rooms.indices.filter { !held.contains($0) && reach($0) > overreach }.max { reach($0) < reach($1) }
            if holdOversized, let worst, held.count + 1 < units.count {
                held.insert(worst)
                continue
            }
            let frames = rooms.indices.map { i -> CGRect in
                var frame = centred(sizes[i], in: rooms[i])
                if held.contains(i) {
                    let bounds = area.insetBy(dx: inset, dy: inset)
                    if frame.width <= bounds.width {
                        frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
                    }
                    if frame.height <= bounds.height {
                        frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
                    }
                }
                return frame
            }
            return Plan(rooms: rooms, frames: frames, held: held)
        }
    }

    private static func centred(_ size: CGSize, in room: CGRect) -> CGRect {
        CGRect(x: (room.midX - size.width / 2).rounded(), y: (room.midY - size.height / 2).rounded(),
               width: size.width, height: size.height)
    }

    /// Each window's room: its cell, shared out by the limits, less `inset` on every side.
    static func rooms(units: [CGRect], limits: [SizeLimits], in area: CGRect, inset: CGFloat,
                      preferred: [PreferredSize?] = []) -> [CGRect] {
        let cells: [CGRect]
        if let root = node(Array(units.indices), units) {
            var solved = [CGRect](repeating: .zero, count: units.count)
            place(root, in: area, limits: limits, preferred: preferred, inset: inset, into: &solved)
            cells = solved
        } else {
            cells = units.map {
                CGRect(x: area.minX + $0.minX * area.width, y: area.minY + $0.minY * area.height,
                       width: $0.width * area.width, height: $0.height * area.height)
            }
        }
        return cells.map { $0.insetBy(dx: inset, dy: inset) }
    }

    private static func node(_ indices: [Int], _ units: [CGRect]) -> Node? {
        if indices.count == 1 { return .leaf(indices[0]) }
        for horizontal in [true, false] {
            let groups = cut(indices, units, horizontal: horizontal)
            guard groups.count > 1 else { continue }
            var children: [Node] = []
            for group in groups {
                guard let child = node(group, units) else { return nil }
                children.append(child)
            }
            let weights = groups.map { group -> CGFloat in
                let low = group.map { horizontal ? units[$0].minX : units[$0].minY }.min() ?? 0
                let high = group.map { horizontal ? units[$0].maxX : units[$0].maxY }.max() ?? 0
                return high - low
            }
            return .split(horizontal: horizontal, children: children, weights: weights)
        }
        return nil
    }

    /// The cells in bands along one axis, split wherever a line crosses no cell.
    private static func cut(_ indices: [Int], _ units: [CGRect], horizontal: Bool) -> [[Int]] {
        let low = { (i: Int) in horizontal ? units[i].minX : units[i].minY }
        let high = { (i: Int) in horizontal ? units[i].maxX : units[i].maxY }
        var groups: [[Int]] = []
        var reach = -CGFloat.infinity
        for i in indices.sorted(by: { low($0) < low($1) }) {
            if low(i) >= reach - 1e-6 {
                groups.append([i])
            } else {
                groups[groups.count - 1].append(i)
            }
            reach = max(reach, high(i))
        }
        return groups
    }

    private static func range(_ node: Node, horizontal: Bool, across: CGFloat,
                              limits: [SizeLimits], preferred: [PreferredSize?] = [],
                              inset: CGFloat) -> ClosedRange<CGFloat> {
        switch node {
        case .leaf(let i):
            let hard = limits[i].range(horizontal: horizontal, across: across - 2 * inset)
            let range = (preferred[safe: i] ?? nil)?
                .range(hard, horizontal: horizontal, across: across - 2 * inset) ?? hard
            return (range.lowerBound + 2 * inset)...(range.upperBound + 2 * inset)
        case let .split(splitHorizontal, children, weights):
            let total = weights.reduce(0, +)
            if splitHorizontal == horizontal {
                let ranges = children.map { range($0, horizontal: horizontal, across: across, limits: limits, preferred: preferred, inset: inset) }
                let low = ranges.map(\.lowerBound).reduce(0, +)
                return low...max(low, ranges.map(\.upperBound).reduce(0, +))
            }
            // Side by side the other way: all share this extent, each with its share of the other.
            let ranges = zip(children, weights).map {
                range($0, horizontal: horizontal, across: across * $1 / total, limits: limits, preferred: preferred, inset: inset)
            }
            let low = ranges.map(\.lowerBound).max() ?? 0
            return low...max(low, ranges.map(\.upperBound).min() ?? .infinity)
        }
    }

    private static func place(_ node: Node, in rect: CGRect, limits: [SizeLimits], preferred: [PreferredSize?],
                              inset: CGFloat, into frames: inout [CGRect]) {
        switch node {
        case .leaf(let i):
            frames[i] = rect
        case let .split(horizontal, children, weights):
            let across = horizontal ? rect.height : rect.width
            let ranges = children.map { range($0, horizontal: horizontal, across: across, limits: limits, inset: inset) }
            let total = horizontal ? rect.width : rect.height
            let extents: [CGFloat]
            if preferred.contains(where: { $0 != nil }) {
                let aims = children.map {
                    range($0, horizontal: horizontal, across: across, limits: limits, preferred: preferred, inset: inset)
                }
                let least = usable(horizontal: horizontal) + 2 * inset
                extents = share(total, ranges: ranges, aims: aims, weights: weights, least: least)
            } else {
                extents = share(total, ranges: ranges, weights: weights)
            }
            var start = horizontal ? rect.minX : rect.minY
            // Rounded only where a cell ends: rounding each on top of the last adds up to a point or
            // more off the far edge.
            var exact = start
            for (child, extent) in zip(children, extents) {
                exact += extent
                let end = exact.rounded()
                let part = horizontal
                    ? CGRect(x: start, y: rect.minY, width: end - start, height: rect.height)
                    : CGRect(x: rect.minX, y: start, width: rect.width, height: end - start)
                place(child, in: part, limits: limits, preferred: preferred, inset: inset, into: &frames)
                start = end
            }
        }
    }

    /// The least of a window that is still of use, which one window's preferred size does not
    /// squeeze another below.
    private static func usable(horizontal: Bool) -> CGFloat { horizontal ? 320 : 220 }

    /// Splits `total` so that each gets an extent within its aim if at all possible. The ranges are
    /// what windows accept, the aims what they prefer. Room that nobody asks for goes to those that
    /// can grow, in proportion to what each asks for. What cannot be had for everyone is given up
    /// in proportion to how much each asks for, while nobody goes below `least` (or a good half of
    /// an even share, if that is less) for it.
    static func share(_ total: CGFloat, ranges: [ClosedRange<CGFloat>], aims: [ClosedRange<CGFloat>],
                      weights: [CGFloat], least: CGFloat) -> [CGFloat] {
        let weightSum = weights.reduce(0, +)
        var wanted: [ClosedRange<CGFloat>] = [], giving: [ClosedRange<CGFloat>] = []
        for (i, hard) in ranges.enumerated() {
            let high = min(max(aims[i].upperBound, hard.lowerBound), hard.upperBound)
            let floor = min(least, total * weights[i] / weightSum * 0.6, high)
            let low = min(max(aims[i].lowerBound, hard.lowerBound, floor), high)
            wanted.append(low...high)
            giving.append(min(max(hard.lowerBound, floor), low)...low)
        }
        if wanted.map(\.upperBound).reduce(0, +) < total {
            let growing = zip(wanted, ranges).map { $0.upperBound...$1.upperBound }
            return share(total, ranges: growing, weights: wanted.map { max($0.upperBound, 1) })
        }
        if wanted.map(\.lowerBound).reduce(0, +) <= total {
            return share(total, ranges: wanted, weights: weights)
        }
        if giving.map(\.lowerBound).reduce(0, +) <= total {
            return share(total, ranges: giving, weights: wanted.map { max($0.lowerBound, 1) })
        }
        // Not even room for what the windows accept and `least` of the others: preferences are moot.
        return share(total, ranges: ranges, weights: weights)
    }

    /// The least of a window worth showing.
    private static let sliver: CGFloat = 80

    /// Splits `total` in proportion to the weights as far as each range allows.
    static func share(_ total: CGFloat, ranges: [ClosedRange<CGFloat>], weights: [CGFloat]) -> [CGFloat] {
        let weightSum = weights.reduce(0, +)
        // One that is not known to need any room is still a window to be seen.
        let floors = zip(ranges, weights).map { min(total * $1 / weightSum * 0.6, sliver, $0.upperBound) }
        let ranges = zip(ranges, floors).map { max($0.lowerBound, $1)...$0.upperBound }
        let lows = ranges.map(\.lowerBound)
        let highs = ranges.map(\.upperBound)
        let lowSum = lows.reduce(0, +)
        // Not enough room for everyone's minimum. What they need beyond the least worth showing shrinks
        // alike, and the windows overlap.
        if lowSum >= total {
            let floorSum = floors.reduce(0, +)
            guard lowSum > floorSum else { return weights.map { _ in total / CGFloat(weights.count) } }
            return zip(lows, floors).map { $1 + ($0 - $1) * (total - floorSum) / (lowSum - floorSum) }
        }
        // More room than all can use: hand out the rest evenly; the windows are centred in it.
        let highSum = highs.reduce(0, +)
        if highSum <= total {
            let spare = (total - highSum) / CGFloat(ranges.count)
            return highs.map { $0 + spare }
        }
        func sizes(_ scale: CGFloat) -> [CGFloat] {
            zip(ranges, weights).map { min(max($1 / weightSum * scale, $0.lowerBound), $0.upperBound) }
        }
        var low: CGFloat = 0
        var high = total * max(1, weightSum) * 1000
        for _ in 0..<80 {
            let mid = (low + high) / 2
            if sizes(mid).reduce(0, +) < total { low = mid } else { high = mid }
        }
        return sizes(high)
    }
}
