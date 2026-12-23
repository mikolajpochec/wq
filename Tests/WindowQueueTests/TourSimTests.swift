import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import WindowQueue

final class TourSimTests: XCTestCase {
    private var prefs: Preferences {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        prefs.stripSide = .left
        return prefs
    }

    private func sim(_ windows: [SimWindow]) -> TourSim {
        let sim = TourSim()
        sim.animated = false
        sim.reset(windows)
        return sim
    }

    private func press(_ sim: TourSim, _ key: Int, _ flags: NSEvent.ModifierFlags = []) {
        sim.press(keyCode: key, flags: flags, prefs: prefs)
    }

    func testShortcutsFollowTheUsersBindings() {
        let sim = sim([.safari, .notes, .terminal])
        press(sim, kVK_ANSI_RightBracket, .option)
        XCTAssertEqual(sim.selected, SimWindow.notes.id)
        XCTAssertTrue(sim.done.contains(.cycled))
        press(sim, kVK_ANSI_LeftBracket, [.option, .shift])
        XCTAssertEqual(sim.queue.first, SimWindow.notes.id)
        // A key that is not one of WindowQueue's shortcuts is left for the window.
        XCTAssertFalse(sim.press(keyCode: kVK_ANSI_W, flags: .command, prefs: prefs))
    }

    func testAimingExtendsAndConfirms() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.superTap(symbol: "⌥")
        XCTAssertTrue(sim.aiming)
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_DownArrow, .shift)
        XCTAssertEqual(sim.aimedIDs, [1, 2, 3])
        XCTAssertTrue(sim.done.contains(.aimedThree))
        press(sim, kVK_Escape)
        XCTAssertFalse(sim.aiming)
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow)
        sim.superTap(symbol: "⌥")
        XCTAssertEqual(sim.selected, SimWindow.notes.id)
        XCTAssertTrue(sim.done.contains(.confirmed))
    }

    func testTilingKeepsTheSimulatorsProportionsAndFollowsTheQueue() throws {
        let sim = sim([.xcode, .simulator, .safari])
        let area = CGRect(x: 0, y: 0, width: 900, height: 500)
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_RightArrow)
        XCTAssertTrue(sim.menuFocused)
        press(sim, kVK_DownArrow) // Main and stack → Columns
        press(sim, kVK_Return)
        XCTAssertEqual(sim.tiled, [5, 6, 1])
        let frames = sim.frames(in: area)
        let phone = try XCTUnwrap(frames[SimWindow.simulator.id])
        XCTAssertEqual(phone.width / phone.height, 0.48, accuracy: 0.01)
        // The others take the room the phone leaves rather than a third each.
        XCTAssertGreaterThan(try XCTUnwrap(frames[SimWindow.xcode.id]).width, area.width / 3)

        // Carrying the Simulator to the front of the queue moves it to the first column.
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow)
        press(sim, kVK_UpArrow, .option)
        XCTAssertEqual(sim.queue.first, SimWindow.simulator.id)
        XCTAssertTrue(sim.done.contains(.reorderedTiles))
        let moved = sim.frames(in: area)
        XCTAssertLessThan(try XCTUnwrap(moved[SimWindow.simulator.id]).minX, try XCTUnwrap(moved[SimWindow.xcode.id]).minX)
    }

    func testMaximizingATiledWindowFreesTheLayout() {
        let sim = sim([.xcode, .simulator, .safari])
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_RightArrow)
        press(sim, kVK_Return)
        XCTAssertEqual(sim.tiled.count, 3)
        press(sim, kVK_ANSI_M, .option)
        XCTAssertTrue(sim.tiled.isEmpty)
    }

    /// As in the app: grouping is about the aimed windows, and the keyboard stays where it was.
    func testGroupingWhileAimingKeepsTheFocus() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow)
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_ANSI_G)
        XCTAssertEqual(sim.groups.first?.ids, [2, 3])
        XCTAssertEqual(sim.selected, SimWindow.safari.id)
        // The same for breaking it up again.
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow)
        press(sim, kVK_ANSI_G)
        XCTAssertTrue(sim.groups.isEmpty)
        XCTAssertEqual(sim.selected, SimWindow.safari.id)
    }

    func testAGroupLockKeepsCyclingInsideIt() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow)
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_ANSI_G) // bare in aiming mode
        XCTAssertEqual(sim.groups.first?.ids, [2, 3])
        XCTAssertEqual(sim.entries.count, 3)
        // Grouping leaves the focus where it was, so the group is stepped into first.
        press(sim, kVK_ANSI_RightBracket, .option)
        XCTAssertEqual(sim.selected, SimWindow.notes.id)
        press(sim, kVK_ANSI_L, [.option, .control])
        XCTAssertNotNil(sim.lockedGroup)
        press(sim, kVK_ANSI_RightBracket, .option)
        press(sim, kVK_ANSI_RightBracket, .option)
        XCTAssertEqual(sim.selected, SimWindow.notes.id)
        XCTAssertTrue(sim.done.contains(.cycledLocked))
        press(sim, kVK_ANSI_L, [.option, .control])
        XCTAssertNil(sim.lockedGroup)
    }

    func testWorkspacesSwitchAndTakeTheWindowAlong() {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes, .terminal], spaces: [3: 2], spaceCount: 3))
        let area = CGRect(x: 0, y: 0, width: 600, height: 400)
        XCTAssertEqual(Set(sim.frames(in: area).keys), [1, 2])
        press(sim, kVK_ANSI_2, .option)
        XCTAssertEqual(Set(sim.frames(in: area).keys), [3])
        XCTAssertEqual(sim.selected, SimWindow.terminal.id)
        // Cycling to a window on another workspace goes there.
        press(sim, kVK_ANSI_RightBracket, .option)
        XCTAssertEqual(sim.shownSpace, [1])
        press(sim, kVK_ANSI_2, [.option, .shift])
        XCTAssertEqual(sim.space(of: sim.selected ?? 0), 2)
        XCTAssertEqual(sim.shownSpace, [2])
        press(sim, kVK_ANSI_0, .option)
        XCTAssertEqual(sim.shownSpace, [3])
        XCTAssertTrue(sim.done.isSuperset(of: [.switchedSpace, .movedToSpace, .wentToEmptySpace]))
    }

    func testGoingToAnEmptyWorkspaceAddsOneWhenAllAreInUse() {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes, .terminal], spaces: [3: 2], spaceCount: 2))
        press(sim, kVK_ANSI_0, .option)
        XCTAssertEqual(sim.spaceCount, 3)
        XCTAssertEqual(sim.shownSpace, [3])
        XCTAssertTrue(sim.done.contains(.wentToEmptySpace))
    }

    func testEachOfATipsShortcutsIsTickedOffOnItsOwn() throws {
        let model = TourModel(store: PreferencesStore())
        model.show(.tips, scheduled: false)
        let index = try XCTUnwrap(model.tips.firstIndex { $0.id == "workspaces" })
        model.showTip(index, scheduled: false)
        let tip = model.tips[index]
        let combo = model.prefs.combo(for: .goToEmptySpace)
        XCTAssertTrue(model.handleKey(keyCode: Int(combo.keyCode), flags: .option))
        XCTAssertEqual(tip.goals.map { tip.used($0, in: model.done) }, [false, false, true],
                       "going to an empty workspace isn't a numbered switch")
        XCTAssertFalse(tip.isDone(model.done))
        model.stop()
    }

    func testEachMonitorHasItsOwnQueue() {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes, .terminal, .mail], monitors: [3: 1, 4: 1], monitorCount: 2))
        XCTAssertEqual(sim.queue(onMonitor: 0), [1, 2])
        press(sim, kVK_Space, [.option, .control])
        XCTAssertEqual(sim.focusedMonitor, 1)
        press(sim, kVK_Space, [.option, .control, .shift])
        XCTAssertEqual(sim.queue(onMonitor: 0).count, 3)
        XCTAssertTrue(sim.done.isSuperset(of: [.switchedMonitor, .movedToMonitor]))
    }

    func testSearchDeclutterAndDragging() throws {
        let sim = sim([.safari, .notes, .terminal, .mail])
        press(sim, kVK_Space, .option)
        XCTAssertTrue(sim.searchOpen)
        XCTAssertTrue(sim.done.contains(.searched), "opening the search is enough for its tip")
        sim.press(keyCode: kVK_ANSI_M, flags: [], prefs: prefs, characters: "m")
        sim.press(keyCode: kVK_ANSI_A, flags: [], prefs: prefs, characters: "a")
        XCTAssertEqual(sim.searchMatches, [SimWindow.mail.id])
        press(sim, kVK_Return)
        XCTAssertEqual(sim.selected, SimWindow.mail.id)

        press(sim, kVK_ANSI_D, .option)
        let frames = Array(sim.frames(in: CGRect(x: 0, y: 0, width: 600, height: 400)).values)
        for (i, a) in frames.enumerated() { for b in frames[(i + 1)...] { XCTAssertFalse(a.insetBy(dx: 1, dy: 1).intersects(b)) } }

        sim.beginDrag(SimWindow.mail.id)
        sim.drag(to: -3)
        sim.endDrag()
        XCTAssertEqual(sim.queue.first, SimWindow.mail.id)
        XCTAssertTrue(sim.done.isSuperset(of: [.searched, .decluttered, .dragged]))
    }

    func testClosingTicksOffEachWay() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        press(sim, kVK_ANSI_Q, .option)
        XCTAssertTrue(sim.closed.contains(SimWindow.safari.id))
        XCTAssertEqual(sim.done, [.closed])
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow)
        press(sim, kVK_ANSI_Q) // bare in aiming mode
        XCTAssertEqual(sim.closed.count, 2)
        XCTAssertFalse(sim.aiming)
        XCTAssertTrue(sim.done.contains(.closedWhileAiming))
    }

    func testClosingWhileAimingSeveralClosesThemAll() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_DownArrow, .shift)
        let aimed = Set(sim.aimedIDs)
        XCTAssertEqual(aimed.count, 3)
        press(sim, kVK_ANSI_Q)
        XCTAssertEqual(sim.closed, aimed)
        XCTAssertFalse(sim.aiming)
        XCTAssertFalse(sim.selected.map(aimed.contains) ?? false)
    }

    /// Groups the first `count` windows and locks cycling to them.
    private func lockGroup(_ sim: TourSim, of count: Int) {
        sim.superTap(symbol: "⌥")
        for _ in 1..<count { press(sim, kVK_DownArrow, .shift) }
        press(sim, kVK_ANSI_G)
        sim.perform(.toggleGroupLock)
    }

    func testClosingAWindowTakesItOutOfItsLockedGroup() throws {
        let sim = sim([.safari, .notes, .terminal, .mail])
        lockGroup(sim, of: 3)
        let group = try XCTUnwrap(sim.lockedGroup)
        sim.click(SimWindow.notes.id)
        sim.perform(.closeWindow)
        XCTAssertEqual(sim.members(group), [1, 3])
        XCTAssertEqual(sim.lockedGroup, group, "two are left, so it is still a group")
        for _ in 0..<4 {
            sim.perform(.cycleNext)
            XCTAssertNotEqual(sim.selected, SimWindow.notes.id, "a closed window is not cycled to")
        }
    }

    func testAGroupLeftWithOneWindowDissolvesAndUnlocks() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        lockGroup(sim, of: 2)
        sim.perform(.closeWindow)
        XCTAssertTrue(sim.groups.isEmpty)
        XCTAssertNil(sim.lockedGroup)
        XCTAssertEqual(sim.entries, [.window(2), .window(3), .window(4)])
        sim.click(SimWindow.notes.id)
        sim.perform(.cycleNext)
        XCTAssertEqual(sim.selected, SimWindow.terminal.id, "cycling goes past what was the group")
    }

    func testClosingAnAimedGroupLeavesNoGroup() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        lockGroup(sim, of: 2)
        sim.superTap(symbol: "⌥")
        press(sim, kVK_ANSI_Q)
        XCTAssertEqual(sim.closed, [1, 2])
        XCTAssertTrue(sim.groups.isEmpty)
        XCTAssertNil(sim.lockedGroup)
    }

    // MARK: - Declutter

    private let desk = CGRect(x: 0, y: 0, width: 600, height: 400)

    func testDeclutteredWindowsStayWhenOneMovesAlongTheQueue() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.perform(.declutter)
        let placed = sim.frames(in: desk)
        sim.perform(.moveRight)
        XCTAssertEqual(sim.queue, [2, 1, 3, 4])
        XCTAssertEqual(sim.frames(in: desk), placed)
        sim.beginDrag(SimWindow.mail.id)
        sim.drag(to: -3)
        sim.endDrag()
        XCTAssertEqual(sim.frames(in: desk), placed, "nor when an icon is dragged")
        sim.perform(.declutter)
        XCTAssertNotEqual(sim.frames(in: desk), placed, "decluttering again goes by the new order")
    }

    func testDeclutteredWindowsStayWhenOneIsMaximizedAndComeBack() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.perform(.declutter)
        let placed = sim.frames(in: desk)
        sim.perform(.maximizeWindow)
        var now = sim.frames(in: desk)
        XCTAssertGreaterThan(now[1]?.width ?? 0, 590)
        now[1] = placed[1]
        XCTAssertEqual(now, placed, "only the maximized one changed")
        sim.perform(.toggleMaximize)
        sim.perform(.toggleMaximize)
        XCTAssertEqual(sim.frames(in: desk), placed, "back where it was before")
    }

    func testDeclutteredWindowsStayWhenOthersLeave() {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes, .terminal, .mail], spaceCount: 2))
        sim.perform(.declutter)
        let placed = sim.frames(in: desk)
        sim.perform(.closeWindow)
        XCTAssertEqual(sim.frames(in: desk), placed.filter { $0.key != 1 }, "one closed")
        sim.click(SimWindow.notes.id)
        sim.perform(.moveToSpace2)
        sim.perform(.space1)
        XCTAssertEqual(sim.frames(in: desk), placed.filter { $0.key > 2 }, "one gone to another workspace")
    }

    func testDeclutterPlacesOnlyTheWindowsOnShow() {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes, .terminal, .mail], spaces: [3: 2, 4: 2], spaceCount: 2))
        sim.perform(.space2)
        let untouched = sim.frames(in: desk)
        sim.perform(.space1)
        sim.perform(.declutter)
        let placed = sim.frames(in: desk)
        sim.perform(.space2)
        XCTAssertEqual(sim.frames(in: desk), untouched)
        sim.perform(.declutter)
        sim.perform(.space1)
        XCTAssertEqual(sim.frames(in: desk), placed, "decluttering one workspace leaves the other's windows")
    }

    func testTilingSomeDeclutteredWindowsLeavesTheRest() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.perform(.declutter)
        let placed = sim.frames(in: desk)
        sim.superTap(symbol: "⌥")
        press(sim, kVK_DownArrow, .shift)
        press(sim, kVK_RightArrow)
        press(sim, kVK_Return)
        XCTAssertEqual(sim.tiled, [1, 2])
        let now = sim.frames(in: desk)
        XCTAssertNotEqual(now[1], placed[1])
        XCTAssertEqual(now[3], placed[3])
        XCTAssertEqual(now[4], placed[4])
    }

    func testKeepingASizeAfterDeclutterMovesNothing() {
        let sim = sim([.safari, .notes, .terminal, .mail])
        sim.perform(.declutter)
        let placed = sim.frames(in: desk)
        sim.perform(.maximizeWindow)
        press(sim, kVK_ANSI_S, [.option, .control])
        press(sim, kVK_ANSI_W)
        XCTAssertEqual(sim.frames(in: desk).filter { $0.key != 1 }, placed.filter { $0.key != 1 })
    }

    // MARK: - The invisible strip setting

    func testTheInvisibleStripSettingShowsOnlyWhereAskedFor() {
        let sim = sim([.safari, .notes])
        var prefs = prefs
        prefs.invisibleStrip = true
        XCTAssertFalse(SimDesktopView(sim: sim, prefs: prefs).stripHidden, "the tips need a strip to use")
        XCTAssertTrue(SimDesktopView(sim: sim, prefs: prefs, showsStripSetting: true).stripHidden)
        sim.perform(.toggleInvisibleStrip)
        XCTAssertTrue(SimDesktopView(sim: sim, prefs: prefs).stripHidden, "the shortcut hides it, as its tip says")
        sim.perform(.toggleInvisibleStrip)
        XCTAssertFalse(SimDesktopView(sim: sim, prefs: prefs).stripHidden)
        prefs.invisibleStrip = false
        XCTAssertFalse(SimDesktopView(sim: sim, prefs: prefs, showsStripSetting: true).stripHidden)
    }

    func testTheTourIsForNewUsersOnly() throws {
        XCTAssertFalse(Preferences().onboardingCompleted)
        let older = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        XCTAssertTrue(older.onboardingCompleted)
    }

    func testNewFeaturesShowOnlyToPeopleUpdating() throws {
        XCTAssertTrue(ShowcasedFeature.unseen(in: Preferences().seenNewFeatures).isEmpty, "a fresh install has seen them all")
        let older = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        XCTAssertEqual(ShowcasedFeature.unseen(in: older.seenNewFeatures), ShowcasedFeature.allCases)
        var seen = older
        for feature in ShowcasedFeature.allCases { seen.seenNewFeatures[feature.rawValue] = true }
        let again = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(seen))
        XCTAssertTrue(ShowcasedFeature.unseen(in: again.seenNewFeatures).isEmpty, "the flag survives a save")
    }

    /// A feature is new for as long as the app is on the minor version that brought it.
    func testAFeatureIsNewOnlyWithinItsMinorVersion() {
        XCTAssertEqual(ShowcasedFeature.new(in: "1.6.1"), [.monitorBrackets])
        XCTAssertEqual(ShowcasedFeature.new(in: "1.6.3"), [.monitorBrackets])
        XCTAssertEqual(ShowcasedFeature.new(in: "1.7.0"), [.preferredSize])
        XCTAssertEqual(ShowcasedFeature.new(in: "1.7.12"), [.preferredSize])
        XCTAssertEqual(ShowcasedFeature.new(in: "1.8.0"), [])
        XCTAssertEqual(ShowcasedFeature.new(in: "2.7.0"), [], "another major version")
        XCTAssertEqual(ShowcasedFeature.new(in: "1.70.0"), [])
        XCTAssertEqual(ShowcasedFeature.new(in: "0"), [], "a bare binary has no version")
    }

    func testEveryShowcasedFeatureNamesItsVersion() {
        for feature in ShowcasedFeature.allCases {
            XCTAssertTrue(ShowcasedFeature.new(in: feature.addedIn).contains(feature), feature.rawValue)
            XCTAssertEqual(feature.addedIn.split(separator: ".").compactMap { Int($0) }.count, 3, feature.rawValue)
        }
    }

    func testTheKeyAfterTheSizeShortcutKeepsTheCurrentWidth() throws {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes]))
        let area = CGRect(x: 0, y: 0, width: 600, height: 300)
        let current = try XCTUnwrap(sim.frames(in: area)[1]).width
        press(sim, kVK_ANSI_S, [.option, .control])
        XCTAssertNotNil(sim.markPrompt)
        XCTAssertFalse(sim.done.contains(.sizedWindow), "not before one is picked")
        press(sim, kVK_ANSI_W)
        XCTAssertTrue(sim.done.contains(.sizedWindow))
        XCTAssertEqual(try XCTUnwrap(sim.frames(in: area)[1]).width, current, accuracy: 2, "nothing moves yet")
        press(sim, kVK_ANSI_D, .option)
        XCTAssertEqual(try XCTUnwrap(sim.frames(in: area)[1]).width, current, accuracy: 2, "decluttering keeps it")
        press(sim, kVK_ANSI_S, [.option, .control])
        press(sim, kVK_ANSI_0)
        XCTAssertEqual(try XCTUnwrap(sim.frames(in: area)[1]).width, 288, accuracy: 2, "an even share again")
    }

    func testWidthAndHeightAreKeptTogether() throws {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes]))
        let area = CGRect(x: 0, y: 0, width: 600, height: 300)
        let current = try XCTUnwrap(sim.frames(in: area)[1]).size
        for key in [kVK_ANSI_W, kVK_ANSI_H] {
            press(sim, kVK_ANSI_S, [.option, .control])
            press(sim, key)
        }
        press(sim, kVK_ANSI_D, .option)
        let kept = try XCTUnwrap(sim.frames(in: area)[1]).size
        XCTAssertEqual(kept.width, current.width, accuracy: 2)
        XCTAssertEqual(kept.height, current.height, accuracy: 2)
    }

    func testThePreferredSizeShowcaseCanBeFinished() {
        let store = PreferencesStore()
        let model = TourModel(store: store) { model in ShowcasedFeature.allCases.map { $0.tip(model) } }
        let tip = ShowcasedFeature.preferredSize.tip(model)
        model.sim.animated = false
        model.sim.reset(tip.setup)
        for step in tip.preview { model.run(step) }
        XCTAssertTrue(tip.isDone(model.sim.done), "\(model.sim.done)")
    }

    func testWhatsNewShowsEveryFeaturesDesktopWhole() {
        let model = TourModel(store: PreferencesStore()) { _ in [] }
        let counts = ShowcasedFeature.allCases.map { $0.tip(model).setup.monitorCount }
        for shown in [counts] + counts.map({ [$0] }) {
            let desk = WhatsNewView.deskSize(monitors: shown)
            XCTAssertLessThanOrEqual(desk.width, WhatsNewView.width - 64)
            for count in shown {
                let scale = SimDesktopView.screenScale(monitors: count, in: desk)
                XCTAssertLessThanOrEqual(SimDesktopView.size.height * scale, desk.height, "\(count) monitors in \(desk)")
                XCTAssertLessThanOrEqual(SimDesktopView.size.width * scale * CGFloat(count), desk.width)
            }
        }
        XCTAssertEqual(SimDesktopView.screenScale(monitors: 1, in: SimDesktopView.size), 1, "the tour's own stays as it is")
    }

    func testMonitorBracketsStepLeftAndRightAndCarryTheWindow() {
        let sim = TourSim()
        sim.animated = false
        sim.reset(SimSetup(windows: [.safari, .notes, .terminal, .mail], monitors: [3: 1, 4: 2], monitorCount: 3))
        XCTAssertEqual(sim.focusedMonitor, 0)
        press(sim, kVK_ANSI_LeftBracket, [.option, .control])
        XCTAssertEqual(sim.focusedMonitor, 2, "left of the first comes round to the last")
        XCTAssertTrue(sim.done.contains(.wentToPreviousMonitor))
        press(sim, kVK_ANSI_RightBracket, [.option, .control])
        XCTAssertEqual(sim.focusedMonitor, 0)
        XCTAssertTrue(sim.done.contains(.wentToNextMonitor))
        let moved = sim.selected
        press(sim, kVK_ANSI_RightBracket, [.option, .control, .shift])
        XCTAssertEqual(sim.focusedMonitor, 1)
        XCTAssertEqual(sim.selected, moved, "the window came along")
        XCTAssertTrue(sim.done.contains(.sentToNextMonitor))
        press(sim, kVK_ANSI_LeftBracket, [.option, .control, .shift])
        XCTAssertEqual(sim.focusedMonitor, 0)
        XCTAssertTrue(sim.done.contains(.sentToPreviousMonitor))
    }

    func testQuickMarkBindsAWindowToAKeyAndJumpsBack() {
        let sim = sim([.safari, .notes, .terminal])
        press(sim, kVK_ANSI_J, .option)
        XCTAssertNil(sim.markPrompt, "nothing bound yet: no key is awaited")
        press(sim, kVK_ANSI_B, .option)
        XCTAssertNotNil(sim.markPrompt)
        press(sim, kVK_ANSI_1)
        XCTAssertNil(sim.markPrompt)
        XCTAssertEqual(sim.marks[kVK_ANSI_1], SimWindow.safari.id)
        XCTAssertTrue(sim.done.contains(.boundKey))

        press(sim, kVK_ANSI_RightBracket, .option)
        XCTAssertEqual(sim.selected, SimWindow.notes.id)
        press(sim, kVK_ANSI_J, .option)
        press(sim, kVK_ANSI_2)
        XCTAssertEqual(sim.selected, SimWindow.notes.id, "a key with nothing on it goes nowhere")
        XCTAssertFalse(sim.done.contains(.jumpedToKey))
        press(sim, kVK_ANSI_J, .option)
        press(sim, kVK_ANSI_1)
        XCTAssertEqual(sim.selected, SimWindow.safari.id)
        XCTAssertTrue(sim.done.contains(.jumpedToKey))

        press(sim, kVK_ANSI_B, .option)
        press(sim, kVK_Escape)
        XCTAssertNil(sim.markPrompt)
        XCTAssertNil(sim.marks[kVK_Escape], "esc cancels")
    }

    func testSuperKeySymbol() {
        XCTAssertEqual(SuperModifier.option.symbol, "⌥")
        XCTAssertEqual(SuperModifier.controlOption.symbol, "⌃⌥")
    }
}

final class TourModelTests: XCTestCase {
    func testOnlyTheWelcomePageHasADemoAndAnyActionStopsIt() {
        XCTAssertTrue(TourPage.allCases.filter { !$0.demo.isEmpty } == [.welcome])
        XCTAssertTrue(TourModel(store: PreferencesStore()).tips.allSatisfy { !$0.preview.isEmpty }, "every tip has a preview")
        let model = TourModel(store: PreferencesStore())
        model.show(.welcome, scheduled: false)
        XCTAssertTrue(model.demoPlaying)
        model.run(.action(.cycleNext))
        XCTAssertTrue(model.done.isEmpty, "the demo's own doings don't tick tasks off")
        model.click(SimWindow.notes.id)
        XCTAssertFalse(model.demoPlaying)
        XCTAssertTrue(model.done.contains(.clicked))

        model.show(.basics)
        XCTAssertFalse(model.demoPlaying)
        XCTAssertTrue(model.awaitingUser, "a lesson page is the user's to try at once")
        XCTAssertTrue(model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: .option))
        XCTAssertFalse(model.awaitingUser)
        XCTAssertTrue(model.done.contains(.cycled))
    }

    /// Lets the model look at what the desktop has just recorded.
    private func settle(_ seconds: TimeInterval = 0.1) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// The tips, with the one of this id up and the desktop the user's.
    private func tour(atTip id: String) throws -> (TourModel, Int) {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.show(.tips, scheduled: false)
        let index = try XCTUnwrap(model.tips.firstIndex { $0.id == id })
        model.showTip(index, scheduled: false)
        model.finishDemo()
        return (model, index)
    }

    func testADoneTipStaysUntilReturn() throws {
        let (model, index) = try tour(atTip: "declutter")
        XCTAssertFalse(model.returnContinues)
        XCTAssertFalse(model.handleKey(keyCode: kVK_Return, flags: []), "nothing to go on from yet")
        XCTAssertEqual(model.tipIndex, index)
        XCTAssertTrue(model.handleKey(keyCode: kVK_ANSI_D, flags: .option))
        settle(1.6)
        XCTAssertTrue(model.finishedTips.contains("declutter"), "ticked in the list")
        XCTAssertEqual(model.tipIndex, index, "and it stays up")
        XCTAssertTrue(model.isStepDone)
        XCTAssertTrue(model.returnContinues)
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: [], isRepeat: true), "a held key is swallowed")
        XCTAssertEqual(model.tipIndex, index)
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertEqual(model.tipIndex, index + 1)
        XCTAssertTrue(model.demoPlaying, "the next one previews")
        XCTAssertFalse(model.isStepDone)
        model.stop()
    }

    func testOtherKeysAfterADoneTipAreStillForIt() throws {
        let (model, index) = try tour(atTip: "declutter")
        XCTAssertTrue(model.handleKey(keyCode: kVK_ANSI_D, flags: .option))
        settle()
        XCTAssertTrue(model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: .option))
        XCTAssertEqual(model.tipIndex, index)
        XCTAssertTrue(model.done.contains(.cycled))
        XCTAssertTrue(model.isStepDone)
    }

    /// Opening the search finishes its tip with the panel still up, and Return picks a window there.
    func testReturnIsTheDesktopsWhileItHasAUseForIt() throws {
        let (model, index) = try tour(atTip: "search")
        XCTAssertTrue(model.handleKey(keyCode: kVK_Space, flags: .option))
        settle()
        XCTAssertTrue(model.isStepDone)
        XCTAssertTrue(model.sim.searchOpen)
        XCTAssertFalse(model.returnContinues)
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertFalse(model.sim.searchOpen)
        XCTAssertEqual(model.tipIndex, index)
        model.superTap()
        XCTAssertFalse(model.returnContinues, "it focuses the aimed window")
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertFalse(model.sim.aiming)
        XCTAssertEqual(model.tipIndex, index)
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertEqual(model.tipIndex, index + 1)
        model.stop()
    }

    func testEveryTipListsWhatToDo() {
        let store = PreferencesStore(unsaved: Preferences())
        let model = TourModel(store: store)
        model.show(.tips, scheduled: false)
        for (index, tip) in model.tips.enumerated() {
            model.showTip(index, scheduled: false)
            XCTAssertEqual(model.tasks.map(\.event), tip.goals.map(\.event), tip.id)
            for task in model.tasks { XCTAssertFalse(task.text.isEmpty, "\(tip.id): \(task.event)") }
        }
        model.showTip(0, scheduled: false)
        XCTAssertEqual(model.tasks.map(\.keys), [["⌥2"], ["⌥⇧1"], ["⌥0"]], "keys that can be pressed as they stand")
        model.stop()
    }

    func testTheNextThingToDoMovesOnAsTasksAreDone() throws {
        let (model, index) = try tour(atTip: "fullscreen")
        XCTAssertEqual(model.nextTask?.event, .fullscreened)
        model.handleKey(keyCode: kVK_ANSI_F, flags: .option)
        XCTAssertEqual(model.tasks.map(model.isDone), [true, false])
        XCTAssertEqual(model.nextTask?.event, .restored)
        model.handleKey(keyCode: kVK_ANSI_F, flags: .option)
        XCTAssertEqual(model.tasks.map(model.isDone), [true, true])
        XCTAssertNil(model.nextTask)
        settle()
        model.showTip(index, scheduled: false)
        XCTAssertNil(model.nextTask, "the preview is on")
        model.finishDemo()
        XCTAssertEqual(model.tasks.map(model.isDone), [true, true], "a tip done before stays done")
        XCTAssertNil(model.nextTask)
    }

    func testTasksCanBeDoneInAnyOrder() {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.show(.basics, scheduled: false)
        model.click(SimWindow.notes.id)
        XCTAssertEqual(model.tasks.map(model.isDone), [false, false, true])
        XCTAssertEqual(model.nextTask?.event, .cycled)
    }

    func testTheWayOnShowsAsSoonAsATipIsDone() throws {
        let (model, index) = try tour(atTip: "fullscreen")
        XCTAssertNil(model.continueHint)
        model.handleKey(keyCode: kVK_ANSI_F, flags: .option)
        XCTAssertNil(model.continueHint, "one of its two shortcuts is still to do")
        model.handleKey(keyCode: kVK_ANSI_F, flags: .option)
        XCTAssertEqual(model.continueHint, .init(keys: ["↩"], text: "for the next tip"))
        settle()
        model.playDemo(scheduled: false)
        XCTAssertNil(model.continueHint, "a preview is on")
        model.showTip(index + 1, scheduled: false)
        model.finishDemo()
        XCTAssertNil(model.continueHint, "the next tip has its own things to do")
    }

    /// Return still belongs to the open search or aim, so the hint says how to get out of it first.
    func testTheWayOnLeadsOutOfWhatTakesReturn() throws {
        let (model, index) = try tour(atTip: "search")
        model.handleKey(keyCode: kVK_Space, flags: .option)
        XCTAssertTrue(model.sim.searchOpen)
        XCTAssertEqual(model.continueHint, .init(keys: ["esc", "↩"], text: "for the next tip"))
        model.handleKey(keyCode: kVK_Escape, flags: [])
        XCTAssertEqual(model.continueHint, .init(keys: ["↩"], text: "for the next tip"))
        settle()
        model.superTap()
        XCTAssertEqual(model.continueHint?.keys, ["esc", "↩"])
        model.handleKey(keyCode: kVK_Escape, flags: [])
        model.handleKey(keyCode: kVK_Return, flags: [])
        XCTAssertEqual(model.tipIndex, index + 1)
        model.stop()
    }

    /// Whatever a tip leaves open, the keys the hint names do lead on.
    func testTheKeysOfTheHintLeadOnFromEveryTip() {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.show(.tips, scheduled: false)
        for index in model.tips.indices.dropLast() {
            model.showTip(index, scheduled: false)
            model.finishDemo()
            let tip = model.tips[index]
            for step in tip.preview {
                model.run(step)
                if model.isStepDone { break }
            }
            settle(0.05)
            guard let hint = model.continueHint else { XCTFail("no hint after \(tip.id)"); continue }
            for key in hint.keys { model.handleKey(keyCode: key == "esc" ? kVK_Escape : kVK_Return, flags: []) }
            XCTAssertEqual(model.tipIndex, index + 1, tip.id)
        }
        model.stop()
    }

    func testTheWayOnFromTheLessons() {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.show(.welcome, scheduled: false)
        XCTAssertNil(model.continueHint, "nothing to do there")
        model.show(.basics, scheduled: false)
        XCTAssertNil(model.continueHint)
        model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: .option)
        model.handleKey(keyCode: kVK_ANSI_LeftBracket, flags: [.option, .shift])
        XCTAssertNil(model.continueHint)
        model.click(SimWindow.notes.id)
        XCTAssertEqual(model.continueHint, .init(keys: ["↩"], text: "to go on to Aiming"))
        model.takesReturn = false
        XCTAssertNil(model.continueHint, "Return is the window's own")
    }

    func testTheWayOnFromTilingWithTheAimStillOpen() {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.show(.tiling, scheduled: false)
        let into = Int(model.intoArrow == "→" ? kVK_RightArrow : model.intoArrow == "←" ? kVK_LeftArrow
            : model.intoArrow == "↓" ? kVK_DownArrow : kVK_UpArrow)
        func openLayouts() {
            if !model.sim.aiming { model.superTap() }
            model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: .shift)
            model.handleKey(keyCode: into, flags: [])
        }
        openLayouts()
        model.handleKey(keyCode: kVK_Return, flags: [])
        if !model.sim.aiming { model.superTap() }
        model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: .option)
        model.handleKey(keyCode: kVK_ANSI_LeftBracket, flags: .option)
        if model.sim.aiming { model.handleKey(keyCode: kVK_Escape, flags: []) }
        openLayouts()
        model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: [])
        model.handleKey(keyCode: kVK_Return, flags: [])
        XCTAssertTrue(model.isStepDone, "\(model.done)")
        if model.sim.aiming { model.handleKey(keyCode: kVK_Escape, flags: []) }
        XCTAssertEqual(model.continueHint, .init(keys: ["↩"], text: "to go on to Setup"))
        openLayouts()
        let hint = model.continueHint
        XCTAssertEqual(hint?.keys, ["esc", "esc", "↩"], "out of the layouts, then out of aiming")
        for key in hint?.keys ?? [] { model.handleKey(keyCode: key == "esc" ? kVK_Escape : kVK_Return, flags: []) }
        XCTAssertEqual(model.page, .setup)
    }

    func testTheWayOnFromTheLastTipSaysItFinishes() throws {
        let (model, index) = try tour(atTip: "declutter")
        for tip in model.tips.indices where tip != index {
            model.showTip(tip, scheduled: false)
            model.finishDemo()
            for step in model.tips[tip].preview { model.run(step) }
            settle(0.05)
        }
        model.showTip(index, scheduled: false)
        model.finishDemo()
        model.handleKey(keyCode: kVK_ANSI_D, flags: .option)
        XCTAssertEqual(model.continueHint, .init(keys: ["↩"], text: "to finish the tips"))
    }

    func testTheLastTipLeadsToTheEnd() throws {
        let (model, index) = try tour(atTip: "declutter")
        for tip in model.tips.indices where tip != index {
            model.showTip(tip, scheduled: false)
            model.finishDemo()
            for step in model.tips[tip].preview { model.run(step) }
            settle(0.05)
            XCTAssertTrue(model.finishedTips.contains(model.tips[tip].id), model.tips[tip].id)
        }
        XCTAssertEqual(model.nextTipIndex(after: 0), index, "the one not done yet")
        model.showTip(index, scheduled: false)
        model.finishDemo()
        XCTAssertTrue(model.handleKey(keyCode: kVK_ANSI_D, flags: .option))
        settle()
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertEqual(model.page, .done)
    }

    func testReturnTurnsThePages() {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.show(.welcome, scheduled: false)
        model.run(.superTap)
        XCTAssertTrue(model.returnContinues, "the demo's aim is not the user's")
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertEqual(model.page, .basics)
        XCTAssertFalse(model.returnContinues, "there are things to try first")
        XCTAssertFalse(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertEqual(model.page, .basics)
        model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: .option)
        model.handleKey(keyCode: kVK_ANSI_LeftBracket, flags: [.option, .shift])
        model.click(SimWindow.notes.id)
        XCTAssertEqual(model.page, .basics)
        XCTAssertTrue(model.isStepDone)
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertEqual(model.page, .aiming)
        model.show(.setup)
        XCTAssertTrue(model.returnContinues)
        XCTAssertTrue(model.handleKey(keyCode: kVK_Return, flags: []))
        XCTAssertEqual(model.page, .tips)
        model.show(.done)
        XCTAssertFalse(model.handleKey(keyCode: kVK_Return, flags: []), "its button takes it")
        model.stop()
    }

    /// Nothing of a page is below the fold, whichever super key the texts name.
    func testEveryPageFitsTheWindow() {
        let store = PreferencesStore(unsaved: Preferences())
        for key in SuperModifier.allCases {
            store.setSuperModifier(key)
            let model = TourModel(store: store)
            for page in [TourPage.welcome, .basics, .aiming, .tiling, .setup] {
                model.show(page, scheduled: false)
                let height = NSHostingView(rootView: TourView(model: model).pageContent).fittingSize.height
                // Permissions still to be granted have a button each.
                let spare: CGFloat = page == .welcome ? 60 : 0
                XCTAssertGreaterThan(height, 300)
                XCTAssertLessThanOrEqual(height + spare, TourView.pageHeight, "\(page) with \(key)")
            }
        }
    }

    /// The way on comes under the tasks once they are done, and the page still has to fit.
    func testADoneLessonFitsTheWindow() {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.show(.basics, scheduled: false)
        model.handleKey(keyCode: kVK_ANSI_RightBracket, flags: .option)
        model.handleKey(keyCode: kVK_ANSI_LeftBracket, flags: [.option, .shift])
        model.click(SimWindow.notes.id)
        XCTAssertNotNil(model.continueHint)
        let height = NSHostingController(rootView: TourView(model: model).pageContent)
            .sizeThatFits(in: NSSize(width: TourView.size.width, height: 10_000)).height
        XCTAssertGreaterThan(height, 300)
        XCTAssertLessThanOrEqual(height, TourView.pageHeight)
    }

    func testStartingTheTourAnewStartsTheTipsAnew() throws {
        let model = TourModel(store: PreferencesStore())
        model.sim.animated = false
        model.start(scheduled: false)
        model.show(.tips, scheduled: false)
        let index = try XCTUnwrap(model.tips.firstIndex { $0.id == "declutter" })
        model.showTip(index, scheduled: false)
        model.finishDemo()
        model.run(.action(.declutter))
        let ticked = expectation(description: "ticked")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { ticked.fulfill() }
        wait(for: [ticked], timeout: 2)
        XCTAssertEqual(model.finishedTips, ["declutter"])
        XCTAssertNotEqual(model.nextTipIndex(after: index - 1), index)

        model.show(.welcome, scheduled: false)
        XCTAssertEqual(model.finishedTips, ["declutter"], "turning the pages back keeps the ticks")
        model.stop()
        model.start(scheduled: false)
        XCTAssertEqual(model.page, .welcome)
        XCTAssertEqual(model.finishedTips, [])
        XCTAssertEqual(model.nextTipIndex(after: index - 1), index, "it is one to do again")
    }

    func testFullscreenTipStartsTiledAndComesBackToTheLayout() throws {
        let model = TourModel(store: PreferencesStore())
        model.show(.tips, scheduled: false)
        let index = try XCTUnwrap(model.tips.firstIndex { $0.id == "fullscreen" })
        XCTAssertEqual(model.tips[index - 1].id, "maximize")
        XCTAssertEqual(model.tips[index - 1].goals.map(\.event), [.maximized], "M has a tip to itself")
        model.showTip(index, scheduled: false)
        model.finishDemo()
        let sim = model.sim
        XCTAssertEqual(sim.tiled.count, 3, "the desktop starts with a layout")
        let area = CGRect(x: 0, y: 0, width: 600, height: 400)
        let before = sim.frames(in: area)
        XCTAssertTrue(model.handleKey(keyCode: kVK_ANSI_F, flags: .option))
        XCTAssertEqual(sim.fullscreen, sim.selected)
        XCTAssertEqual(sim.tiled.count, 3, "fullscreen keeps the layout")
        XCTAssertEqual(model.done, [.fullscreened])
        XCTAssertNotEqual(sim.frames(in: area), before)
        XCTAssertTrue(model.handleKey(keyCode: kVK_ANSI_F, flags: .option))
        XCTAssertNil(sim.fullscreen)
        XCTAssertEqual(sim.frames(in: area), before, "back exactly where it was")
        XCTAssertTrue(model.tips[index].isDone(model.done))
    }

    func testGroupsIsTheLastTipAndCanBeDone() throws {
        let model = TourModel(store: PreferencesStore())
        XCTAssertFalse(TourPage.allCases.map(\.title).contains("Groups"), "no Groups page")
        let tip = try XCTUnwrap(model.tips.last)
        XCTAssertEqual(tip.id, "groups")
        model.show(.tips, scheduled: false)
        model.showTip(model.tips.count - 1, scheduled: false)
        for step in tip.preview { model.run(step) }
        XCTAssertTrue(tip.isDone(model.sim.done), "the preview does what the tip asks")
    }

    func testATipsPreviewEndsOnTheSameTip() {
        let model = TourModel(store: PreferencesStore())
        model.show(.tips)
        let ended = expectation(description: "preview over")
        DispatchQueue.main.asyncAfter(deadline: .now() + model.demoLength + 0.5) {
            XCTAssertEqual(model.tipIndex, 0, "no moving on by itself")
            XCTAssertFalse(model.demoPlaying)
            XCTAssertTrue(model.awaitingUser)
            ended.fulfill()
        }
        wait(for: [ended], timeout: 30)
    }
}
