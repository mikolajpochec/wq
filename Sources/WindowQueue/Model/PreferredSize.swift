import Combine
import CoreGraphics
import Foundation

/// What a window should measure where there is room for it: a width, a height, a shape, or any of
/// those together.
///
/// It is an aim, not a limit. The user resizes the window freely; tiling, decluttering and moving
/// to another monitor give it this size as far as the other windows can make room.
struct PreferredSize: Codable, Hashable {
    var width: CGFloat?
    var height: CGFloat?
    /// Width over height.
    var ratio: CGFloat?

    static func width(_ points: CGFloat) -> PreferredSize { PreferredSize(width: points) }
    static func height(_ points: CGFloat) -> PreferredSize { PreferredSize(height: points) }
    static func ratio(_ ratio: CGFloat) -> PreferredSize { PreferredSize(ratio: ratio) }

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

    subscript(kind: Kind) -> CGFloat? {
        get {
            switch kind {
            case .width: return width
            case .height: return height
            case .ratio: return ratio
            }
        }
        set {
            switch kind {
            case .width: width = newValue
            case .height: height = newValue
            case .ratio: ratio = newValue
            }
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

    /// One measure of a window of this size, as a preference.
    static func measured(_ kind: Kind, of size: CGSize) -> PreferredSize {
        switch kind {
        case .width: return .width(size.width)
        case .height: return .height(size.height)
        case .ratio: return .ratio(size.width / max(size.height, 1))
        }
    }

    // MARK: Adding up

    /// Both preferences together. Where a width, a height and a ratio cannot all be had, `other`,
    /// the newer, wins: a new ratio takes the height's place, a new width or height the ratio's.
    func adding(_ other: PreferredSize) -> PreferredSize {
        var sum = PreferredSize(width: other.width ?? width, height: other.height ?? height, ratio: other.ratio ?? ratio)
        if let width = sum.width, let height = sum.height, let ratio = sum.ratio,
           abs(width / max(height, 1) / ratio - 1) >= 0.01 {
            if other.ratio == nil {
                sum.ratio = nil
            } else if other.height == nil {
                sum.height = nil
            } else {
                sum.width = nil
            }
        }
        return sum
    }

    /// What is left without one of the measures; nil when that is nothing.
    func removing(_ kind: Kind) -> PreferredSize? {
        var rest = self
        rest[kind] = nil
        return rest == PreferredSize() ? nil : rest
    }

    /// A pick in the size menu.
    enum Choice {
        /// Whatever the window measures now.
        case current(Kind)
        case with(PreferredSize)
        case without(Kind)
        case clear

        /// The preferred size after the pick.
        func applied(to size: PreferredSize?, measured: CGSize?) -> PreferredSize? {
            switch self {
            case .current(let kind):
                guard let measured else { return size }
                return (size ?? PreferredSize()).adding(.measured(kind, of: measured))
            case .with(let more): return (size ?? PreferredSize()).adding(more)
            case .without(let kind): return size?.removing(kind)
            case .clear: return nil
            }
        }
    }

    struct MenuItem {
        let title: String
        var key = ""
        var ticked = false
        let choice: Choice
    }

    /// What the size menu offers, in sections.
    /// - Parameters:
    ///   - size: the preferred size in force.
    ///   - measured: what the window measures now.
    static func menu(for size: PreferredSize?, measured: CGSize?) -> [[MenuItem]] {
        // Picking one again only takes the size again: a toggle would lose it to a second press.
        let current = zip(Kind.allCases, ["w", "h", "r"]).map { kind, key in
            let now = measured.flatMap { PreferredSize.measured(kind, of: $0)[kind] }.map { " (\(text(kind, $0)))" } ?? ""
            return MenuItem(title: "Current \(kind.title)\(now)", key: key,
                            ticked: measured.map { size?.isMet(kind, by: $0) == true } ?? false, choice: .current(kind))
        }
        let ratios = commonRatios.enumerated().map { index, ratio in
            MenuItem(title: ratio.title, key: "\(index + 1)", ticked: size?.ratio == ratio.size.ratio, choice: .with(ratio.size))
        }
        let set = Kind.allCases.compactMap { kind in size?[kind].map { (kind, $0) } }
        let removals = set.count < 2 ? [] : set.map { kind, value in
            MenuItem(title: "Remove \(kind.title) (\(text(kind, value)))", choice: .without(kind))
        }
        return [current, ratios, removals + [MenuItem(title: "No Preferred Size", key: "0", choice: .clear)]]
    }

    // MARK: In words

    /// A value as `parse` reads it.
    static func text(_ kind: Kind, _ value: CGFloat) -> String {
        guard kind == .ratio else { return "\(Int(value.rounded()))" }
        return commonRatios.first { $0.size.ratio == value }?.title.replacingOccurrences(of: "∶", with: ":")
            ?? String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// "1200 wide", "1200 × 800", "1200 wide, 16:9".
    var label: String {
        let across = width.map { Self.text(.width, $0) }, down = height.map { Self.text(.height, $0) }
        var parts: [String] = []
        if let across, let down {
            parts.append("\(across) × \(down)")
        } else if let across {
            parts.append("\(across) wide")
        } else if let down {
            parts.append("\(down) high")
        }
        if let ratio { parts.append(Self.text(.ratio, ratio)) }
        return parts.joined(separator: ", ")
    }

    // MARK: Applying

    /// Whether this measure is set and a window of this size has it already, near enough.
    func isMet(_ kind: Kind, by size: CGSize) -> Bool {
        switch kind {
        case .width: return width.map { abs(size.width - $0) <= 2 } ?? false
        case .height: return height.map { abs(size.height - $0) <= 2 } ?? false
        case .ratio: return ratio.map { abs(size.width / max(size.height, 1) / $0 - 1) < 0.01 } ?? false
        }
    }

    /// The width that is set, or that the height and the ratio come to.
    private var fullWidth: CGFloat? { width ?? ratio.flatMap { ratio in height.map { $0 * ratio } } }
    /// The height that is set, or that the width and the ratio come to.
    private var fullHeight: CGFloat? { height ?? ratio.flatMap { ratio in width.map { $0 / ratio } } }

    /// The most of `room` a window with this preference takes up.
    func box(in room: CGSize) -> CGSize {
        let size = CGSize(width: min(fullWidth ?? room.width, room.width), height: min(fullHeight ?? room.height, room.height))
        guard let ratio else { return size }
        return CGSize(width: min(size.width, size.height * ratio), height: min(size.height, size.width / ratio))
    }

    /// A free-standing window's size with the preference met, as far as `area` allows.
    func applied(to size: CGSize, within area: CGSize) -> CGSize {
        let width = fullWidth ?? size.width
        let height = fullHeight ?? ratio.map { width / $0 } ?? size.height
        return box(in: CGSize(width: min(width, area.width), height: min(height, area.height)))
    }

    /// The same for a frame in Cocoa screen coordinates: its top left corner stays where it was,
    /// unless the window would then reach out of `area`.
    func applied(to frame: CGRect, in area: CGRect) -> CGRect {
        let size = applied(to: frame.size, within: area.size)
        return Declutter.fit(CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height),
                             into: area)
    }

    /// The extents that meet the preference along one axis for a window that fills `across` along
    /// the other, out of those the window accepts.
    func range(_ hard: ClosedRange<CGFloat>, horizontal: Bool, across: CGFloat) -> ClosedRange<CGFloat> {
        func clamp(_ value: CGFloat) -> CGFloat { min(max(value, hard.lowerBound), hard.upperBound) }
        // What gives it its shape.
        let shaped = ratio.map { horizontal ? across * $0 : across / $0 }
        guard let aim = [horizontal ? fullWidth : fullHeight, shaped].compactMap({ $0 }).min() else { return hard }
        return clamp(aim)...clamp(aim)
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

    /// The window goes by another id now: a tab of it came to the front.
    func renamed(_ old: CGWindowID, to new: CGWindowID) {
        // Twice optional: a window can be set to have no size of its own.
        if let size = windows.removeValue(forKey: old) { windows.updateValue(size, forKey: new) }
    }

    /// Forgets windows that have closed.
    func prune(keeping live: Set<CGWindowID>) {
        let dead = windows.keys.filter { !live.contains($0) }
        for id in dead { windows.removeValue(forKey: id) }
    }

    /// What an app's size is saved under.
    static func app(of window: ManagedWindow) -> String { window.bundleID ?? window.appName }
}
