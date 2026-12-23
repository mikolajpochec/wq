import AppKit

/// Frames for the windows of apps that are stuck, given once the app answers again.
///
/// A window following a neighbour's resize gets a new frame with every step of the mouse, and each
/// question to an app that does not answer takes up its whole timeout on the main thread.
final class LateNudges {
    typealias Setter = (NSRect) -> (landed: NSRect?, answered: Bool)

    /// An app that has not answered for this long is asked again with the next frame.
    static let patience: TimeInterval = 120

    private let whenAnswering: (pid_t, @escaping () -> Void) -> Void
    private var stuckUntil: [pid_t: Date] = [:]
    private var waiting: [pid_t: [CGWindowID: (frame: NSRect, set: Setter)]] = [:]

    init(whenAnswering: @escaping (pid_t, @escaping () -> Void) -> Void) { self.whenAnswering = whenAnswering }

    func isStuck(_ pid: pid_t) -> Bool { stuckUntil[pid].map { $0 > Date() } ?? false }

    /// - Parameter set: sets the frame, and says where the window landed and whether its app answered.
    /// - Returns: where it landed, nil when that is not known yet.
    func nudge(_ id: CGWindowID, of pid: pid_t, to frame: NSRect, set: @escaping Setter) -> NSRect? {
        if !isStuck(pid) {
            let result = set(frame)
            guard !result.answered else { return result.landed }
            stuckUntil[pid] = Date().addingTimeInterval(Self.patience)
            waiting[pid] = [:]
            whenAnswering(pid) { [weak self] in
                guard let self else { return }
                self.stuckUntil[pid] = nil
                for late in (self.waiting.removeValue(forKey: pid) ?? [:]).values { _ = late.set(late.frame) }
            }
        }
        waiting[pid]?[id] = (frame, set)
        return nil
    }
}
