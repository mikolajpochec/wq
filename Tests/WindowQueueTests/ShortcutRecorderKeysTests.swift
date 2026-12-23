import AppKit
import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class ShortcutRecorderKeysTests: XCTestCase {
    private var recorded: [KeyCombo] = []

    private func recorder(bare: Bool = false) -> ShortcutRecorder.RecorderView {
        let view = ShortcutRecorder.RecorderView()
        view.allowsBareKey = bare
        view.onChange = { [unowned self] in recorded.append($0) }
        return view
    }

    private func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
                         keyCode: UInt16(code))!
    }

    override func tearDown() {
        ShortcutRecording.shared.isActive = false
        recorded = []
    }

    /// Registered, ⇧A would take the capital letter away from every app.
    func testShiftAloneMakesNoGlobalShortcutOfAKeyThatTypes() {
        let view = recorder()
        XCTAssertTrue(view.accessibilityPerformPress())
        view.keyDown(with: key(kVK_ANSI_A, .shift))
        XCTAssertEqual(recorded, [])
        XCTAssertTrue(ShortcutRecording.shared.isActive, "still waiting for one that will do")
        view.keyDown(with: key(kVK_F5, .shift))
        XCTAssertEqual(recorded, [KeyCombo(keyCode: kVK_F5, modifiers: UInt32(shiftKey))])
    }

    func testAimingKeysMayBeHeldWithShift() {
        let view = recorder(bare: true)
        XCTAssertTrue(view.accessibilityPerformPress())
        view.keyDown(with: key(kVK_ANSI_A, .shift))
        XCTAssertEqual(recorded, [KeyCombo(keyCode: kVK_ANSI_A, modifiers: UInt32(shiftKey))])
    }

    func testOnlyEscapeOnItsOwnCancels() {
        let view = recorder()
        XCTAssertTrue(view.accessibilityPerformPress())
        view.keyDown(with: key(kVK_Escape))
        XCTAssertEqual(recorded, [])
        XCTAssertFalse(ShortcutRecording.shared.isActive)
        XCTAssertTrue(view.accessibilityPerformPress())
        view.keyDown(with: key(kVK_Escape, .option))
        XCTAssertEqual(recorded, [KeyCombo(keyCode: kVK_Escape, modifiers: UInt32(optionKey))])
    }

    func testItStartsFromTheKeyboardAndSpeaks() {
        let view = recorder()
        view.combo = KeyCombo(keyCode: kVK_F5, modifiers: UInt32(optionKey))
        XCTAssertTrue(view.isAccessibilityElement())
        XCTAssertEqual(view.accessibilityRole(), .button)
        XCTAssertEqual(view.accessibilityValue() as? String, "⌥F5")
        view.keyDown(with: key(kVK_Space))
        XCTAssertTrue(ShortcutRecording.shared.isActive)
    }
}
