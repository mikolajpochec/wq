import Foundation

/// Runs a refresh a moment after it was asked for. Asking again meanwhile only ever brings it
/// forward, and gets one more look when its own moment comes, as a change can show only then. Putting it off each time instead would wait for as long as a title keeps changing, as one
/// with a spinner does, and the queue would miss windows opening and closing.
final class RefreshSchedule {
    private let refresh: () -> Void
    private var pending: (work: DispatchWorkItem, due: DispatchTime)?
    /// The latest moment a refresh was asked for.
    private var latest = DispatchTime.now()

    init(refresh: @escaping () -> Void) { self.refresh = refresh }

    /// Main thread only.
    func request(after delay: TimeInterval) {
        let due = DispatchTime.now() + delay
        latest = max(latest, due)
        schedule(at: due)
    }

    private func schedule(at due: DispatchTime) {
        if let pending {
            guard due < pending.due else { return }
            pending.work.cancel()
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pending = nil
            refresh()
            if latest > due, latest > .now() { schedule(at: latest) }
        }
        pending = (work, due)
        DispatchQueue.main.asyncAfter(deadline: due, execute: work)
    }
}
