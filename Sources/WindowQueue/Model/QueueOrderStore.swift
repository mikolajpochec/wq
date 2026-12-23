import AppKit
import Combine
import Foundation

/// Remembers the queue's order between runs.
///
/// Window ids only exist for the lifetime of a login session, so what is saved is a list of
/// `ManagedWindow.orderKey` values — application plus title. Restoring is best-effort by design: it
/// happens once, as soon as the first windows are discovered, and anything that fails to match is
/// simply left in discovery order.
final class QueueOrderStore {
    private static let defaultsKey = "queueOrder.v1"
    private static let saveDelay: TimeInterval = 10

    private var cancellable: AnyCancellable?
    private var hasRestored = false

    /// Reorders the queue to match the last saved arrangement, once.
    func restore(into model: WindowQueueModel) {
        guard !hasRestored, !model.windows.isEmpty else { return }
        hasRestored = true

        guard let saved = UserDefaults.standard.stringArray(forKey: Self.defaultsKey),
              !saved.isEmpty
        else { return }
        model.applyOrder(keys: saved)
    }

    /// Starts recording the order, a while after each change and before the Mac shuts down.
    func startSaving(_ model: WindowQueueModel) {
        let save = DelayedSave(after: Self.saveDelay) { [weak self, weak model] in
            // An empty queue is a transient state, during launch or while the last window closes,
            // and saving it would throw away a perfectly good arrangement.
            guard let self, let model, !model.windows.isEmpty else { return }
            // The logout may have been called off since; the change still counts then.
            guard Date() > self.pausedUntil else { self.save?.request(); return }
            UserDefaults.standard.set(model.windows.map(\.orderKey), forKey: Self.defaultsKey)
        }
        self.save = save
        cancellable = model.$windows
            .map { $0.map(\.orderKey) }
            .removeDuplicates()
            .sink { _ in save.request() }
        // Logging out, the other apps go one after another; what is left of the queue by the end is
        // not the order to come back to.
        powerOff = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willPowerOffNotification)
            .sink { [weak self] _ in
                save.flush()
                self?.pausedUntil = Date().addingTimeInterval(60)
            }
    }

    /// Saves a change still waiting to be: the app is quitting.
    func flush() { save?.flush() }

    private var save: DelayedSave?
    private var powerOff: AnyCancellable?
    private var pausedUntil = Date.distantPast
}
