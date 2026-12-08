import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import WindowQueue

/// Aiming mode takes Space, Return, the arrows, [ ] and so on for itself. Held with the modifiers
/// of one of WindowQueue's shortcuts they are that shortcut instead: with windows aimed, the
/// monitor keys must send them to the other monitor, not commit the aim or shuffle the queue.
final class AimingShortcutTests: XCTestCase {
    private let opt = CGEventFlags.maskAlternate
    private let ctrl = CGEventFlags.maskControl
    private let shift = CGEventFlags.maskShift

    private func prefs() -> Preferences {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        return prefs
    }

    private func shortcut(_ key: Int, _ flags: CGEventFlags, _ prefs: Preferences? = nil) -> HotkeyAction? {
        AimingKeyCapture.shortcut(keyCode: key, flags: flags, prefs: prefs ?? self.prefs())
    }

    func testMoveToNextMonitorOnSpaceIsTheShortcut() {
        XCTAssertEqual(shortcut(kVK_Space, [opt, ctrl, shift]), .moveToNextMonitor)
    }

    func testFocusNextMonitorOnSpaceIsTheShortcut() {
        XCTAssertEqual(shortcut(kVK_Space, [opt, ctrl]), .focusNextMonitor)
    }

    func testMonitorStepsOnBracketsAreTheShortcuts() {
        XCTAssertEqual(shortcut(kVK_ANSI_LeftBracket, [opt, ctrl, shift]), .sendToPreviousMonitor)
        XCTAssertEqual(shortcut(kVK_ANSI_RightBracket, [opt, ctrl, shift]), .sendToNextMonitor)
        XCTAssertEqual(shortcut(kVK_ANSI_LeftBracket, [opt, ctrl]), .previousMonitor)
        XCTAssertEqual(shortcut(kVK_ANSI_RightBracket, [opt, ctrl]), .nextMonitor)
    }

    func testBareAndShiftedAimingKeysStayWithAiming() {
        XCTAssertNil(shortcut(kVK_Space, []))
        XCTAssertNil(shortcut(kVK_Space, shift))
        XCTAssertNil(shortcut(kVK_Return, []))
        XCTAssertNil(shortcut(kVK_ANSI_RightBracket, []))
        XCTAssertNil(shortcut(kVK_ANSI_RightBracket, shift))
        XCTAssertNil(shortcut(kVK_RightArrow, shift))
    }

    func testQueueShortcutsKeepTheirAimingMeaning() {
        // Super-[ ] and super-Shift-[ ] move the aim or carry the aimed windows along the queue,
        // which is what aiming already does with those keys.
        XCTAssertNil(shortcut(kVK_ANSI_LeftBracket, opt))
        XCTAssertNil(shortcut(kVK_ANSI_RightBracket, opt))
        XCTAssertNil(shortcut(kVK_ANSI_LeftBracket, [opt, shift]))
        XCTAssertNil(shortcut(kVK_ANSI_RightBracket, [opt, shift]))
    }

    func testUnboundModifiedAimingKeyStaysWithAiming() {
        XCTAssertNil(shortcut(kVK_Return, [opt, ctrl]))
        XCTAssertNil(shortcut(kVK_LeftArrow, [opt, ctrl, shift]))
    }

    func testFollowsTheUsersBindings() {
        var custom = prefs()
        custom.bindings[HotkeyAction.moveToNextMonitor.rawValue] =
            KeyCombo(keyCode: UInt32(kVK_RightArrow), modifiers: UInt32(cmdKey | controlKey))
        XCTAssertEqual(shortcut(kVK_RightArrow, [.maskCommand, ctrl], custom), .moveToNextMonitor)
        XCTAssertNil(shortcut(kVK_Space, [opt, ctrl, shift], custom))
    }
}
