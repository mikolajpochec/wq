import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

/// Settings can hold a value this version does not know: one from a newer version, or a feature
/// that was removed. That one entry goes, not every entry beside it.
final class PreferencesDecodingTests: XCTestCase {
    /// The stored settings with some of them changed.
    private func decode(_ edit: (inout [String: Any]) -> Void, from prefs: Preferences = Preferences()) throws -> Preferences {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)) as? [String: Any])
        edit(&json)
        return try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testAnUnknownAnimationLeavesTheOthersOff() throws {
        var prefs = Preferences()
        prefs.disabledAnimations = [.aimCursor, .stripLayout]
        let read = try decode({ $0["disabledAnimations"] = ($0["disabledAnimations"] as! [Any]) + ["fromTheFuture"] }, from: prefs)
        XCTAssertEqual(read.disabledAnimations, [.aimCursor, .stripLayout])
    }

    func testAnUnknownActionLeavesTheOtherAimingKeysBound() throws {
        var prefs = Preferences()
        prefs.aimBindings = ["15": .toggleRecording]
        let read = try decode({
            var keys = $0["aimBindings"] as! [String: Any]
            keys["16"] = "fromTheFuture"
            $0["aimBindings"] = keys
        }, from: prefs)
        XCTAssertEqual(read.aimBindings, ["15": .toggleRecording])
    }

    func testABrokenShortcutLeavesTheOthersAsTheyWereSet() throws {
        var prefs = Preferences()
        let mine = KeyCombo(keyCode: UInt32(kVK_F5), modifiers: UInt32(cmdKey))
        prefs.bindings[HotkeyAction.toggleGroup.rawValue] = mine
        let read = try decode({
            var keys = $0["bindings"] as! [String: Any]
            keys[HotkeyAction.cycleNext.rawValue] = "nonsense"
            $0["bindings"] = keys
        }, from: prefs)
        XCTAssertEqual(read.combo(for: .toggleGroup), mine)
        XCTAssertEqual(read.combo(for: .cycleNext), Preferences().combo(for: .cycleNext))
    }

    func testSettingsReadBackAsTheyWereSaved() throws {
        var prefs = Preferences()
        prefs.disabledAnimations = []
        prefs.aimBindings = ["15": .toggleRecording]
        XCTAssertEqual(try decode({ _ in }, from: prefs), prefs)
    }
}
