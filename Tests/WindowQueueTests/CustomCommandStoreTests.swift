import XCTest
@testable import WindowQueue

final class CustomCommandStoreTests: XCTestCase {
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("windowqueue/commands.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CustomCommandStoreTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private let terminal = CustomCommand(name: "Terminal", keys: "super+Return", run: "open -na Ghostty")

    // MARK: - Where the file lives

    func testLivesInTheXDGConfigFolderWhenOneIsSet() {
        let url = CustomCommandStore.defaultURL(environment: ["XDG_CONFIG_HOME": "/tmp/conf"],
                                                home: URL(fileURLWithPath: "/Users/someone"))
        XCTAssertEqual(url.path, "/tmp/conf/windowqueue/commands.json")
    }

    func testLivesInDotConfigOtherwise() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertEqual(CustomCommandStore.defaultURL(environment: [:], home: home).path,
                       "/Users/someone/.config/windowqueue/commands.json")
        XCTAssertEqual(CustomCommandStore.defaultURL(environment: ["XDG_CONFIG_HOME": ""], home: home).path,
                       "/Users/someone/.config/windowqueue/commands.json")
    }

    // MARK: - Reading

    func testAMissingFileMeansNoCommands() {
        let store = CustomCommandStore(url: url)
        store.reload()
        XCTAssertEqual(store.commands, [])
        XCTAssertNil(store.loadError)
    }

    func testReadsTheFile() throws {
        try write(#"{ "commands": [ { "name": "Terminal", "keys": "super+Return", "run": "open -na Ghostty" } ] }"#)
        let store = CustomCommandStore(url: url)
        store.reload()
        XCTAssertEqual(store.commands, [terminal])
        XCTAssertNil(store.loadError)
    }

    func testABrokenFileKeepsTheCommandsReadBefore() throws {
        try write(#"{ "commands": [ { "name": "Terminal", "keys": "super+Return", "run": "open -na Ghostty" } ] }"#)
        let store = CustomCommandStore(url: url)
        store.reload()
        try write(#"{ "commands": [ "#)
        store.reload()
        XCTAssertEqual(store.commands, [terminal])
        XCTAssertNotNil(store.loadError)
    }

    func testAFixedFileClearsTheError() throws {
        try write("nope")
        let store = CustomCommandStore(url: url)
        store.reload()
        XCTAssertNotNil(store.loadError)
        try write(#"{ "commands": [] }"#)
        store.reload()
        XCTAssertNil(store.loadError)
    }

    // MARK: - Writing

    func testSavingCreatesTheFolderAndTheFile() throws {
        let store = CustomCommandStore(url: url)
        try store.save([terminal])
        XCTAssertEqual(store.commands, [terminal])
        let again = CustomCommandStore(url: url)
        again.reload()
        XCTAssertEqual(again.commands, [terminal])
    }

    func testDoesNotSaveOverAFileItCouldNotRead() throws {
        try write("{ broken")
        let store = CustomCommandStore(url: url)
        store.reload()
        XCTAssertThrowsError(try store.save([terminal])) { error in
            XCTAssertEqual(error as? CustomCommandStore.SaveError, .fileUnreadable)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ broken")
    }

    // MARK: - Watching

    func testPicksUpAnEditMadeElsewhere() throws {
        try write(#"{ "commands": [] }"#)
        let store = CustomCommandStore(url: url)
        store.reload()
        store.startWatching()
        let arrived = expectation(description: "the edited commands arrive")
        let watch = store.$commands.dropFirst().sink { commands in
            if commands == [self.terminal] { arrived.fulfill() }
        }
        // Written the way editors save: a new file moved over the old one.
        let temporary = url.deletingLastPathComponent().appendingPathComponent("commands.json.tmp")
        try Data(#"{ "commands": [ { "name": "Terminal", "keys": "super+Return", "run": "open -na Ghostty" } ] }"#.utf8)
            .write(to: temporary)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        wait(for: [arrived], timeout: 3)
        watch.cancel()
    }

    /// Editors such as nano write into the file they opened, which the folder says nothing about.
    func testPicksUpAnEditWrittenIntoTheSameFile() throws {
        try write(#"{ "commands": [] }"#)
        let store = CustomCommandStore(url: url)
        store.reload()
        store.startWatching()
        try waitForTerminal(in: store) { try self.writeInPlace(self.terminalFile, to: self.url) }
    }

    /// A dotfiles setup links the file from somewhere else, and edits it there.
    func testPicksUpAnEditToTheFileALinkPointsTo() throws {
        let real = try linkToFileElsewhere()
        let store = CustomCommandStore(url: url)
        store.reload()
        store.startWatching()
        try waitForTerminal(in: store) { try self.writeInPlace(self.terminalFile, to: real) }
    }

    func testKeepsWatchingAFileThatWasReplaced() throws {
        try write(#"{ "commands": [] }"#)
        let store = CustomCommandStore(url: url)
        store.reload()
        store.startWatching()
        try Data(#"{ "commands": [ { "keys": "super+T", "run": "true" } ] }"#.utf8).write(to: url, options: .atomic)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        try waitForTerminal(in: store) { try self.writeInPlace(self.terminalFile, to: self.url) }
    }

    func testPicksUpAFolderThatWasDeletedAndMadeAgain() throws {
        try write(#"{ "commands": [] }"#)
        let store = CustomCommandStore(url: url)
        store.reload()
        store.startWatching()
        try FileManager.default.removeItem(at: url.deletingLastPathComponent())
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        try waitForTerminal(in: store) { try self.write(self.terminalFile) }
    }

    // MARK: - Changing

    /// The edit on disk has not been noticed yet; a change from Settings must not undo it.
    func testAChangeBuildsOnAnEditNotYetRead() throws {
        try write(#"{ "commands": [] }"#)
        let store = CustomCommandStore(url: url)
        store.reload()
        try write(terminalFile)
        let added = CustomCommand(keys: "super+T", run: "true")
        try store.update { $0 + [added] }
        XCTAssertEqual(store.commands, [terminal, added])
        XCTAssertEqual(try CustomCommand.decodeFile(Data(contentsOf: url)), [terminal, added])
    }

    /// Settings names the command it changes by its id, which has to outlive a reading of the file.
    func testACommandKeepsItsIdWhenTheFileIsReadAgain() throws {
        try write(terminalFile)
        let store = CustomCommandStore(url: url)
        store.reload()
        let id = store.commands[0].id
        try write(#"{ "commands": [ { "keys": "super+T", "run": "true" }, { "name": "Terminal", "keys": "super+Return", "run": "open -na Ghostty" } ] }"#)
        store.reload()
        XCTAssertEqual(store.commands.count, 2)
        XCTAssertEqual(store.commands.last?.id, id)
        XCTAssertNotEqual(store.commands.first?.id, id)
    }

    /// Its folder is on a disk not connected now, say, and a file of its own would hide the commands there.
    func testALinkToAMissingFileIsNotReplaced() throws {
        let elsewhere = try linkToFileElsewhere()
        try FileManager.default.removeItem(at: elsewhere)
        let store = CustomCommandStore(url: url)
        store.reload()
        XCTAssertThrowsError(try store.save([terminal]))
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
    }

    func testSavingWritesThroughALink() throws {
        let real = try linkToFileElsewhere()
        let store = CustomCommandStore(url: url)
        store.reload()
        try store.save([terminal])
        XCTAssertEqual(try CustomCommand.decodeFile(Data(contentsOf: real)), [terminal])
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: url.path), "still a link")
    }

    private let terminalFile = #"{ "commands": [ { "name": "Terminal", "keys": "super+Return", "run": "open -na Ghostty" } ] }"#

    private func linkToFileElsewhere() throws -> URL {
        let dotfiles = folder.appendingPathComponent("dotfiles")
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let real = dotfiles.appendingPathComponent("commands.json")
        try Data(#"{ "commands": [] }"#.utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: real)
        return real
    }

    private func writeInPlace(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func waitForTerminal(in store: CustomCommandStore, after edit: () throws -> Void) throws {
        let arrived = expectation(description: "the edited commands arrive")
        arrived.assertForOverFulfill = false
        let watch = store.$commands.sink { if $0 == [self.terminal] { arrived.fulfill() } }
        try edit()
        wait(for: [arrived], timeout: 3)
        watch.cancel()
    }
}
