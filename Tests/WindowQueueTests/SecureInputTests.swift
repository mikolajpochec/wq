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
}
