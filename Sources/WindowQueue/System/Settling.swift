import Foundation

/// Waits for something that has no notification of its own, for no longer than it takes.
enum Settling {
    /// Looks every `pause` until `isDone` says so or `limit` has passed, then calls `then` once, on
    /// the main queue. The first look comes after one pause.
    static func wait(upTo limit: TimeInterval, every pause: TimeInterval = 0.05,
                     until isDone: @escaping () -> Bool, then: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(limit)
        func look() {
            DispatchQueue.main.asyncAfter(deadline: .now() + pause) {
                if Date() >= deadline || isDone() { then() } else { look() }
            }
        }
        look()
    }
}
