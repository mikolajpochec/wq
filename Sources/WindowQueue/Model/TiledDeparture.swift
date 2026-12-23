import CoreGraphics

/// What becomes of a tiled layout when windows of it turn up on another workspace.
enum TiledDeparture: Equatable {
    case nothing
    /// All of them went to the same workspace, and the layout with them.
    case moved(to: UInt64)
    /// These left the others behind.
    case left(Set<CGWindowID>)

    /// - Parameters:
    ///   - spaces: the workspace of each window of the layout, nil where unknown.
    ///   - isCarrying: windows are being taken over one at a time right now, so where they are says
    ///     nothing yet about where they are going.
    ///   - isWorkspace: false for the space of a macOS fullscreen window. That one is on a visit, and
    ///     the layout is looked at again once it is back.
    static func of(spaces: [CGWindowID: UInt64?], home: UInt64, isCarrying: Bool,
                   isWorkspace: (UInt64) -> Bool = { _ in true }) -> TiledDeparture {
        guard !isCarrying else { return .nothing }
        guard spaces.values.compactMap({ $0 }).allSatisfy(isWorkspace) else { return .nothing }
        let left = spaces.compactMapValues { $0 }.filter { $0.value != home }
        guard !left.isEmpty else { return .nothing }
        let destinations = Set(left.values)
        if left.count == spaces.count, destinations.count == 1, let destination = destinations.first {
            return .moved(to: destination)
        }
        return .left(Set(left.keys))
    }
}
