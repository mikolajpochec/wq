import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import WindowQueue

final class MenuKeyMapperTests: XCTestCase {
    private func mapper(previous: Int = kVK_ANSI_LeftBracket, next: Int = kVK_ANSI_RightBracket) -> MenuKeyMapper {
        var prefs = Preferences()
        prefs.bindings[HotkeyAction.cyclePrevious.rawValue] = KeyCombo(keyCode: UInt32(previous), modifiers: UInt32(optionKey))
        prefs.bindings[HotkeyAction.cycleNext.rawValue] = KeyCombo(keyCode: UInt32(next), modifiers: UInt32(optionKey))
        return MenuKeyMapper(prefs: prefs)
    }

    private func press(_ key: Int) -> CGEvent {
        CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true)!
    }

    func testMapsTheCycleKeysAndSpace() {
        XCTAssertEqual(mapper().replacement(for: press(kVK_ANSI_LeftBracket)), CGKeyCode(kVK_UpArrow))
        XCTAssertEqual(mapper().replacement(for: press(kVK_ANSI_RightBracket)), CGKeyCode(kVK_DownArrow))
        XCTAssertEqual(mapper().replacement(for: press(kVK_Space)), CGKeyCode(kVK_Return))
        XCTAssertNil(mapper().replacement(for: press(kVK_ANSI_Q)))
    }

    /// With cycling on super-Up and super-Down the arrow it replays comes back through its own tap,
    /// and mapping that again would go on for ever.
    func testLeavesTheKeysItReplaysAlone() {
        let arrows = mapper(previous: kVK_UpArrow, next: kVK_DownArrow)
        XCTAssertEqual(arrows.replacement(for: press(kVK_UpArrow)), CGKeyCode(kVK_UpArrow))
        for key in [kVK_UpArrow, kVK_DownArrow, kVK_Return] {
            let replayed = MenuKeyMapper.replay(CGKeyCode(key), down: true)!
            XCTAssertNil(arrows.replacement(for: replayed))
        }
    }
}
