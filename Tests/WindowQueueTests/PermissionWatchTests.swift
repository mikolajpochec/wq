import XCTest
@testable import WindowQueue

final class PermissionWatchTests: XCTestCase {
    func testTellsOfAccessTakenAwayAndGivenBackOnceEach() {
        var trusted = true
        var changes: [Bool] = []
        let permissions = Permissions(check: { trusted })
        permissions.watch(every: 0.01) { changes.append($0) }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        settle()
        XCTAssertEqual(changes, [], "nothing has changed")
        trusted = false
        settle()
        XCTAssertEqual(changes, [false])
        trusted = true
        settle()
        XCTAssertEqual(changes, [false, true])
    }
}
