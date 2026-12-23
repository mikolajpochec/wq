import AppKit
import Carbon.HIToolbox

/// A window or an app put on a key, vim-marks style but in two strokes and with no letters to
/// learn: the bind shortcut, then any key, binds; the jump shortcut, then that key, goes back.
struct QuickMark: Codable, Equatable {
    enum Kind: String, Codable {
        /// This very window.
        case window
        /// Whichever window of the app; pressed again from inside the app, its next window.
        case app
    }

    var kind: Kind
    /// The window, while it lives (window marks only).
    var windowID: CGWindowID?
    /// The window's `orderKey`, to find it again after the app or WindowQueue restarted.
    var orderKey: String?
    var bundleID: String?
    var appName: String
    /// What the window was called when it was bound, for the popup.
    var title: String

    init(kind: Kind, window: ManagedWindow) {
        self.kind = kind
        windowID = kind == .window ? window.id : nil
        orderKey = kind == .window ? window.orderKey : nil
        bundleID = window.bundleID
        appName = window.appName
        title = kind == .window ? window.displayTitle : window.appName
    }

    func belongs(_ window: ManagedWindow) -> Bool {
        if let bundleID, let other = window.bundleID { return bundleID == other }
        return appName == window.appName
    }

    enum Target: Equatable {
        case window(CGWindowID)
        /// Nothing of the app is open: start it.
        case launch(bundleID: String)
        /// The window is there, but out of the queue with its app hidden.
        case hidden(CGWindowID)
        case gone
    }

    /// Where pressing this mark goes.
    ///
    /// - Parameters:
    ///   - windows: the queue, in order.
    ///   - recent: window ids, most recently focused first.
    ///   - current: the window focused now.
    ///   - hidden: windows still open but out of the queue.
    func target(in windows: [ManagedWindow], recent: [CGWindowID], current: CGWindowID?, hidden: Set<CGWindowID> = []) -> Target {
        switch kind {
        case .window:
            // Window ids start over after a restart, so the number alone could be any app's window.
            if let windowID, windows.contains(where: { $0.id == windowID && belongs($0) }) { return .window(windowID) }
            if let windowID, hidden.contains(windowID) { return .hidden(windowID) }
            if let orderKey, let match = windows.first(where: { $0.orderKey == orderKey }) {
                return .window(match.id)
            }
            // The exact window is gone; its app is the next best thing.
            let ofApp = windows.filter(belongs)
            if let any = Self.mostRecent(ofApp, recent: recent) { return .window(any.id) }
            return bundleID.map { .launch(bundleID: $0) } ?? .gone
        case .app:
            let ofApp = windows.filter(belongs)
            guard !ofApp.isEmpty else { return bundleID.map { .launch(bundleID: $0) } ?? .gone }
            // Already in the app: walk on through its windows in queue order.
            if let current, let index = ofApp.firstIndex(where: { $0.id == current }) {
                return .window(ofApp[(index + 1) % ofApp.count].id)
            }
            return .window(Self.mostRecent(ofApp, recent: recent)!.id)
        }
    }

    private static func mostRecent(_ windows: [ManagedWindow], recent: [CGWindowID]) -> ManagedWindow? {
        for id in recent {
            if let window = windows.first(where: { $0.id == id }) { return window }
        }
        return windows.first
    }
}

/// The marks, keyed by virtual key code, kept in their own defaults entry so the preferences file
/// stays about preferences.
final class QuickMarkStore: ObservableObject {
    /// The running app's marks, shared by the prompts and the settings.
    static let shared = QuickMarkStore()

    private static let key = "quickMarks.v1"
    private let defaults: UserDefaults

    @Published private(set) var marks: [Int: QuickMark] = [:]
    /// Window ids, most recently focused first, for app marks to land where the user last was.
    private(set) var recent: [CGWindowID] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let stored = try? JSONDecoder().decode([String: QuickMark].self, from: data) {
            marks = Dictionary(uniqueKeysWithValues: stored.compactMap { key, mark in
                Int(key).map { ($0, mark) }
            })
        }
    }

    func set(_ mark: QuickMark?, keyCode: Int) {
        marks[keyCode] = mark
        save()
    }

    func noteFocus(_ id: CGWindowID) {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 200 { recent.removeLast(recent.count - 200) }
    }

    /// A native tab came to the front in place of another: the mark goes along.
    func renamed(_ old: CGWindowID, to new: CGWindowID) {
        var changed = marks
        for (key, mark) in marks where mark.kind == .window && mark.windowID == old { changed[key]?.windowID = new }
        guard changed != marks else { return }
        marks = changed
        save()
    }

    /// Keeps what marked windows are found by up to date: titles change all the time, and after a
    /// restart the title is all there is to go by.
    /// - Parameter known: every window still open, those out of the queue too.
    func refresh(from windows: [ManagedWindow], known: Set<CGWindowID> = []) {
        var changed = marks
        let queued = Set(windows.map(\.id))
        for (key, mark) in marks where mark.kind == .window {
            // Out of the queue but still open, it comes back. A window of the same name is not it.
            if let id = mark.windowID, known.contains(id), !queued.contains(id) { continue }
            guard let window = windows.first(where: { $0.id == mark.windowID && mark.belongs($0) })
                    ?? windows.first(where: { $0.orderKey == mark.orderKey }),
                  !window.title.isEmpty else { continue }
            changed[key]?.windowID = window.id
            changed[key]?.orderKey = window.orderKey
            changed[key]?.title = window.displayTitle
        }
        guard changed != marks else { return }
        marks = changed
        saveSoon.request()
    }

    /// The window's own marks, and its app's, for the popup to say what is already bound.
    func keys(for window: ManagedWindow) -> [Int] {
        marks.filter { _, mark in
            mark.belongs(window) && (mark.kind == .app || mark.windowID == window.id)
        }.keys.sorted()
    }

    /// Takes whatever is on a key off it, open or not, and says what it was.
    @discardableResult
    func unbind(keyCode: Int) -> QuickMark? {
        guard let mark = marks[keyCode] else { return nil }
        set(nil, keyCode: keyCode)
        return mark
    }

    /// Writes down what is still waiting to be: the app is quitting.
    func flush() { saveSoon.flush() }

    /// For titles, which some windows change every second.
    private lazy var saveSoon = DelayedSave(after: 10) { [weak self] in self?.save() }

    private func save() {
        let stored = Dictionary(uniqueKeysWithValues: marks.map { ("\($0.key)", $0.value) })
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.key) }
    }

    static let escapeKeyCode = kVK_Escape

    /// Keys that cannot be a mark: Escape cancels, Delete unbinds and the rest are better left alone.
    static func isMarkable(keyCode: Int) -> Bool {
        ![kVK_Escape, kVK_Return, kVK_Tab, kVK_Command, kVK_Shift, kVK_Option, kVK_Control,
          kVK_RightCommand, kVK_RightShift, kVK_RightOption, kVK_RightControl, kVK_Function,
          kVK_CapsLock, kVK_Delete].contains(keyCode)
    }
}

/// What a key pressed at one of the quick mark prompts means.
enum QuickMarkPrompt {
    case bind, jump, unbind

    enum Answer: Equatable {
        case cancel
        /// Carry on with this key.
        case key(Int)
        /// Ask which key to unbind instead.
        case startUnbinding
        /// Not a key this prompt can use: keep waiting.
        case refused
    }

    func answer(keyCode: Int, marks: [Int: QuickMark]) -> Answer {
        if keyCode == QuickMarkStore.escapeKeyCode { return .cancel }
        if self == .unbind { return marks[keyCode] == nil ? .refused : .key(keyCode) }
        if keyCode == kVK_Delete { return marks.isEmpty ? .refused : .startUnbinding }
        return QuickMarkStore.isMarkable(keyCode: keyCode) ? .key(keyCode) : .refused
    }
}
