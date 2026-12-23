import AppKit

/// Whether applications answer at all, asked before a layout asks one of them a dozen things.
///
/// Each question to an app that is stuck costs its whole timeout, and placing one window takes several.
enum AnswerCheck {
    /// Those that let a simple question time out. Asked side by side, so any number of stuck apps
    /// costs one timeout.
    static func silent(among pids: [pid_t], ask: @escaping (pid_t) -> AXError = question) -> Set<pid_t> {
        let pids = Array(Set(pids))
        let lock = NSLock()
        var silent: Set<pid_t> = []
        DispatchQueue.concurrentPerform(iterations: pids.count) { index in
            guard ask(pids[index]) == .cannotComplete else { return }
            lock.withLock { _ = silent.insert(pids[index]) }
        }
        return silent
    }

    /// Asks again and again, off the main thread, until the app answers, and says so on the main
    /// queue. Gives up without a word after `patience`.
    static func whenAnswering(_ pid: pid_t, every pause: TimeInterval = 0.25, patience: TimeInterval = 10,
                              ask: @escaping (pid_t) -> AXError = question, then: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(patience)
        func attempt() {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + pause) {
                if ask(pid) != .cannotComplete {
                    DispatchQueue.main.async(execute: then)
                } else if Date() < deadline {
                    attempt()
                }
            }
        }
        attempt()
    }

    static func question(_ pid: pid_t) -> AXError {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(AXPrivate.application(pid), kAXRoleAttribute as CFString, &value)
    }
}
