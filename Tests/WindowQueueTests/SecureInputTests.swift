import XCTest
@testable import WindowQueue

final class SecureInputTests: XCTestCase {
    func testNoSessionMeansNoOwner() {
        XCTAssertNil(SecureInput.ownerPID(in: nil))
    }

    func testMissingKeyMeansNoOwner() {
        XCTAssertNil(SecureInput.ownerPID(in: ["kCGSSessionOnConsoleKey": true]))
    }

    func testZeroPIDMeansNoOwner() {
        XCTAssertNil(SecureInput.ownerPID(in: ["kCGSSessionSecureInputPID": 0]))
    }

    func testOwnerPIDIsRead() {
        XCTAssertEqual(SecureInput.ownerPID(in: ["kCGSSessionSecureInputPID": 4449]), 4449)
    }

    func testOwnerPIDAsNSNumberIsRead() {
        XCTAssertEqual(SecureInput.ownerPID(in: ["kCGSSessionSecureInputPID": NSNumber(value: 70156)]), 70156)
    }

    func testNonNumericPIDMeansNoOwner() {
        XCTAssertNil(SecureInput.ownerPID(in: ["kCGSSessionSecureInputPID": "abc"]))
    }

    func testNoticeNamesTheApp() {
        let notice = SecureInput.notice(appName: "Google Chrome")
        XCTAssertTrue(notice.title.contains("Google Chrome"), notice.title)
        XCTAssertFalse(notice.subtitle.isEmpty)
    }

    func testNoticeWithoutAppName() {
        let notice = SecureInput.notice(appName: nil)
        XCTAssertFalse(notice.title.isEmpty)
        XCTAssertFalse(notice.title.contains("nil"))
    }

    func testNoticeHasNoEmDash() {
        for name in ["Ghostty", nil] as [String?] {
            let notice = SecureInput.notice(appName: name)
            XCTAssertFalse((notice.title + notice.subtitle).contains("\u{2014}"))
        }
    }
}
