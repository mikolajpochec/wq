import AppKit
import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class ShortcutRecorderTests: XCTestCase {
    private var window: NSWindow!
    private var recorder: ShortcutRecorder.RecorderView!
    private var recorded: [KeyCombo] = []

    override func setUp() {
        recorder = ShortcutRecorder.RecorderView(frame: NSRect(x: 0, y: 0, width: 130, height: 24))
        recorder.onChange = { [unowned self] in recorded.append($0) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(recorder)
    }

    override func tearDown() {
        recorder.removeFromSuperview()
        window.close()
        ShortcutRecording.shared.isActive = false
    }

    private func key(_ code: Int, _ flags: NSEvent.ModifierFlags, _ characters: String) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: UInt16(code))!
    }

    private func startRecording() {
        recorder.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }

    func testRecordingHoldsUntilTheKeysArePressed() {
        XCTAssertFalse(ShortcutRecording.shared.isActive)
        startRecording()
        XCTAssertTrue(ShortcutRecording.shared.isActive)
        recorder.keyDown(with: key(kVK_ANSI_T, .option, "t"))
        XCTAssertEqual(recorded, [KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(optionKey))])
        XCTAssertFalse(ShortcutRecording.shared.isActive)
    }

    func testEscapeEndsIt() {
        startRecording()
        recorder.keyDown(with: key(kVK_Escape, [], "\u{1b}"))
        XCTAssertFalse(ShortcutRecording.shared.isActive)
        XCTAssertEqual(recorded, [])
    }

    /// ⌘W is offered to the window's menus before any view sees it, and would close Settings.
    func testCommandShortcutsAreRecordedNotRun() {
        startRecording()
        XCTAssertTrue(recorder.performKeyEquivalent(with: key(kVK_ANSI_W, .command, "w")))
        XCTAssertEqual(recorded, [KeyCombo(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(cmdKey))])
    }

    func testCommandShortcutsAreLeftAloneOtherwise() {
        XCTAssertFalse(recorder.performKeyEquivalent(with: key(kVK_ANSI_W, .command, "w")))
        XCTAssertEqual(recorded, [])
    }

    /// Left on, recording would keep every shortcut switched off.
    func testLeavingTheWindowEndsIt() {
        startRecording()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(ShortcutRecording.shared.isActive)
    }

    func testTheRecorderGoingAwayEndsIt() {
        startRecording()
        recorder.removeFromSuperview()
        XCTAssertFalse(ShortcutRecording.shared.isActive)
    }
}
