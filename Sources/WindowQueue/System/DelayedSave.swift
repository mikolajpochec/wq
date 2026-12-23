import Foundation

/// Writes something down a while after it changed, however often it goes on changing meanwhile.
///
/// Waiting for the changes to stop instead would wait forever: a terminal with a spinner in its
/// title changes the queue every second for as long as it runs.
final class DelayedSave {
    private let delay: TimeInterval
    private let save: () -> Void
    private var pending: DispatchWorkItem?

    init(after delay: TimeInterval, save: @escaping () -> Void) {
        self.delay = delay
        self.save = save
    }

    /// Main thread only.
    func request() {
        guard pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.save()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Saves now what is still waiting to be: the app is quitting.
    func flush() {
        guard let pending else { return }
        pending.cancel()
        self.pending = nil
        save()
    }
}
