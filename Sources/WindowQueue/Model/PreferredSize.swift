import Combine
import CoreGraphics
import Foundation

/// What a window should measure where there is room for it: a width, a height or a shape.
///
/// It is an aim, not a limit. The user resizes the window freely; tiling, decluttering and moving
/// to another monitor give it this size as far as the other windows can make room.
enum PreferredSize: Codable, Hashable {
    case width(CGFloat)
    case height(CGFloat)
    /// Width over height.
    case ratio(CGFloat)

    enum Kind: CaseIterable {
        case width, height, ratio

        var title: String {
            switch self {
            case .width: return "Width"
            case .height: return "Height"
            case .ratio: return "Ratio"
            }
        }
    }

    var kind: Kind {
        switch self {
        case .width: return .width
        case .height: return .height
        case .ratio: return .ratio
        }
    }

    /// The shapes offered by name, and what each is called.
    static let commonRatios: [(title: String, size: PreferredSize)] =
        [(16, 9), (3, 2), (4, 3), (1, 1), (9, 16)].map { ("\($0)∶\($1)", .ratio(CGFloat($0) / CGFloat($1))) }

    /// Reads a value as text, for the debug command: points for a width or height, `16:9` or `1.5` for a ratio.
    static func parse(_ text: String, as kind: Kind) -> PreferredSize? {
        var text = text.lowercased().filter { !$0.isWhitespace }.replacingOccurrences(of: ",", with: ".")
        func number(_ text: Substring) -> CGFloat? {
            guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber || $0 == "." }) else { return nil }
            return Double(text).map { CGFloat($0) }
        }
        guard kind == .ratio else {
            for unit in ["pt", "px"] where text.hasSuffix(unit) { text.removeLast(2) }
            guard let points = number(text[...]), (100...10000).contains(points) else { return nil }
            return kind == .width ? .width(points) : .height(points)
        }
        let parts = text.split(omittingEmptySubsequences: false) { ":/x∶".contains($0) }.map(number)
        guard (1...2).contains(parts.count), let across = parts[0], let down = parts.count == 2 ? parts[1] : 1, down > 0,
              (0.1...10).contains(across / down)
        else { return nil }
        return .ratio(across / down)
    }

    /// The value as `parse` reads it.
    var text: String {
        switch self {
        case .width(let points), .height(let points): return "\(Int(points.rounded()))"
        case .ratio(let ratio):
            return Self.commonRatios.first { $0.size == self }?.title.replacingOccurrences(of: "∶", with: ":")
                ?? String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), ratio)
        }
    }

    /// "1200 wide", "16:9".
    var label: String {
        switch self {
        case .width: return "\(text) wide"
        case .height: return "\(text) high"
        case .ratio: return text
        }
    }

    /// The same kind of measure, taken from a window of this size.
    static func measured(_ kind: Kind, of size: CGSize) -> PreferredSize {
        switch kind {
        case .width: return .width(size.width)
        case .height: return .height(size.height)
        case .ratio: return .ratio(size.width / Swift.max(size.height, 1))
        }
    }

    /// Whether a window of this size is as preferred already, near enough.
    func isMet(by size: CGSize) -> Bool {
        switch self {
        case .width(let width): return abs(size.width - width) <= 2
        case .height(let height): return abs(size.height - height) <= 2
        case .ratio(let ratio): return abs(size.width / Swift.max(size.height, 1) / ratio - 1) < 0.01
        }
    }

    /// The most of `room` a window with this preference takes up.
    func box(in room: CGSize) -> CGSize {
        switch self {
        case .width(let width): return CGSize(width: min(width, room.width), height: room.height)
        case .height(let height): return CGSize(width: room.width, height: min(height, room.height))
        case .ratio(let ratio):
            return CGSize(width: min(room.width, room.height * ratio), height: min(room.height, room.width / ratio))
        }
    }

    /// A free-standing window's size with the preference met, as far as `area` allows.
    func applied(to size: CGSize, within area: CGSize) -> CGSize {
        switch self {
        case .width(let width): return CGSize(width: min(width, area.width), height: min(size.height, area.height))
        case .height(let height): return CGSize(width: min(size.width, area.width), height: min(height, area.height))
        case .ratio(let ratio): return box(in: CGSize(width: min(size.width, area.width), height: min(size.width / ratio, area.height)))
        }
    }

    /// The same for a frame in Cocoa screen coordinates: its top left corner stays where it was,
    /// unless the window would then reach out of `area`.
    func applied(to frame: CGRect, in area: CGRect) -> CGRect {
        let size = applied(to: frame.size, within: area.size)
        return Declutter.fit(CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height),
                             into: area)
    }

    /// The extents that meet the preference along one axis, with `across` along the other, out of
    /// those the window accepts.
    func range(_ hard: ClosedRange<CGFloat>, horizontal: Bool, across: CGFloat) -> ClosedRange<CGFloat> {
        func clamp(_ value: CGFloat) -> CGFloat { min(max(value, hard.lowerBound), hard.upperBound) }
        switch self {
        case .width(let width) where horizontal: return clamp(width)...clamp(width)
        case .height(let height) where !horizontal: return clamp(height)...clamp(height)
        case .ratio(let ratio): return hard.lowerBound...clamp(horizontal ? across * ratio : across / ratio)
        default: return hard
        }
    }
}

/// The preferred sizes the user has set: for one window, which last until it closes (window ids
/// are handed out per session, and nothing else tells an app's windows apart for good), and for
/// all of an app's windows, which are saved.
final class PreferredSizes: ObservableObject {
    static let shared = PreferredSizes()
    private static let key = "preferredSizes.v1"

    /// A nil value is a window set to none, whatever its app's size is.
    @Published private var windows: [CGWindowID: PreferredSize?] = [:]
    @Published private var apps: [String: PreferredSize] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: PreferredSize].self, from: data) {
            apps = saved
        }
    }

    func size(for window: CGWindowID, app: String?) -> PreferredSize? {
        if let own = windows[window] { return own }
        return appSize(app)
    }

    func size(for window: ManagedWindow) -> PreferredSize? {
        size(for: window.id, app: Self.app(of: window))
    }

    func appSize(_ app: String?) -> PreferredSize? { app.flatMap { apps[$0] } }

    func set(_ size: PreferredSize?, forWindow window: CGWindowID, app: String?) {
        if size == nil, appSize(app) == nil {
            windows.removeValue(forKey: window)
        } else {
            windows.updateValue(size, forKey: window)
        }
    }

    /// - Parameter open: the app's windows, whose own sizes give way to the new one.
    func set(_ size: PreferredSize?, forApp app: String, windows open: [CGWindowID]) {
        apps[app] = size
        for id in open { windows.removeValue(forKey: id) }
        defaults.set(try? JSONEncoder().encode(apps), forKey: Self.key)
    }

    /// Forgets windows that have closed.
    func prune(keeping live: Set<CGWindowID>) {
        let dead = windows.keys.filter { !live.contains($0) }
        for id in dead { windows.removeValue(forKey: id) }
    }

    /// What an app's size is saved under.
    static func app(of window: ManagedWindow) -> String { window.bundleID ?? window.appName }
}
