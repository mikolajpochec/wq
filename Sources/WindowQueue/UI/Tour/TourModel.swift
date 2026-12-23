import AppKit
import Carbon.HIToolbox
import Combine

/// The tour's pages, in order.
enum TourPage: Int, CaseIterable, Identifiable {
    case welcome, basics, aiming, tiling, setup, tips, done

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: return "Welcome"
        case .basics: return "Focus"
        case .aiming: return "Aiming"
        case .tiling: return "Tiling"
        case .setup: return "Setup"
        case .tips: return "Tips"
        case .done: return "All set"
        }
    }

    /// The pretend desktop answers the keys on these pages.
    var isInteractive: Bool { self != .setup && self != .done }

    var windows: [SimWindow] {
        switch self {
        case .tiling: return [.xcode, .simulator, .safari, .terminal]
        case .aiming: return [.safari, .notes, .terminal, .mail, .music]
        default: return [.safari, .notes, .terminal, .mail]
        }
    }

    /// The Welcome page's demo, the keys shown as it presses them. It loops until the user does
    /// anything; the lesson pages have none — they are the user's to try from the start, and a
    /// desktop moving on its own there read as canned rather than responsive. (The tips preview
    /// each tip in turn instead; see `TourTip`.)
    var demo: [TourModel.DemoStep] {
        guard self == .welcome else { return [] }
        return [.wait(1), .action(.cycleNext), .wait(1), .action(.cycleNext), .wait(1.2), .superTap,
                .wait(0.8), .key(.previous), .wait(0.6), .key(.previous), .wait(0.6), .key(.next, extend: true),
                .wait(0.6), .key(.next, extend: true), .wait(1), .key(.into), .wait(0.9), .key(.enter), .wait(1.8),
                .superTap, .wait(0.7), .key(.cancel), .wait(1), .action(.cycleNext), .wait(1.5)]
    }
}

/// One of the tips on the last page: what it does, its keys, and a preview on the pretend desktop
/// that the user then tries.
struct TourTip: Identifiable {
    /// One of a tip's shortcuts, and what the pretend desktop records once it has been used.
    struct Goal {
        let keys: String
        let event: TourEvent
        /// What to do, for the "Your turn" card.
        var task = ""
        /// The keys to press for it, one cap each, where `keys` alone doesn't say.
        var press: [String]?
    }

    let id: String
    let symbol: String
    let title: String
    let goals: [Goal]
    let text: String
    /// What to try, for the "Your turn" card.
    let hint: String
    let setup: SimSetup
    let preview: [TourModel.DemoStep]

    var keys: [String] { goals.map(\.keys) }

    func used(_ goal: Goal, in done: Set<TourEvent>) -> Bool { done.contains(goal.event) }

    /// Every one of the tip's shortcuts has been used.
    func isDone(_ done: Set<TourEvent>) -> Bool { goals.allSatisfy { done.contains($0.event) } }
}

/// Drives the tour: which page is up, the demo or preview playing on it, and the keys the user tries.
final class TourModel: ObservableObject {
    enum DemoKey { case next, previous, into, enter, cancel, all }

    enum DemoStep {
        /// A shortcut pressed with its full combo.
        case action(HotkeyAction)
        /// A shortcut's key alone, as aiming mode takes it.
        case bareAction(HotkeyAction)
        case key(DemoKey, extend: Bool = false, carry: Bool = false)
        case superTap
        case click(Int)
        /// Typed into the search panel.
        case type(String)
        /// A key on its own, as pressed after a quick mark shortcut.
        case press(Int)
        /// The pretend pointer goes to an icon of the strip (nil hides it).
        case pointer(Int?)
        case lift(Int)
        case dragStep(Int)
        case drop
        case wait(TimeInterval)
    }

    @Published private(set) var page: TourPage = .welcome
    @Published private(set) var demoPlaying = false
    /// When the demo started and how long it runs, for its progress bar.
    @Published private(set) var demoStarted = Date.distantPast
    @Published private(set) var demoLength: TimeInterval = 1
    /// The desktop is the user's and they haven't done anything yet: it says it's their turn, so it
    /// is not mistaken for something predefined.
    @Published private(set) var awaitingUser = false
    /// The tip on show, until the user goes on or picks another one.
    @Published private(set) var tipIndex = 0
    let sim = TourSim()
    let store: PreferencesStore
    private var demoWork: [DispatchWorkItem] = []
    private var simWatch: AnyCancellable?
    /// The tips the user has done on the desktop, ticked in the list.
    @Published private(set) var finishedTips: Set<String> = []

    /// Tips other than the tour's own, for a showcase built on the same desktop (What's New).
    private let tipSource: ((TourModel) -> [TourTip])?
    /// Return goes on to the next step. Off where the window's own buttons take it (What's New).
    var takesReturn = true

    init(store: PreferencesStore, tips tipSource: ((TourModel) -> [TourTip])? = nil) {
        self.store = store
        self.tipSource = tipSource
        sim.reset(TourPage.welcome.windows)
        // `objectWillChange` fires before the change lands; look on the next turn.
        simWatch = sim.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.markTipIfDone() }
        }
    }

    var prefs: Preferences { store.prefs }

    /// Starts anew on `page`, as when the window is opened again. No tip counts as done, or the
    /// tour would have none left to move on to.
    func start(at page: TourPage = .welcome, scheduled: Bool = true) {
        finishedTips = []
        show(page, scheduled: scheduled)
    }

    /// - Parameter scheduled: off, the demo is only marked as playing and its steps are left for
    ///   the caller to `run` — for rendering the tour without timers.
    func show(_ page: TourPage, scheduled: Bool = true) {
        stopDemo()
        awaitingUser = false
        self.page = page
        sim.clearDone()
        if page == .tips {
            showTip(0, scheduled: scheduled)
            return
        }
        resetDesktop()
        if page.demo.isEmpty {
            awaitingUser = page.isInteractive
        } else {
            playDemo(scheduled: scheduled)
        }
    }

    func next() {
        if let next = TourPage(rawValue: page.rawValue + 1) { show(next) }
    }

    func back() {
        if let previous = TourPage(rawValue: page.rawValue - 1) { show(previous) }
    }

    func stop() {
        stopDemo()
    }

    /// What the user has done on this page; the demo's own doings don't count.
    var done: Set<TourEvent> { demoPlaying ? [] : sim.done }

    // MARK: - Going on

    /// The user has tried everything the page or the tip asks for.
    var isStepDone: Bool {
        if let tip = currentTip { return !demoPlaying && (finishedTips.contains(tip.id) || tip.isDone(sim.done)) }
        let tasks = self.tasks
        return !tasks.isEmpty && tasks.allSatisfy { done.contains($0.event) }
    }

    /// Return goes on from here. Nothing in the tour moves on by itself. A page with things to try waits
    /// for them, and the desktop comes first while it has a use for the key.
    var returnContinues: Bool {
        guard takesReturn else { return false }
        switch page {
        case .done: return false
        case .setup: return true
        case .welcome: return demoPlaying || !sim.usesReturn
        case .basics, .aiming, .tiling, .tips: return isStepDone && !sim.usesReturn
        }
    }

    /// How to go on once everything asked for is done: the keys to press in turn, and where they lead.
    struct ContinueHint: Equatable {
        let keys: [String]
        let text: String
    }

    /// Nil until then, and on the pages with nothing to do. While the desktop has a use for Return, the
    /// keys start with the way out of there.
    var continueHint: ContinueHint? {
        guard takesReturn, isStepDone else { return nil }
        let text: String
        if page == .tips {
            text = nextTipIndex(after: tipIndex) == nil ? "to finish the tips" : "for the next tip"
        } else {
            guard let next = TourPage(rawValue: page.rawValue + 1) else { return nil }
            text = "to go on to \(next.title)"
        }
        return ContinueHint(keys: Array(repeating: "esc", count: sim.escapesToLeave) + ["↩"], text: text)
    }

    /// The next tip to do, or the next page once there is none.
    func goOn() {
        if page == .tips, let next = nextTipIndex(after: tipIndex) {
            showTip(next)
        } else {
            next()
        }
    }

    /// One thing the user is asked to try: the keys to press, if any, and what they do.
    struct Task {
        let event: TourEvent
        let keys: [String]
        let text: String
    }

    /// The first thing still to do.
    var nextTask: Task? { demoPlaying ? nil : tasks.first { !isDone($0) } }

    /// A tip done before stays done when it comes up again.
    func isDone(_ task: Task) -> Bool { isStepDone || done.contains(task.event) }

    /// What a lesson page or a tip asks the user to try.
    var tasks: [Task] {
        switch page {
        case .basics:
            return [Task(event: .cycled, keys: [combo(.cycleNext)], text: "Go to the next window"),
                    Task(event: .moved, keys: [combo(.moveLeft)], text: "Move the window"),
                    Task(event: .clicked, keys: [], text: "Click an icon in the strip")]
        case .aiming:
            return [Task(event: .aimed, keys: [superSymbol], text: "Tap it on its own to aim"),
                    Task(event: .aimedThree, keys: ["⇧]"], text: "Aim at three windows"),
                    Task(event: .confirmed, keys: ["↩"], text: "Focus the aimed window")]
        case .tiling:
            return [Task(event: .aimed, keys: [superSymbol], text: "Tap it on its own to aim"),
                    Task(event: .tiled, keys: ["⇧]", intoArrow, "↩"], text: "Tile two windows"),
                    Task(event: .reorderedTiles, keys: [superSymbol, "\(superSymbol)["], text: "Aim and reorder them"),
                    Task(event: .secondLayout, keys: [], text: "Tile in another layout")]
        case .tips:
            return currentTip?.goals.map { Task(event: $0.event, keys: $0.press ?? [$0.keys], text: $0.task) } ?? []
        default:
            return []
        }
    }

    // MARK: - Tips

    var currentTip: TourTip? { page == .tips ? tips[safe: tipIndex] : nil }

    /// Previews a tip; when it ends the desktop is the user's, still on this tip.
    func showTip(_ index: Int, scheduled: Bool = true) {
        guard tips.indices.contains(index) else { return }
        tipIndex = index
        playDemo(scheduled: scheduled)
    }

    /// The user picked a tip from the list: its preview plays once.
    func pickTip(_ index: Int) {
        showTip(index)
    }

    /// The user has used every one of the tip's shortcuts, so it is ticked in the list. It stays up
    /// until they go on.
    private func markTipIfDone() {
        guard page == .tips, !demoPlaying, let tip = currentTip, tip.isDone(sim.done), !finishedTips.contains(tip.id) else { return }
        finishedTips.insert(tip.id)
    }

    /// The first tip after `index` the user hasn't done, wrapping round; nil once all are done.
    func nextTipIndex(after index: Int) -> Int? {
        let all = tips
        return (1..<max(all.count, 1)).lazy.map { (index + $0) % all.count }.first { !self.finishedTips.contains(all[$0].id) }
    }

    var tips: [TourTip] {
        if let tipSource { return tipSource(self) }
        let superKey = superSymbol
        let launcher = prefs.launcher.title
        var tips = [
            TourTip(id: "workspaces", symbol: "square.grid.3x3", title: "Workspaces",
                    goals: [.init(keys: "\(combo(.space1))…9", event: .switchedSpace, task: "Go to workspace 2", press: [combo(.space2)]), .init(keys: "\(combo(.moveToSpace1))…9", event: .movedToSpace, task: "Take the window to workspace 1", press: [combo(.moveToSpace1)]),
                            .init(keys: combo(.goToEmptySpace), event: .wentToEmptySpace, task: "Find an empty workspace")],
                    text: "\(combo(.space1))…9 go to workspace N; \(combo(.moveToSpace1))…9 take the window along. \(combo(.goToEmptySpace)) finds an empty one.",
                    hint: "\(combo(.space2)), \(combo(.moveToSpace1)) and \(combo(.goToEmptySpace))",
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail], spaces: [3: 2, 4: 2], spaceCount: 3),
                    preview: [.wait(0.8), .action(.space2), .wait(1.3), .action(.space1), .wait(1.1), .action(.cycleNext),
                              .wait(0.9), .action(.moveToSpace2), .wait(1.5), .action(.goToEmptySpace), .wait(1.4),
                              .action(.space1), .wait(1.2)]),
            TourTip(id: "search", symbol: "magnifyingglass", title: "Search",
                    goals: [.init(keys: combo(.search), event: .searched, task: "Open the search")],
                    text: "Find any window by typing part of its name; ↩ goes there.",
                    hint: "\(combo(.search)) to open the search",
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail, .music]),
                    preview: [.wait(0.8), .action(.search), .wait(0.8), .type("t"), .wait(0.35), .type("e"), .wait(0.35),
                              .type("r"), .wait(1.1), .key(.enter), .wait(1.6)]),
            TourTip(id: "launcher", symbol: "sparkle.magnifyingglass", title: "Launcher",
                    goals: [.init(keys: combo(.openLauncher), event: .launched, task: "Open \(launcher)"), .init(keys: "\(superKey) \(superKey)", event: .doubleTapped, task: "Tap it twice, quickly", press: [superKey, superKey])],
                    text: "\(combo(.openLauncher)) opens \(launcher). Two quick taps of \(superKey): \(prefs.superDoubleTapAction?.title.lowercased() ?? "focus the aimed window").",
                    hint: "\(combo(.openLauncher)), then tap \(superKey) twice",
                    setup: SimSetup(windows: [.safari, .notes, .terminal]),
                    preview: [.wait(0.8), .action(.openLauncher), .wait(2.3), .superTap, .wait(0.15), .superTap, .wait(2.3)]),
            TourTip(id: "maximize", symbol: "arrow.up.left.and.arrow.down.right", title: "Maximize",
                    goals: [.init(keys: combo(.maximizeWindow), event: .maximized, task: "Fill the screen")],
                    text: "\(combo(.maximizeWindow)) fills the screen beside the strip, and the window stays that size. A tiled window leaves its layout.",
                    hint: combo(.maximizeWindow),
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail]),
                    preview: [.wait(0.8), .action(.maximizeWindow), .wait(1.6), .action(.cycleNext), .wait(1.2),
                              .action(.maximizeWindow), .wait(1.6)]),
            TourTip(id: "fullscreen", symbol: "arrow.up.backward.and.arrow.down.forward.square", title: "Fullscreen",
                    goals: [.init(keys: combo(.toggleMaximize), event: .fullscreened, task: "Go fullscreen"), .init(keys: "\(combo(.toggleMaximize)) again", event: .restored, task: "Put the window back", press: [combo(.toggleMaximize)])],
                    text: "\(combo(.toggleMaximize)) is a visit, not a new size. The window goes fullscreen over its layout; \(combo(.toggleMaximize)) again puts it back exactly where it was, the layout untouched.",
                    hint: "\(combo(.toggleMaximize)) to go fullscreen, then \(combo(.toggleMaximize)) again to come back",
                    setup: SimSetup(windows: [.safari, .notes, .terminal],
                                    tiled: [SimWindow.safari.id, SimWindow.notes.id, SimWindow.terminal.id]),
                    preview: [.wait(1), .action(.toggleMaximize), .wait(1.8), .action(.toggleMaximize), .wait(1.4), .action(.cycleNext),
                              .wait(1), .action(.toggleMaximize), .wait(1.8), .action(.toggleMaximize), .wait(1.4)]),
            TourTip(id: "close", symbol: "xmark.square", title: "Close windows",
                    goals: [.init(keys: combo(.closeWindow), event: .closed, task: "Close the window"), .init(keys: "Q while aiming", event: .closedWhileAiming, task: "Aim and close", press: [superKey, "Q"])],
                    text: "\(combo(.closeWindow)) closes the selected window and hands the selection to the next one. While aiming, Q alone closes the aimed window.",
                    hint: "\(combo(.closeWindow)), then tap \(superKey), aim and press Q",
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail]),
                    preview: [.wait(0.8), .action(.closeWindow), .wait(1.4), .superTap, .wait(0.7), .key(.next), .wait(0.7),
                              .bareAction(.closeWindow), .wait(1.6)]),
            TourTip(id: "declutter", symbol: "rectangle.3.group", title: "Declutter",
                    goals: [.init(keys: combo(.declutter), event: .decluttered, task: "Bring every window into view")],
                    text: "Every window in view at once, none on top of another, resized as little as possible.",
                    hint: combo(.declutter),
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail]),
                    preview: [.wait(1), .action(.declutter), .wait(2.6)]),
            TourTip(id: "capture", symbol: "camera.viewfinder", title: "Picture or video",
                    goals: [.init(keys: combo(.screenshotWindow), event: .pictured, task: "Take a picture"), .init(keys: combo(.toggleRecording), event: .videoSaved, task: "Start a video, again to stop")],
                    text: "\(combo(.screenshotWindow)) takes a picture, \(combo(.toggleRecording)) starts and stops a video, of the one window, not the screen.",
                    hint: "\(combo(.screenshotWindow)), then \(combo(.toggleRecording)) to start and stop",
                    setup: SimSetup(windows: [.safari, .notes, .terminal]),
                    preview: [.wait(0.8), .action(.screenshotWindow), .wait(1.5), .action(.toggleRecording), .wait(2.4),
                              .action(.toggleRecording), .wait(1.5)]),
            TourTip(id: "invisible", symbol: "eye.slash", title: "Invisible strip",
                    goals: [.init(keys: combo(.toggleInvisibleStrip), event: .hidStrip, task: "Hide the strip"), .init(keys: superKey, event: .peekedStrip, task: "Tap it to see the strip")],
                    text: "Hide the strip and get its room back; it shows up again whenever aiming mode opens.",
                    hint: "\(combo(.toggleInvisibleStrip)), then tap \(superKey) to see the strip",
                    setup: SimSetup(windows: [.safari, .notes, .terminal]),
                    preview: [.wait(0.8), .action(.toggleInvisibleStrip), .wait(1.4), .superTap, .wait(1.3), .key(.cancel),
                              .wait(1), .action(.toggleInvisibleStrip), .wait(1.3)]),
            TourTip(id: "marks", symbol: "bookmark", title: "Bind a window to a key",
                    goals: [.init(keys: "\(combo(.bindWindowKey)) 1", event: .boundKey, task: "Bind the window to 1", press: [combo(.bindWindowKey), "1"]), .init(keys: "\(combo(.jumpToKey)) 1", event: .jumpedToKey, task: "Jump back to it", press: [combo(.jumpToKey), "1"])],
                    text: "\(combo(.bindWindowKey)), then any key, binds the window to that key; \(combo(.jumpToKey)), then the key, jumps back to it from anywhere. \(combo(.bindAppKey)) binds the whole app instead.",
                    hint: "\(combo(.bindWindowKey)) then 1, go to another window, then \(combo(.jumpToKey)) then 1",
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail]),
                    preview: [.wait(0.8), .action(.bindWindowKey), .wait(1.2), .press(kVK_ANSI_1), .wait(1.3), .action(.cycleNext),
                              .wait(0.7), .action(.cycleNext), .wait(1), .action(.jumpToKey), .wait(1.2), .press(kVK_ANSI_1),
                              .wait(1.8)]),
            TourTip(id: "drag", symbol: "hand.draw", title: "Drag and drop",
                    goals: [.init(keys: "Drag an icon", event: .dropped, task: "Drag an icon along the strip", press: [])],
                    text: "Drag an icon along the strip to reorder the queue.",
                    hint: "Drag an icon along the strip",
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail]),
                    preview: [.wait(0.6), .pointer(SimWindow.mail.id), .wait(0.8), .lift(SimWindow.mail.id), .wait(0.4),
                              .dragStep(-1), .wait(0.45), .dragStep(-1), .wait(0.45), .dragStep(-1), .wait(0.6), .drop,
                              .wait(0.8), .pointer(nil), .wait(1)]),
            TourTip(id: "groups", symbol: "square.stack.3d.up", title: "Groups",
                    goals: [.init(keys: "\(superKey) ⇧] G", event: .grouped, task: "Group two windows", press: [superKey, "⇧]", "G"]), .init(keys: combo(.toggleGroupLock), event: .locked, task: "Lock cycling to the group"),
                            .init(keys: combo(.cycleNext), event: .cycledLocked, task: "Go through the group")],
                    text: "Tap \(superKey), aim at two or more windows with ⇧], then G: they share one place in the strip and open in a strip of their own. \(combo(.toggleGroupLock)) locks cycling to the group (and unlocks it); \(combo(.toggleGroup)) ungroups.",
                    hint: "tap \(superKey), ⇧], G, then \(combo(.toggleGroupLock)) and \(combo(.cycleNext))",
                    setup: SimSetup(windows: [.safari, .notes, .terminal, .mail, .music]),
                    preview: [.wait(0.8), .superTap, .wait(0.8), .key(.next, extend: true), .wait(0.8), .bareAction(.toggleGroup),
                              .wait(1.4), .action(.toggleGroupLock), .wait(1.2), .action(.cycleNext), .wait(0.9),
                              .action(.cycleNext), .wait(1), .action(.toggleGroupLock), .wait(1.3)]),
        ]
        if prefs.multiMonitorMode {
            tips.insert(TourTip(id: "monitors", symbol: "display.2", title: "Monitors",
                                goals: [.init(keys: combo(.focusNextMonitor), event: .switchedMonitor, task: "Go to the next monitor"), .init(keys: combo(.moveToNextMonitor), event: .movedToMonitor, task: "Take the window along")],
                                text: "Each monitor has its own strip. \(combo(.focusNextMonitor)) goes to the next monitor, \(combo(.moveToNextMonitor)) takes the window along; \(combo(.focusMonitor1))…4 go to monitor N.",
                                hint: "\(combo(.focusNextMonitor)), then \(combo(.moveToNextMonitor))",
                                setup: SimSetup(windows: [.safari, .notes, .terminal, .mail], monitors: [3: 1, 4: 1], monitorCount: 2),
                                preview: [.wait(0.9), .action(.focusNextMonitor), .wait(1.4), .action(.focusNextMonitor), .wait(1.3),
                                          .action(.moveToNextMonitor), .wait(1.6), .action(.focusNextMonitor), .wait(1.3)]),
                        at: 1)
        }
        return tips
    }

    // MARK: - Demo

    private var demoSteps: [DemoStep] { currentTip?.preview ?? page.demo }

    private func resetDesktop() {
        if let tip = currentTip {
            sim.reset(tip.setup)
        } else {
            sim.reset(page.windows)
        }
    }

    /// Plays the demo (or the tip's preview) from the start.
    func playDemo(scheduled: Bool = true) {
        stopDemo()
        resetDesktop()
        awaitingUser = false
        demoPlaying = true
        guard scheduled else { return }
        var at: TimeInterval = 0
        var lastStep: TimeInterval = 0
        for step in demoSteps {
            if case .wait(let seconds) = step {
                at += seconds
                continue
            }
            let work = DispatchWorkItem { [weak self] in self?.run(step) }
            demoWork.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + at, execute: work)
            lastStep = at
        }
        demoStarted = Date()
        // A tip's preview ends as soon as its last step has had a moment to show.
        demoLength = page == .tips ? lastStep + 1.2 : at + 0.6
        let end = DispatchWorkItem { [weak self] in self?.demoEnded() }
        demoWork.append(end)
        DispatchQueue.main.asyncAfter(deadline: .now() + demoLength, execute: end)
    }

    /// The Welcome demo loops; a tip's preview hands the desktop to the user, on the same tip.
    private func demoEnded() {
        guard page == .tips else {
            playDemo()
            return
        }
        finishDemo()
    }

    /// Ends the demo and gives the desktop, back as it started, to the user.
    func finishDemo() {
        stopDemo()
        resetDesktop()
        sim.clearDone()
        awaitingUser = page.isInteractive
    }

    private func stopDemo() {
        demoWork.forEach { $0.cancel() }
        demoWork = []
        demoPlaying = false
    }

    /// The user pressed a key, clicked or dragged: the demo makes way at once, the desktop starts
    /// afresh, and the tips stay on this one.
    func takeOver() {
        awaitingUser = false
        guard demoPlaying else { return }
        stopDemo()
        resetDesktop()
        sim.clearDone()
    }

    func run(_ step: DemoStep) {
        Self.perform(step, on: sim, prefs: prefs)
    }

    /// Plays one step on a pretend desktop, with the keys the given settings bind.
    static func perform(_ step: DemoStep, on sim: TourSim, prefs: Preferences) {
        switch step {
        case .action(let action):
            let combo = prefs.combo(for: action)
            sim.press(keyCode: Int(combo.keyCode), flags: flags(combo.modifiers), prefs: prefs)
        case .bareAction(let action):
            sim.press(keyCode: Int(prefs.combo(for: action).keyCode), flags: [], prefs: prefs)
        case .key(let key, let extend, let carry):
            var flags: NSEvent.ModifierFlags = []
            if extend { flags.insert(.shift) }
            if carry { flags.formUnion(prefs.superModifier.eventFlags) }
            sim.press(keyCode: keyCode(key, prefs: prefs), flags: flags, prefs: prefs)
        case .superTap:
            sim.superTap(symbol: prefs.superModifier.symbol, doubleTap: prefs.superDoubleTapAction)
        case .click(let id):
            sim.click(id)
        case .type(let text):
            sim.type(text)
        case .press(let keyCode):
            sim.press(keyCode: keyCode, flags: [], prefs: prefs)
        case .pointer(let id):
            sim.point(at: id)
        case .lift(let id):
            sim.beginDrag(id)
        case .dragStep(let step):
            sim.drag(by: step)
        case .drop:
            sim.endDrag()
        case .wait:
            break
        }
    }

    private static func keyCode(_ key: DemoKey, prefs: Preferences) -> Int {
        switch key {
        // [ and ] move along the queue whichever side the strip is on; the arrows work too.
        case .next: return kVK_ANSI_RightBracket
        case .previous: return kVK_ANSI_LeftBracket
        case .into:
            switch prefs.stripSide {
            case .left: return kVK_RightArrow
            case .right: return kVK_LeftArrow
            case .top: return kVK_DownArrow
            case .bottom: return kVK_UpArrow
            }
        case .enter: return kVK_Return
        case .cancel: return kVK_Escape
        case .all: return kVK_ANSI_A
        }
    }

    private static func flags(_ carbon: UInt32) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbon & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbon & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbon & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return flags
    }

    // MARK: - The user's turn

    @discardableResult
    func handleKey(keyCode: Int, flags: NSEvent.ModifierFlags, characters: String? = nil, isRepeat: Bool = false) -> Bool {
        if [kVK_Return, kVK_ANSI_KeypadEnter].contains(keyCode), flags.isDisjoint(with: [.command, .option, .control, .shift]),
           returnContinues {
            // Held down, it would run through the tour.
            if !isRepeat { goOn() }
            return true
        }
        guard page.isInteractive else { return false }
        // The user is trying it: whatever the key, the demo stops at once.
        takeOver()
        return sim.press(keyCode: keyCode, flags: flags, prefs: prefs, characters: characters)
    }

    func superTap() {
        guard page.isInteractive else { return }
        takeOver()
        sim.superTap(symbol: prefs.superModifier.symbol, doubleTap: prefs.superDoubleTapAction)
    }

    func click(_ id: Int) {
        takeOver()
        sim.click(id)
    }

    // MARK: - Words

    func combo(_ action: HotkeyAction) -> String { prefs.combo(for: action).displayString }

    var superSymbol: String { prefs.superModifier.symbol }

    /// The arrow pointing from the strip into the screen.
    var intoArrow: String {
        switch prefs.stripSide {
        case .left: return "→"
        case .right: return "←"
        case .top: return "↓"
        case .bottom: return "↑"
        }
    }
}
