import XCTest
@testable import WindowQueue

final class CommandRunnerTests: XCTestCase {
    private func status(of command: String, shell: String = "/bin/sh") -> Int32? {
        let done = expectation(description: "the command finishes")
        var status: Int32?
        CommandRunner.run(command, shell: shell) { code in
            status = code
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return status
    }

    func testReportsTheCommandsExitStatus() {
        XCTAssertEqual(status(of: "exit 0"), 0)
        XCTAssertEqual(status(of: "exit 3"), 3)
    }

    func testOneStoppedOnPurposeHasNotFailed() {
        for signal in ["TERM", "KILL", "INT", "HUP"] {
            XCTAssertTrue(status(of: "kill -\(signal) $$").map(CommandRunner.wasStopped) == true, signal)
        }
        XCTAssertEqual(status(of: "kill -SEGV $$"), 139)
        for status in [0, 1, 15, 127, 139, CommandRunner.notStarted] as [Int32] {
            XCTAssertFalse(CommandRunner.wasStopped(status), "\(status)")
        }
    }

    func testRunsTheWholeLineInTheShell() {
        XCTAssertEqual(status(of: "test \"$(echo a b | wc -w | tr -d ' ')\" = 2"), 0)
    }

    func testReportsAShellThatCannotStart() {
        XCTAssertEqual(status(of: "true", shell: "/nonexistent/shell"), CommandRunner.notStarted)
    }

    func testFindsTheLoginShellOfTheAccount() {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: CommandRunner.loginShell))
    }
}
