import XCTest
@testable import WindowQueue

final class AnswerCheckTests: XCTestCase {
    func testOnlyAnAppThatLetsTheQuestionTimeOutIsSilent() {
        let answers: [pid_t: AXError] = [1: .success, 2: .cannotComplete, 3: .attributeUnsupported, 4: .apiDisabled]
        XCTAssertEqual(AnswerCheck.silent(among: [1, 2, 3, 4], ask: { answers[$0]! }), [2])
    }

    func testStuckAppsAreAskedSideBySideAndOnceEach() {
        let lock = NSLock()
        var asked: [pid_t] = []
        let start = Date()
        let silent = AnswerCheck.silent(among: [1, 2, 3, 2, 1]) { pid in
            lock.withLock { asked.append(pid) }
            Thread.sleep(forTimeInterval: 0.2)
            return .cannotComplete
        }
        XCTAssertEqual(silent, [1, 2, 3])
        XCTAssertEqual(asked.sorted(), [1, 2, 3])
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    func testWaitsForTheAppAndThenSaysSoOnceOnTheMainThread() {
        let lock = NSLock()
        var asked = 0
        let answered = expectation(description: "answered")
        AnswerCheck.whenAnswering(1, every: 0.01, patience: 5, ask: { _ in
            XCTAssertFalse(Thread.isMainThread)
            return lock.withLock { asked += 1; return asked < 3 ? .cannotComplete : .success }
        }, then: {
            XCTAssertTrue(Thread.isMainThread)
            answered.fulfill()
        })
        wait(for: [answered], timeout: 3)
        XCTAssertEqual(lock.withLock { asked }, 3)
    }

    func testGivesUpOnAnAppThatNeverAnswers() {
        let lock = NSLock()
        var asked = 0
        let answered = expectation(description: "answered")
        answered.isInverted = true
        AnswerCheck.whenAnswering(1, every: 0.01, patience: 0.1, ask: { _ in
            lock.withLock { asked += 1 }
            return .cannotComplete
        }, then: { answered.fulfill() })
        wait(for: [answered], timeout: 0.4)
        let soFar = lock.withLock { asked }
        XCTAssertGreaterThan(soFar, 1)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(lock.withLock { asked }, soFar)
    }
}
