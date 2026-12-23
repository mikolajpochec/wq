import Foundation

/// Runs its work once for any number of requests made in the same turn of the run loop.
///
/// One action changes several published properties, and each change asks for the strip to be brought
/// up to date: confirming an aim did so seven times over, each with a round of questions to the
/// WindowServer.
final class Coalesced {
    private let work: () -> Void
    private var isScheduled = false

    init(_ work: @escaping () -> Void) {
        self.work = work
    }

    /// Main thread only.
    func request() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async { [self] in
            isScheduled = false
            work()
        }
    }
}
