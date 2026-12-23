import Carbon.HIToolbox
import CoreGraphics
import XCTest
@testable import WindowQueue

/// What a key pressed in aiming mode does, when it is not one of the mode's own.
final class AimingTargetTests: XCTestCase {
    private let opt = CGEventFlags.maskAlternate
    private let shift = CGEventFlags.maskShift
    private let cmd = CGEventFlags.maskCommand
    private let terminal = CustomCommand(name: "Terminal", keys: "super+Return", run: "open -na Ghostty")
    private let notes = CustomCommand(name: "Notes", keys: "super+shift+Y", run: "open -a Notes")

    private func prefs(tabCycling: TabCycling = .off) -> Preferences {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.tabCycling = tabCycling
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        return prefs
    }

    private func target(_ key: Int, _ flags: CGEventFlags, _ prefs: Preferences? = nil) -> HotkeyManager.Target? {
        HotkeyManager.target(forAimingKey: key, flags: flags, prefs: prefs ?? self.prefs(), commands: [terminal, notes])
    }

    func testAShortcutWorksWithAndWithoutItsSuperKey() {
        let combo = prefs().combo(for: .toggleGroup)
        XCTAssertEqual(target(Int(combo.keyCode), opt), .action(.toggleGroup))
        XCTAssertEqual(target(Int(combo.keyCode), []), .action(.toggleGroup))
    }

    func testAKeyBoundForAimingComesFirst() {
        var custom = prefs()
        let key = Int(custom.combo(for: .toggleGroup).keyCode)
        custom.aimBindings["\(key)"] = .toggleRecording
        XCTAssertEqual(target(key, [], custom), .action(.toggleRecording))
        XCTAssertEqual(target(key, opt, custom), .action(.toggleGroup))
    }

    func testCommandsRunOnTheirKeys() {
        XCTAssertEqual(target(kVK_ANSI_Y, [opt, shift]), .command(notes))
        XCTAssertNil(target(kVK_ANSI_Y, []), "without super it is not that shortcut: it has shift too")
    }

    /// Tab cycling is on the keyboard everywhere else, so it moves the aim here.
    func testTabCyclingMovesTheAim() {
        XCTAssertEqual(target(kVK_Tab, cmd, prefs(tabCycling: .command)), .action(.cycleNext))
        XCTAssertEqual(target(kVK_Tab, [cmd, shift], prefs(tabCycling: .command)), .action(.cyclePrevious))
        XCTAssertEqual(target(kVK_Tab, opt, prefs(tabCycling: .option)), .action(.cycleNext))
        XCTAssertNil(target(kVK_Tab, cmd, prefs()))
    }

    func testAnUnusedKeyDoesNothing() {
        XCTAssertNil(target(kVK_F9, []))
    }

    // MARK: - The mode's own keys

    private func claimed(_ key: Int, _ flags: CGEventFlags) -> HotkeyManager.Target? {
        AimingKeyCapture.claimed(keyCode: key, flags: flags, prefs: prefs(), commands: [terminal, notes])
    }

    /// Super-Return used to confirm the aim instead of opening the terminal.
    func testACommandOnReturnIsRunRatherThanConfirming() {
        XCTAssertEqual(claimed(kVK_Return, opt), .command(terminal))
        XCTAssertNil(claimed(kVK_Return, []))
        XCTAssertNil(claimed(kVK_Return, shift))
    }

    func testAShortcutOnAnAimingKeyIsStillThatShortcut() {
        XCTAssertEqual(claimed(kVK_Space, [opt, .maskControl, shift]), .action(.moveToNextMonitor))
        XCTAssertNil(claimed(kVK_ANSI_RightBracket, opt), "already means the same thing in the mode")
    }

    func testOnlyWalkingTheQueueRepeats() {
        for key in [.up, .down, .left, .right, .back, .forward] as [AimingKeyCapture.Key] {
            XCTAssertTrue(AimingKeyCapture.actsOnRepeat(key))
        }
        for key in [.enter, .space, .all, .cancel] as [AimingKeyCapture.Key] {
            XCTAssertFalse(AimingKeyCapture.actsOnRepeat(key))
        }
    }

    /// Whatever key a shortcut is on, holding it walks on or does nothing more.
    func testAShortcutThatWalksTheQueueRepeatsOnAnyKey() {
        for action in [.cycleNext, .cyclePrevious, .moveLeft, .moveRight] as [HotkeyAction] {
            XCTAssertTrue(AimingKeyCapture.actsOnRepeat(.action(action)))
        }
        for target in [.action(.closeWindow), .action(.toggleGroup), .command(terminal), nil] as [HotkeyManager.Target?] {
            XCTAssertFalse(AimingKeyCapture.actsOnRepeat(target))
        }
    }
}
