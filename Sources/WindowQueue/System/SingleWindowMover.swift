import AppKit

/// Moves windows of other apps to a workspace one by one, without the rest of their app, the pointer
/// or the user going along. Every macOS version refuses some ways of asking, always silently, so each
/// is tried in turn and the windows' own workspaces say whether it worked.
struct SingleWindowMover {
    /// One way of asking macOS.
    struct Way {
        var name: String
        /// Windows it is no use for are left out.
        var takes: (_ window: ManagedWindow, _ target: UInt64) -> Bool = { _, _ in true }
        /// - Returns: what has to be kept alive until the windows have moved.
        var ask: (_ windows: [ManagedWindow], _ target: UInt64) -> AnyObject?
    }

    let ways: [Way]
    private var records: [WindowSpaceMover.SingleMoves]
    /// Where windows are now.
    private let spaces: ([CGWindowID]) -> [CGWindowID: UInt64]
    private let pause: (TimeInterval) -> Void

    init(ways: [Way],
         spaces: @escaping ([CGWindowID]) -> [CGWindowID: UInt64] = { SpacesBridge.shared.spaces(forWindows: $0) },
         pause: @escaping (TimeInterval) -> Void = { usleep(UInt32($0 * 1_000_000)) }) {
        self.ways = ways
        self.spaces = spaces
        self.pause = pause
        records = ways.map { _ in .init() }
    }

    /// How long to wait between looks. The move is made in the background, in a few milliseconds as a
    /// rule, but a busy Mac gets a quarter of a second.
    private static let looks: [TimeInterval] = [0.003, 0.004, 0.008, 0.015, 0.03, 0.06, 0.12]

    /// - Returns: the windows still elsewhere.
    mutating func move(_ windows: [ManagedWindow], to target: UInt64) -> [ManagedWindow] {
        var left = windows.filter { $0.spaceID != target }
        for (index, way) in ways.enumerated() where records[index].isWorthTrying {
            let asked = left.filter { way.takes($0, target) }
            guard !asked.isEmpty else { continue }
            var behind = Set(asked.map(\.id))
            let request = way.ask(asked, target)
            withExtendedLifetime(request) {
                for wait in Self.looks {
                    pause(wait)
                    let now = spaces(Array(behind))
                    behind = behind.filter { now[$0] != target }
                    if behind.isEmpty { break }
                }
            }
            records[index].note(asked: asked.count, arrived: asked.count - behind.count)
            Diagnostics.note("space mover: \(way.name), \(asked.count - behind.count) of \(asked.count) reached \(target)")
            let moved = Set(asked.map(\.id)).subtracting(behind)
            left.removeAll { moved.contains($0.id) }
        }
        return left
    }
}
