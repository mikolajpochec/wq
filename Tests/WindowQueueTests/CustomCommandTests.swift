import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class CustomCommandTests: XCTestCase {
    private func prefs(superModifier: SuperModifier = .option, multiMonitor: Bool = true) -> Preferences {
        var prefs = Preferences()
        prefs.superModifier = superModifier
        prefs.multiMonitorMode = multiMonitor
        prefs.bindings = Preferences.defaultBindings(superMask: superModifier.carbonMask)
        return prefs
    }

    // MARK: - File

    func testReadsTheCommandsOfAFile() throws {
        let json = """
        { "commands": [
            { "name": "New terminal", "keys": "super+Return", "run": "open -na Ghostty" },
            { "keys": "super+shift+B", "run": "open -a Safari" }
        ] }
        """
        let commands = try CustomCommand.decodeFile(Data(json.utf8))
        XCTAssertEqual(commands, [
            CustomCommand(name: "New terminal", keys: "super+Return", run: "open -na Ghostty"),
            CustomCommand(name: "", keys: "super+shift+B", run: "open -a Safari"),
        ])
    }

    func testAFileWithoutCommandsHasNone() throws {
        XCTAssertEqual(try CustomCommand.decodeFile(Data("{}".utf8)), [])
    }

    func testRefusesAFileThatIsNotJSON() {
        XCTAssertThrowsError(try CustomCommand.decodeFile(Data("commands: nope".utf8)))
    }

    func testRefusesACommandWithNothingToRun() {
        let json = #"{ "commands": [ { "keys": "super+Return" } ] }"#
        XCTAssertThrowsError(try CustomCommand.decodeFile(Data(json.utf8)))
    }

    func testKeepsKeysThatDoNotParse() throws {
        let json = #"{ "commands": [ { "keys": "super+Retrun", "run": "true" } ] }"#
        XCTAssertEqual(try CustomCommand.decodeFile(Data(json.utf8)).first?.keys, "super+Retrun")
    }

    func testWritesWhatItReadsBack() throws {
        let commands = [
            CustomCommand(name: "New terminal", keys: "super+Return", run: "open -na Ghostty"),
            CustomCommand(keys: "ctrl+F5", run: "echo \"quoted\" && say hi"),
        ]
        XCTAssertEqual(try CustomCommand.decodeFile(CustomCommand.encodeFile(commands)), commands)
    }

    func testDoesNotWriteTheRowIdentity() {
        let text = String(decoding: CustomCommand.encodeFile([CustomCommand(keys: "super+T", run: "true")]), as: UTF8.self)
        XCTAssertFalse(text.contains("\"id\""))
    }

    func testWritesTheSameBytesForTheSameCommands() {
        let commands = [CustomCommand(name: "a", keys: "super+T", run: "true")]
        XCTAssertEqual(CustomCommand.encodeFile(commands), CustomCommand.encodeFile(commands))
    }

    // MARK: - Title

    func testIsCalledByItsNameOrElseByWhatItRuns() {
        XCTAssertEqual(CustomCommand(name: "Terminal", keys: "super+T", run: "open -a Ghostty").title, "Terminal")
        XCTAssertEqual(CustomCommand(name: "  ", keys: "super+T", run: "open -a Ghostty").title, "open -a Ghostty")
    }

    // MARK: - Statuses

    func testFreeKeysAreLiveWithTheSuperKeyFilledIn() {
        let commands = [CustomCommand(keys: "super+Return", run: "true")]
        XCTAssertEqual(CustomCommand.statuses(for: commands, prefs: prefs(superModifier: .control)),
                       [.live(KeyCombo(keyCode: kVK_Return, modifiers: UInt32(controlKey)))])
    }

    func testKeysThatDoNotParseAreInvalid() {
        let commands = [CustomCommand(keys: "super+Retrun", run: "true")]
        XCTAssertEqual(CustomCommand.statuses(for: commands, prefs: prefs()), [.invalid(.unknownKey("Retrun"))])
    }

    func testABuiltInShortcutKeepsItsKeys() {
        let commands = [CustomCommand(keys: "super+Q", run: "true")]
        XCTAssertEqual(CustomCommand.statuses(for: commands, prefs: prefs()),
                       [.taken(by: HotkeyAction.closeWindow.title)])
    }

    func testABuiltInShortcutMovedElsewhereFreesItsKeys() {
        var prefs = prefs()
        prefs.bindings[HotkeyAction.closeWindow.rawValue] = KeyCombo(keyCode: kVK_ANSI_Q, modifiers: UInt32(optionKey | shiftKey))
        let commands = [CustomCommand(keys: "super+Q", run: "true")]
        XCTAssertEqual(CustomCommand.statuses(for: commands, prefs: prefs),
                       [.live(KeyCombo(keyCode: kVK_ANSI_Q, modifiers: UInt32(optionKey)))])
    }

    func testMonitorShortcutsTakeNoKeysWithoutMultiMonitorMode() {
        let commands = [CustomCommand(keys: "super+ctrl+space", run: "true")]
        XCTAssertEqual(CustomCommand.statuses(for: commands, prefs: prefs(multiMonitor: false)),
                       [.live(KeyCombo(keyCode: kVK_Space, modifiers: UInt32(optionKey | controlKey)))])
        XCTAssertEqual(CustomCommand.statuses(for: commands, prefs: prefs(multiMonitor: true)),
                       [.taken(by: HotkeyAction.focusNextMonitor.title)])
    }

    func testTheFirstOfTwoCommandsOnTheSameKeysKeepsThem() {
        let commands = [
            CustomCommand(name: "First", keys: "super+Return", run: "true"),
            CustomCommand(name: "Second", keys: "super+Enter", run: "true"),
        ]
        XCTAssertEqual(CustomCommand.statuses(for: commands, prefs: prefs()), [
            .live(KeyCombo(keyCode: kVK_Return, modifiers: UInt32(optionKey))),
            .taken(by: "First"),
        ])
    }
}
