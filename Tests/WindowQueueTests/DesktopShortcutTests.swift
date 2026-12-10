import Carbon.HIToolbox
import XCTest
@testable import WindowQueue

final class DesktopShortcutTests: XCTestCase {
    func testHotKeysCoverDesktopsOneToNine() {
        XCTAssertEqual(DesktopShortcut.hotKey(forDesktop: 1), 118)
        XCTAssertEqual(DesktopShortcut.hotKey(forDesktop: 9), 126)
        XCTAssertNil(DesktopShortcut.hotKey(forDesktop: 0))
        XCTAssertNil(DesktopShortcut.hotKey(forDesktop: 10))
        XCTAssertNil(DesktopShortcut.hotKey(forDesktop: -3))
    }

    func testUsesTheBoundComboWhenEnabled() {
        let shortcut = DesktopShortcut.resolve(desktop: 3, bound: (CGKeyCode(kVK_ANSI_3), .maskControl), enabled: true)
        XCTAssertEqual(shortcut, DesktopShortcut(hotKey: 120, keyCode: CGKeyCode(kVK_ANSI_3),
                                                 flags: .maskControl, enableForPress: false))
    }

    func testKeepsARemappedCombo() {
        let flags: CGEventFlags = [.maskControl, .maskShift]
        let shortcut = DesktopShortcut.resolve(desktop: 2, bound: (CGKeyCode(kVK_ANSI_W), flags), enabled: true)
        XCTAssertEqual(shortcut?.keyCode, CGKeyCode(kVK_ANSI_W))
        XCTAssertEqual(shortcut?.flags, flags)
    }

    func testDisabledShortcutIsSwitchedOnForThePress() {
        let shortcut = DesktopShortcut.resolve(desktop: 5, bound: (CGKeyCode(kVK_ANSI_5), .maskControl), enabled: false)
        XCTAssertEqual(shortcut?.enableForPress, true)
    }

    func testUnknownBindingFallsBackToControlDigit() {
        let shortcut = DesktopShortcut.resolve(desktop: 6, bound: nil, enabled: false)
        XCTAssertEqual(shortcut, DesktopShortcut(hotKey: 123, keyCode: CGKeyCode(kVK_ANSI_6),
                                                 flags: .maskControl, enableForPress: true))
    }

    func testUnknownEnabledStateJustPosts() {
        XCTAssertEqual(DesktopShortcut.resolve(desktop: 1, bound: nil, enabled: nil)?.enableForPress, false)
    }

    func testNoShortcutPastNine() {
        XCTAssertNil(DesktopShortcut.resolve(desktop: 10, bound: (CGKeyCode(kVK_ANSI_0), .maskControl), enabled: true))
    }
}
