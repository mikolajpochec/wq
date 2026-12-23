import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class CommandKeysTests: XCTestCase {
    private func keys(_ text: String) throws -> CommandKeys {
        try CommandKeys(parsing: text)
    }

    private func assertFails(_ text: String, with expected: CommandKeys.ParseError,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try keys(text), file: file, line: line) { error in
            XCTAssertEqual(error as? CommandKeys.ParseError, expected, file: file, line: line)
        }
    }

    func testSuperAndReturn() throws {
        XCTAssertEqual(try keys("super+Return"),
                       CommandKeys(keyCode: UInt32(kVK_Return), modifiers: 0, usesSuper: true))
    }

    func testEnterIsReturn() throws {
        XCTAssertEqual(try keys("super+Enter"), try keys("super+Return"))
    }

    func testIgnoresCaseAndSpacesAroundThePluses() throws {
        XCTAssertEqual(try keys(" SUPER + Shift + t "),
                       CommandKeys(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(shiftKey), usesSuper: true))
    }

    func testReadsEveryModifierUnderItsNames() throws {
        let all = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        let expected = CommandKeys(keyCode: UInt32(kVK_ANSI_X), modifiers: all, usesSuper: false)
        XCTAssertEqual(try keys("cmd+alt+ctrl+shift+x"), expected)
        XCTAssertEqual(try keys("command+option+control+shift+x"), expected)
        XCTAssertEqual(try keys("opt+ctrl+cmd+shift+x"), expected)
    }

    func testReadsDigitsFunctionKeysAndPunctuation() throws {
        XCTAssertEqual(try keys("super+1").keyCode, UInt32(kVK_ANSI_1))
        XCTAssertEqual(try keys("ctrl+F5").keyCode, UInt32(kVK_F5))
        XCTAssertEqual(try keys("super+space").keyCode, UInt32(kVK_Space))
        XCTAssertEqual(try keys("super+[").keyCode, UInt32(kVK_ANSI_LeftBracket))
        XCTAssertEqual(try keys("super+-").keyCode, UInt32(kVK_ANSI_Minus))
        XCTAssertEqual(try keys("super+left").keyCode, UInt32(kVK_LeftArrow))
    }

    func testShiftAloneIsEnoughOfAModifier() throws {
        XCTAssertEqual(try keys("shift+F1").modifiers, UInt32(shiftKey))
    }

    func testRefusesNothing() {
        assertFails("", with: .empty)
        assertFails("   ", with: .empty)
    }

    func testRefusesModifiersWithoutAKey() {
        assertFails("super", with: .missingKey)
        assertFails("super+", with: .missingKey)
        assertFails("super+shift", with: .missingKey)
    }

    func testRefusesTwoKeys() {
        assertFails("super+a+b", with: .severalKeys)
    }

    func testRefusesAMisspelledKey() {
        assertFails("super+Retrun", with: .unknownKey("Retrun"))
    }

    func testRefusesABareKey() {
        assertFails("Return", with: .missingModifier)
    }

    func testWritesModifiersInSymbolOrderThenTheKey() throws {
        XCTAssertEqual(try keys("shift+SUPER+t").text, "super+shift+T")
        XCTAssertEqual(try keys("cmd+shift+alt+ctrl+enter").text, "ctrl+alt+shift+cmd+Return")
    }

    func testEveryKeyItWritesReadsBackTheSame() throws {
        let names = ["a", "z", "0", "9", "return", "space", "tab", "escape", "delete", "forwarddelete",
                     "home", "end", "pageup", "pagedown", "left", "right", "up", "down", "f1", "f12",
                     "[", "]", "-", "=", ";", "'", ",", ".", "/", "\\", "`"]
        for name in names {
            let parsed = try keys("super+\(name)")
            XCTAssertEqual(try keys(parsed.text), parsed, name)
        }
    }

    func testSuperFollowsTheSuperKey() throws {
        let parsed = try keys("super+shift+Return")
        XCTAssertEqual(parsed.combo(superMask: UInt32(optionKey)),
                       KeyCombo(keyCode: kVK_Return, modifiers: UInt32(optionKey | shiftKey)))
        XCTAssertEqual(parsed.combo(superMask: UInt32(cmdKey | optionKey)),
                       KeyCombo(keyCode: kVK_Return, modifiers: UInt32(cmdKey | optionKey | shiftKey)))
    }

    func testKeysWithoutSuperIgnoreTheSuperKey() throws {
        XCTAssertEqual(try keys("ctrl+T").combo(superMask: UInt32(optionKey)),
                       KeyCombo(keyCode: kVK_ANSI_T, modifiers: UInt32(controlKey)))
    }

    func testARecordedComboHoldingTheSuperKeyIsWrittenWithSuper() {
        let recorded = KeyCombo(keyCode: kVK_Return, modifiers: UInt32(optionKey | shiftKey))
        XCTAssertEqual(CommandKeys(combo: recorded, superMask: UInt32(optionKey)),
                       CommandKeys(keyCode: UInt32(kVK_Return), modifiers: UInt32(shiftKey), usesSuper: true))
    }

    func testARecordedComboHoldingPartOfTheSuperKeyKeepsItsModifiers() {
        let recorded = KeyCombo(keyCode: kVK_Return, modifiers: UInt32(optionKey))
        XCTAssertEqual(CommandKeys(combo: recorded, superMask: UInt32(controlKey | optionKey)),
                       CommandKeys(keyCode: UInt32(kVK_Return), modifiers: UInt32(optionKey), usesSuper: false))
    }

    /// A key without a name, such as one on the number pad, is written by its code. Recorded in
    /// Settings, it has to work when it is read back.
    func testAKeyWithoutANameReadsBackByItsCode() throws {
        let keys = CommandKeys(keyCode: 82, modifiers: 0, usesSuper: true)
        XCTAssertEqual(keys.text, "super+#82")
        XCTAssertEqual(try CommandKeys(parsing: keys.text), keys)
    }

    func testRefusesACodeThatIsNoKey() {
        assertFails("super+#", with: .unknownKey("#"))
        assertFails("super+#x", with: .unknownKey("#x"))
        assertFails("super+#999", with: .unknownKey("#999"))
        assertFails("super+#-1", with: .unknownKey("#-1"))
    }
}
