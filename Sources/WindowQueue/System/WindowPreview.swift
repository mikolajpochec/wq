import AppKit

/// Pictures of windows, for the popup to show what it is naming.
///
/// `CGWindowListCreateImage` is the only way to get at one window's contents without a capture
/// stream, and it needs Screen Recording access — the same grant that fills window titles in.
/// Without it, and for a window on another workspace, there is nothing to show and the popup falls
/// back to text alone.
enum WindowPreview {
    private static var cache: [CGWindowID: (image: NSImage, taken: Date)] = [:]
    /// A window's contents change as the user works; a picture is only reused for a moment.
    private static let maximumAge: TimeInterval = 2

    /// Longest side of the thumbnail handed back, in points.
    static let maximumSize: CGFloat = 420

    /// The picture at the size it is shown, for a Retina display: a full-size one of a large window
    /// takes up tens of megabytes.
    static func thumbnail(of capture: CGImage) -> CGImage {
        let scale = maximumSize * 2 / CGFloat(max(capture.width, capture.height))
        guard scale < 1 else { return capture }
        let width = Int((CGFloat(capture.width) * scale).rounded())
        let height = Int((CGFloat(capture.height) * scale).rounded())
        guard let context = CGContext(data: nil, width: max(width, 1), height: max(height, 1), bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: capture.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
                                          ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return capture }
        context.interpolationQuality = .high
        context.draw(capture, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? capture
    }

    /// The pictures still worth keeping.
    static func kept(_ taken: [CGWindowID: Date], now: Date) -> Set<CGWindowID> {
        Set(taken.filter { now.timeIntervalSince($0.value) < maximumAge }.keys)
    }

    private static func dropOldPictures() {
        let kept = kept(cache.mapValues(\.taken), now: Date())
        cache = cache.filter { kept.contains($0.key) }
    }

    /// A picture taken a moment ago.
    static func recent(_ id: CGWindowID) -> NSImage? {
        cache[id].flatMap { Date().timeIntervalSince($0.taken) < maximumAge ? $0.image : nil }
    }

    /// One picture takes some 25 ms, and a tiled layout needs several.
    private static let queue = DispatchQueue(label: "WindowQueue.preview", qos: .userInitiated)
    private static let orderLock = NSLock()
    private static var latestOrder = 0

    /// Takes pictures of the windows that have no recent one, in the background, and calls back on
    /// the main queue if there are any new. A later call takes the place of one still going on.
    static func take(_ ids: [CGWindowID], then: @escaping () -> Void) {
        let order = orderLock.withLock { latestOrder += 1; return latestOrder }
        let missing = ids.filter { recent($0) == nil }
        guard !missing.isEmpty, ScreenRecordingAccess.wasGranted else { return }
        queue.async {
            var taken: [CGWindowID: NSImage] = [:]
            for id in missing {
                guard orderLock.withLock({ latestOrder == order }) else { break }
                taken[id] = capture(id)
            }
            guard !taken.isEmpty else { return }
            DispatchQueue.main.async {
                for (id, image) in taken { cache[id] = (image, Date()) }
                // None is used once it is old, so none is kept: the popup holds on to the one it shows.
                DispatchQueue.main.asyncAfter(deadline: .now() + maximumAge + 0.1) { dropOldPictures() }
                then()
            }
        }
    }

    private static func capture(_ id: CGWindowID) -> NSImage? {
        guard let capture = CGWindowListCreateImage(.null, .optionIncludingWindow, id,
                                                    [.boundsIgnoreFraming, .nominalResolution]),
              capture.width > 40, capture.height > 40
        else { return nil }

        let scale = min(maximumSize / CGFloat(capture.width), maximumSize / CGFloat(capture.height), 1)
        let size = NSSize(width: (CGFloat(capture.width) * scale).rounded(),
                          height: (CGFloat(capture.height) * scale).rounded())
        return NSImage(cgImage: thumbnail(of: capture), size: size)
    }

    /// One window of a tiled group, as the popup draws it: its picture (if one can be taken) at
    /// its place on screen.
    struct Tile: Identifiable {
        let id: CGWindowID
        let image: NSImage?
        /// Screen frame, top-left origin; only the windows' places relative to each other matter.
        let frame: CGRect
        /// The window the popup is about; the others are only context.
        let isFocus: Bool
    }

    /// The windows of a tiled group with the pictures there are of them, each where it sits on screen, so the popup can
    /// show the whole layout with the hovered window picked out. Nil when there is nothing to lay
    /// out (fewer than two windows with a known place).
    static func group(_ ids: [CGWindowID], focus: CGWindowID,
                      knownFrames: [CGWindowID: CGRect]) -> [Tile]? {
        guard ids.count > 1, ScreenRecordingAccess.wasGranted else { return nil }
        let live = bounds(of: ids)
        let tiles = ids.compactMap { id -> Tile? in
            guard let frame = live[id] ?? knownFrames[id], frame.width > 40, frame.height > 40
            else { return nil }
            return Tile(id: id, image: recent(id), frame: frame, isFocus: id == focus)
        }
        guard tiles.count > 1, tiles.contains(where: \.isFocus) else { return nil }
        return tiles
    }

    /// Where the WindowServer has these windows now; the model's frames can lag a relayout.
    private static func bounds(of ids: [CGWindowID]) -> [CGWindowID: CGRect] {
        var pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let array = CFArrayCreate(nil, &pointers, pointers.count, nil),
              let info = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]]
        else { return [:] }
        var result: [CGWindowID: CGRect] = [:]
        for entry in info {
            guard let number = entry[kCGWindowNumber as String] as? NSNumber,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary)
            else { continue }
            result[CGWindowID(number.uint32Value)] = rect
        }
        return result
    }
}
