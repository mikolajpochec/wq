import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class SuperModifierTests: XCTestCase {
    private let option = UInt32(optionKey), control = UInt32(controlKey), shift = UInt32(shiftKey), command = UInt32(cmdKey)

    private func preferences() -> Preferences {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        return prefs
    }

    func testDefaultsBecomeTheDefaultsOfTheNewKey() {
        var prefs = preferences()
        for modifier in SuperModifier.allCases {
            prefs.changeSuper(to: modifier)
            XCTAssertEqual(prefs.superModifier, modifier)
            XCTAssertEqual(prefs.bindings, Preferences.defaultBindings(superMask: modifier.carbonMask))
        }
    }

    /// As the shortcuts of commands do, which are written down with "super".
    func testAShortcutOfTheUsersOwnMovesAlongWithTheKey() {
        var prefs = preferences()
        prefs.bindings[HotkeyAction.search.rawValue] = KeyCombo(keyCode: kVK_ANSI_G, modifiers: option | shift)
        prefs.changeSuper(to: .command)
        XCTAssertEqual(prefs.combo(for: .search), KeyCombo(keyCode: kVK_ANSI_G, modifiers: command | shift))
        prefs.changeSuper(to: .option)
        XCTAssertEqual(prefs.combo(for: .search), KeyCombo(keyCode: kVK_ANSI_G, modifiers: option | shift))
    }

    func testAShortcutWithoutTheKeyStaysAsItIs() {
        var prefs = preferences()
        let mine = KeyCombo(keyCode: kVK_F5, modifiers: command)
        prefs.bindings[HotkeyAction.search.rawValue] = mine
        prefs.changeSuper(to: .controlOption)
        XCTAssertEqual(prefs.combo(for: .search), mine)
    }

    /// ⌃⌥G held with ⌃ as the new key would come down to ⌃G, another shortcut altogether.
    func testAShortcutThatWouldLoseAModifierStaysAsItIs() {
        var prefs = preferences()
        let mine = KeyCombo(keyCode: kVK_ANSI_G, modifiers: control | option)
        prefs.bindings[HotkeyAction.search.rawValue] = mine
        prefs.changeSuper(to: .control)
        XCTAssertEqual(prefs.combo(for: .search), mine)
    }
}
