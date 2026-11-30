import XCTest
import Carbon.HIToolbox
@testable import WindowQueue

final class SecureInputKeysTests: XCTestCase {
    // MARK: - Keys and modifiers

    func testKeyCodesCoverWhatTheModesRead() {
        let codes = Set(SecureInputKeys.keyCodes)
        let needed = [kVK_ANSI_A, kVK_ANSI_Z, kVK_ANSI_0, kVK_ANSI_9, kVK_ANSI_LeftBracket,
                      kVK_ANSI_RightBracket, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space, kVK_Tab,
                      kVK_Delete, kVK_Escape, kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow,
                      kVK_RightArrow, kVK_ANSI_Grave, kVK_ISO_Section, kVK_F1, kVK_F12]
        for code in needed {
            XCTAssertTrue(codes.contains(UInt32(code)), "missing key code \(code)")
        }
    }

    func testKeyCodesLeaveOutModifierKeys() {
        let codes = Set(SecureInputKeys.keyCodes)
        for code in [kVK_Command, kVK_Shift, kVK_Option, kVK_Control, kVK_RightCommand,
                     kVK_RightShift, kVK_RightOption, kVK_RightControl, kVK_Function, kVK_CapsLock] {
            XCTAssertFalse(codes.contains(UInt32(code)), "modifier key \(code) registered")
        }
    }

    func testKeyCodesHaveNoDuplicates() {
        XCTAssertEqual(SecureInputKeys.keyCodes.count, Set(SecureInputKeys.keyCodes).count)
    }

    func testModifierCombosAreAllSixteenOnce() {
        let combos = SecureInputKeys.modifierCombos
        XCTAssertEqual(combos.count, 16)
        XCTAssertEqual(Set(combos).count, 16)
        let all = UInt32(cmdKey | shiftKey | optionKey | controlKey)
        XCTAssertTrue(combos.allSatisfy { $0 & ~all == 0 })
    }

    func testBareThenShiftComeFirst() {
        XCTAssertEqual(Array(SecureInputKeys.modifierCombos.prefix(2)), [0, UInt32(shiftKey)])
    }

    func testFlagsMatchCarbonModifiers() {
        XCTAssertEqual(SecureInputKeys.flags(carbonModifiers: 0), [])
        XCTAssertEqual(SecureInputKeys.flags(carbonModifiers: UInt32(shiftKey)), .maskShift)
        XCTAssertEqual(SecureInputKeys.flags(carbonModifiers: UInt32(cmdKey | optionKey | controlKey)),
                       [.maskCommand, .maskAlternate, .maskControl])
    }

    // MARK: - Characters and events

    /// Holds for US and Polish layouts alike, the ones in use here.
    func testCharactersFollowTheLayoutAndShift() {
        XCTAssertEqual(SecureInputKeys.characters(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: 0), "a")
        XCTAssertEqual(SecureInputKeys.characters(keyCode: UInt32(kVK_ANSI_A), carbonModifiers: UInt32(shiftKey)), "A")
        XCTAssertEqual(SecureInputKeys.characters(keyCode: UInt32(kVK_ANSI_1), carbonModifiers: 0), "1")
        XCTAssertEqual(SecureInputKeys.characters(keyCode: UInt32(kVK_ANSI_1), carbonModifiers: UInt32(shiftKey)), "!")
    }

    func testKeyDownEventLooksLikeTheTappedOne() throws {
        let event = try XCTUnwrap(SecureInputKeys.keyDownEvent(keyCode: UInt32(kVK_ANSI_RightBracket),
                                                                carbonModifiers: UInt32(controlKey | optionKey),
                                                                characters: "]"))
        XCTAssertEqual(event.type, .keyDown)
        XCTAssertEqual(event.keyCode, kVK_ANSI_RightBracket)
        XCTAssertTrue(event.flags.contains([.maskControl, .maskAlternate]))
        XCTAssertFalse(event.flags.contains(.maskShift))
        XCTAssertFalse(event.flags.contains(.maskCommand))
        XCTAssertEqual(event.typedCharacters, "]")
        XCTAssertEqual(event.getIntegerValueField(.keyboardEventAutorepeat), 0)
    }

    func testKeyDownEventCarriesShiftedCharacters() throws {
        let event = try XCTUnwrap(SecureInputKeys.keyDownEvent(keyCode: UInt32(kVK_ANSI_A),
                                                                carbonModifiers: UInt32(shiftKey),
                                                                characters: "A"))
        XCTAssertEqual(event.typedCharacters, "A")
        XCTAssertTrue(event.flags.contains(.maskShift))
    }

    // MARK: - Router

    private final class FakeKeys: HotKeySet {
        var onPress: ((UInt32, UInt32) -> Void)?
        var registered = false
        var registerCount = 0
        func register() { registered = true; registerCount += 1 }
        func unregister() { registered = false }
        func press(_ code: Int, _ mods: Int = 0) { onPress?(UInt32(code), UInt32(mods)) }
    }

    private final class Owner {}

    func testNothingRegisteredUntilAGrabJoins() {
        let keys = FakeKeys()
        let router = SecureInputKeyRouter(keys: keys)
        XCTAssertFalse(keys.registered)
        XCTAssertFalse(router.isActive)
    }

    func testFirstGrabRegistersAndLastOneLeavingUnregisters() {
        let keys = FakeKeys()
        let router = SecureInputKeyRouter(keys: keys)
        let a = Owner(), b = Owner()
        router.add(a) { _, _ in }
        router.add(b) { _, _ in }
        XCTAssertTrue(keys.registered)
        XCTAssertEqual(keys.registerCount, 1, "registered once, not per grab")
        router.remove(a)
        XCTAssertTrue(keys.registered)
        router.remove(b)
        XCTAssertFalse(keys.registered)
        XCTAssertFalse(router.isActive)
    }

    func testPressGoesToTheGrabThatJoinedLast() {
        let keys = FakeKeys()
        let router = SecureInputKeyRouter(keys: keys)
        let aiming = Owner(), prompt = Owner()
        var aimingGot: [UInt32] = [], promptGot: [UInt32] = []
        router.add(aiming) { code, _ in aimingGot.append(code) }
        router.add(prompt) { code, _ in promptGot.append(code) }
        keys.press(kVK_ANSI_K)
        XCTAssertEqual(promptGot, [UInt32(kVK_ANSI_K)])
        XCTAssertEqual(aimingGot, [])
        router.remove(prompt)
        keys.press(kVK_Return, shiftKey)
        XCTAssertEqual(aimingGot, [UInt32(kVK_Return)])
    }

    func testModifiersReachTheHandler() {
        let keys = FakeKeys()
        let router = SecureInputKeyRouter(keys: keys)
        let owner = Owner()
        var got: UInt32?
        router.add(owner) { _, mods in got = mods }
        keys.press(kVK_ANSI_A, shiftKey | cmdKey)
        XCTAssertEqual(got, UInt32(shiftKey | cmdKey))
    }

    func testAddingTheSameGrabTwiceKeepsOneEntry() {
        let keys = FakeKeys()
        let router = SecureInputKeyRouter(keys: keys)
        let owner = Owner()
        var count = 0
        router.add(owner) { _, _ in count += 1 }
        router.add(owner) { _, _ in count += 1 }
        keys.press(kVK_ANSI_A)
        XCTAssertEqual(count, 1)
        router.remove(owner)
        XCTAssertFalse(keys.registered)
        XCTAssertFalse(router.contains(owner))
    }

    func testRemovingAnUnknownGrabDoesNothing() {
        let keys = FakeKeys()
        let router = SecureInputKeyRouter(keys: keys)
        var changes: [Bool] = []
        router.onActiveChange = { changes.append($0) }
        router.remove(Owner())
        XCTAssertFalse(keys.registered)
        XCTAssertEqual(changes, [])
    }

    /// WindowQueue's own shortcuts must be out of the way before the hot keys take every combo,
    /// and come back only once they are gone.
    func testActiveChangeBracketsRegistration() {
        let keys = FakeKeys()
        let router = SecureInputKeyRouter(keys: keys)
        var log: [String] = []
        router.onActiveChange = { active in log.append("active=\(active) registered=\(keys.registered)") }
        let owner = Owner()
        router.add(owner) { _, _ in }
        router.remove(owner)
        XCTAssertEqual(log, ["active=true registered=false", "active=false registered=false"])
    }

    func testPressWithNoGrabIsDropped() {
        let keys = FakeKeys()
        _ = SecureInputKeyRouter(keys: keys)
        keys.press(kVK_ANSI_A) // must not crash
    }

    // MARK: - Real hot keys

    func testCarbonSetRegistersAndUnregistersCleanly() {
        let set = CarbonHotKeySet()
        set.register()
        set.unregister()
        set.unregister() // twice is harmless
        set.register()
        set.unregister()
    }
}
