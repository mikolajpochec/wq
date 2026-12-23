import XCTest
@testable import WindowQueue

/// The script that swaps the new app in, run on made-up apps with `open` and `xattr` stubbed out.
final class UpdaterSwapTests: XCTestCase {
    private var root: URL!
    private var target: URL { root.appendingPathComponent("Applications/WindowQueue.app") }
    private var download: URL { root.appendingPathComponent("download") }
    private var new: URL { download.appendingPathComponent("WindowQueue.app") }
    private var backup: URL { download.appendingPathComponent("WindowQueue-previous.app") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UpdaterSwapTests-\(UUID().uuidString)")
        for (app, text) in [(target, "old"), (new, "new")] {
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: app.appendingPathComponent("version"))
        }
        try stub("open", "exit 0")
        try stub("xattr", "exit 0")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func stub(_ name: String, _ body: String) throws {
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = bin.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// - Parameter pid: the copy of the app that has to quit first; by default one that never runs.
    private func swap(pid: String = "99999999", tries: Int = 2) throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", Updater.swapScript, "sh", pid, new.path, target.path, backup.path, "\(tries)"]
        shell.environment = ["PATH": root.appendingPathComponent("bin").path + ":/usr/bin:/bin"]
        try shell.run()
        shell.waitUntilExit()
    }

    private func version(of app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("version"), encoding: .utf8)
    }

    func testPutsTheNewAppInPlaceAndCleansUp() throws {
        try swap()
        XCTAssertEqual(version(of: target), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.path))
    }

    func testPutsTheOldAppBackWhenTheNewOneCannotGoIn() throws {
        try FileManager.default.removeItem(at: new)
        try swap()
        XCTAssertEqual(version(of: target), "old")
    }

    /// Two copies would run at once, one of them with its files gone from under it.
    func testLeavesAnAppThatDoesNotQuitAlone() throws {
        try stub("open", "touch '\(root.path)/opened'")
        try swap(pid: "\(ProcessInfo.processInfo.processIdentifier)")
        XCTAssertEqual(version(of: target), "old")
        XCTAssertFalse(FileManager.default.fileExists(atPath: download.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("opened").path))
    }

    /// The old app was moved aside and nothing can be moved back: it is the only copy left.
    func testKeepsTheOldAppWhenItCannotBePutBack() throws {
        try stub("mv", #"case "$1" in */Applications/*) exec /bin/mv "$@";; *) exit 1;; esac"#)
        try swap()
        XCTAssertNil(version(of: target))
        XCTAssertEqual(version(of: backup), "old")
    }
}
