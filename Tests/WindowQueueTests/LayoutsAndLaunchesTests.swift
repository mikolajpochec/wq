import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

/// Layouts, launches, shortcuts and commands in the situations between the usual ones.
final class LayoutsAndLaunchesTests: XCTestCase {
    private func layout(_ name: String, _ count: Int) -> TileLayout {
        TileLayout.options(for: count).first { $0.name == name }!
    }

    // MARK: Layouts

    func testAWindowDraggedOutRightAfterTilingIsNotPulledBackLater() {
        let desk = SimDesktop()
        desk.tile(layout: layout("Columns", 3), settle: false)
        desk.advance(0.5)
        desk.move(3, by: NSPoint(x: -300, y: -250))   // press, move, release; 3 s pass
        let left = desk.f(3)
        XCTAssertEqual(desk.broken, [1], "a moved window ends the layout")
        desk.drag(2, [.right], through: [10, 40, 80])
        XCTAssertEqual(desk.f(3), left, "the window dragged out stays where the user put it")
    }

    func testNeighboursStillFollowAfterTheGapSettingIsLowered() {
        let desk = SimDesktop(gap: 20)
        desk.tile(layout: layout("Side by side", 2))
        desk.gap = 4
        let before = desk.f(2)
        desk.drag(1, [.right], through: [20, 60, 120])
        XCTAssertNotEqual(desk.f(2), before, "the neighbour follows")
        XCTAssertEqual(desk.overlaps(), [])
    }

    /// The green button on a tiled window, and back. The layout waits for it.
    func testMacOSFullscreenKeepsTheLayout() {
        for id: CGWindowID in 1...3 {
            let desk = SimDesktop()
            desk.tile(layout: layout("Columns", 3))
            let cell = desk.f(id)
            desk.fullscreen = [id]
            desk.windows[id]?.frame = NSRect(x: 0, y: 0, width: 1800, height: 1140)
            desk.tracker.frameChanged(id)
            desk.advance(5)
            desk.fullscreen = []
            // Halfway back.
            desk.windows[id]?.frame = NSRect(x: 100, y: 90, width: 1500, height: 900)
            desk.tracker.frameChanged(id)
            desk.advance(0.3)
            desk.windows[id]?.frame = cell
            desk.tracker.frameChanged(id)
            desk.advance(5)
            XCTAssertEqual(desk.broken, [], "window \(id)")
            // And it is a layout as before.
            desk.move(id, by: NSPoint(x: -300, y: -250))
            XCTAssertEqual(desk.broken, [1], "window \(id)")
        }
    }

    /// Left somewhere else than it was, it is out of the layout.
    func testComingBackFromMacOSFullscreenElsewhereEndsTheLayout() {
        let desk = SimDesktop()
        desk.tile(layout: layout("Columns", 3))
        desk.fullscreen = [2]
        desk.tracker.frameChanged(2)
        desk.fullscreen = []
        desk.windows[2]?.frame = NSRect(x: 100, y: 90, width: 1500, height: 900)
        desk.tracker.frameChanged(2)
        desk.advance(5)
        XCTAssertEqual(desk.broken, [1])
    }

    func testMacOSFullscreenIsNotLeavingTheLayout() {
        // 99 is the space macOS makes for the fullscreen window.
        let isWorkspace = { (space: UInt64) in space < 99 }
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 99, 2: 10], home: 10, isCarrying: false, isWorkspace: isWorkspace), .nothing)
        // Looked at again once it is back.
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 99, 2: 11], home: 10, isCarrying: false, isWorkspace: isWorkspace), .nothing)
        XCTAssertEqual(TiledDeparture.of(spaces: [1: 10, 2: 11], home: 10, isCarrying: false, isWorkspace: isWorkspace), .left([2]))
    }

    private func cols(_ n: Int) -> TileLayout { layout(n == 2 ? "Side by side" : "Columns", n) }
    private let full = NSRect(x: 0, y: 0, width: 1800, height: 1140)

    func testGreenButtonWithinTwoSeconds() {
        for id: CGWindowID in 1...3 {
            let d = SimDesktop(); d.tile(layout: cols(3), settle: false)
            d.advance(0.5)
            let before = (1...3).map { d.f(CGWindowID($0)) }
            d.mouse = true; d.advance(0.05); d.mouse = false
            d.fullscreen = [id]; d.windows[id]?.frame = full
            d.advance(5)
            for m: CGWindowID in 1...3 where m != id { XCTAssertEqual(d.f(m), before[Int(m)-1]) }
            XCTAssertEqual(d.broken, [])
        }
    }

    func testKeyboardFullscreenWithinTwoSecondsAndBack() {
        for id: CGWindowID in 1...3 { for notice in [true, false] {
            let d = SimDesktop(); d.tile(layout: cols(3), settle: false)
            d.advance(0.5)
            let cell = d.f(id)
            d.fullscreen = [id]; d.windows[id]?.frame = full
            d.advance(5)
            if notice { d.tracker.frameChanged(id) }
            d.fullscreen = []
            d.windows[id]?.frame = cell; d.tracker.frameChanged(id)
            d.advance(5)
            XCTAssertEqual(d.broken, [])
        } }
    }

    func testOwnFullscreenWithinTwoSecondsAfterClick() {
        let d = SimDesktop(); d.tile(layout: cols(2), settle: false)
        d.advance(0.5); let b = d.f(2)
        d.mouse = true; d.advance(0.05); d.mouse = false
        d.windows[1]?.frame = d.area; d.placed[1] = d.area
        d.advance(5); XCTAssertEqual(d.f(2), b)
    }

    func testNoticeUnderAClickInFullscreen() {
        for id: CGWindowID in 1...3 {
            let d = SimDesktop(); d.tile(layout: cols(3))
            let before = (1...3).map { d.f(CGWindowID($0)) }
            d.fullscreen = [id]; d.windows[id]?.frame = full; d.tracker.frameChanged(id); d.advance(5)
            d.mouse = true; d.tracker.frameChanged(id); d.advance(0.1); d.mouse = false; d.advance(3)
            for m: CGWindowID in 1...3 where m != id { XCTAssertEqual(d.f(m), before[Int(m)-1]) }
            XCTAssertEqual(d.broken, [])
        }
    }

    /// Back from fullscreen with its notices dropped, then moved out right after.
    func testStaleVisit() {
        let d = SimDesktop(); let l = TileLayout.options(for: 3).first { $0.name == "Columns" }!
        d.tile(layout: l)
        let cell = d.f(3)
        d.fullscreen = [3]; d.windows[3]?.frame = NSRect(x: 0, y: 0, width: 1800, height: 1140); d.tracker.frameChanged(3); d.advance(4)
        d.fullscreen = []; d.windows[3]?.frame = cell
        d.tile(layout: l, settle: false)
        d.advance(0.5)
        d.move(3, by: NSPoint(x: -300, y: -250)); d.advance(3)
        XCTAssertEqual(d.broken, [1])
    }

    // MARK: Trimming beside the strip

    func testOnlyASecondZoomGoesBackToTheSizeBefore() {
        let zoomed = CGRect(x: 0, y: 25, width: 1800, height: 1100), trimmed = CGRect(x: 60, y: 25, width: 1740, height: 1100)
        XCTAssertTrue(ScreenEdgeGuard.isSecondZoom(zoomed, from: trimmed, trimmed: trimmed, zoomed: zoomed))
        let leftHalf = CGRect(x: 0, y: 25, width: 900, height: 1100)
        XCTAssertFalse(ScreenEdgeGuard.isSecondZoom(leftHalf, from: trimmed, trimmed: trimmed, zoomed: zoomed), "tiled by macOS")
        XCTAssertFalse(ScreenEdgeGuard.isSecondZoom(zoomed, from: leftHalf, trimmed: trimmed, zoomed: zoomed), "changed since")
        XCTAssertFalse(ScreenEdgeGuard.isSecondZoom(zoomed, from: nil, trimmed: trimmed, zoomed: zoomed))
    }

    // MARK: Launches

    /// A command that opened nothing, then the user's own window on another monitor.
    func testAWindowOpenedAfterGoingElsewhereIsNotTheLaunchs() {
        XCTAssertFalse(LaunchPlacement.isMeant(isNewProcess: false, sinceSelection: 1.5, sinceLaunch: 10, wentElsewhere: true))
        XCTAssertTrue(LaunchPlacement.isMeant(isNewProcess: false, sinceSelection: 1.5, sinceLaunch: 10, wentElsewhere: false))
        XCTAssertTrue(LaunchPlacement.isMeant(isNewProcess: false, sinceSelection: 0.5, sinceLaunch: 1, wentElsewhere: true), "too soon to tell")
        XCTAssertTrue(LaunchPlacement.isMeant(isNewProcess: true, sinceSelection: 6, sinceLaunch: 10, wentElsewhere: true), "a slow start")
    }

    // MARK: Shortcuts and commands

    func testANewActionsDefaultDoesNotTakeAShortcutTheUserSet() {
        var prefs = Preferences()
        prefs.bindings = Preferences.defaultBindings(superMask: UInt32(optionKey))
        prefs.bindings["preferredSize"] = nil // saved by a version without it
        let mine = KeyCombo(keyCode: kVK_ANSI_S, modifiers: UInt32(optionKey | controlKey))
        prefs.bindings["jumpToKey"] = mine
        let owner = HotkeyManager.bindings(for: prefs, commands: []).first { $0.combo == mine }?.target
        XCTAssertEqual(owner, .action(.jumpToKey))
    }

    func testALinkedFileThatComesBackIsReadAgain() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LayoutsAndLaunches-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = folder.appendingPathComponent("config"), dotfiles = folder.appendingPathComponent("dotfiles")
        for dir in [config, dotfiles] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let real = dotfiles.appendingPathComponent("commands.json"), link = config.appendingPathComponent("commands.json")
        let json = Data(#"{ "commands": [ { "keys": "super+Return", "run": "true" } ] }"#.utf8)
        try json.write(to: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let store = CustomCommandStore(url: link)
        store.reload(); store.startWatching()
        XCTAssertEqual(store.commands.count, 1)
        try FileManager.default.removeItem(at: real)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(store.commands.count, 0)
        try json.write(to: real)
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        XCTAssertEqual(store.commands.count, 1, "the file is back")
    }

    /// tcsh takes `-l` only on its own.
    func testCommandsRunInEveryLoginShell() {
        for shell in ["/bin/zsh", "/bin/bash", "/bin/tcsh", "/bin/csh", "/bin/ksh"] where FileManager.default.isExecutableFile(atPath: shell) {
            let done = expectation(description: shell)
            CommandRunner.run("exit 3", shell: shell) { status in
                XCTAssertEqual(status, 3, shell)
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
        }
    }

    func testAnAbsurdStoredSizeIsBroughtIntoRange() throws {
        let huge = try JSONDecoder().decode(Preferences.self, from: Data(#"{"iconSize": 1e300, "stripMargin": 1e300}"#.utf8))
        XCTAssertLessThanOrEqual(huge.iconSize, 256)
        XCTAssertLessThanOrEqual(huge.stripMargin, 400)
        let negative = try JSONDecoder().decode(Preferences.self, from: Data(#"{"iconSize": -5, "stripMargin": -5}"#.utf8))
        XCTAssertGreaterThanOrEqual(negative.iconSize, 8)
        XCTAssertGreaterThanOrEqual(negative.stripMargin, 0)
        let own = try JSONDecoder().decode(Preferences.self, from: Data(#"{"iconSize": 60, "stripMargin": 50}"#.utf8))
        XCTAssertEqual(own.iconSize, 60)
        XCTAssertEqual(own.stripMargin, 50)
    }
}
