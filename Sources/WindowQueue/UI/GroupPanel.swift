import AppKit
import Combine
import SwiftUI

/// What the panel beside the strip is showing: the windows of one group.
final class GroupPanelState: ObservableObject {
    @Published var number = 0
    @Published var windows: [ManagedWindow] = []
    @Published var selectedID: CGWindowID?
    /// The group is only being peeked at from the pointer, not stepped into.
    @Published var isPeek = false
    /// Aiming mode's cursor and run, so the group's strip highlights them like the main one.
    @Published var aimingID: CGWindowID?
    @Published var aimedIDs: Set<CGWindowID> = []
    /// Windows a fullscreen window in this group is covering, folded into one tile here.
    @Published var coveredIDs: Set<CGWindowID> = []
    /// The fullscreen window, which is drawn as one thing with the tile of what it covers.
    @Published var maximizedID: CGWindowID?
    /// Aiming mode grows the strip; this one grows with it.
    @Published var scale: CGFloat = 1
    /// Which layout each window is held in, so a group's strip marks tiled windows as the main
    /// strip does, and whether the numbers are worth showing at all.
    @Published var tiledNumbers: [CGWindowID: Int] = [:]
    @Published var showsTiledNumbers = false
    /// Cycling is locked to this group; the strip wears a padlock.
    @Published var isLocked = false
    /// Standing in for the main strip, it leads with a way back to it where the workspace badge is.
    @Published var showsBack = false
    /// Doors out of the group, standing where the window before its first one and after its last
    /// one would be.
    @Published var showsForwardDoor = false
    @Published var showsBackwardDoor = false
    /// The next cycle step forwards or backwards from the selection leaves the group: its door
    /// lights up.
    @Published var exitsForward = false
    @Published var exitsBackward = false

    /// Rows ahead of the windows: the back tile, while standing in for the main strip, and the door
    /// a step back out of the group goes through.
    var leadingRows: Int { (showsBack ? 1 : 0) + (showsBackwardDoor ? 1 : 0) }
    /// Rows after the windows: the door a step on out of the group goes through.
    var trailingRows: Int { showsForwardDoor ? 1 : 0 }
}

/// The contents of a group, drawn as a second strip beside the first one: the same icons, the same
/// material, the same size — it reads as a continuation of the strip rather than a menu.
struct GroupPanelView: View {
    @ObservedObject var state: GroupPanelState
    @ObservedObject var store: PreferencesStore
    @ObservedObject var marks = WindowMarks.shared
    var pick: (ManagedWindow) -> Void
    var back: () -> Void = {}
    /// A window was dragged to another place among the group's windows (an index into
    /// `state.windows`).
    var move: (ManagedWindow, Int) -> Void = { _, _ in }
    /// Where the window being dragged would land if dropped now, nil once it is not carried.
    var dragTarget: (ManagedWindow?, Int) -> Void = { _, _ in }

    /// The window being carried along the strip, and how far it has come.
    @State private var draggingID: CGWindowID?
    @State private var dragOffset: CGFloat = 0

    private var prefs: Preferences { store.prefs }
    private var side: StripSide { prefs.stripSide }

    private var stack: AnyLayout {
        side.isVertical
            ? AnyLayout(VStackLayout(spacing: StripMetrics.spacing))
            : AnyLayout(HStackLayout(spacing: StripMetrics.spacing))
    }

    /// What the group's strip shows: its windows, with the ones a fullscreen window covers folded
    /// into a single cascade — the same thing the main strip does, in the place they live.
    private var entries: [Entry] {
        var out: [Entry] = []
        var covered: [ManagedWindow] = []
        for window in state.windows {
            // The maximized window rides at the front of the cascade: the window on top and the
            // windows under it are one thing, and take one place here.
            if state.coveredIDs.contains(window.id) || isFrontOfCascade(window) {
                covered.append(window)
            } else {
                out.append(.window(window))
            }
        }
        if !covered.isEmpty { out.append(.cascade(covered)) }
        return out
    }

    private enum Entry: Identifiable {
        case window(ManagedWindow)
        case cascade([ManagedWindow])

        var id: String {
            switch self {
            case .window(let window): return "w\(window.id)"
            case .cascade: return "cascade"
            }
        }
    }

    var body: some View {
        stack {
            if state.showsBack { backTile }
            if state.showsBackwardDoor { exitTile(forward: false) }
            ForEach(entries) { entry in
                switch entry {
                case .window(let window): row(for: window)
                case .cascade(let windows): cascade(windows)
                }
            }
            if state.showsForwardDoor { exitTile(forward: true) }
        }
        .padding(StripMetrics.padding)
        .frame(width: side.isVertical ? StripMetrics.thickness(prefs: prefs) : nil,
               height: side.isVertical ? nil : StripMetrics.thickness(prefs: prefs))
        // Behind the icons but above the panel's background, exactly as on the main strip.
        .background(alignment: side.isVertical ? .top : .leading) { aimedRunHighlight }
        .dockGlassBackground(cornerRadius: StripMetrics.corner(prefs: prefs),
                             opacity: prefs.stripOpacity,
                             border: state.isPeek ? nil : Color.accentColor.opacity(0.55),
                             borderWidth: state.isPeek ? 1 : 1.5)
        .overlay(alignment: .topTrailing) { if state.isLocked { lockMark } }
        // The gesture goes with the row, so nothing says that a drag is over when its window closes.
        .onChange(of: draggingID != nil && !rowWindows.contains { $0.id == draggingID }) { _, isGone in
            guard isGone else { return }
            draggingID = nil
            dragOffset = 0
            dragTarget(nil, 0)
        }
        // Grown from the screen edge, the way the main strip grows while aiming.
        .scaleEffect(state.scale, anchor: scaleAnchor)
        .animation(prefs.instantAiming && state.scale > 1
                   ? nil : prefs.animation(.aimingMode, .spring(response: 0.18, dampingFraction: 0.82)),
                   value: state.scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    /// The edge the strip is pinned to, which is where it grows from and sits against.
    private var alignment: Alignment {
        switch side {
        case .left: return .leading
        case .right: return .trailing
        case .top: return .top
        case .bottom: return .bottom
        }
    }

    private var scaleAnchor: UnitPoint {
        switch side {
        case .left: return .leading
        case .right: return .trailing
        case .top: return .top
        case .bottom: return .bottom
        }
    }

    /// The covered windows as one tile: the first few icons behind each other, and how many.
    private func cascade(_ windows: [ManagedWindow]) -> some View {
        let ordered = windows.filter { $0.id == state.maximizedID } + windows.filter { $0.id != state.maximizedID }
        let covered = max(ordered.count - 1, 0)
        let aimed = ordered.contains { isAimingRun ? state.aimedIDs.contains($0.id) : $0.id == state.aimingID }
        let selected = !aimed && !isAimingRun && ordered.contains { $0.id == state.selectedID }
        let highlight: Color? = aimed ? .orange : selected ? .accentColor : nil
        let peek = Array(ordered.prefix(StripMetrics.stackPeek))
        let middle = CGFloat(peek.count - 1) / 2
        return ZStack {
            ForEach(Array(peek.enumerated().reversed()), id: \.element.id) { depth, window in
                let back = CGFloat(depth)
                let lean = (back - middle) * StripMetrics.stackStep
                icon(for: window)
                    .frame(width: prefs.iconSize, height: prefs.iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: StripMetrics.iconCorner(prefs: prefs), style: .continuous))
                    .saturation(1 - back * 0.35)
                    .opacity(1 - back * 0.28)
                    .scaleEffect(1 - back * 0.1)
                    .offset(x: side.isVertical ? 0 : lean, y: side.isVertical ? lean : 0)
            }
        }
        .frame(width: prefs.iconSize, height: prefs.iconSize)
        .overlay(alignment: .bottomTrailing) {
            Text("+\(covered)")
                .font(.system(size: max(8, prefs.iconSize * 0.3), weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .background(Capsule().fill(Color.accentColor.opacity(0.95)))
                .offset(x: 3, y: 3)
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: StripMetrics.rowCorner(prefs: prefs), style: .continuous)
                .fill(highlight?.opacity(0.28) ?? .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StripMetrics.rowCorner(prefs: prefs), style: .continuous)
                .strokeBorder(highlight ?? .clear, lineWidth: aimed ? 2.5 : 1.5)
        )
        .help("\(covered) window\(covered == 1 ? "" : "s") behind the fullscreen one")
        // A click on the tile is a click on the card on top of it: the fullscreen window, the one
        // the tile shows and the one the user can see.
        .contentShape(Rectangle())
        .onPanelClick {
            if let front = ordered.first { pick(front) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ordered.first?.displayTitle ?? ""), \(covered) window\(covered == 1 ? "" : "s") behind it")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if let front = ordered.first { pick(front) } }
    }

    /// Back to the main strip, in the workspace badge's place and shape: in place of the strip, the
    /// group's strip would otherwise leave no way out but the keyboard.
    private var backTile: some View {
        Image(systemName: "arrow.uturn.backward")
            .font(.system(size: prefs.iconSize * 0.45, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: prefs.iconSize, height: prefs.iconSize)
            .background(
                RoundedRectangle(cornerRadius: StripMetrics.badgeCorner(prefs: prefs), style: .continuous)
                    .fill(Color.primary.opacity(0.12))
            )
            .padding(4)
            .contentShape(Rectangle())
            .help("Back to the strip")
            .onPanelClick { back() }
    }

    /// Tells that the cycle shortcuts go round this group only.
    private var lockMark: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: max(7, prefs.iconSize * 0.28), weight: .bold))
            .foregroundStyle(.white)
            .padding(3)
            .background(Circle().fill(Color.accentColor.opacity(0.95)))
            .padding(2)
            .help("Cycling is locked to this group")
    }

    /// The way out of the group past its end: a window's place holding an exit sign instead of an
    /// icon, lit when the next step goes through it. Clicked, it leaves the group as the back tile
    /// does, which is why the doors stand in for that tile.
    private func exitTile(forward: Bool) -> some View {
        let lit = forward ? state.exitsForward : state.exitsBackward
        return Image(systemName: "rectangle.portrait.and.arrow.forward")
            .font(.system(size: prefs.iconSize * 0.45, weight: .semibold))
            .foregroundStyle(lit ? Color.accentColor : Color.secondary.opacity(0.6))
            // Backwards along a horizontal strip leaves to the left, and the sign points there. On a
            // vertical strip it stays upright: turned, it reads as a share button.
            .scaleEffect(x: !forward && !side.isVertical ? -1 : 1)
            .frame(width: prefs.iconSize, height: prefs.iconSize)
            .background(
                RoundedRectangle(cornerRadius: StripMetrics.badgeCorner(prefs: prefs), style: .continuous)
                    .strokeBorder(lit ? Color.accentColor : Color.secondary.opacity(0.35),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            )
            .padding(4)
            .contentShape(Rectangle())
            .help(lit ? (forward ? "The next step leaves the group" : "The previous step leaves the group")
                  : (forward ? "Past the last window, cycling leaves the group"
                             : "Before the first window, cycling leaves the group"))
            .onPanelClick { back() }
    }

    /// Marks a window still held in a layout, exactly as the main strip marks one.
    private func tiledMark(_ number: Int) -> some View {
        let size = max(7, prefs.iconSize * 0.3)
        return HStack(spacing: 1) {
            Image(systemName: "square.grid.2x2.fill")
            if state.showsTiledNumbers { Text("\(number)") }
        }
        .font(.system(size: size, weight: .bold))
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 2)
        .padding(.vertical, 1)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .offset(x: -1, y: -1)
        .help("Tiled group \(number), moving a window frees it")
    }

    @ViewBuilder
    private func icon(for window: ManagedWindow) -> some View {
        if let image = window.icon {
            Image(nsImage: image).resizable().interpolation(.high)
        } else {
            RoundedRectangle(cornerRadius: StripMetrics.iconCorner(prefs: prefs))
                .fill(Color.secondary.opacity(0.3))
        }
    }

    /// Whether this window is the one the cascade is hiding windows behind.
    private func isFrontOfCascade(_ window: ManagedWindow) -> Bool {
        !state.coveredIDs.isEmpty && window.id == state.maximizedID
    }

    /// The windows that get a row of their own here: the covered ones share the cascade tile.
    private var rows: [ManagedWindow] {
        state.windows.filter { !state.coveredIDs.contains($0.id) && !isFrontOfCascade($0) }
    }

    /// Several windows are aimed at, which the group's strip shows as runs rather than a cursor.
    private var isAimingRun: Bool { state.aimedIDs.count > 1 }

    /// Positions of the aimed windows grouped into runs of neighbours, each drawn as one highlight.
    private var aimedRuns: [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        for (index, window) in rows.enumerated() where state.aimedIDs.contains(window.id) {
            if let last = out.last, last.upperBound == index - 1 {
                out[out.count - 1] = last.lowerBound...index
            } else {
                out.append(index...index)
            }
        }
        return out
    }

    /// One continuous highlight for each run of aimed windows, so a group's windows join up under
    /// the aim the way the main strip's do instead of each carrying its own box.
    @ViewBuilder
    private var aimedRunHighlight: some View {
        if isAimingRun {
            let thickness = StripMetrics.rowHeight(prefs: prefs)
            let step = thickness + StripMetrics.spacing
            ZStack(alignment: side.isVertical ? .top : .leading) {
                ForEach(aimedRuns, id: \.lowerBound) { run in
                    // The back tile and a backward exit, when shown, take rows ahead of the windows.
                    let start = StripMetrics.padding + CGFloat(run.lowerBound + state.leadingRows) * step
                    let length = CGFloat(run.count) * thickness + CGFloat(run.count - 1) * StripMetrics.spacing
                    RoundedRectangle(cornerRadius: StripMetrics.rowCorner(prefs: prefs), style: .continuous)
                        .fill(Color.orange.opacity(0.28))
                        .overlay(
                            RoundedRectangle(cornerRadius: StripMetrics.rowCorner(prefs: prefs), style: .continuous)
                                .strokeBorder(Color.orange, lineWidth: 2.5)
                        )
                        .frame(width: side.isVertical ? thickness : length,
                               height: side.isVertical ? length : thickness)
                        .offset(x: side.isVertical ? 0 : start, y: side.isVertical ? start : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side.isVertical ? .top : .leading)
            .animation(prefs.animation(.aimCursor, .spring(response: 0.16, dampingFraction: 0.87)), value: state.aimedIDs)
        }
    }

    private func row(for window: ManagedWindow) -> some View {
        // A run of several aimed windows is drawn as one highlight behind them all, so its rows
        // carry none of their own.
        let aimed = window.id == state.aimingID && !isAimingRun
        // The fullscreen window is highlighted together with its cascade, not as a row of its own.
        let selected = window.id == state.selectedID && !aimed && !isAimingRun
        let tint = marks.tint(for: window.id)
        // Selected in its own colour, if it has one, rather than ringed inside the selection.
        let highlight: Color? = aimed ? .orange : (selected ? (tint?.color ?? .accentColor) : nil)
        return icon(for: window)
            .frame(width: prefs.iconSize, height: prefs.iconSize)
            .windowLabel(window, prefs: prefs)
        // Above the row's fill, and kept under the aim's box, as on the main strip.
        .tintGlow(highlight == nil || aimed ? tint : nil, prefs: prefs, inset: aimed ? -4 : 1)
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: StripMetrics.rowCorner(prefs: prefs), style: .continuous)
                .fill(highlight?.opacity(0.28) ?? .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StripMetrics.rowCorner(prefs: prefs), style: .continuous)
                .strokeBorder(highlight ?? .clear,
                              lineWidth: window.id == state.aimingID ? 2.5 : 1.5)
        )
        .overlay(alignment: .topLeading) {
            if let number = state.tiledNumbers[window.id] { tiledMark(number) }
        }
        .contentShape(Rectangle())
        .help(window.displayTitle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.displayTitle)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { pick(window) }
        .offset(x: side.isVertical ? 0 : shift(of: window), y: side.isVertical ? shift(of: window) : 0)
        .animation(window.id == draggingID || draggingID == nil ? nil
                       : prefs.animation(.stripLayout, .easeOut(duration: 0.11)), value: dragRows?.target)
        .zIndex(window.id == draggingID ? 1 : 0)
        // The panel is never key, so a zero-distance drag is what registers a click in it. Moved
        // further, it carries the window to another place in the group. Measured in the window's
        // coordinates, since the row itself travels with the pointer.
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in dragChanged(window, by: along(value.translation)) }
            .onEnded { value in dragEnded(window, by: along(value.translation)) })
    }

    // MARK: - Dragging

    /// How far the pointer has to travel before a press counts as a drag, as on the main strip.
    private static let dragThreshold: CGFloat = 4

    private var step: CGFloat { StripMetrics.rowHeight(prefs: prefs) + StripMetrics.spacing }

    /// The windows drawn as rows of their own, in order. The cascade, when there is one, comes
    /// after them all and does not take part in dragging.
    private var rowWindows: [ManagedWindow] {
        entries.compactMap { entry in
            if case .window(let window) = entry { return window }
            return nil
        }
    }

    private func along(_ translation: CGSize) -> CGFloat {
        // Aiming draws the strip larger; the rows are measured, and moved, at their own size.
        (side.isVertical ? translation.height : translation.width) / max(state.scale, 0.1)
    }

    /// The rows the carried window started and would land at.
    private var dragRows: (origin: Int, target: Int)? {
        let rows = rowWindows
        guard let draggingID, let origin = rows.firstIndex(where: { $0.id == draggingID }) else { return nil }
        let target = min(max(origin + Int((dragOffset / step).rounded()), 0), rows.count - 1)
        return (origin, target)
    }

    /// How far a row is drawn from its place: the carried one follows the pointer, and those it
    /// passes step aside into the room it left.
    private func shift(of window: ManagedWindow) -> CGFloat {
        guard let rows = dragRows else { return 0 }
        if window.id == draggingID { return dragOffset }
        guard let index = rowWindows.firstIndex(where: { $0.id == window.id }) else { return 0 }
        if rows.origin < index, index <= rows.target { return -step }
        if rows.target <= index, index < rows.origin { return step }
        return 0
    }

    /// The place in `state.windows` the carried window would take.
    private func targetPlace() -> Int? {
        guard let rows = dragRows else { return nil }
        let landing = rowWindows[rows.target]
        return state.windows.firstIndex(where: { $0.id == landing.id })
    }

    private func dragChanged(_ window: ManagedWindow, by offset: CGFloat) {
        guard draggingID != nil || abs(offset) >= Self.dragThreshold else { return }
        draggingID = window.id
        // The icon stays with the pointer; only the ones stepping aside for it glide.
        dragOffset = offset
        if let place = targetPlace() { dragTarget(window, place) }
    }

    private func dragEnded(_ window: ManagedWindow, by offset: CGFloat) {
        guard draggingID == window.id else {
            pick(window)
            return
        }
        dragOffset = offset
        let place = targetPlace()
        draggingID = nil
        dragOffset = 0
        dragTarget(nil, 0)
        if let place { move(window, place) }
    }
}

/// Hosting view that reports the pointer, since the panel is never key and SwiftUI's own hover
/// tracking would never fire in it — the same reason the main strip has one of these.
private final class GroupHostingView: NSHostingView<GroupPanelView> {
    var onPointerMoved: ((NSPoint?) -> Void)?
    var onMiddleClick: ((NSPoint) -> Void)?

    private var tracking: NSTrackingArea?

    required init(rootView: GroupPanelView) {
        super.init(rootView: rootView)
    }

    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) {
        fatalError("unsupported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerMoved?(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        onPointerMoved?(nil)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
        onMiddleClick?(convert(event.locationInWindow, from: nil))
    }

    var onRightClick: ((NSPoint) -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        guard let onRightClick else { return super.rightMouseDown(with: event) }
        onRightClick(convert(event.locationInWindow, from: nil))
    }
}

/// Owns the panel that shows a group's windows beside the strip.
final class GroupPanelController {
    /// Where the group's strip goes on screen.
    enum Placement: Equatable {
        /// Carrying on from one end of the main strip, as the preferences place it.
        case beside
        /// In the main strip's own place, which steps aside meanwhile.
        case replacing
        /// Over the main strip, centred on the entry of the group with this member.
        case over(CGWindowID)
    }

    let state = GroupPanelState()
    private let store: PreferencesStore
    private var panel: OverlayPanel?
    private var hosting: GroupHostingView?
    private var hoveredID: CGWindowID?
    /// The panel is fading away; a show in the meantime catches it and brings it back.
    private var isHiding = false
    /// The frame the panel is on its way to. While an animation runs the live frame is somewhere in
    /// between, so comparing against that would restart the animation on every model change.
    private var targetFrame: NSRect?

    /// Screen rect of the strip's content and the edge it lives on, so the group's strip can carry
    /// on in the same line rather than sitting beside it.
    var stripFrameProvider: (() -> (frame: NSRect, side: StripSide)?)?
    /// A window in the panel was clicked.
    var onPick: ((ManagedWindow) -> Void)?
    /// The pointer came to rest on a window in the panel, or left it.
    var onHover: ((ManagedWindow?) -> Void)?
    /// The back tile was clicked: the user wants the main strip again.
    var onBack: (() -> Void)?
    /// A window was dragged to another place among the group's windows, given as an index into
    /// the windows shown.
    var onMove: ((ManagedWindow, Int) -> Void)?
    /// While a window is dragged along the panel: where it would land, nil when the drag is over.
    var onDragTarget: ((ManagedWindow?, Int) -> Void)?
    /// A window in the panel was middle-clicked, which closes it as it does in the strip.
    var onClose: ((ManagedWindow) -> Void)?
    /// A window's row was right-clicked: the window, and the view and point to open a menu at.
    var onContextMenu: ((ManagedWindow, NSView, NSPoint) -> Void)?

    init(store: PreferencesStore) {
        self.store = store
    }

    var isVisible: Bool { panel?.isVisible == true }
    private var placement: Placement = .beside

    /// Screen rect of a window's entry in the main strip, which the group's strip lies over when
    /// it is placed over its group.
    var entryFrameProvider: ((CGWindowID) -> NSRect?)?

    func show(number: Int, windows: [ManagedWindow], selected: CGWindowID?, peek: Bool,
              aimingID: CGWindowID? = nil, aimedIDs: Set<CGWindowID> = [],
              coveredIDs: Set<CGWindowID> = [], maximizedID: CGWindowID? = nil,
              tiledNumbers: [CGWindowID: Int] = [:], showsTiledNumbers: Bool = false,
              locked: Bool = false, exits: (forward: Bool, backward: Bool) = (false, false),
              doors: (forward: Bool, backward: Bool) = (false, false),
              aiming: Bool = false, placement: Placement = .beside) {
        guard windows.count > 1 else {
            hide()
            return
        }
        state.number = number
        state.windows = windows
        state.selectedID = selected
        state.isPeek = peek
        state.aimingID = aimingID
        state.aimedIDs = aimedIDs
        state.coveredIDs = coveredIDs
        state.maximizedID = maximizedID
        if let hoveredID, !windows.contains(where: { $0.id == hoveredID }) { clearHover() }
        state.tiledNumbers = tiledNumbers
        state.showsTiledNumbers = showsTiledNumbers
        state.isLocked = locked
        state.exitsForward = exits.forward
        state.exitsBackward = exits.backward
        state.showsForwardDoor = doors.forward
        state.showsBackwardDoor = doors.backward
        // Doors kept at both ends are a way out already, so the back tile gives way to them. Doors
        // that come and go with the selection would take the way back with them.
        state.showsBack = placement == .replacing
            && !(store.prefs.groupExitDoors == .always && (doors.forward || doors.backward))
        state.scale = aiming ? max(1, store.prefs.aimingScale) : 1
        let moved = panel?.isVisible == true && self.placement != placement
        self.placement = placement

        var view = GroupPanelView(state: state, store: store) { [weak self] window in
            self?.onPick?(window)
        }
        view.back = { [weak self] in self?.onBack?() }
        view.move = { [weak self] window, place in self?.onMove?(window, place) }
        view.dragTarget = { [weak self] window, place in self?.onDragTarget?(window, place) }
        let hosting = self.hosting ?? GroupHostingView(rootView: view)
        hosting.rootView = view
        if self.hosting == nil {
            hosting.onPointerMoved = { [weak self] point in self?.pointerMoved(to: point) }
            hosting.onMiddleClick = { [weak self] point in
                guard let self, let window = self.window(at: point) else { return }
                self.onClose?(window)
            }
            hosting.onRightClick = { [weak self, weak hosting] point in
                guard let self, let hosting, let window = self.window(at: point) else { return }
                self.onContextMenu?(window, hosting, point)
            }
        }
        self.hosting = hosting

        let panel = self.panel ?? {
            let panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: hosting.fittingSize))
            panel.acceptsMouseMovedEvents = true
            panel.contentView = hosting
            return panel
        }()
        self.panel = panel
        // Room for the grown strip: the panel cannot resize mid-animation without clipping it.
        // The size is worked out from the rows rather than read off the hosting view: SwiftUI lays
        // the new contents out on a later turn, so `fittingSize` here still describes the old ones
        // and the panel would keep the wrong size and place until the next change.
        let scale = max(1, store.prefs.aimingScale)
        let thickness = StripMetrics.thickness(prefs: store.prefs)
        let along = contentLength(rows: rowCount(of: windows, covered: coveredIDs, maximized: state.maximizedID) + leadingRows
                                  + state.trailingRows)
        let size = store.prefs.stripSide.isVertical
            ? NSSize(width: thickness * scale, height: along * state.scale)
            : NSSize(width: along * state.scale, height: thickness * scale)
        let target = NSRect(origin: origin(for: size), size: size)

        if panel.isVisible, moved, !isHiding {
            // Stepping in or out of a group it only peeked at moves the strip between the main
            // strip's side and its place: a jump there would read as a different strip.
            targetFrame = target
            NSAnimationContext.runAnimationGroup { context in
                context.duration = store.prefs.duration(.groupStrip, StripMetrics.layoutDuration)
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(target, display: true)
            }
            return
        }
        if panel.isVisible {
            // A fade on the way out was under way, or the group changed size: either way the panel
            // travels to its new place rather than jumping there, in step with the main strip.
            isHiding = false
            guard targetFrame != target || panel.alphaValue < 1 else { return }
            targetFrame = target
            NSAnimationContext.runAnimationGroup { context in
                context.duration = store.prefs.duration(.groupStrip, StripMetrics.layoutDuration)
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
            return
        }

        // Opening: the strip unfolds out of the end of the main one, so the two read as one bar
        // growing rather than a second one appearing on top of the windows.
        isHiding = false
        targetFrame = target
        panel.alphaValue = 0
        panel.setFrame(folded(target), display: false)
        panel.orderFrontRegardless()
        OverlaySpace.shared.adopt(panel)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = store.prefs.duration(.groupStrip, StripMetrics.layoutDuration)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    /// The panel as it starts and ends its life: folded away against the main strip.
    private func folded(_ target: NSRect) -> NSRect {
        let share: CGFloat = 0.25
        guard placement == .beside else {
            // Not carrying on from the strip, it grows out of its own middle: out of the group's
            // entry, or out of the strip it replaces.
            let vertical = store.prefs.stripSide.isVertical
            let along = (vertical ? target.height : target.width) * share
            return vertical
                ? NSRect(x: target.minX, y: target.midY - along / 2, width: target.width, height: along)
                : NSRect(x: target.midX - along / 2, y: target.minY, width: along, height: target.height)
        }
        if store.prefs.stripSide.isVertical {
            let height = target.height * share
            // Aligned to the end, the group's strip sits above the main one and folds downwards.
            let y = isBeforeStrip ? target.minY : target.maxY - height
            return NSRect(x: target.minX, y: y, width: target.width, height: height)
        }
        let width = target.width * share
        let x = isBeforeStrip ? target.maxX - width : target.minX
        return NSRect(x: x, y: target.minY, width: width, height: target.height)
    }

    /// The group's strip goes in front of the main one, as the preferences place it.
    private var isBeforeStrip: Bool { store.prefs.groupStripIsBefore }

    func hide() {
        guard let panel, panel.isVisible, !isHiding else {
            clearHover()
            state.windows = []
            return
        }
        isHiding = true
        clearHover()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = store.prefs.duration(.groupStrip, StripMetrics.layoutDuration * 0.6)
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(folded(panel.frame), display: true)
        } completionHandler: { [weak self] in
            guard let self, self.isHiding else { return }
            self.isHiding = false
            self.targetFrame = nil
            panel.orderOut(nil)
            panel.alphaValue = 1
            self.state.windows = []
        }
    }

    private func clearHover() {
        guard hoveredID != nil else { return }
        hoveredID = nil
        guard state.aimingID == nil else { return }
        onHover?(nil)
    }

    /// Names the window under the pointer, the way hovering the main strip does.
    private func pointerMoved(to point: NSPoint?) {
        // The popup names what is aimed at meanwhile.
        guard state.aimingID == nil else { return hoveredID = nil }
        let hovered = point.flatMap { window(at: $0) }
        guard hovered?.id != hoveredID else { return }
        hoveredID = hovered?.id
        onHover?(hovered)
    }

    /// The window whose row a point in the panel falls on.
    private func window(at point: NSPoint) -> ManagedWindow? {
        guard let hosting else { return nil }
        let prefs = store.prefs
        let along: CGFloat
        if prefs.stripSide.isVertical {
            along = hosting.isFlipped ? point.y : hosting.bounds.height - point.y
        } else {
            along = point.x
        }
        guard let row = StripLayout.groupRow(atPanelPoint: along, scale: state.scale, prefs: prefs) else { return nil }
        let index = row - leadingRows
        // Windows folded into the cascade are not rows of their own.
        // The fullscreen window shares the cascade's tile, so it is not a row of its own either.
        let folded = state.coveredIDs.isEmpty ? [] : state.coveredIDs.union([state.maximizedID].compactMap { $0 })
        let rows = state.windows.filter { !folded.contains($0.id) }
        // The cascade comes after them and stands for the window in front of it.
        if index == rows.count, !folded.isEmpty, let front = state.windows.first(where: { $0.id == state.maximizedID }) { return front }
        return rows.indices.contains(index) ? rows[index] : nil
    }

    /// How much room the group's strip takes along the strip's own direction, gap included, so the
    /// main strip can make space for it and the pair can be centred as one.
    /// - Parameter aiming: while aiming the strip is drawn larger, and takes more room with it.
    /// - Parameter doors: the exit doors shown at either end, which take a window's room each.
    /// - Parameter maximized: the fullscreen window, which shares a tile with those it covers.
    func length(for windows: [ManagedWindow], covered: Set<CGWindowID> = [], maximized: CGWindowID? = nil, aiming: Bool = false,
                doors: (forward: Bool, backward: Bool) = (false, false)) -> CGFloat {
        guard windows.count > 1 else { return 0 }
        let extra = (doors.forward ? 1 : 0) + (doors.backward ? 1 : 0)
        let content = contentLength(rows: rowCount(of: windows, covered: covered, maximized: maximized) + extra)
        return content * (aiming ? max(1, store.prefs.aimingScale) : 1) + Self.gap
    }

    /// Whether a group's strip has a place now. The main strip steps aside over macOS fullscreen, and
    /// this one would be left alone in the middle of it.
    static func belongsOnScreen(hasStrip: Bool, isStripOff: Bool, isAiming: Bool) -> Bool {
        hasStrip || isStripOff || isAiming
    }

    /// The start of something that long, kept between two edges. Too long for them, it keeps its start.
    static func within(_ start: CGFloat, length: CGFloat, from low: CGFloat, to high: CGFloat) -> CGFloat {
        max(min(start, high - length), low)
    }

    private var leadingRows: Int { state.leadingRows }

    /// Rows the group's strip draws: covered windows share the cascade tile, so they count as one.
    private func rowCount(of windows: [ManagedWindow], covered: Set<CGWindowID>, maximized: CGWindowID?) -> Int {
        // Covered windows and the fullscreen window in front of them share one tile.
        var folded = covered
        if !covered.isEmpty, let maximized { folded.insert(maximized) }
        let hidden = windows.count { folded.contains($0.id) }
        return windows.count - hidden + (hidden > 0 ? 1 : 0)
    }

    /// How long that many rows are, padding included, before aiming scales them.
    private func contentLength(rows: Int) -> CGFloat {
        let count = CGFloat(rows)
        return StripMetrics.padding * 2 + count * StripMetrics.rowHeight(prefs: store.prefs)
            + max(0, count - 1) * StripMetrics.spacing
    }

    /// Screen rect of one window's row in the group's strip, so the name popup points at the icon
    /// the user is actually looking at rather than at the group's entry in the main strip.
    func rowFrame(for id: CGWindowID) -> (frame: NSRect, side: StripSide)? {
        // The fullscreen window shares the cascade's tile, so it is not a row of its own either.
        let folded = state.coveredIDs.isEmpty ? [] : state.coveredIDs.union([state.maximizedID].compactMap { $0 })
        let rows = state.windows.filter { !folded.contains($0.id) }
        guard let panel, panel.isVisible,
              // The cascade comes after the rows.
              let index = rows.firstIndex(where: { $0.id == id })
                ?? (state.windows.contains { $0.id == id } ? rows.count : nil)
        else { return nil }
        let prefs = store.prefs
        // While the aim is in here the strip is drawn scaled, and it fills the panel along its own
        // direction, so the rows scale with it.
        let scale = state.scale
        let row = StripMetrics.rowHeight(prefs: prefs) * scale
        let offset = (StripMetrics.padding + CGFloat(index + leadingRows)
                      * (StripMetrics.rowHeight(prefs: prefs) + StripMetrics.spacing)) * scale
        let thickness = StripMetrics.thickness(prefs: prefs) * scale
        let frame = panel.frame
        switch prefs.stripSide {
        case .left:
            return (NSRect(x: frame.minX, y: frame.maxY - offset - row, width: thickness, height: row), .left)
        case .right:
            return (NSRect(x: frame.maxX - thickness, y: frame.maxY - offset - row,
                           width: thickness, height: row), .right)
        case .top:
            return (NSRect(x: frame.minX + offset, y: frame.maxY - thickness, width: row, height: thickness), .top)
        case .bottom:
            return (NSRect(x: frame.minX + offset, y: frame.minY, width: row, height: thickness), .bottom)
        }
    }

    /// Room left between the two strips.
    static let gap: CGFloat = 8

    /// Carries on where the strip ends, in the same line and the same lane: below it on a side
    /// strip, after it on a top or bottom one. There is room there, and a bar hanging off the side
    /// of the strip would cover the windows instead.
    private func origin(for size: NSSize) -> NSPoint {
        let gap = Self.gap
        // Before or after the strip, as the preferences place it. Either way the two read as one
        // strip broken by a gap.
        let before = isBeforeStrip
        guard let strip = stripFrameProvider?() else {
            let visible = NSScreen.main?.visibleFrame ?? .zero
            return NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
        }
        let screen = NSScreen.screens.first { $0.frame.intersects(strip.frame) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let vertical = strip.side.isVertical
        // Across the strip, pinned to the same screen edge as the main strip.
        let across: CGFloat
        switch strip.side {
        case .left: across = strip.frame.minX
        case .right: across = strip.frame.maxX - size.width
        case .top: across = strip.frame.maxY - size.height
        case .bottom: across = strip.frame.minY
        }

        // Along the strip: the start of the span, in screen coordinates (bottom for a side strip).
        var start: CGFloat?
        switch placement {
        case .beside:
            break
        case .replacing:
            // In the main strip's place, keeping its alignment: from the same end, or around the
            // same middle. A side strip's start is its top, which is the frame's max Y.
            let length = vertical ? size.height : size.width
            let (low, high) = vertical ? (strip.frame.minY, strip.frame.maxY) : (strip.frame.minX, strip.frame.maxX)
            let fromHigh = vertical ? store.prefs.stripAlignment == .start : store.prefs.stripAlignment == .end
            switch store.prefs.stripAlignment {
            case .center: start = (low + high) / 2 - length / 2
            default: start = fromHigh ? high - length : low
            }
        case .over(let id):
            // Centred on the group's entry, so it reads as the entry opening up.
            let entry = entryFrameProvider?(id) ?? strip.frame
            start = vertical ? entry.midY - size.height / 2 : entry.midX - size.width / 2
        }
        if let start {
            return vertical
                ? NSPoint(x: across, y: min(max(start, visible.minY), visible.maxY - size.height))
                : NSPoint(x: Self.within(start, length: size.width, from: visible.minX, to: visible.maxX), y: across)
        }

        // The panel carries spare room for aiming to grow into, and the strip inside it sits against
        // the screen edge; line that edge up with the main strip's rather than the panel's middle,
        // or the group's strip stands off the edge by half the spare room.
        switch strip.side {
        case .left, .right:
            let x = strip.side == .left ? strip.frame.minX : strip.frame.maxX - size.width
            // "After" the strip runs downwards, the way the queue does.
            let after = strip.frame.minY - gap - size.height
            let ahead = strip.frame.maxY + gap
            var y = before ? ahead : after
            if y < visible.minY || y + size.height > visible.maxY { y = before ? after : ahead }
            return NSPoint(x: x, y: min(max(y, visible.minY), visible.maxY - size.height))
        case .top, .bottom:
            let y = strip.side == .bottom ? strip.frame.minY : strip.frame.maxY - size.height
            let after = strip.frame.maxX + gap
            let ahead = strip.frame.minX - gap - size.width
            var x = before ? ahead : after
            if x < visible.minX || x + size.width > visible.maxX { x = before ? after : ahead }
            return NSPoint(x: Self.within(x, length: size.width, from: visible.minX, to: visible.maxX), y: y)
        }
    }
}
