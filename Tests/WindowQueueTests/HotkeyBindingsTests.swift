import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class HotkeyBindingsTests: XCTestCase {
    private func prefs(tabCycling: TabCycling = .off) -> Preferences {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.tabCycling = tabCycling
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        return prefs
    }

    private func commandBindings(_ bindings: [HotkeyManager.Binding]) -> [HotkeyManager.Binding] {
        bindings.filter { if case .command = $0.target { return true } else { return false } }
    }

    func testRegistersALiveCommandOnItsKeys() {
        let terminal = CustomCommand(keys: "super+Return", run: "open -na Ghostty")
        let bindings = HotkeyManager.bindings(for: prefs(), commands: [terminal])
        XCTAssertEqual(commandBindings(bindings), [
            HotkeyManager.Binding(target: .command(terminal),
                                  combo: KeyCombo(keyCode: kVK_Return, modifiers: UInt32(optionKey)), isExtra: false),
        ])
    }

    func testLeavesOutCommandsWhoseKeysAreInvalidOrTaken() {
        let commands = [CustomCommand(keys: "super+Retrun", run: "true"), CustomCommand(keys: "super+Q", run: "true")]
        XCTAssertEqual(commandBindings(HotkeyManager.bindings(for: prefs(), commands: commands)), [])
    }

    func testTabCyclingStepsAsideForACommandOnItsKeys() {
        let command = CustomCommand(keys: "cmd+Tab", run: "true")
        let bindings = HotkeyManager.bindings(for: prefs(tabCycling: .command), commands: [command])
        let onCommandTab = bindings.filter { $0.combo == KeyCombo(keyCode: kVK_Tab, modifiers: UInt32(cmdKey)) }
        XCTAssertEqual(onCommandTab.map(\.target), [.command(command)])
    }
}
