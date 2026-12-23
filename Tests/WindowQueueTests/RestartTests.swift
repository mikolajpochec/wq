import XCTest
@testable import WindowQueue

/// Granting Screen Recording has macOS quit the app: it has to come back, and the tour with it.
final class TourProgressTests: XCTestCase {
    private var suite: String!
    private var progress: TourProgress!

    override func setUp() {
        suite = "TourProgressTests-\(UUID().uuidString)"
        progress = TourProgress(defaults: UserDefaults(suiteName: suite)!)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    func testANewUserStartsAtTheBeginning() {
        XCTAssertNil(progress.page)
        XCTAssertEqual(progress.pageAtLaunch(completed: false), .welcome)
        XCTAssertNil(progress.pageAtLaunch(completed: true))
    }

    func testAnUnfinishedTourGoesOnWhereItWas() {
        progress.note(.setup)
        XCTAssertEqual(progress.pageAtLaunch(completed: false), .setup)
        XCTAssertEqual(progress.pageAtLaunch(completed: true), .setup, "opened again from the menu")
        progress.clear()
        XCTAssertNil(progress.pageAtLaunch(completed: true))
    }

    func testAPageThatNoLongerExistsIsForgotten() {
        progress.note(.tips)
        for key in progress.defaults.persistentDomain(forName: suite)?.keys.map({ $0 }) ?? [] { progress.defaults.set(99, forKey: key) }
        XCTAssertNil(progress.page)
        XCTAssertNil(progress.pageAtLaunch(completed: true))
    }

    private func controller() -> TourWindowController {
        TourWindowController(store: PreferencesStore(unsaved: Preferences()), progress: progress)
    }

    func testTheOpenTourKeepsNoteOfItsPage() {
        let tour = controller()
        XCTAssertNil(progress.page, "not opened yet")
        tour.model.show(.aiming, scheduled: false)
        XCTAssertEqual(progress.page, .aiming)
        tour.model.show(.welcome, scheduled: false)
        XCTAssertEqual(progress.page, .welcome)
        tour.model.stop()
    }

    func testClosingTheTourEndsItAndQuittingDoesNot() {
        let tour = controller()
        var closed = 0
        tour.onClose = { closed += 1 }
        tour.model.show(.tiling, scheduled: false)
        tour.isQuitting = true
        tour.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertEqual(progress.page, .tiling)
        XCTAssertEqual(closed, 0)
        tour.isQuitting = false
        tour.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        XCTAssertNil(progress.page)
        XCTAssertEqual(closed, 1)
    }

    func testReachingTheEndFinishesTheTour() {
        let tour = controller()
        var closed = 0
        tour.onClose = { closed += 1 }
        tour.model.show(.tips, scheduled: false)
        tour.model.show(.done, scheduled: false)
        XCTAssertNil(progress.page, "nothing left to come back to")
        XCTAssertEqual(closed, 1, "and it counts as seen")
        tour.model.stop()
    }
}

/// The script that brings the app back, run with `open` and `ps` stubbed out.
final class SettingsRelaunchTests: XCTestCase {
    private var root: URL!
    private let target = "/Applications/Window Queue.app"
    private var opened: Int { ((try? String(contentsOf: root.appendingPathComponent("opened"), encoding: .utf8)) ?? "").split(separator: "\n").count }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SettingsRelaunchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try stub("ps", "cat '\(root.path)/running' 2>/dev/null; exit 0")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func stub(_ name: String, _ body: String) throws {
        let file = root.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// `open` that fails the first `failures` times, as while macOS takes the app for running.
    private func stubOpen(failures: Int) throws {
        try stub("open", """
            echo "$1" >> '\(root.path)/opened'
            if [ "$(wc -l < '\(root.path)/opened')" -le \(failures) ]; then exit 1; fi
            echo '\(target)/Contents/MacOS/WindowQueue' > '\(root.path)/running'
            """)
    }

    private func relaunch(pid: String = "99999999", tries: Int = 6) throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", SettingsRelaunch.script, "sh", pid, target, "\(tries)", "0.05"]
        shell.environment = ["PATH": root.path + ":/usr/bin:/bin"]
        try shell.run()
        shell.waitUntilExit()
    }

    func testOpensTheAppAgain() throws {
        try stubOpen(failures: 0)
        try relaunch()
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("opened"), encoding: .utf8), target + "\n")
    }

    func testKeepsTryingWhileMacOSTakesItForRunning() throws {
        try stubOpen(failures: 3)
        try relaunch()
        XCTAssertEqual(opened, 4)
    }

    func testLeavesItWhenMacOSHasReopenedIt() throws {
        try stubOpen(failures: 0)
        try Data("/usr/bin/other\n\(target)/Contents/MacOS/WindowQueue\n".utf8).write(to: root.appendingPathComponent("running"))
        try relaunch()
        XCTAssertEqual(opened, 0, "opening it again would bring up its settings")
    }

    func testGivesUpInTheEnd() throws {
        try stubOpen(failures: 100)
        try relaunch(tries: 3)
        XCTAssertEqual(opened, 3)
    }

    func testLeavesAnAppThatDidNotQuit() throws {
        try stubOpen(failures: 0)
        try relaunch(pid: "\(ProcessInfo.processInfo.processIdentifier)", tries: 2)
        XCTAssertEqual(opened, 0)
    }

    func testOnlySystemSettingsHasItComeBack() {
        XCTAssertTrue(SettingsRelaunch.isAskedFor(by: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/MacOS/SecurityPrivacyExtension"))
        XCTAssertTrue(SettingsRelaunch.isAskedFor(by: "/System/Applications/System Settings.app/Contents/MacOS/System Settings"))
        XCTAssertFalse(SettingsRelaunch.isAskedFor(by: "/System/Applications/Utilities/Activity Monitor.app/Contents/MacOS/Activity Monitor"))
        XCTAssertFalse(SettingsRelaunch.isAskedFor(by: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"), "logging out")
        XCTAssertFalse(SettingsRelaunch.isAskedFor(by: "/usr/bin/osascript"))
        XCTAssertFalse(SettingsRelaunch.isAskedFor(by: nil), "its own Quit")
    }
}
