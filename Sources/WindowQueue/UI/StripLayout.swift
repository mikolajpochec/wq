import AppKit
import SwiftUI

/// Where everything in the strip sits.
///
/// The strip is not a uniform list — it starts with the current-workspace badge — and drag
/// targeting, hover hit-testing, the popup anchor and the panel's own height all need the same
/// answers about that geometry. They are worked out once here instead of being re-derived —
/// differently — in each of those places.
struct StripLayout {
    enum Element: Identifiable {
        /// The accent badge showing the workspace currently in view.
        case badge
        case window(ManagedWindow)
        /// Where the windows of an empty workspace the user is on would go.
        case emptySlot
        /// The windows a maximized window covers, collapsed into one tile.
        case hiddenStack(windows: [ManagedWindow])
        /// A group of windows, which the strip shows as a single entry.
        case group(id: Int, windows: [ManagedWindow])

        var id: String {
            switch self {
            case .badge: return "badge"
            case .emptySlot: return "empty-slot"
            case .hiddenStack: return "hidden-stack"
            case .group(let id, _): return "group-\(id)"
            case .window(let window): return "window-\(window.id)"
            }
        }

        var window: ManagedWindow? {
            if case .window(let window) = self { return window }
            return nil
        }
    }

    let elements: [Element]
    private let heights: [CGFloat]
    /// Offset from the top of the strip to the top edge of each element.
    private let tops: [CGFloat]
    /// Index into `elements` for each window, in queue order. Windows collapsed into the hidden
    /// stack all point at that one element.
    private let windowElements: [Int]

    let totalHeight: CGFloat

    /// Where the empty-workspace marker goes among the windows.
    enum SlotPlacement: Equatable {
        case before(CGWindowID)
        case end
    }

    /// - Parameters:
    ///   - collapsed: windows drawn as one stacked tile instead of a row each. The maximized
    ///     window is one of them: it sits at the front of the cascade, so the tile is the whole
    ///     thing — the window on top and everything it covers — in a single place on the strip.
    ///   - groups: windows that belong to a group, by group number, drawn as one entry each.
    init(windows: [ManagedWindow], prefs: Preferences, slot: SlotPlacement? = nil,
         collapsed: Set<CGWindowID> = [], groups: [CGWindowID: Int] = [:]) {
        var elements: [Element] = []
        if prefs.showSpaceBadge { elements.append(.badge) }
        var windowElements: [Int] = []
        var stackElement: Int?
        // Those in a group are in the group's tile, and one window on its own is no stack.
        let ungrouped = windows.filter { collapsed.contains($0.id) && groups[$0.id] == nil }
        let hidden = ungrouped.count > 1 ? ungrouped : []
        var groupElements: [Int: Int] = [:]
        for window in windows {
            // A window in a group is shown in that group, cascade or no cascade: the fullscreen
            // cascade for its windows belongs in the group's own strip.
            if let number = groups[window.id] {
                if let existing = groupElements[number] {
                    windowElements.append(existing)
                } else {
                    let members = windows.filter { groups[$0.id] == number }
                    groupElements[number] = elements.count
                    windowElements.append(elements.count)
                    elements.append(.group(id: number, windows: members))
                }
                continue
            }
            if collapsed.contains(window.id), !hidden.isEmpty {
                if stackElement == nil {
                    stackElement = elements.count
                    elements.append(.hiddenStack(windows: hidden))
                }
                windowElements.append(stackElement!)
            } else {
                windowElements.append(elements.count)
                elements.append(.window(window))
            }
        }
        switch slot {
        case .before(let id):
            let index = elements.firstIndex { $0.window?.id == id } ?? elements.count
            elements.insert(.emptySlot, at: index)
        case .end:
            elements.append(.emptySlot)
        case nil:
            break
        }

        let heights = elements.map { element -> CGFloat in
            switch element {
            // The badge is inset like a row, so the gap above it matches the gap beside it.
            case .badge: return StripMetrics.rowHeight(prefs: prefs)
            case .window: return StripMetrics.rowHeight(prefs: prefs)
            case .emptySlot: return StripMetrics.slotLength(prefs: prefs)
            // A group's tile is a row: its icons are stacked in place, not leaned out along the
            // strip. The cascade leans out by one step for each card behind the front one.
            case .group: return StripMetrics.rowHeight(prefs: prefs)
            case .hiddenStack(let windows): return StripMetrics.stackLength(prefs: prefs, cards: windows.count)
            }
        }

        var tops: [CGFloat] = []
        var cursor = StripMetrics.padding
        for height in heights {
            tops.append(cursor)
            cursor += height + StripMetrics.spacing
        }

        self.elements = elements
        self.heights = heights
        self.tops = tops
        // The empty slot shifts the elements after it, so the map is built against the final list.
        let slotIndex = elements.firstIndex { if case .emptySlot = $0 { return true } else { return false } }
        self.windowElements = windowElements.map { index in
            guard let slotIndex, index >= slotIndex else { return index }
            return index + 1
        }
        // The trailing spacing of the last element is not part of the content.
        totalHeight = elements.isEmpty
            ? StripMetrics.padding * 2
            : cursor - StripMetrics.spacing + StripMetrics.padding
    }

    var windowCount: Int { windowElements.count }

    /// Where the strip's content starts along its panel. A strip longer than its panel starts
    /// before it, by as much as its alignment leaves hanging over that end.
    static func start(inPanel length: CGFloat, content: CGFloat, leading: CGFloat, trailing: CGFloat,
                      fraction: CGFloat) -> CGFloat {
        leading + (length - leading - trailing - content) * fraction
    }

    /// The offset along the unscaled content that a point in the panel falls on. While aiming the
    /// strip is drawn grown about the end it is aligned to, so the point is taken back through that.
    func offset(atPanelPoint point: CGFloat, start: CGFloat, scale: CGFloat, fraction: CGFloat) -> CGFloat {
        guard scale > 0 else { return point - start }
        let anchor = totalHeight * fraction
        return anchor + (point - start - anchor) / scale
    }

    /// Windows drawn inside the hidden stack, in queue order.
    var hiddenWindows: [ManagedWindow] {
        for element in elements {
            if case .hiddenStack(let windows) = element { return windows }
        }
        return []
    }

    func topOffset(ofWindowAt index: Int) -> CGFloat {
        guard windowElements.indices.contains(index) else { return StripMetrics.padding }
        return tops[windowElements[index]]
    }

    func centreOffset(ofWindowAt index: Int) -> CGFloat {
        guard windowElements.indices.contains(index) else { return StripMetrics.padding }
        let element = windowElements[index]
        return tops[element] + heights[element] / 2
    }

    /// Where the given windows sit along the strip, merged into one stretch for each run of
    /// neighbouring entries. A group or the collapsed stack counts once, however many of its
    /// windows are in the list, and a run is as long as the entries it covers are drawn.
    func spans(ofWindowsAt positions: [Int]) -> [(start: CGFloat, length: CGFloat)] {
        let entries = Set(positions.compactMap { windowElements.indices.contains($0) ? windowElements[$0] : nil })
        var runs: [ClosedRange<Int>] = []
        for entry in entries.sorted() {
            if let last = runs.last, last.upperBound == entry - 1 {
                runs[runs.count - 1] = last.lowerBound...entry
            } else {
                runs.append(entry...entry)
            }
        }
        return runs.map { run in
            (tops[run.lowerBound], tops[run.upperBound] + heights[run.upperBound] - tops[run.lowerBound])
        }
    }

    /// The window whose band contains `offset`, measured from the top of the strip content. A point
    /// on the hidden stack answers with the first window inside it.
    func windowIndex(atOffsetFromTop offset: CGFloat) -> Int? {
        for (position, element) in windowElements.enumerated() {
            // The band includes the spacing below the row, so the gaps between icons stay live.
            let top = tops[element]
            let bottom = top + heights[element] + StripMetrics.spacing
            if offset >= top, offset < bottom { return position }
        }
        return nil
    }

    /// The row of a group's strip a point falls on, counted from the strip's start, doors and the
    /// back tile included. The group's strip fills its panel, drawn `scale` times its size.
    static func groupRow(atPanelPoint point: CGFloat, scale: CGFloat, prefs: Preferences) -> Int? {
        let offset = point / max(scale, 0.01) - StripMetrics.padding
        guard offset >= 0 else { return nil }
        return Int(offset / (StripMetrics.rowHeight(prefs: prefs) + StripMetrics.spacing))
    }

    /// Whether the point falls on the current-workspace badge at the head of the strip.
    func isBadge(atOffsetFromTop offset: CGFloat) -> Bool {
        for (index, element) in elements.enumerated() {
            guard case .badge = element else { continue }
            return offset >= tops[index] && offset < tops[index] + heights[index] + StripMetrics.spacing
        }
        return false
    }

    /// The group whose tile the point falls on.
    func group(atOffsetFromTop offset: CGFloat) -> Int? {
        for (index, element) in elements.enumerated() {
            guard case .group(let id, _) = element,
                  offset >= tops[index], offset < tops[index] + heights[index] + StripMetrics.spacing
            else { continue }
            return id
        }
        return nil
    }

    /// Whether the point falls on the tile the covered windows are collapsed into.
    func isHiddenStack(atOffsetFromTop offset: CGFloat) -> Bool {
        for (index, element) in elements.enumerated() {
            guard case .hiddenStack = element else { continue }
            return offset >= tops[index] && offset < tops[index] + heights[index] + StripMetrics.spacing
        }
        return false
    }

    /// Like `windowIndex(atOffsetFromTop:)`, but never misses: a point above or below every icon
    /// resolves to the first or last one. Dragging needs an answer for any position the cursor can
    /// reach, including well outside the strip.
    /// The place an icon carried by `offset` is dropped at.
    /// - Parameters:
    ///   - origin: where it is now.
    ///   - travel: how far the pointer itself has gone, where the strip has moved under it since.
    ///   - hasMoved: it has been carried at all. A press that has not is a click where it is.
    ///   - hasUnfolded: the fullscreen tile unfolded when the drag began, so its row has moved away from
    ///     under the pointer. Within half a row of the start it still counts as where it was.
    func dropIndex(start: CGFloat, offset: CGFloat, travel: CGFloat? = nil, origin: Int, hasUnfolded: Bool, hasMoved: Bool) -> Int? {
        guard hasMoved else { return origin }
        if hasUnfolded, windowElements.indices.contains(origin), abs(travel ?? offset) < heights[windowElements[origin]] / 2 {
            return origin
        }
        return nearestWindowIndex(toOffsetFromTop: start + offset)
    }

    func nearestWindowIndex(toOffsetFromTop offset: CGFloat) -> Int? {
        guard !windowElements.isEmpty else { return nil }
        if let hit = windowIndex(atOffsetFromTop: offset) { return hit }

        var best = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for position in windowElements.indices {
            let distance = abs(centreOffset(ofWindowAt: position) - offset)
            if distance < bestDistance {
                bestDistance = distance
                best = position
            }
        }
        return best
    }
}
