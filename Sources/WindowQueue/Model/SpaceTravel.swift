import Foundation

/// Where the user is between asking for a desktop and it being on show. The slide takes about half a
/// second, during which the desktop being left still counts as the one on show.
struct SpaceTravel: Equatable {
    /// The desktop last asked for.
    var requested: UInt64?
    /// Seconds since it was.
    var sinceRequest: TimeInterval
    /// The desktop on show on the requested one's monitor.
    var shown: UInt64?

    /// Whether being at `target` needs nothing done. It is on show, and nothing is on its way elsewhere.
    func isThere(_ target: UInt64, isShowing: Bool) -> Bool {
        isShowing && !(isUnderWay && target == shown)
    }

    /// What a switch to `target` starts from. With a slide under way, the desktop it leads to.
    var origin: UInt64? { isUnderWay ? requested : shown }

    /// Long enough for the slide, and for a jump that starts it a beat late.
    private static let slide: TimeInterval = 1.2

    private var isUnderWay: Bool { requested != nil && requested != shown && sinceRequest < Self.slide }

    /// - Parameters:
    ///   - destination: where a slide is on its way to, if one is.
    ///   - isShowing: whether `space` is on show.
    /// - Returns: whether the user has asked to be on another desktop than `space` since `start`, or just before.
    static func hasLeft(_ space: UInt64?, requested: UInt64?, requestedAt: Date, since start: Date,
                        destination: UInt64?, isShowing: Bool) -> Bool {
        guard requested != space else { return false }
        if requestedAt > start { return true }
        // One from before may be old news, with the user on `space` again by now.
        return requestedAt > start.addingTimeInterval(-slide) && (destination.map { $0 != space } ?? !isShowing)
    }
}
