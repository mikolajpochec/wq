import AppKit
import Combine

/// The ordered window queue.
///
/// Order is stable: new windows are appended, and cycling never reorders. Only the explicit
/// move operations change the order. Scope filtering is a view over the same array, so the
/// manual order survives workspace switches.
final class WindowQueueModel: ObservableObject {
    @Published private(set) var windows: [ManagedWindow] = []
    @Published var selectedID: CGWindowID?
    /// The window aiming mode is pointing at. Nil whenever the mode is off. Aiming deliberately
    /// does not touch `selectedID`: nothing is focused until the user confirms.
    @Published var aimingID: CGWindowID? {
        didSet { noteChosenAim() }
    }
    /// Where a multi-window aim started; the aimed windows run from here to `aimingID`.
    @Published var aimAnchorID: CGWindowID? {
        didSet { noteChosenAim() }
    }
    /// Windows picked one by one with Shift-click, aimed at alongside the run. Need not be next to
    /// each other.
    @Published var aimPinnedIDs: Set<CGWindowID> = [] {
        didSet { noteChosenAim() }
    }
    /// The group the aim has stepped into, whose windows it then walks one by one. Outside one, a
    /// group is a single place in the strip and aiming at it aims at all of its windows.
    @Published private(set) var aimInsideGroupID: Int?
    @Published var scope: QueueScope = .global {
        didSet { seatAim() }
    }
    /// The monitor scope also keeps to the desktop each monitor has on show.
    @Published var monitorScopeByWorkspace = false {
        didSet { seatAim() }
    }
    /// Keeps the queue grouped by workspace as windows come and go.
    @Published var autoSortByWorkspace = true
    /// Cycling and the aim come round from one end of the queue to the other; off, they stop there.
    var wrapsAround = true
    @Published var currentSpaceID: UInt64? {
        didSet {
            guard currentSpaceID != oldValue else { return }
            // There, or somewhere else after all.
            if headedSpaceID != nil { headedSpaceID = nil }
            // The marker belongs to one workspace; leaving it takes the marker away, and arriving
            // on another empty one puts it back there.
            updateEmptySlot(clearingSelection: true)
            seatAim()
        }
    }

    /// The user is on a workspace with no windows left: nothing is selected, and the strip marks
    /// the place in the queue where that workspace's windows would be.
    struct EmptySlot: Equatable {
        let spaceID: UInt64
        /// The window the marker sits in front of, or nil for the end of the queue.
        let beforeID: CGWindowID?
    }

    @Published private(set) var emptySlot: EmptySlot?
    /// The window that has just taken the marker's place, so the strip can animate it in there.
    @Published private(set) var slotFilledID: CGWindowID?
    @Published var currentSpaceIndex: Int?
    /// The display the strip is on is showing a fullscreen window.
    @Published var currentSpaceIsFullscreen = false

    /// One connected display, for the monitor scope.
    struct Monitor: Equatable {
        let id: CGDirectDisplayID
        /// In WindowServer coordinates (origin top-left of the primary display), like window frames.
        let frame: CGRect
        /// Its own desktops, when displays have separate Spaces; empty otherwise.
        let spaceIDs: Set<UInt64>
        /// The desktop it has on show, when displays have separate Spaces.
        var shownSpaceID: UInt64? = nil
    }

    /// Connected displays, numbered left to right.
    @Published var monitors: [Monitor] = [] {
        didSet {
            if let headedSpaceID, isShown(headedSpaceID) { self.headedSpaceID = nil }
        }
    }
    /// The display being worked on: the one with the keyboard focus.
    @Published var currentMonitorID: CGDirectDisplayID? {
        didSet { seatAim() }
    }
    /// The one of them WindowQueue has just gone to, while macOS still counts another screen as the main one.
    @Published var heldMonitorID: CGDirectDisplayID?
    /// Multi-monitor mode: every monitor's strip shows its own queue — the scope applied to that
    /// monitor — while keyboard cycling works on the one being worked on.
    @Published var queuePerMonitor = false
    /// The monitor whose queue `visibleWindows` is, while a strip on another one is being handled.
    private var monitorOverride: CGDirectDisplayID?
    /// `visibleWindows` is what a strip shows, or what is aimed at, which can be ahead of the workspace on show.
    private var isForStrip = false
    /// Desktop ids in Mission Control order, so a window can be labelled with its workspace number.
    @Published var spaceOrder: [UInt64] = [] {
        didSet {
            guard spaceOrder != oldValue else { return }
            // Desktops reordered in Mission Control reorder the workspaces the queue is grouped by.
            if autoSortByWorkspace { sortByWorkspace() }
            updateEmptySlot()
            seatAim()
        }
    }

    /// The window filling its workspace, which the queue puts first there and cycling sticks to.
    @Published private(set) var maximizedID: CGWindowID?
    /// Where that window sat in the queue before, to put it back: its neighbours rather than an
    /// index, which windows opening, closing or being moved meanwhile would make point elsewhere.
    private var placeBeforeMaximize: (after: CGWindowID?, before: CGWindowID?)?

    /// A set of windows laid out together and still holding that layout. The arrangement follows
    /// the queue: reorder them and they are laid out again that way.
    struct TiledGroup: Identifiable, Equatable {
        /// Small number shown in the strip, so several groups can be told apart.
        let id: Int
        var ids: [CGWindowID]
        var layout: String
    }

    @Published private(set) var tiledGroups: [TiledGroup] = []

    /// Fires whenever the selection changes in a way that should be announced to the user.
    let announcement = PassthroughSubject<ManagedWindow, Never>()

    /// Called when the user reorders the queue by hand. Automatic sorting gives way to a manual
    /// arrangement rather than undoing it a moment later; the sort shortcut turns it back on.
    var onManualReorder: (() -> Void)?

    // MARK: - Ahead of a switch

    /// The workspace a switch asked for goes to, until it is on show. The strip and the aim are ahead: what
    /// a shortcut acts on is still what is on show.
    @Published private(set) var headedSpaceID: UInt64?

    /// The window that will be selected there.
    private var headedSelectionID: CGWindowID?

    /// The user has asked for another workspace. One on show already needs no waiting for.
    func head(for space: UInt64, frontToBack: @autoclosure () -> [CGWindowID] = []) {
        let isAhead = spaceOrder.contains(space) && !isShown(space)
        // Settled first, as setting the other draws the strip.
        headedSelectionID = isAhead ? windowInUse(on: space, frontToBack: frontToBack())?.id : nil
        let headed = isAhead ? space : nil
        guard headedSpaceID != headed else { return }
        headedSpaceID = headed
        if aimingID != nil { seatAim() }
    }

    /// It has taken too long, and may not happen at all.
    func endHeading(for space: UInt64) {
        guard headedSpaceID == space else { return }
        headedSpaceID = nil
        if aimingID != nil { seatAim() }
    }

    private func isShown(_ space: UInt64) -> Bool {
        space == currentSpaceID || monitors.contains { $0.shownSpaceID == space }
    }

    /// The same, for the strip of a monitor. With desktops of its own, only that monitor's strip is ahead.
    private func headedSpace(onMonitor monitor: CGDirectDisplayID?) -> UInt64? {
        guard let headedSpaceID else { return nil }
        guard queuePerMonitor, let monitor = monitor ?? currentMonitorID,
              let owner = monitors.first(where: { $0.spaceIDs.contains(headedSpaceID) }) else { return headedSpaceID }
        return owner.id == monitor ? headedSpaceID : nil
    }

    /// On the way to another workspace, its windows are the ones to aim at.
    var isNothingToAimAt: Bool { onMonitor(currentMonitorID) { visibleWindows.isEmpty } }

    /// The window the strip marks.
    var stripSelectedID: CGWindowID? {
        headedSpaceID != nil ? headedSelectionID : selectedID
    }

    /// The number of the workspace being gone to, on the strip of its monitor.
    func headedWorkspaceNumber(onMonitor monitor: CGDirectDisplayID?) -> Int? {
        guard let headedSpaceID else { return nil }
        if let monitor, let owner = monitors.first(where: { $0.spaceIDs.contains(headedSpaceID) }), owner.id != monitor { return nil }
        return spaceOrder.firstIndex(of: headedSpaceID).map { $0 + 1 }
    }

    // MARK: - Visible slice

    var visibleWindows: [ManagedWindow] {
        visibleIndices.map { windows[$0] }
    }

    /// The display a window is on: the one owning its desktop, else the one holding most of it.
    func monitorID(of window: ManagedWindow) -> CGDirectDisplayID? {
        if let space = window.spaceID, let owner = monitors.first(where: { $0.spaceIDs.contains(space) }) {
            return owner.id
        }
        guard let frame = window.frame else { return nil }
        let best = monitors.max { lhs, rhs in
            Self.area(lhs.frame.intersection(frame)) < Self.area(rhs.frame.intersection(frame))
        }
        return best.flatMap { Self.area($0.frame.intersection(frame)) > 0 ? $0.id : nil }
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    /// Runs `body` with the queue as the strip on `monitor` shows it: in multi-monitor mode each
    /// monitor has its own, and a drag on a strip reorders that one.
    func onMonitor<T>(_ monitor: CGDirectDisplayID?, _ body: () -> T) -> T {
        let wasForStrip = isForStrip
        isForStrip = true
        defer { isForStrip = wasForStrip }
        guard queuePerMonitor, let monitor, monitor != currentMonitorID else { return body() }
        let previous = monitorOverride
        monitorOverride = monitor
        defer {
            monitorOverride = previous
            if previous == nil, isSeatDue { seatAim() }
        }
        return body()
    }

    /// What the wheel or a click on the badge of a strip has to do before it acts.
    enum StripVisit: Equatable {
        /// That strip shows the queue being worked on.
        case stay
        /// It has a queue of its own, so its monitor becomes the one worked on.
        case go(CGDirectDisplayID)
        /// It is another monitor's and has no windows to act on.
        case nothing
    }

    func visit(stripOn monitor: CGDirectDisplayID?) -> StripVisit {
        guard queuePerMonitor, scope != .global, monitors.count > 1, let monitor else { return .stay }
        guard monitor == currentMonitorID || !stripWindows(onMonitor: monitor).isEmpty else { return .nothing }
        return .go(monitor)
    }

    /// Records that windows were just put on another monitor, ahead of the next reading of them.
    func noteMoved(_ ids: [CGWindowID], toMonitor monitor: CGDirectDisplayID) {
        guard let target = monitors.first(where: { $0.id == monitor }) else { return }
        if let space = target.shownSpaceID, target.spaceIDs.contains(space) {
            let strangers = windows.filter { ids.contains($0.id) && !($0.spaceID.map(target.spaceIDs.contains) ?? false) }
            updateSpaces(Dictionary(strangers.map { ($0.id, space) }, uniquingKeysWith: { first, _ in first }))
        } else if target.spaceIDs.isEmpty {
            // Without desktops of its own, a monitor's windows are told by their frames.
            var updated = windows
            for index in updated.indices where ids.contains(updated[index].id) { updated[index].frame = target.frame }
            if updated != windows { windows = updated }
        }
    }

    /// The windows the strip on a monitor shows.
    func stripWindows(onMonitor monitor: CGDirectDisplayID?) -> [ManagedWindow] {
        onMonitor(monitor) { visibleWindows }
    }

    /// The empty workspace's marker belongs on the strip of the monitor being worked on.
    func slotPlacement(onMonitor monitor: CGDirectDisplayID?) -> StripLayout.SlotPlacement? {
        if let space = headedSpace(onMonitor: monitor) {
            guard !windows.contains(where: { $0.spaceID == space && !$0.isMinimized }) else { return nil }
            return place(ofSlotBefore: slotAnchor(for: space), among: stripWindows(onMonitor: monitor))
        }
        guard !queuePerMonitor || monitor == nil || monitor == currentMonitorID else { return nil }
        return slotPlacement
    }

    /// Indices into `windows` of the entries the current scope exposes.
    private var visibleIndices: [Int] {
        let viewed = monitorOverride ?? currentMonitorID
        let isCurrent = monitorOverride == nil
        // Another monitor's strip shows the desktop that monitor has on show.
        let headed = isForStrip || aimingID != nil ? headedSpace(onMonitor: viewed) : nil
        let shown = headed ?? (isCurrent ? currentSpaceID
            : monitors.first { $0.id == viewed }?.shownSpaceID ?? currentSpaceID)
        if scope == .monitor {
            var indices = Array(windows.indices)
            if monitors.count > 1, let viewed {
                // A window whose display cannot be told (minimized, nothing read yet) stays in the
                // queue of the monitor being worked on.
                indices = indices.filter { monitorID(of: windows[$0]).map { $0 == viewed } ?? isCurrent }
            }
            guard monitorScopeByWorkspace, let current = shown else { return indices }
            return keepingToSpace(current, indices)
        }
        guard scope == .currentSpace, let current = shown else {
            return Array(windows.indices)
        }
        return keepingToSpace(current, Array(windows.indices))
    }

    /// The indices whose window is on `space`.
    private func keepingToSpace(_ space: UInt64, _ indices: [Int]) -> [Int] {
        let filtered = indices.filter { windows[$0].spaceID == space }
        // A workspace we cannot resolve — a fullscreen space, or one not read yet — should not blank
        // the strip out entirely. A desktop that is simply empty shows nothing but its empty slot.
        guard filtered.isEmpty, !spaceOrder.contains(space) else { return filtered }
        return indices
    }

    var aimedWindow: ManagedWindow? {
        guard let aimingID else { return nil }
        return windows.first { $0.id == aimingID }
    }

    /// Starts aiming at whatever is selected, so the first step moves from where the user is.
    @discardableResult
    func beginAiming() -> ManagedWindow? {
        let wasForStrip = isForStrip
        isForStrip = true
        defer { isForStrip = wasForStrip }
        aimAnchorID = nil
        aimPinnedIDs = []
        lastAimStep = 1
        // Started from inside a group, aiming starts there too: the windows to choose between are
        // the ones on show, not the queue the group is folded into.
        let start = stripSelectedID
        aimInsideGroupID = start.flatMap { group(of: $0)?.id }
        if aimableWindows.isEmpty { aimInsideGroupID = nil }
        let aimable = aimableWindows
        let selected = [start, selectedID].lazy.compactMap { $0 }.first { id in aimable.contains { $0.id == id } }
        aimingID = selected ?? aimable.first?.id
        closeGroupLeftOpen()
        return aimedWindow
    }

    /// Takes in changes of what is on show that belong together.
    func changeView(_ changes: () -> Void) {
        // One change can be part of a larger one.
        let isPart = isChangingView
        isChangingView = true
        changes()
        isChangingView = isPart
        seatAim()
    }

    /// In between such changes there can be nothing on show, which is no reason to end an aim.
    private var isChangingView = false

    /// What the user has aimed at. The queue and the view change under an aim, and a run would then
    /// cover other windows than it did.
    private var chosenAim: Set<CGWindowID> = []
    /// The queue as it was before windows went, to tell which are near one that has gone.
    private var orderBefore: [CGWindowID] = []
    private var isSeatingAim = false
    /// The queue changed while that of another monitor was in view, which the aim is not on.
    private var isSeatDue = false

    private func noteChosenAim() {
        guard !isSeatingAim else { return }
        chosenAim = aimedIDs
    }

    /// Puts the aim back on what was aimed at, after windows closed, opened, moved or left the view.
    /// Nothing joins it, since the next key may close it all. A group is one place on the strip, and
    /// a window that opens in one aimed at whole does belong to it. Only when nothing of it is left
    /// does the aim go to another window, and with none on show it ends.
    private func seatAim() {
        guard !isChangingView, !isSeatingAim else { return }
        isSeatDue = monitorOverride != nil
        guard !isSeatDue else { return }
        // With nothing left to aim at, what was picked goes too.
        guard let aim = aimingID else { return endAiming() }
        isSeatingAim = true
        defer {
            isSeatingAim = false
            chosenAim = aimedIDs
            // The aim may have left the group it was in.
            closeGroupLeftOpen()
        }
        if aimableWindows.isEmpty { aimInsideGroupID = nil }
        let stops = aimableWindows.map(\.id)
        guard !stops.isEmpty else {
            isSeatingAim = false
            return endAiming()
        }

        let entries = aimEntries.map { Set($0.map(\.id)) }
        let left = entries.indices.filter { !entries[$0].isDisjoint(with: chosenAim) }
        let kept = left.reduce(into: Set<CGWindowID>()) { $0.formUnion(entries[$1]) }
        let now = aimedIDs
        if !now.isEmpty, now.isSubset(of: kept), kept.intersection(chosenAim).isSubset(of: now) {
            // What was picked and is out of view does not come back later.
            if !aimPinnedIDs.isSubset(of: now) { aimPinnedIDs.formIntersection(now) }
            // A group is stepped on from where it stands, and another of its windows may be first now.
            if !stops.contains(aim), let entry = entries.first(where: { $0.contains(aim) }),
               let stop = stops.first(where: entry.contains) { aimingID = stop }
            return
        }

        aimAnchorID = nil
        aimPinnedIDs = []
        let isGone = !windows.contains { $0.id == aim }
        let order = isGone ? orderBefore : windows.map(\.id)
        let nearest = { (ids: [CGWindowID]) -> CGWindowID? in
            guard let origin = order.firstIndex(of: aim) else { return ids.first }
            return order.enumerated().filter { ids.contains($0.element) }
                .min { abs($0.offset - origin) < abs($1.offset - origin) }?.element ?? ids.first
        }
        let candidates = stops.filter(kept.contains)
        guard !candidates.isEmpty else {
            aimingID = isGone ? nearest(stops) : stops[0]
            return
        }
        if !candidates.contains(aim) { aimingID = nearest(candidates) }
        guard left.count > 1, let first = left.first, let last = left.last,
              let place = entries.firstIndex(where: { entry in aimingID.map(entry.contains) ?? false }) else { return }
        // Side by side with the aim at one end it is a run again, which can grow and shrink.
        if last - first == left.count - 1, place == first || place == last {
            aimAnchorID = entries[place == first ? last : first].first
        } else {
            aimPinnedIDs = kept
        }
    }

    /// Windows the aim can land on: the same ones cycling reaches, so the collapsed tile is passed
    /// over rather than stepped into.
    private var aimableWindows: [ManagedWindow] {
        if let id = aimInsideGroupID, let group = groups.first(where: { $0.id == id }) {
            let visible = Set(visibleWindows.map(\.id))
            return members(of: group).filter { visible.contains($0.id) && !isCovered($0) }
        }
        let reachable = visibleWindows.filter { !isCovered($0) }
        return reachable.filter { window in
            guard let group = group(of: window.id) else { return true }
            // The group stands in the walk at whichever of its windows is reachable first.
            let ids = Set(group.ids)
            return reachable.first { ids.contains($0.id) }?.id == window.id
        }
    }

    /// The group the aim is pointing at as a whole, if it is on one and has not stepped inside.
    var aimedGroup: WindowGroup? {
        guard aimInsideGroupID == nil, let aimingID else { return nil }
        return group(of: aimingID)
    }

    /// Steps into the aimed group, so the aim can pick out one of its windows.
    ///
    /// A group is entered from the side the aim arrived from: walking down the strip the aim lands
    /// on the group's first window, walking up it lands on its last, the same way the queue stops at
    /// whichever end of a group it reaches first.
    @discardableResult
    func enterAimedGroup() -> Bool {
        guard let group = aimedGroup else { return false }
        aimInsideGroupID = group.id
        openGroupID = group.id
        aimAnchorID = nil
        aimPinnedIDs = []
        let members = aimableWindows
        aimingID = (lastAimStep < 0 ? members.last?.id : members.first?.id) ?? aimingID
        return true
    }

    /// Steps out of the open group without moving the selection: the main strip comes back, with
    /// the group's tile holding the selection, until a window is picked again.
    func closeOpenGroup() {
        openGroupID = nil
    }

    /// Steps back out to the strip, with the aim on the group as a whole again.
    @discardableResult
    func leaveAimedGroup() -> Bool {
        guard let id = aimInsideGroupID, let group = groups.first(where: { $0.id == id }) else { return false }
        aimInsideGroupID = nil
        closeGroupLeftOpen()
        aimAnchorID = nil
        aimPinnedIDs = []
        // The group's stop, which with the queue kept to one workspace need not be its first window.
        aimingID = aimableWindows.first { group.ids.contains($0.id) }?.id ?? aimingID
        seatAim()
        return true
    }

    /// Which way the aim last moved, so a group is entered at the end the aim arrives at.
    private(set) var lastAimStep = 1

    func endAiming() {
        // Setting any of these redraws every strip, changed or not.
        if aimingID != nil { aimingID = nil }
        if aimAnchorID != nil { aimAnchorID = nil }
        if !aimPinnedIDs.isEmpty { aimPinnedIDs = [] }
        if aimInsideGroupID != nil { aimInsideGroupID = nil }
        closeGroupLeftOpen()
    }

    /// A group is open for the selected window or for the aim inside it, and closes without either.
    private func closeGroupLeftOpen() {
        guard let open = openGroupID, aimInsideGroupID == nil,
              selectedID.flatMap({ group(of: $0)?.id }) != open else { return }
        openGroupID = nil
    }

    /// Every window the aim covers, in queue order: the run from the anchor to the aim — or just
    /// the aimed window — plus any picked one by one.
    var aimedWindows: [ManagedWindow] {
        // Asked for every icon on every redraw, nearly always with no aim to speak of.
        guard aimingID != nil else { return [] }
        return run(over: aimEntries)
    }

    /// The places of the strip the aim is on, in order.
    private var aimEntries: [[ManagedWindow]] {
        // Inside a group the aim walks that group's own strip, so the run is measured along the
        // group's windows. Measuring it along the queue would sweep in whatever happens to sit
        // between two members, which is not on the strip the user is aiming at.
        if let id = aimInsideGroupID, let group = groups.first(where: { $0.id == id }) {
            return members(of: group).filter { !isCovered($0) || $0.id == aimingID }.map { [$0] }
        }
        // From the strip the run is measured along its entries, a group aimed at whole: its
        // windows need not sit next to each other in the queue, so a run over queue positions
        // would sweep in a group only partly between the ends, or miss one it spans.
        return stripEntries
    }

    /// The visible queue as the strip shows it: one entry per window, except that a group's
    /// windows share one, where the first of them stands.
    private var stripEntries: [[ManagedWindow]] {
        var entries: [[ManagedWindow]] = []
        var groupEntry: [Int: Int] = [:]
        for window in visibleWindows {
            guard let group = group(of: window.id) else {
                entries.append([window])
                continue
            }
            if let index = groupEntry[group.id] {
                entries[index].append(window)
            } else {
                groupEntry[group.id] = entries.count
                entries.append([window])
            }
        }
        return entries
    }

    /// The windows of `entries` the aim covers, in queue order: every entry from the anchor's to
    /// the aim's, plus any holding a window picked one by one. Anything picked that is not among
    /// them is left out — a run only ever covers the strip it is drawn on.
    private func run(over entries: [[ManagedWindow]]) -> [ManagedWindow] {
        func entry(of id: CGWindowID?) -> Int? {
            guard let id else { return nil }
            return entries.firstIndex { $0.contains { $0.id == id } }
        }
        guard let aim = entry(of: aimingID) else { return [] }
        let anchor = entry(of: aimAnchorID) ?? aim
        var ids = Set<CGWindowID>()
        for (index, windows) in entries.enumerated()
        where (min(aim, anchor)...max(aim, anchor)).contains(index)
            || windows.contains(where: { aimPinnedIDs.contains($0.id) }) {
            for window in windows { ids.insert(window.id) }
        }
        return visibleWindows.filter { ids.contains($0.id) }
    }

    var aimedIDs: Set<CGWindowID> { Set(aimedWindows.map(\.id)) }

    /// Grows or shrinks the aimed run by moving its free end, stopping at the ends of the queue.
    @discardableResult
    func extendAim(by delta: Int) -> ManagedWindow? {
        if delta != 0 { lastAimStep = delta }
        let visible = aimableWindows
        guard let current = visible.firstIndex(where: { $0.id == aimingID }) else { return nil }
        if aimAnchorID == nil { aimAnchorID = aimingID }
        aimingID = visible[min(max(current + delta, 0), visible.count - 1)].id
        return aimedWindow
    }

    /// Aims at everything within reach: the group's own windows once the aim has stepped into one,
    /// and the whole visible queue otherwise. Pressing again drops back to the window the aim is on.
    @discardableResult
    func aimAll() -> Bool {
        guard aimingID != nil else { return false }
        let reachable = aimableWindows.map(\.id)
        guard !reachable.isEmpty else { return false }
        aimAnchorID = nil
        if Set(reachable).isSubset(of: aimedIDs) {
            aimPinnedIDs = []
            return false
        }
        aimPinnedIDs = Set(reachable)
        return true
    }

    /// Adds a window to what is aimed at, or takes it out again, leaving the rest as it is.
    func toggleAim(_ id: CGWindowID) {
        guard aimingID != nil, let window = visibleWindows.first(where: { $0.id == id }),
              !isCovered(window),
              // Inside a group the aim is on that group's own strip, which other windows are not on.
              aimInsideGroupID == nil || group(of: id)?.id == aimInsideGroupID
        else { return }
        // Everything aimed so far stays aimed, whether it came from a run or from earlier clicks.
        var picked = Set(aimedWindows.map(\.id))
        aimAnchorID = nil
        // From the strip a group is one entry, picked or dropped as a whole.
        let entry = aimInsideGroupID == nil ? Set(group(of: id)?.ids ?? [id]) : [id]
        if picked.contains(id) {
            guard !picked.subtracting(entry).isEmpty else { return }
            picked.subtract(entry)
            // The aim itself has to stay on something that is still aimed, and that it can step
            // on from: a group's stop, not any of its windows.
            if let aimingID, entry.contains(aimingID) {
                let order = aimableWindows.map(\.id)
                let origin = order.firstIndex(of: aimingID) ?? 0
                self.aimingID = order.enumerated()
                    .filter { picked.contains($0.element) }
                    .min { abs($0.offset - origin) < abs($1.offset - origin) }?.element
                    ?? picked.first
            }
        } else {
            picked.formUnion(entry)
            aimingID = aimableWindows.first { entry.contains($0.id) }?.id ?? id
        }
        aimPinnedIDs = picked
    }

    /// Moves the whole aimed run one slot along the queue, keeping it together and aimed. A
    /// fullscreen window takes along what it covers, as it does outside aiming.
    func moveAimedGroup(by delta: Int) {
        let aimed = aimedWindows.map(\.id)
        moveGroup(aimed.contains { $0 == maximizedID } ? aimed + maximizedGroupIDs : aimed, by: delta)
    }

    /// Puts the visible windows in this order, in one change: every write to the queue redraws the
    /// strips, and halfway through a window would be in it twice.
    private func arrangeVisible(_ order: [ManagedWindow]) {
        var next = windows
        for (slot, index) in visibleIndices.enumerated() { next[index] = order[slot] }
        guard next.map(\.id) != windows.map(\.id) else { return }
        windows = next
        seatAim()
    }

    /// The windows the strip shows as one entry with this one. Its group, or a fullscreen window and
    /// what it covers.
    private func entry(of id: CGWindowID) -> Set<CGWindowID> {
        if let group = group(of: id) { return Set(group.ids) }
        let stack = maximizedGroupIDs
        return stack.contains(id) ? Set(stack) : [id]
    }

    /// Where a step from `position` in `order` leads, past the entry next to it on the strip, which
    /// stands where its first window is. Windows moving within an entry of their own go one by one.
    private func slot(after position: Int, by delta: Int, in order: [ManagedWindow], moving: Set<CGWindowID>) -> Int {
        // The places in front of an entry, and the end.
        var seen = Set<CGWindowID>()
        var stops = order.indices.filter { index in
            let entry = entry(of: order[index].id)
            defer { seen.formUnion(entry) }
            return !entry.isDisjoint(with: moving) || !seen.contains(order[index].id)
        }
        stops.append(order.count)
        let ahead = delta > 0 ? stops.filter { $0 > position } : stops.filter { $0 < position }.reversed()
        guard delta != 0, !ahead.isEmpty else { return position }
        return ahead[min(abs(delta), ahead.count) - 1]
    }

    /// Moves a set of windows one slot along the queue, keeping them together.
    func moveGroup(_ groupIDs: [CGWindowID], by delta: Int) {
        let visible = visibleWindows
        let ids = Set(groupIDs)
        let group = visible.filter { ids.contains($0.id) }
        guard !group.isEmpty else { return }
        guard let first = visible.firstIndex(where: { ids.contains($0.id) }) else { return }
        var order = visible.filter { !ids.contains($0.id) }
        let destination = slot(after: first, by: delta, in: order, moving: ids)
        guard destination != first else { return }
        noteManualReorder()

        order.insert(contentsOf: group, at: destination)
        arrangeVisible(order)
    }

    /// Moves the aim within the visible slice without focusing anything, wrapping around at the
    /// ends unless that is turned off.
    @discardableResult
    func moveAim(by delta: Int) -> ManagedWindow? {
        // A key still on its way when the mode ended does not open it again.
        guard aimingID != nil else { return nil }
        if delta != 0 { lastAimStep = delta }
        aimAnchorID = nil
        aimPinnedIDs = []
        let visible = aimableWindows
        guard !visible.isEmpty else { return nil }
        let current = visible.firstIndex { $0.id == aimingID } ?? (delta > 0 ? -1 : 0)
        aimingID = visible[step(from: current, by: delta, count: visible.count)].id
        return aimedWindow
    }

    var selectedWindow: ManagedWindow? {
        guard let selectedID else { return nil }
        return windows.first { $0.id == selectedID }
    }

    private var selectedVisiblePosition: Int? {
        guard let selectedID else { return nil }
        return visibleWindows.firstIndex { $0.id == selectedID }
    }

    /// 1-based workspace number a window sits on, or nil for a minimised or unplaced window.
    func workspaceNumber(of window: ManagedWindow) -> Int? {
        window.spaceID.flatMap { workspaceNumber(ofSpace: $0) }
    }

    /// The number the strip — and Mission Control — gives this workspace.
    func workspaceNumber(ofSpace space: UInt64) -> Int? {
        spaceOrder.firstIndex(of: space).map { $0 + 1 }
    }

    // MARK: - Groups

    /// Windows kept together under one entry in the strip. The queue keeps every window in its own
    /// place; a group only changes how the strip shows them and how cycling walks past them.
    struct WindowGroup: Identifiable, Equatable {
        let id: Int
        var ids: [CGWindowID]
    }

    @Published private(set) var groups: [WindowGroup] = []
    /// The group whose windows are on show beside the strip, because the selection is inside it.
    @Published private(set) var openGroupID: Int?
    /// The group cycling is locked to: while set, the cycle shortcuts and the scroll wheel walk only
    /// its windows. Goes when the group does.
    @Published private(set) var lockedGroupID: Int?

    var lockedGroup: WindowGroup? {
        lockedGroupID.flatMap { id in groups.first { $0.id == id } }
    }

    /// The window to be in when cycling is locked to that group from aiming.
    func windowToLock(in group: WindowGroup) -> CGWindowID? {
        if let selectedID, group.ids.contains(selectedID) { return selectedID }
        if let aimingID, group.ids.contains(aimingID) { return aimingID }
        return members(of: group).first?.id
    }

    /// Locks cycling to the selected window's group, or lifts the lock. Returns the group now
    /// locked, nil when unlocked or there is no group to lock.
    @discardableResult
    func toggleGroupLock() -> WindowGroup? {
        if lockedGroupID != nil {
            lockedGroupID = nil
            for id in absences.keys { absences[id]?.wasLocked = false }
            return nil
        }
        guard let group = openGroup ?? selectedID.flatMap({ self.group(of: $0) }) else { return nil }
        lockedGroupID = group.id
        return group
    }

    private func dropStaleGroupLock() {
        if let locked = lockedGroupID, !groups.contains(where: { $0.id == locked }) { lockedGroupID = nil }
    }

    func group(of id: CGWindowID) -> WindowGroup? {
        groups.first { $0.ids.contains(id) }
    }

    var openGroup: WindowGroup? {
        openGroupID.flatMap { id in groups.first { $0.id == id } }
    }

    /// The group's windows in queue order.
    func members(of group: WindowGroup) -> [ManagedWindow] {
        let ids = Set(group.ids)
        return windows.filter { ids.contains($0.id) }
    }

    /// Puts windows in a group of their own, taking them out of any group they were in.
    @discardableResult
    func makeGroup(_ ids: [CGWindowID]) -> WindowGroup? {
        // The number of a group these windows end for good may still have its colour.
        let taken = awayGroupIDs
        forgetGroups(of: ids)
        // Grouped by hand they are windows of their own, and none is a tab still on its way.
        for id in ids { latecomers[id] = nil }
        return formGroup(ids, avoiding: taken)
    }

    @discardableResult
    private func formGroup(_ ids: [CGWindowID], number old: Int? = nil, avoiding taken: Set<Int> = []) -> WindowGroup? {
        let moving = Set(ids)
        for index in groups.indices { groups[index].ids.removeAll { moving.contains($0) } }
        groups.removeAll { $0.ids.count < 2 }
        // A group broken up here no longer exists to be open or aimed inside, and its number may
        // go to the new one below, which is neither.
        if let open = openGroupID, !groups.contains(where: { $0.id == open }) { openGroupID = nil }
        if let inside = aimInsideGroupID, !groups.contains(where: { $0.id == inside }) { aimInsideGroupID = nil }
        dropStaleGroupLock()
        // Once the new group is made: the selected window may have left the one open for it.
        defer {
            seatAim()
            closeGroupLeftOpen()
        }
        guard ids.count > 1 else { return nil }
        var number = 1
        let away = taken.union(awayGroupIDs)
        while groups.contains(where: { $0.id == number }) || away.contains(number) { number += 1 }
        if let old, !groups.contains(where: { $0.id == old }) { number = old }
        let group = WindowGroup(id: number, ids: ids)
        groups.append(group)
        return group
    }

    /// Breaks up the group a window belongs to; every window stays in the queue where it is.
    func ungroup(containing id: CGWindowID) {
        guard let group = group(of: id) else { return }
        forgetGroups(of: group.ids)
        groups.removeAll { $0.id == group.id }
        if openGroupID == group.id { openGroupID = nil }
        if aimInsideGroupID == group.id { aimInsideGroupID = nil }
        dropStaleGroupLock()
        seatAim()
        closeGroupLeftOpen()
    }

    /// Selects without the user having picked anything: the window they were in is gone, or the
    /// workspace has changed. The open group follows, as it does with `select`.
    private func passSelection(to id: CGWindowID?) {
        if Diagnostics.isEnabled, selectedID != id {
            Diagnostics.note("selection passes to \(id.map(String.init) ?? "none")")
        }
        noteUse(of: id)
        if selectedID != id { selectedID = id }
        let group = id.flatMap { group(of: $0)?.id }
        if openGroupID != group { openGroupID = group }
    }

    /// The first window of each group is the one the queue stops at; the rest are reached by
    /// stepping into the group, which happens as soon as one of them is selected.
    /// - Parameter backwards: which end of a closed group the queue stops at. Walking forwards it
    ///   is the first window, walking backwards the last, so a group is entered from the side the
    ///   user arrives from.
    /// - Parameter among: the windows the caller can actually reach. A group's stop has to be one of
    ///   them: with the queue scoped to one workspace, or a member covered by a fullscreen window,
    ///   the group's own first or last window may not be there to stop at, and the group would drop
    ///   out of the walk entirely.
    private func isSkippedInsideGroup(_ window: ManagedWindow, backwards: Bool = false,
                                      among reachable: [ManagedWindow]? = nil) -> Bool {
        guard let group = group(of: window.id) else { return false }
        if group.id == openGroupID { return false }
        let ids = Set(group.ids)
        let members = (reachable ?? windows).filter { ids.contains($0.id) }
        return (backwards ? members.last?.id : members.first?.id) != window.id
    }

    // MARK: - Tiled groups

    /// Records a layout. The windows leave whatever group they were in before, and a group that
    /// loses too many windows to be a layout disappears.
    @discardableResult
    func setTiled(_ ids: [CGWindowID], layout: String) -> TiledGroup? {
        let moving = Set(ids)
        for index in tiledGroups.indices {
            tiledGroups[index].ids.removeAll { moving.contains($0) }
        }
        tiledGroups.removeAll { $0.ids.count < 2 }
        guard ids.count > 1 else {
            objectWillChange.send()
            return nil
        }
        // The lowest number nobody is using, so the numbers stay small as groups come and go.
        var number = 1
        while tiledGroups.contains(where: { $0.id == number }) { number += 1 }
        let group = TiledGroup(id: number, ids: ids, layout: layout)
        tiledGroups.append(group)
        objectWillChange.send()
        return group
    }

    /// Frees the group a window belongs to: its windows keep their frames, they are simply no
    /// longer held in a layout.
    func clearTiled(containing id: CGWindowID) {
        guard tiledGroups.contains(where: { $0.ids.contains(id) }) else { return }
        tiledGroups.removeAll { $0.ids.contains(id) }
        objectWillChange.send()
    }

    /// Takes windows out of their layouts, leaving the rest of each layout in it. A layout left
    /// with a single window is no layout any more and goes.
    func releaseFromTiled(_ ids: Set<CGWindowID>) {
        guard tiledGroups.contains(where: { !Set($0.ids).isDisjoint(with: ids) }) else { return }
        for index in tiledGroups.indices { tiledGroups[index].ids.removeAll { ids.contains($0) } }
        tiledGroups.removeAll { $0.ids.count < 2 }
        objectWillChange.send()
    }

    func clearTiled() {
        guard !tiledGroups.isEmpty else { return }
        tiledGroups = []
        objectWillChange.send()
    }

    func isTiled(_ window: ManagedWindow) -> Bool {
        tiledGroup(of: window.id) != nil
    }

    func tiledGroup(of id: CGWindowID) -> TiledGroup? {
        tiledGroups.first { $0.ids.contains(id) }
    }

    var tiledIDs: [CGWindowID] { tiledGroups.flatMap(\.ids) }

    /// A group's windows in the order the queue has them now, which is the order they should be
    /// laid out in.
    func tiledWindowsInQueueOrder(_ group: TiledGroup) -> [ManagedWindow] {
        let ids = Set(group.ids)
        return windows.filter { ids.contains($0.id) }
    }

    // MARK: - Focus on one window

    /// A window has been maximized: it goes to the head of its workspace's run in the queue, and
    /// everything else on that workspace steps aside — drawn as covered, and skipped while cycling.
    func beginFocus(on id: CGWindowID) {
        // Filling the screen again with the window already in front changes nothing: its place
        // before the first time is the one to go back to.
        guard maximizedID != id else { return }
        // Another window's focus ends first, and that puts it back in the queue — so where this
        // one is is only known after.
        endFocus()
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        placeBeforeMaximize = (after: index > 0 ? windows[index - 1].id : nil,
                               before: index + 1 < windows.count ? windows[index + 1].id : nil)
        maximizedID = id
        // In a group or a tiled layout it takes over only that: it goes to the head of its mates,
        // so the group or the layout keeps its place on the strip.
        let covering = coveredMates(of: id)
        guard let space = windows[index].spaceID,
              let first = windows.firstIndex(where: {
                  $0.spaceID == space && (covering?.contains($0.id) ?? true)
              })
        else { return }
        // Changed as a whole: every assignment is published, and a queue without the window, even
        // for a moment, reads as the window having closed.
        var next = windows
        let window = next.remove(at: index)
        next.insert(window, at: min(first, next.count))
        windows = next
        // What was aimed at may be covered now, and the aim goes to what covers it.
        guard aimingID != nil else { return }
        let covered = Set(windows.filter(isCovered).map(\.id))
        if let aim = aimingID, covered.contains(aim) {
            isSeatingAim = true
            aimAnchorID = nil
            aimPinnedIDs = []
            isSeatingAim = false
            aimingID = id
        } else {
            chosenAim.subtract(covered)
        }
        seatAim()
    }

    /// The window is no longer maximized: the queue goes back to the order it had.
    func endFocus() {
        guard let id = maximizedID else { return }
        maximizedID = nil
        defer { placeBeforeMaximize = nil }
        guard let place = placeBeforeMaximize,
              let index = windows.firstIndex(where: { $0.id == id })
        else { return }
        var rest = windows
        let window = rest.remove(at: index)
        // Beside whichever old neighbour is still there and still on the same workspace; with
        // neither, it stays where it is.
        let sameSpace = { (other: CGWindowID?) -> Int? in
            other.flatMap { other in rest.firstIndex { $0.id == other && $0.spaceID == window.spaceID } }
        }
        if let after = sameSpace(place.after) {
            rest.insert(window, at: after + 1)
        } else if let before = sameSpace(place.before) {
            rest.insert(window, at: before)
        } else if place.after == nil, let first = rest.firstIndex(where: { $0.spaceID == window.spaceID }) {
            // It was at the very head of the queue, so it goes back to the head of its workspace.
            rest.insert(window, at: first)
        } else {
            return
        }
        windows = rest
        if autoSortByWorkspace { sortByWorkspace() }
        seatAim()
    }

    /// Whether a window is one of those the maximized window is covering: the rest of its
    /// workspace, or for a window in a group only the rest of that group, so cycling can still
    /// step out of the group to the workspace's other windows.
    func isCovered(_ window: ManagedWindow) -> Bool {
        guard let maximizedID, window.id != maximizedID,
              // Minimized, it covers nothing until it is back.
              let maximized = windows.first(where: { $0.id == maximizedID }), !maximized.isMinimized,
              window.spaceID != nil, window.spaceID == maximized.spaceID
        else { return false }
        // Monitors can share one workspace, and it covers only its own.
        if let own = monitorID(of: window), let its = monitorID(of: maximized), own != its { return false }
        guard let mates = coveredMates(of: maximizedID) else { return true }
        return mates.contains(window.id)
    }

    /// The only windows a maximized one covers when it belongs to a group or a tiled layout: the
    /// rest of that group or layout. Nil for a window on its own, which covers its whole workspace.
    private func coveredMates(of id: CGWindowID) -> Set<CGWindowID>? {
        if let group = group(of: id) { return Set(group.ids) }
        if let tiled = tiledGroup(of: id) { return Set(tiled.ids) }
        return nil
    }

    /// Windows cycling can reach: everything, less the ones a maximized window is covering.
    /// Everything except the windows a maximized window covers.
    private var cyclableWindows: [ManagedWindow] { cyclableWindows(backwards: false) }

    private func cyclableWindows(backwards: Bool) -> [ManagedWindow] {
        let reachable = visibleWindows.filter { !isCovered($0) }
        // Locked to a group, the walk goes round its windows only — unless none of them is here to
        // reach (another monitor's or workspace's queue), when the lock would leave nowhere to go.
        if let locked = lockedGroup {
            let ids = Set(locked.ids)
            let members = reachable.filter { ids.contains($0.id) }
            if !members.isEmpty { return members }
        }
        var stops = reachable.filter { !isSkippedInsideGroup($0, backwards: backwards, among: reachable) }
        // A group's windows need not sit next to each other in the queue, but inside the group they
        // are walked one after another, from where the group stands, before the walk leaves it —
        // a window that happens to lie between two of them is not part of the group.
        if let open = openGroup, let first = stops.firstIndex(where: { open.ids.contains($0.id) }) {
            let ids = Set(open.ids)
            let members = stops.filter { ids.contains($0.id) }
            stops.removeAll { ids.contains($0.id) }
            stops.insert(contentsOf: members, at: min(first, stops.count))
        }
        return stops
    }

    /// Where a window dropped at `target` goes. Dropped on a group it is not in, that is beside the
    /// group, past all of it when carried down the strip, never between its windows.
    func dropPlace(of id: CGWindowID, at target: Int) -> Int {
        let visible = visibleWindows
        guard visible.indices.contains(target), group(of: id)?.id != group(of: visible[target].id)?.id,
              let span = groupSpan(of: visible[target].id), let origin = visible.firstIndex(where: { $0.id == id })
        else { return target }
        guard target > origin else { return span.lowerBound }
        // The group is drawn as one tile where its first window is, so right after it comes the next
        // thing drawn, even with more of the group's windows further on.
        return nextEntry(after: span.lowerBound, in: visible, without: [id]).map { $0 - 1 } ?? visible.count - 1
    }

    /// The first window after a place that has a tile of its own there, or starts a group's.
    private func nextEntry(after place: Int, in visible: [ManagedWindow], without moving: Set<CGWindowID>) -> Int? {
        var drawn = Set(visible[...place].compactMap { group(of: $0.id)?.id })
        for index in visible.indices.dropFirst(place + 1) where !moving.contains(visible[index].id) {
            guard let group = group(of: visible[index].id)?.id else { return index }
            if drawn.insert(group).inserted { return index }
        }
        return nil
    }

    /// Where windows carried as one land among the rest. In front of what they are dropped on when
    /// carried up the strip, behind it when carried down, a group counting as one.
    func blockPlace(of moving: Set<CGWindowID>, at target: Int, from origin: Int) -> Int {
        let visible = visibleWindows
        guard visible.indices.contains(target) else { return max(min(target, visible.count - moving.count), 0) }
        var place = target > origin ? target + 1 : target
        if !moving.contains(visible[target].id), let span = groupSpan(of: visible[target].id) {
            place = target > origin ? nextEntry(after: span.lowerBound, in: visible, without: moving) ?? visible.count : span.lowerBound
        }
        return max(place - visible.prefix(place).count { moving.contains($0.id) }, 0)
    }

    /// Groups with a window away that may come back to them. Their numbers and colours are kept.
    var awayGroupIDs: Set<Int> {
        let grouped = absences.filter { $0.value.group != nil }
        let there = existing(Set(grouped.keys))
        return Set(grouped.compactMap { id, absence in absence.isHidden || there.contains(id) ? absence.group?.id : nil })
    }

    /// Visible positions of the first and last window of the group `id` belongs to, which the strip
    /// shows as a single entry. Nil for a window in no group.
    func groupSpan(of id: CGWindowID) -> ClosedRange<Int>? {
        guard let group = group(of: id) else { return nil }
        let ids = Set(group.ids)
        let positions = visibleWindows.indices.filter { ids.contains(visibleWindows[$0].id) }
        guard let low = positions.first, let high = positions.last else { return nil }
        return low...high
    }

    /// The queue as it would be with `id` moved to place `target` among its group's windows. The
    /// group's windows trade the places they hold in the queue and nothing else moves, so the
    /// group keeps its spot in the strip. Nil when the window is in no group or would not move.
    func queueAfterMoving(_ id: CGWindowID, toPlaceInGroup target: Int) -> [ManagedWindow]? {
        guard let group = group(of: id) else { return nil }
        let ids = Set(group.ids)
        let slots = windows.indices.filter { ids.contains(windows[$0].id) }
        var members = slots.map { windows[$0] }
        guard let origin = members.firstIndex(where: { $0.id == id }) else { return nil }
        let destination = min(max(target, 0), members.count - 1)
        guard destination != origin else { return nil }
        members.insert(members.remove(at: origin), at: destination)
        var order = windows
        for (slot, member) in zip(slots, members) { order[slot] = member }
        return order
    }

    /// Moves a window to another place among its group's windows: what dragging it along the
    /// group's strip does. A tiled group is laid out in queue order, so this also rearranges it.
    func move(_ id: CGWindowID, toPlaceInGroup target: Int) {
        guard let order = queueAfterMoving(id, toPlaceInGroup: target) else { return }
        noteManualReorder()
        windows = order
        seatAim()
    }

    // MARK: - Reconciliation

    /// Keeps accessibility elements found for windows the enumeration could not reach, so the next
    /// action on them does not have to look again.
    func adoptElements(_ elements: [CGWindowID: AXUIElement]) {
        guard !elements.isEmpty else { return }
        var updated = windows
        for index in updated.indices {
            if let element = elements[updated[index].id] { updated[index].element = element }
        }
        windows = updated
    }

    /// Called when a window takes over another's place: a tab coming to the front in place of the
    /// one that was. Old id first.
    var onHandoff: ((CGWindowID, CGWindowID) -> Void)?

    /// Tabs of an app's window — Ghostty's, Finder's, any native macOS tabs — are separate windows,
    /// and only the tab in front is ordered in. Switching tabs therefore looks like one window
    /// closing and another opening: same app, same workspace, same frame. The one arriving takes the
    /// place of the one that went, rather than being treated as new and put after the selection.
    /// - Parameter present: the windows there now that were in the queue before.
    private func tabHandoffs(vanished: [ManagedWindow], arriving: inout [ManagedWindow], present: [ManagedWindow])
        -> [CGWindowID: ManagedWindow] {
        var handoffs: [CGWindowID: ManagedWindow] = [:]
        for old in vanished {
            guard let frame = old.frame, let spaceID = old.spaceID,
                  let index = arriving.firstIndex(where: { new in
                      new.pid == old.pid && new.spaceID == spaceID
                          && new.frame.map { Self.sameFrame($0, frame) } == true
                  })
            else { continue }
            handoffs[old.id] = arriving.remove(at: index)
        }
        // A look at the wrong moment finds both tabs, and the new one is in the queue already.
        latecomers = latecomers.filter { Date().timeIntervalSince($0.value) < 4 }
        for old in vanished where handoffs[old.id] == nil {
            // A tab behind another still exists. A window that was closed does not.
            guard let frame = old.frame, let spaceID = old.spaceID, !latecomers.isEmpty, stillExists(old.id),
                  let twin = present.first(where: { new in
                      latecomers[new.id].map { $0 > latecomers[old.id] ?? .distantPast } == true && new.pid == old.pid && new.spaceID == spaceID
                          && new.frame.map { Self.sameFrame($0, frame) } == true
                  })
            else { continue }
            latecomers[twin.id] = nil
            handoffs[old.id] = twin
        }
        return handoffs
    }

    /// A look between the two finds neither tab. The one that turns up right after takes over what is
    /// remembered of the one that went, which still exists behind it.
    /// - Returns: the new ids, each with the old one.
    private func lateTabs(arriving: [ManagedWindow]) -> [CGWindowID: CGWindowID] {
        let recent = absences.filter { !$0.value.isHidden && Date().timeIntervalSince($0.value.since) < 1 }
        guard !arriving.isEmpty, !recent.isEmpty else { return [:] }
        var there = existing(Set(recent.keys)).subtracting(arriving.map(\.id))
        var tabs: [CGWindowID: CGWindowID] = [:]
        // One away for longer was a window of its own once, before it became a tab.
        let isFree = { (id: CGWindowID) in self.absences[id].map { !$0.isHidden && recent[id] == nil } ?? true }
        for new in arriving where isFree(new.id) {
            guard let frame = new.frame, let space = new.spaceID, let old = recent.filter({ id, absence in
                there.contains(id) && absence.pid == new.pid && absence.spaceID == space
                    && absence.frame.map { Self.sameFrame($0, frame) } == true
            }).max(by: { ($0.value.since, $0.key) < ($1.value.since, $1.key) })?.key else { continue }
            there.remove(old)
            tabs[new.id] = old
            absences[new.id] = absences.removeValue(forKey: old)
            handOff(old, to: new.id)
        }
        return tabs
    }

    /// The selection as it last passed from a window that went to its neighbour, until something is picked.
    private var inheritance: (from: CGWindowID, to: CGWindowID)?

    /// When the windows new to the queue came, for a moment.
    private var latecomers: [CGWindowID: Date] = [:]

    private static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2
            && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// Points everything that named `old` at `new` instead.
    private func handOff(_ old: CGWindowID, to new: CGWindowID) {
        // The new one may have been in the queue for a moment, and in a group there. It takes the old
        // one's place in everything instead.
        for index in groups.indices { groups[index].ids.removeAll { $0 == new } }
        for index in tiledGroups.indices { tiledGroups[index].ids.removeAll { $0 == new } }
        for (space, id) in lastUsed where id == old { lastUsed[space] = new }
        let swap = { (id: CGWindowID) in id == old ? new : id }
        // Windows that are away know the old one by its place and group too.
        let takeOver = { (ids: [CGWindowID]) in ids.contains(old) ? ids.filter { $0 != new }.map(swap) : ids }
        absences = absences.mapValues { absence in
            var absence = absence
            absence.order = takeOver(absence.order)
            if let ids = absence.group?.ids { absence.group?.ids = takeOver(ids) }
            return absence
        }
        if let passed = inheritance { inheritance = (swap(passed.from), swap(passed.to)) }
        if selectedID == old { selectedID = new }
        // The new one is not in the queue yet, which is no change of what is aimed at.
        isSeatingAim = true
        defer { isSeatingAim = false }
        chosenAim = Set(chosenAim.map(swap))
        if aimingID == old { aimingID = new }
        if aimAnchorID == old { aimAnchorID = new }
        if aimPinnedIDs.contains(old) { aimPinnedIDs = Set(aimPinnedIDs.map(swap)) }
        if maximizedID == old { maximizedID = new }
        if let place = placeBeforeMaximize {
            placeBeforeMaximize = (after: place.after.map(swap), before: place.before.map(swap))
        }
        for index in groups.indices where groups[index].ids.contains(old) {
            groups[index].ids = groups[index].ids.map(swap)
        }
        for index in tiledGroups.indices where tiledGroups[index].ids.contains(old) {
            tiledGroups[index].ids = tiledGroups[index].ids.map(swap)
        }
        if let slot = emptySlot, slot.beforeID == old {
            emptySlot = EmptySlot(spaceID: slot.spaceID, beforeID: new)
        }
        Diagnostics.note("tab handoff: \(old) → \(new)")
        onHandoff?(old, new)
    }

    /// Whether macOS still has a window that is out of the queue.
    var existing: (Set<CGWindowID>) -> Set<CGWindowID> = SpacesBridge.existing
    var stillExists: (CGWindowID) -> Bool {
        get { { [existing] in !existing([$0]).isEmpty } }
        set { existing = { $0.filter(newValue) } }
    }

    /// Windows no longer in the queue that may come back to it. An app hidden, a window on its way into
    /// fullscreen. What is known about them is worth keeping while the WindowServer knows them.
    var absentIDs: Set<CGWindowID> { Set(absences.keys) }

    var isAppHidden: (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.isHidden == true }

    /// Windows out of the queue because their app was hidden. They come back with it.
    var hiddenIDs: Set<CGWindowID> { Set(absences.filter(\.value.isHidden).keys) }

    /// Where a window that dropped out of the queue belongs, should it come back. Window ids are not
    /// used again while the user is logged in, so one that comes back is the same window.
    private struct Absence {
        /// The whole queue as it was.
        var order: [CGWindowID]
        var group: WindowGroup?
        let pid: pid_t?
        let frame: CGRect?
        /// Whether that group was the open one, and the locked one.
        let wasOpen: Bool
        var wasLocked: Bool
        let spaceID: UInt64?
        /// It went with its app hidden, rather than closed.
        let isHidden: Bool
        let since: Date
    }
    private var absences: [CGWindowID: Absence] = [:]
    /// The queue as it was when a window went into macOS fullscreen, for its place on the way back.
    private var ordersBeforeFullscreen: [CGWindowID: [CGWindowID]] = [:]
    /// Closed windows are in there too, and never come back.
    private static let absencesKept = 200

    /// The queue with the windows that are away in their places, so that one leaving now and one that
    /// left before know of each other whichever comes back first.
    private func withAbsent(_ order: [CGWindowID]) -> [CGWindowID] {
        var whole = order
        let present = Set(order)
        // The last to go first, since it knew of those before it.
        let there = existing(Set(absences.keys))
        let away = absences.filter { !present.contains($0.key) && ($0.value.isHidden || there.contains($0.key)) }
            .sorted { ($0.value.since, $1.key) > ($1.value.since, $0.key) }
        for (id, absence) in away {
            guard let origin = absence.order.firstIndex(of: id) else { continue }
            if let index = absence.order[..<origin].reversed().lazy.compactMap({ whole.firstIndex(of: $0) }).first {
                whole.insert(id, at: index + 1)
            } else if let index = absence.order[(origin + 1)...].lazy.compactMap({ whole.firstIndex(of: $0) }).first {
                whole.insert(id, at: index)
            }
        }
        return whole
    }

    private func noteAbsences(_ gone: [CGWindowID], order: [CGWindowID]) {
        let order = gone.isEmpty ? order : withAbsent(order)
        for id in gone {
            let window = windows.first { $0.id == id }
            var group = group(of: id)
            // With others of the group away already, it is the whole one that all of them come back to.
            if let known = group, let whole = absences.values.compactMap(\.group).filter({ $0.id == known.id && !Set($0.ids).isDisjoint(with: known.ids) })
                .max(by: { $0.ids.count < $1.ids.count }) {
                group?.ids = whole.ids + known.ids.filter { !whole.ids.contains($0) }
            }
            // The last one of it here is in no group by now.
            let last = group != nil ? nil : absences.values.filter { $0.group?.ids.contains(id) ?? false }
                .max { ($0.group?.ids.count ?? 0) < ($1.group?.ids.count ?? 0) }
            group = group ?? last?.group
            absences[id] = Absence(order: ordersBeforeFullscreen[id] ?? order, group: group, pid: window?.pid, frame: window?.frame,
                                   wasOpen: last?.wasOpen ?? (group != nil && group?.id == openGroupID),
                                   wasLocked: last?.wasLocked ?? (group != nil && group?.id == lockedGroupID), spaceID: window?.spaceID,
                                   isHidden: window.map { isAppHidden($0.pid) } ?? false, since: Date())
        }
        guard absences.count > Self.absencesKept else { return }
        let old = absences.sorted { $0.value.since < $1.value.since }.prefix(absences.count - Self.absencesKept)
        for (id, _) in old { absences[id] = nil }
    }

    /// The place in `queue` of a window that is back, after the nearest window that was before it.
    private static func place(of id: CGWindowID, in queue: [ManagedWindow], from order: [CGWindowID]) -> Int? {
        guard let origin = order.firstIndex(of: id) else { return nil }
        for before in order[..<origin].reversed() {
            if let index = queue.firstIndex(where: { $0.id == before }) { return index + 1 }
        }
        for after in order[(origin + 1)...] {
            if let index = queue.firstIndex(where: { $0.id == after }) { return index }
        }
        return nil
    }

    /// Whether the window there has the same ones before and after it as in that order.
    private static func isInPlace(_ index: Int, in queue: [ManagedWindow], from order: [CGWindowID]) -> Bool {
        guard let origin = order.firstIndex(of: queue[index].id) else { return true }
        let earlier = Set(order[..<origin]), later = Set(order[(origin + 1)...])
        return !queue[..<index].contains { later.contains($0.id) } && !queue[(index + 1)...].contains { earlier.contains($0.id) }
    }

    /// Puts windows that are back into the group they were in, or makes it again with the ones left of it.
    private func rejoinGroups(_ back: [CGWindowID: Absence]) {
        let present = Set(windows.map(\.id))
        for (id, absence) in back.sorted(by: { $0.key < $1.key }) {
            guard let old = absence.group?.ids, group(of: id) == nil else { continue }
            if let index = groups.firstIndex(where: { !Set($0.ids).isDisjoint(with: old) }) {
                let members = groups[index].ids + [id]
                groups[index].ids = old.filter(members.contains) + members.filter { !old.contains($0) }
            } else {
                let left = old.filter { present.contains($0) && group(of: $0) == nil }
                guard left.count > 1, let group = formGroup(left, number: absence.group?.id) else { continue }
                if absence.wasOpen, let selectedID, group.ids.contains(selectedID) { openGroupID = group.id }
                if absence.wasLocked, lockedGroupID == nil { lockedGroupID = group.id }
            }
        }
    }

    /// The user has grouped these windows anew or broken their group up, so none that is away comes
    /// back into the group as it was.
    private func forgetGroups(of ids: [CGWindowID]) {
        for (id, absence) in absences where absence.group.map({ !Set($0.ids).isDisjoint(with: ids) }) == true {
            absences[id]?.group = nil
        }
    }

    /// A window in macOS fullscreen is sorted behind the desktops. On its way back it goes where it was.
    private func returnFromFullscreen(_ next: inout [ManagedWindow], back: [CGWindowID: Absence],
                                      arriving: [ManagedWindow], previousOrder: [CGWindowID]) {
        let isFullscreen = { (space: UInt64?) in
            space.map { !self.spaceOrder.isEmpty && !self.spaceOrder.contains($0) } ?? false
        }
        let present = Set(next.map(\.id)).union(arriving.map(\.id))
        ordersBeforeFullscreen = ordersBeforeFullscreen.filter { present.contains($0.key) || absences[$0.key] != nil }
        for window in arriving {
            ordersBeforeFullscreen[window.id] = isFullscreen(window.spaceID) ? back[window.id]?.order : nil
        }
        let before = Dictionary(windows.map { ($0.id, $0.spaceID) }, uniquingKeysWith: { first, _ in first })
        for window in next {
            guard let old = before[window.id], isFullscreen(old) != isFullscreen(window.spaceID) else { continue }
            if isFullscreen(window.spaceID) {
                ordersBeforeFullscreen[window.id] = previousOrder
            } else if let order = ordersBeforeFullscreen.removeValue(forKey: window.id),
                      let index = next.firstIndex(where: { $0.id == window.id }),
                      !Self.isInPlace(index, in: next, from: order) {
                next.remove(at: index)
                next.insert(window, at: Self.place(of: window.id, in: next, from: order) ?? index)
            }
        }
    }

    // MARK: - Where new windows go

    /// The window a new window is to follow, noted when the app starts opening it. The enumeration
    /// only sees the window a moment later, and by then the selection may already have moved.
    private var arrivalAnchor: (id: CGWindowID, at: Date)?
    /// The last time the selection followed focus the user gave some app outside the queue.
    private var lastFocusFollow: (from: CGWindowID?, pid: pid_t, at: Date)?

    /// Called whenever the selection follows focus given outside the queue, even to the window
    /// already selected — coming back to its app is still arriving at it.
    var onFocusFollowed: ((CGWindowID) -> Void)?

    /// Called when the selected window closed and the selection passed to `successor`, the nearest
    /// window on the same workspace, so the successor can be brought up as well.
    var onSelectionInherited: ((_ successor: CGWindowID, _ closed: ManagedWindow) -> Void)?

    /// Called with the windows new to the queue after each merge (tabs taking another's place aside).
    var onWindowsArrived: (([ManagedWindow]) -> Void)?

    /// Selects a window because it took focus outside the queue.
    func followFocus(to id: CGWindowID) {
        guard let window = windows.first(where: { $0.id == id }) else { return }
        let from = selectedID
        // Unlike a pick the user makes in the queue, this can be the app shuffling focus as it
        // opens a window, so where that window is to go stands.
        let anchor = arrivalAnchor
        let open = openGroupID
        select(id: id, announce: false)
        arrivalAnchor = anchor
        // Focus reported again for the window that already had it is no reason to reopen a group
        // the user stepped out of.
        if from == id { openGroupID = open }
        if from != id { lastFocusFollow = (from, window.pid, Date()) }
        onFocusFollowed?(id)
    }

    /// Called as an app starts opening a window, before the enumeration has it: remembers the
    /// window it is to land beside. An app coming forward to open one first focuses a window it
    /// already had, which drags the selection there for a moment; that detour is not where the user
    /// was, so the window selected before it is the one kept.
    func noteWindowOpening(pid: pid_t, now: Date = Date()) {
        if let anchor = arrivalAnchor, now.timeIntervalSince(anchor.at) < 1 { return }
        var anchor = selectedID
        if let follow = lastFocusFollow, follow.pid == pid, now.timeIntervalSince(follow.at) < 1,
           let from = follow.from, windows.contains(where: { $0.id == from }) {
            anchor = from
        }
        arrivalAnchor = anchor.map { ($0, now) }
    }

    /// Merges a freshly enumerated set of windows into the queue, preserving existing order.
    func reconcile(with discovered: [ManagedWindow]) {
        changeView { takeIn(discovered) }
        // The aim may have been what kept a group open, and have left it with its window.
        closeGroupLeftOpen()
    }

    private func takeIn(_ discovered: [ManagedWindow]) {
        let discoveredByID = Dictionary(uniqueKeysWithValues: discovered.map { ($0.id, $0) })
        let knownIDs = Set(windows.map(\.id))
        var arriving = discovered.filter { !knownIDs.contains($0.id) }
        let handoffs = tabHandoffs(vanished: windows.filter { discoveredByID[$0.id] == nil },
                                   arriving: &arriving, present: discovered.filter { knownIDs.contains($0.id) })
        for (old, new) in handoffs { handOff(old, to: new.id) }
        // If the selected window is about to disappear, where it was decides what comes next.
        let previousOrder = windows.map(\.id)
        orderBefore = previousOrder
        let vanishedSelection = selectedID.flatMap { id in
            discoveredByID[id] == nil ? windows.first { $0.id == id } : nil
        }
        let taken = Set(handoffs.values.map(\.id))
        noteAbsences(previousOrder.filter { discoveredByID[$0] == nil && handoffs[$0] == nil }, order: previousOrder)
        var next: [ManagedWindow] = []

        for existing in windows where !taken.contains(existing.id) {
            // A tab brought to the front stands where the tab it replaced stood.
            if let tab = handoffs[existing.id] {
                next.append(tab)
                continue
            }
            guard var updated = discoveredByID[existing.id] else { continue }
            updated.spaceID = updated.spaceID ?? existing.spaceID
            // AX only sees the active Space, so keep what we learned while the window was visible.
            updated.element = updated.element ?? existing.element
            if updated.title.isEmpty { updated.title = existing.title }
            next.append(updated)
        }

        // New windows land directly after the current one, the way a tiling WM inserts next to the
        // focused client, rather than at the far end of the queue.
        var fresh = arriving
        let late = lateTabs(arriving: arriving)
        // At the start every window is new, and none of them a new tab.
        if !windows.isEmpty { for window in arriving where late[window.id] == nil { latecomers[window.id] = Date() } }
        var back = absences.filter { absence in arriving.contains { $0.id == absence.key } }
        for id in back.keys { absences[id] = nil }
        // One that turns up on another workspace was closed and opened again there, which makes it a
        // new one. macOS fullscreen is no workspace, and going in or out of it is not moving away.
        back = back.filter { id, absence in
            guard let old = absence.spaceID, let new = arriving.first(where: { $0.id == id })?.spaceID, old != new else { return true }
            return !spaceOrder.contains(old) || !spaceOrder.contains(new)
        }

        returnFromFullscreen(&next, back: back, arriving: arriving, previousOrder: previousOrder)

        // A window opening on the empty workspace the user is on takes the marked place. One that is
        // back has a place of its own, and the one last in use there comes first.
        let fillers = emptySlot.map { slot in
            fresh.indices.filter { (fresh[$0].spaceID ?? currentSpaceID) == slot.spaceID }
        } ?? []
        if let slot = emptySlot,
           let filler = fillers.first(where: { fresh[$0].id == lastUsed[slot.spaceID] }) ?? fillers.first {
            let window = fresh.remove(at: filler)
            let index = back[window.id].flatMap { Self.place(of: window.id, in: next, from: $0.order) }
                ?? slot.beforeID.flatMap { id in next.firstIndex { $0.id == id } } ?? next.count
            next.insert(window, at: index)
            emptySlot = nil
            passSelection(to: window.id)
            slotFilledID = window.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                if self?.slotFilledID == window.id { self?.slotFilledID = nil }
            }
        }

        // One that was here before goes back where it was.
        let returning = fresh.filter { back[$0.id] != nil }
            .sorted { (back[$0.id]?.order.firstIndex(of: $0.id) ?? 0) < (back[$1.id]?.order.firstIndex(of: $1.id) ?? 0) }
        for window in returning {
            guard let order = back[window.id]?.order,
                  let index = Self.place(of: window.id, in: next, from: order) ?? (next.isEmpty ? 0 : nil) else { continue }
            next.insert(window, at: index)
            fresh.removeAll { $0.id == window.id }
            Diagnostics.note("back in the queue: \(window.appName) \(window.id)")
        }

        if !fresh.isEmpty {
            // Beside the window selected when the app began opening it, if that is still here.
            let anchor = arrivalAnchor
                .flatMap { anchor in Date().timeIntervalSince(anchor.at) < 5 ? anchor.id : nil }
                .flatMap { id in next.contains { $0.id == id } ? id : nil }
                ?? selectedID
            arrivalAnchor = nil
            // A window tiled with others stands for its whole layout: the new one goes after the
            // last of the tiled group, not between its windows.
            let anchorGroup = anchor.flatMap { tiledGroup(of: $0) }.map { Set($0.ids) } ?? []
            let insertionIndex = anchor
                .flatMap { id in next.lastIndex { $0.id == id || anchorGroup.contains($0.id) } }
                .map { $0 + 1 } ?? next.count
            next.insert(contentsOf: fresh, at: insertionIndex)
            if Diagnostics.isEnabled {
                Diagnostics.note("new \(fresh.map { "\($0.appName) \($0.id)" }.joined(separator: ", ")) "
                                 + "after \(anchor.map(String.init) ?? "none") (selected "
                                 + "\(selectedID.map(String.init) ?? "none"))")
            }
            // Opened from inside a group, a window belongs with the one it was opened beside: it
            // joins the group, rather than landing in the queue between the group's windows.
            if let anchor, let index = groups.firstIndex(where: { $0.id == openGroupID }),
               groups[index].ids.contains(anchor) {
                groups[index].ids.append(contentsOf: fresh.map(\.id))
            }
        }

        guard next != windows else {
            // Equality leaves out what the strip does not show, but the frame is how a switched tab
            // is matched to its window, and the element is how a window is reached at all.
            let moved = zip(next, windows).contains { new, old in
                new.frame != old.frame || (new.element != nil && old.element == nil)
            }
            if moved { windows = next }
            return
        }
        windows = next
        // One that was only out of the queue with its app hidden has not just been opened. One that was
        // closed has, even when its app kept it and shows the same one again.
        let opened = arriving.filter { back[$0.id]?.isHidden != true && late[$0.id] == nil }
        if !opened.isEmpty { onWindowsArrived?(opened) }
        // A window that has gone leaves its group; one window is not a group.
        if !groups.isEmpty {
            let present = Set(windows.map(\.id))
            for index in groups.indices { groups[index].ids.removeAll { !present.contains($0) } }
            groups.removeAll { $0.ids.count < 2 }
            if let openGroupID, !groups.contains(where: { $0.id == openGroupID }) { self.openGroupID = nil }
            if let inside = aimInsideGroupID, !groups.contains(where: { $0.id == inside }) { aimInsideGroupID = nil }
            dropStaleGroupLock()
        }
        rejoinGroups(back)
        // The selection went to the neighbour of a tab that was only being switched.
        if let passed = inheritance, selectedID == passed.to, late[passed.from] != nil {
            inheritance = nil
            passSelection(to: passed.from)
        }
        // A tiled window that has gone leaves its group; below two there is no layout left.
        if !tiledGroups.isEmpty {
            let present = Set(windows.map(\.id))
            for index in tiledGroups.indices {
                tiledGroups[index].ids.removeAll { !present.contains($0) }
            }
            tiledGroups.removeAll { $0.ids.count < 2 }
        }
        // A maximized window that has gone takes the covering with it.
        if let maximizedID, !windows.contains(where: { $0.id == maximizedID }) {
            self.maximizedID = nil
            placeBeforeMaximize = nil
        }
        if autoSortByWorkspace { sortByWorkspace() }
        if let vanished = vanishedSelection {
            followVanishedSelection(vanished, previousOrder: previousOrder)
        }
        updateEmptySlot()
        clampSelection()
    }

    /// The window that takes over when `id` closes: only for the one in use, since closing another
    /// from the strip is no reason to go anywhere.
    /// - Parameter along: windows closing in the same go.
    func successor(closing id: CGWindowID, along: Set<CGWindowID> = []) -> ManagedWindow? {
        guard id == selectedID, let window = selectedWindow else { return nil }
        // On the workspace in view, only a window that is also here can take over; with none left
        // the strip falls back to an empty slot once the window is gone.
        if let space = window.spaceID, space == currentSpaceID {
            return nearestWindow(on: space, to: window, in: windows.map(\.id), excluding: along)
        }
        guard let first = neighbour(after: id) else { return nil }
        return along.contains(first.id) ? visibleWindows.first { $0.id != id && !along.contains($0.id) } : first
    }

    func updateSpaces(_ spaces: [CGWindowID: UInt64]) {
        // Put back in one go: each write to the queue redraws every strip.
        var updated = windows
        for index in updated.indices {
            if let space = spaces[updated[index].id] { updated[index].spaceID = space }
        }
        guard updated != windows else { return }
        windows = updated
        if autoSortByWorkspace { sortByWorkspace() }
        updateEmptySlot()
        seatAim()
    }

    private func clampSelection() {
        if let selectedID, windows.contains(where: { $0.id == selectedID }) { return }
        // A fullscreen space goes with its window, and which desktop the user lands on is not known yet.
        if let space = currentSpaceID, !spaceOrder.isEmpty, !spaceOrder.contains(space), lastWindow(on: space) == nil {
            return passSelection(to: nil)
        }
        // On an empty workspace nothing is meant to be selected.
        passSelection(to: emptySlot != nil ? nil : (currentSpaceID.flatMap(lastWindow(on:)) ?? visibleWindows.first)?.id)
    }

    // MARK: - Selection

    func select(id: CGWindowID, announce: Bool) {
        guard let window = windows.first(where: { $0.id == id }) else { return }
        // Selecting a window inside a group steps into it, and selecting anything else steps out.
        let group = group(of: id)?.id
        if openGroupID != group { openGroupID = group }
        if Diagnostics.isEnabled, selectedID != id {
            Diagnostics.note("select \(window.appName) id=\(id) announce=\(announce)")
        }
        if selectedID != id { selectedID = id }
        inheritance = nil
        noteUse(of: id)
        if emptySlot != nil { emptySlot = nil }
        // Picking a window says where the user is now; an earlier note of where a window being
        // opened should go (one that never turned up, like a sheet) no longer applies.
        arrivalAnchor = nil
        if announce { announcement.send(window) }
    }

    /// Selects a window picked by name or key. One behind the fullscreen window ends fullscreen
    /// first, or it would be selected while out of the cycle.
    func selectWithinReach(id: CGWindowID, announce: Bool) {
        if let window = windows.first(where: { $0.id == id }), isCovered(window) { endFocus() }
        select(id: id, announce: announce)
    }

    /// Where the walk stands with the selection in a group that was stepped out of: on the group's
    /// tile, which is where its first window is, whichever of its windows is selected. The group's
    /// one stop is put there. Nil when the selection is anywhere else.
    private func placeOfClosedGroup(in stops: inout [ManagedWindow]) -> Int? {
        guard let selectedID, let group = group(of: selectedID), group.id != openGroupID, group.id != lockedGroupID,
              let stop = stops.firstIndex(where: { group.ids.contains($0.id) }) else { return nil }
        let window = stops.remove(at: stop)
        let ahead = Set(visibleWindows.prefix { !group.ids.contains($0.id) }.map(\.id))
        let place = stops.lastIndex { ahead.contains($0.id) }.map { $0 + 1 } ?? 0
        stops.insert(window, at: place)
        return place
    }

    /// Moves the selection by `delta` positions within the visible slice, wrapping around at the
    /// ends unless that is turned off. At an end with wrapping off, nothing changes.
    @discardableResult
    func cycle(by delta: Int) -> ManagedWindow? {
        var visible = cyclableWindows(backwards: delta < 0)
        guard !visible.isEmpty else { return nil }
        let steppedOutOf = placeOfClosedGroup(in: &visible)
        if Diagnostics.isEnabled, !groups.isEmpty {
            let stops = visible.map { "\($0.appName) \($0.id)\(group(of: $0.id).map { "/g\($0.id)" } ?? "")" }
            Diagnostics.note("cycle \(delta) from \(selectedID.map(String.init) ?? "none") "
                             + "open=\(openGroupID.map(String.init) ?? "none") stops: \(stops.joined(separator: ", "))")
        }
        let current = steppedOutOf ?? visible.firstIndex { $0.id == selectedID } ?? (delta > 0 ? -1 : visible.count)
        let next = step(from: current, by: delta, count: visible.count)
        guard wrapsAround || next != current else { return nil }
        let window = visible[next]
        select(id: window.id, announce: true)
        return window
    }

    /// Whether one cycle step from the selection, each way, would leave the open group it is in:
    /// what the group's strip marks so the step out is no surprise. Neither while the selection is
    /// outside an open group, or cycling is locked to it.
    var groupExitDirections: (forward: Bool, backward: Bool) {
        guard let open = openGroup, lockedGroupID != open.id,
              let selectedID, open.ids.contains(selectedID) else { return (false, false) }
        func leaves(_ delta: Int) -> Bool {
            let visible = cyclableWindows(backwards: delta < 0)
            guard let current = visible.firstIndex(where: { $0.id == selectedID }) else { return false }
            let next = step(from: current, by: delta, count: visible.count)
            return next != current && !open.ids.contains(visible[next].id)
        }
        return (leaves(1), leaves(-1))
    }

    /// Where a step of `delta` from `index` lands among `count` places: round the ends, or held
    /// at them with wrapping off.
    func step(from index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        if wrapsAround { return ((index + delta) % count + count) % count }
        return min(max(index + delta, 0), count - 1)
    }

    // MARK: - Reordering

    /// The maximized window and the windows it covers, which move through the queue as one.
    var maximizedGroupIDs: [CGWindowID] {
        // In a group, the windows it covers are the group's, which already moves as one.
        guard let maximizedID, group(of: maximizedID) == nil else { return [] }
        let group = visibleWindows.filter { $0.id == maximizedID || isCovered($0) }
        return group.count > 1 ? group.map(\.id) : []
    }

    /// Swaps the selected window with its neighbour `delta` positions away in the visible slice.
    func move(by delta: Int) {
        // A maximized window carries the windows it covers with it; they are one block in the queue.
        let group = maximizedGroupIDs
        if selectedID == maximizedID, !group.isEmpty {
            moveGroup(group, by: delta)
            return
        }
        let indices = visibleIndices
        guard let position = selectedVisiblePosition else { return }
        let target = position + delta
        guard indices.indices.contains(target) else { return }
        // Stepping past a group steps past all of it: the strip shows it as one entry, and a window
        // swapped in next to its first member would sit in the middle of it in the queue.
        let neighbour = windows[indices[target]]
        if let selectedID, self.group(of: selectedID)?.id != self.group(of: neighbour.id)?.id,
           let span = groupSpan(of: neighbour.id) {
            move(id: selectedID, toVisiblePosition: delta > 0 ? span.upperBound : span.lowerBound)
            return
        }
        // The same goes for a fullscreen window and what it covers.
        if let selectedID, group.contains(neighbour.id), !group.contains(selectedID) {
            moveGroup([selectedID], by: delta)
            return
        }
        noteManualReorder()
        windows.swapAt(indices[position], indices[target])
    }

    private func noteManualReorder() {
        ordersBeforeFullscreen = [:]
        guard autoSortByWorkspace else { return }
        autoSortByWorkspace = false
        onManualReorder?()
    }

    /// Moves a window, the selected one unless told otherwise, to the front of the visible slice.
    func moveToStart(_ id: CGWindowID? = nil) {
        guard let id = id ?? selectedID else { return }
        move(id: id, toVisiblePosition: 0)
    }

    func moveToEnd(_ id: CGWindowID? = nil) {
        guard let id = id ?? selectedID else { return }
        move(id: id, toVisiblePosition: visibleIndices.count - 1)
    }

    /// The window the selection should fall to once `id` is gone.
    func neighbour(after id: CGWindowID) -> ManagedWindow? {
        let visible = visibleWindows
        guard let position = visible.firstIndex(where: { $0.id == id }), visible.count > 1 else {
            return nil
        }
        return visible[position + 1 < visible.count ? position + 1 : position - 1]
    }

    /// First and last visible position of the run of windows sharing `id`'s workspace.
    func groupBounds(of id: CGWindowID) -> ClosedRange<Int>? {
        let visible = visibleWindows
        guard let position = visible.firstIndex(where: { $0.id == id }) else { return nil }
        let workspace = workspaceNumber(of: visible[position])

        var lower = position
        while lower > 0, workspaceNumber(of: visible[lower - 1]) == workspace { lower -= 1 }
        var upper = position
        while upper < visible.count - 1, workspaceNumber(of: visible[upper + 1]) == workspace {
            upper += 1
        }
        return lower...upper
    }

    /// Puts the queue back into a previously saved order.
    ///
    /// Greedy and forgiving: each saved key claims the first window still unplaced that matches it. A
    /// key left over then claims a window of the same application, since titles change, and those of
    /// windows on other workspaces cannot be read without Screen Recording access. Anything the save
    /// does not account for keeps its discovered position at the end.
    func applyOrder(keys: [String]) {
        var remaining = windows
        func claim(_ matches: (ManagedWindow) -> Bool) -> ManagedWindow? {
            remaining.firstIndex(where: matches).map { remaining.remove(at: $0) }
        }
        var placed = keys.map { key in claim { $0.orderKey == key } }
        for (slot, key) in keys.enumerated() where placed[slot] == nil {
            placed[slot] = claim { $0.isSameApp(asOrderKey: key) }
        }
        let ordered = placed.compactMap { $0 } + remaining

        guard ordered.map(\.id) != windows.map(\.id) else { return }
        windows = ordered
        if autoSortByWorkspace { sortByWorkspace() }
    }

    /// Groups the queue by workspace, in Mission Control order.
    ///
    /// The selected window closed. On the workspace the user is looking at, the selection moves to
    /// the nearest window left there, or to an empty slot when there is none — never to a window
    /// out of sight on another workspace.
    private func followVanishedSelection(_ vanished: ManagedWindow, previousOrder: [CGWindowID]) {
        guard let space = vanished.spaceID, space == currentSpaceID else { return }
        if let nearest = nearestWindow(on: space, to: vanished, in: previousOrder) {
            passSelection(to: nearest.id)
            inheritance = (vanished.id, nearest.id)
            onSelectionInherited?(nearest.id, vanished)
        } else {
            showEmptySlot(for: space)
        }
    }

    /// The workspace among `candidates` with no windows on it that lies closest to `origin` in the
    /// order given, the later one on a tie. `origin` itself counts when it is empty, unless it is
    /// to be left. Minimized windows are nowhere, so they do not occupy a workspace, and neither do
    /// the windows `ignoring` names — the ones about to leave.
    func nearestEmptySpace(to origin: UInt64, among candidates: [UInt64],
                           ignoring leaving: Set<CGWindowID> = [], includingOrigin: Bool = true) -> UInt64? {
        guard let start = candidates.firstIndex(of: origin) else { return nil }
        let occupied = Set(windows.filter { !$0.isMinimized && !leaving.contains($0.id) }.compactMap(\.spaceID))
        return candidates.indices
            .filter { !occupied.contains(candidates[$0]) && (includingOrigin || $0 != start) }
            .min { left, right in
                let (l, r) = (abs(left - start), abs(right - start))
                return l == r ? left > right : l < r
            }
            .map { candidates[$0] }
    }

    /// The window on `space` closest in `order` to where `window` sits, that one excluded.
    func nearestWindow(on space: UInt64, to window: ManagedWindow, in order: [CGWindowID],
                       excluding excluded: Set<CGWindowID> = []) -> ManagedWindow? {
        let id = window.id
        guard let origin = order.firstIndex(of: id) else { return nil }
        let here = visibleWindows
            .filter { $0.id != id && $0.spaceID == space && !$0.isMinimized && !excluded.contains($0.id) }
        // Monitors can share one workspace. The keyboard stays on its own while that has others.
        let monitor = monitorID(of: window)
        let near = here.filter { monitorID(of: $0) == monitor }
        return (near.isEmpty ? here : near)
            .min { left, right in
                let leftDistance = order.firstIndex(of: left.id).map { abs($0 - origin) } ?? .max
                let rightDistance = order.firstIndex(of: right.id).map { abs($0 - origin) } ?? .max
                return leftDistance < rightDistance
            }
    }

    /// Keeps the empty slot true to the workspace in view: shown whenever it has no windows, in the
    /// place a new window would go, and gone as soon as a window is there.
    /// - Parameter clearingSelection: also drop a selection left on another workspace. Only right
    ///   for arriving on the workspace: during a switch already under way, the selection is the
    ///   window being travelled to.
    func updateEmptySlot(clearingSelection: Bool = false) {
        // Before the first enumeration there is nothing to say.
        guard let current = currentSpaceID, !windows.isEmpty else { return }
        guard spaceOrder.contains(current) else {
            // A fullscreen space has no place in the queue, and its window is the one in use.
            if !spaceOrder.isEmpty, emptySlot != nil { emptySlot = nil }
            if selectedID == nil, let window = visibleWindows.first(where: { $0.spaceID == current }) {
                passSelection(to: window.id)
            }
            return
        }
        let occupied = windows.contains { $0.spaceID == current && !$0.isMinimized }

        if occupied {
            // Arriving from an empty workspace, or a window turning up on this one.
            guard emptySlot != nil || selectedID == nil else { return }
            if Diagnostics.isEnabled {
                let here = windows.filter { $0.spaceID == current && !$0.isMinimized }
                    .map { "\($0.appName) \($0.id)" }
                Diagnostics.note("empty slot cleared on space \(current): \(here.joined(separator: ", "))")
            }
            emptySlot = nil
            if selectedID == nil {
                passSelection(to: lastWindow(on: current)?.id)
            }
        } else if emptySlot?.spaceID != current || emptySlot?.beforeID != slotAnchor(for: current) {
            let keep = clearingSelection ? nil : selectedID
            showEmptySlot(for: current)
            if let keep { passSelection(to: keep) }
        }
    }

    /// The window last selected on each workspace.
    private var lastUsed: [UInt64: CGWindowID] = [:]

    private func noteUse(of id: CGWindowID?) {
        guard let id, let space = windows.first(where: { $0.id == id })?.spaceID else { return }
        lastUsed[space] = id
    }

    /// Where to carry on, on a workspace, which is the window last in use there, else the first one.
    private func lastWindow(on space: UInt64) -> ManagedWindow? {
        let here = visibleWindows.filter { $0.spaceID == space && !$0.isMinimized }
        return here.first { $0.id == lastUsed[space] } ?? here.first
    }

    /// The window a shortcut means on a desktop just arrived at, which is the selected one, else the one last
    /// in use there, else the one in front. Looks at the whole queue, as the strip may not have
    /// caught up with the desktop yet.
    func windowInUse(on space: UInt64, frontToBack: @autoclosure () -> [CGWindowID] = []) -> ManagedWindow? {
        if let selected = selectedWindow, selected.spaceID == space { return selected }
        let here = windows.filter { $0.spaceID == space && !$0.isMinimized }
        guard !here.isEmpty else { return nil }
        if let last = here.first(where: { $0.id == lastUsed[space] }) { return last }
        return frontToBack().lazy.compactMap { id in here.first { $0.id == id } }.first ?? here.first
    }

    /// The first window of a later workspace, which a new window on `space` would go in front of.
    private func slotAnchor(for space: UInt64) -> CGWindowID? {
        guard let rank = spaceOrder.firstIndex(of: space) else { return nil }
        return windows.first { window in
            guard let other = window.spaceID.flatMap({ spaceOrder.firstIndex(of: $0) }) else { return false }
            return other > rank
        }?.id
    }

    /// Leaves the user on a workspace with no windows: nothing selected, and a marker where that
    /// workspace's windows would sit in the queue.
    func showEmptySlot(for space: UInt64) {
        if Diagnostics.isEnabled, emptySlot?.spaceID != space {
            Diagnostics.note("empty slot shown for space \(space)")
        }
        passSelection(to: nil)
        emptySlot = EmptySlot(spaceID: space, beforeID: slotAnchor(for: space))
    }

    /// The marker's place among the windows the strip shows.
    var slotPlacement: StripLayout.SlotPlacement? {
        guard let emptySlot else { return nil }
        return place(ofSlotBefore: emptySlot.beforeID, among: visibleWindows)
    }

    private func place(ofSlotBefore id: CGWindowID?, among windows: [ManagedWindow]) -> StripLayout.SlotPlacement {
        guard let id, windows.contains(where: { $0.id == id }) else { return .end }
        return .before(id)
    }

    /// Records that windows now live on `space` and moves them in the queue to where that workspace's
    /// windows are: after its last one, or, when it had none, just before the first window of a
    /// later workspace. Their order among themselves is kept.
    func relocate(_ ids: [CGWindowID], toSpace space: UInt64) {
        let moving = Set(ids)
        guard !moving.isEmpty, let targetRank = spaceOrder.firstIndex(of: space) else { return }

        var moved = windows.filter { moving.contains($0.id) }
        for index in moved.indices { moved[index].spaceID = space }
        var rest = windows.filter { !moving.contains($0.id) }

        let insertion: Int
        if let last = rest.lastIndex(where: { $0.spaceID == space }) {
            insertion = last + 1
        } else if let later = rest.firstIndex(where: { window in
            window.spaceID.flatMap { spaceOrder.firstIndex(of: $0) }.map { $0 > targetRank } ?? false
        }) {
            insertion = later
        } else {
            insertion = rest.count
        }
        rest.insert(contentsOf: moved, at: insertion)
        windows = rest
        updateEmptySlot()
        seatAim()
    }

    /// The last of these windows that is on that workspace.
    func last(of ids: [CGWindowID], onSpace space: UInt64) -> ManagedWindow? {
        ids.reversed().lazy.compactMap { id in self.windows.first { $0.id == id && $0.spaceID == space } }.first
    }

    /// Windows sent to a workspace are there. Those that were already keep their place.
    func arrived(_ ids: [CGWindowID], onSpace space: UInt64) {
        let there = Set(windows.filter { $0.spaceID == space }.map(\.id))
        relocate(ids.filter { !there.contains($0) }, toSpace: space)
    }

    /// The sort is stable, so the order the user arranged inside a workspace is kept; windows whose
    /// workspace cannot be resolved (a minimised window has none) collect at the end.
    func sortByWorkspace() {
        let order = spaceOrder
        func rank(_ window: ManagedWindow) -> Int {
            guard let space = window.spaceID,
                  let index = order.firstIndex(of: space)
            else { return Int.max }
            return index
        }

        let sorted = windows.enumerated()
            .sorted { left, right in
                let leftRank = rank(left.element)
                let rightRank = rank(right.element)
                return leftRank == rightRank ? left.offset < right.offset : leftRank < rightRank
            }
            .map(\.element)

        guard sorted.map(\.id) != windows.map(\.id) else { return }
        windows = sorted
    }

    /// Moves a group of windows to an absolute slot within the visible slice, keeping them
    /// together and in their own order — what dragging the collapsed tile does.
    func move(ids: [CGWindowID], toVisiblePosition target: Int) {
        let moving = Set(ids)
        let visible = visibleWindows
        let group = visible.filter { moving.contains($0.id) }
        guard !group.isEmpty, group.count < visible.count else { return }
        noteManualReorder()

        var order = visible.filter { !moving.contains($0.id) }
        let destination = min(max(target, 0), order.count)
        order.insert(contentsOf: group, at: destination)
        arrangeVisible(order)
    }

    /// Moves one window to an absolute slot within the visible slice, leaving windows the current
    /// scope hides where they are.
    func move(id: CGWindowID, toVisiblePosition target: Int) {
        let group = maximizedGroupIDs
        if id == maximizedID, !group.isEmpty {
            move(ids: group, toVisiblePosition: target)
            return
        }
        let indices = visibleIndices
        guard let position = visibleWindows.firstIndex(where: { $0.id == id }),
              indices.indices.contains(target),
              position != target
        else { return }
        noteManualReorder()

        let sourceIndex = indices[position]
        // Changed as a whole, as in `beginFocus`.
        var next = windows
        let window = next.remove(at: sourceIndex)
        // Where the other visible windows are with this one out.
        let remaining = indices.filter { $0 != sourceIndex }.map { $0 > sourceIndex ? $0 - 1 : $0 }
        let insertionIndex: Int
        if target <= 0 {
            insertionIndex = remaining.first ?? 0
        } else if target >= remaining.count {
            insertionIndex = (remaining.last.map { $0 + 1 }) ?? next.count
        } else {
            insertionIndex = remaining[target]
        }
        next.insert(window, at: min(insertionIndex, next.count))
        windows = next
        seatAim()
    }
}
