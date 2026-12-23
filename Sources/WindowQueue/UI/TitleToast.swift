import AppKit
import SwiftUI

private struct ToastView: View {
    let title: String
    let subtitle: String
    /// A picture of the window, when one can be taken.
    var preview: NSImage?
    /// The whole tiled group the window belongs to, laid out as on screen, in place of `preview`.
    var group: [WindowPreview.Tile]? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                // One line, unless it was written as several.
                .lineLimit(subtitle.components(separatedBy: "\n").count)
            }
            // Under the name: the words say which window it is, the picture shows what is in it.
            if let group {
                GroupPreview(tiles: group)
            } else if let preview {
                Image(nsImage: preview)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: WindowPreview.maximumSize, maxHeight: WindowPreview.maximumSize * 0.75)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                    )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassBackground(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// A tiled group in miniature: every window at its place, the one the popup names at full strength
/// and outlined, the rest dimmed.
private struct GroupPreview: View {
    let tiles: [WindowPreview.Tile]

    var body: some View {
        let union = tiles.dropFirst().reduce(tiles[0].frame) { $0.union($1.frame) }
        let maxHeight = WindowPreview.maximumSize * 0.75
        let scale = min(WindowPreview.maximumSize / union.width, maxHeight / union.height, 1)
        let size = CGSize(width: (union.width * scale).rounded(), height: (union.height * scale).rounded())
        // The focused window last, so it is drawn on top where windows overlap.
        let ordered = tiles.filter { !$0.isFocus } + tiles.filter(\.isFocus)
        ZStack(alignment: .topLeading) {
            ForEach(ordered) { tile in
                let rect = CGRect(x: (tile.frame.minX - union.minX) * scale,
                                  y: (tile.frame.minY - union.minY) * scale,
                                  width: tile.frame.width * scale, height: tile.frame.height * scale)
                    .insetBy(dx: 1, dy: 1)
                tileView(tile)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder private func tileView(_ tile: WindowPreview.Tile) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            if let image = tile.image {
                Image(nsImage: image).resizable()
            } else {
                shape.fill(Color.primary.opacity(0.12))
            }
            if !tile.isFocus { Color.black.opacity(0.45) }
        }
        .clipShape(shape)
        .opacity(tile.isFocus ? 1 : 0.6)
        .overlay(
            shape.strokeBorder(tile.isFocus ? Color.accentColor : Color.primary.opacity(0.15),
                               lineWidth: tile.isFocus ? 2 : 1)
        )
    }
}

/// Transient popup showing the name of the window that was just selected.
///
/// Usually one bubble beside the strip the user is looking at. While aiming, the aimed window's name
/// is shown beside every strip, since the aim is on all of them at once.
final class ToastController {
    /// While set (a menu of WindowQueue's is open), nothing pops up: the popup and its window
    /// picture would cover the menu.
    var isSuppressed = false {
        didSet { if isSuppressed { hideNow() } }
    }
    /// One popup window. Built once and updated in place: while an icon is dragged this is
    /// refreshed on every slot change, and rebuilding the hosting view each time is what makes a
    /// press feel sluggish.
    private final class Bubble {
        let panel: OverlayPanel
        let hosting: NSHostingView<ToastView>

        init(view: ToastView) {
            hosting = NSHostingView(rootView: view)
            panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: hosting.fittingSize))
            panel.contentView = hosting
            // Only there to be read: a click goes to what is under it.
            panel.ignoresMouseEvents = true
        }
    }

    private let store: PreferencesStore
    private var bubbles: [Bubble] = []
    private var hideWorkItem: DispatchWorkItem?
    /// The window the popup is up for, and the pictures it is shown with.
    private var shownWindow: CGWindowID?
    private var pictures: [CGWindowID: NSImage] = [:]
    /// Bumped by every show, so a fade-out already under way does not take down a newer popup.
    private var generation = 0

    /// Supplies the on-screen rect of a window's row in the strip, so the toast appears right
    /// beside the icon it describes rather than in the middle of the strip.
    var anchorProvider: ((CGWindowID) -> (frame: NSRect, side: StripSide)?)?
    /// The window's row on every strip on screen, for a popup shown beside each of them.
    var everyAnchorProvider: ((CGWindowID) -> [NSRect])?
    /// The windows of the tiled group a window is in (itself included, layout order), for a
    /// preview of the whole layout; nil or a single window when it is not tiled.
    var tiledMatesProvider: ((CGWindowID) -> [ManagedWindow]?)?

    init(store: PreferencesStore) {
        self.store = store
    }

    /// - Parameters:
    ///   - pinned: keep the popup up instead of hiding it after the configured delay, for as long
    ///     as the icon is held.
    ///   - everywhere: beside every strip on screen rather than only the one in use.
    func show(_ window: ManagedWindow, pinned: Bool = false, everywhere: Bool = false) {
        // Before any picture is taken, which is slow and would go nowhere.
        guard store.prefs.toastEnabled, !isSuppressed, !isPrompting else { return }
        // Only where the window is not on screen to look at anyway: hovering an icon and aiming,
        // both of which hold the popup up. Cycling with the keyboard brings the window forward as it
        // goes, so a picture of it would be a picture of what is already there.
        let wantsPicture = store.prefs.showWindowPreview && pinned
        // A tiled window is shown with its whole layout, so it is clear which part of it this is.
        let group = wantsPicture ? tiledMatesProvider?(window.id).flatMap { mates in
            WindowPreview.group(mates.map(\.id), focus: window.id,
                                knownFrames: Dictionary(mates.compactMap { mate in mate.frame.map { (mate.id, $0) } },
                                                        uniquingKeysWith: { first, _ in first }))
        } : nil
        // The same window again keeps the pictures it is shown with until there are newer ones.
        if shownWindow != window.id { pictures = [:] }
        for id in group?.map(\.id) ?? [window.id] {
            if let recent = WindowPreview.recent(id) { pictures[id] = recent }
        }
        let known = pictures
        show(title: window.displayTitle, subtitle: window.appName, beside: window.id, pinned: pinned,
             everywhere: everywhere, preview: wantsPicture && group == nil ? known[window.id] : nil,
             group: group?.map { .init(id: $0.id, image: known[$0.id], frame: $0.frame, isFocus: $0.isFocus) })
        shownWindow = window.id
        pictures = known
        guard wantsPicture else { return }
        // The name is up at once, and the pictures join it as soon as they are taken.
        let shown = generation
        WindowPreview.take(group?.map(\.id) ?? [window.id]) { [weak self] in
            // Nothing newer is up, and it has not been let go of meanwhile.
            guard let self, self.generation == shown, self.hideWorkItem == nil else { return }
            self.show(window, pinned: pinned, everywhere: everywhere)
        }
    }

    /// A popup in the middle of the screen, for something that is not about one window — a group
    /// of windows just acted on, say.
    func showCentred(title: String, subtitle: String) {
        guard store.prefs.toastEnabled, !isSuppressed, !isPrompting else { return }
        presentCentred(title: title, subtitle: subtitle, autoHide: true)
    }

    /// A question waiting for a key (binding a quick mark, say): in the middle of the screen until
    /// `endPrompt`, with nothing else allowed to take its place meanwhile. Shown even with popups
    /// turned off, since the user would not know what the keyboard is waiting for otherwise.
    func showPrompt(title: String, subtitle: String) {
        isPrompting = true
        presentCentred(title: title, subtitle: subtitle, autoHide: false)
    }

    func endPrompt() {
        guard isPrompting else { return }
        isPrompting = false
        hideNow()
    }

    private(set) var isPrompting = false

    private func presentCentred(title: String, subtitle: String, autoHide: Bool) {
        generation += 1
        forgetPictures()
        if bubbles.isEmpty { bubbles.append(Bubble(view: ToastView(title: title, subtitle: subtitle))) }
        guard let bubble = bubbles.first else { return }
        bubble.hosting.rootView = ToastView(title: title, subtitle: subtitle)
        let size = bubble.hosting.fittingSize
        let clamped = NSSize(width: min(max(size.width, 140), 480), height: size.height)
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let origin = NSPoint(x: screen.midX - clamped.width / 2,
                             y: screen.midY - clamped.height / 2)
        present(bubble, at: NSRect(origin: origin, size: clamped))
        for extra in bubbles.dropFirst() { extra.panel.orderOut(nil) }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        guard autoHide else { return }
        scheduleHide(after: max(store.prefs.toastDuration, 1.2))
    }

    /// A popup with any text, placed beside a window's icon.
    func show(title: String, subtitle: String, beside windowID: CGWindowID,
              pinned: Bool = false, everywhere: Bool = false, preview: NSImage? = nil,
              group: [WindowPreview.Tile]? = nil) {
        guard store.prefs.toastEnabled, !isSuppressed, !isPrompting else { return }
        generation += 1
        forgetPictures()

        let side = store.prefs.stripSide
        var anchors: [NSRect?] = [anchorProvider?(windowID)?.frame]
        if everywhere, let all = everyAnchorProvider?(windowID), !all.isEmpty { anchors = all }

        let view = ToastView(title: title, subtitle: subtitle, preview: preview, group: group)
        while bubbles.count < anchors.count { bubbles.append(Bubble(view: view)) }

        for (bubble, anchor) in zip(bubbles, anchors) {
            bubble.hosting.rootView = view
            let size = bubble.hosting.fittingSize
            let clamped = NSSize(width: min(max(size.width, 140), 480), height: size.height)
            present(bubble, at: NSRect(origin: position(for: clamped, anchor: anchor, side: side), size: clamped))
        }
        // Bubbles for strips this popup does not point from.
        for bubble in bubbles.dropFirst(anchors.count) { bubble.panel.orderOut(nil) }

        hideWorkItem?.cancel()
        hideWorkItem = nil
        guard !pinned else { return }
        scheduleHide(after: store.prefs.toastDuration)
    }

    private func present(_ bubble: Bubble, at frame: NSRect) {
        let panel = bubble.panel
        // Already on screen — while an icon is being dragged this is called on every slot change,
        // so move it rather than fading it in again.
        let wasVisible = panel.isVisible && panel.alphaValue > 0
        panel.setFrame(frame, display: true)

        if wasVisible {
            panel.orderFrontRegardless()
            // It may be halfway through fading out; bring it back rather than let it finish.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = store.prefs.duration(.namePopup, 0.08)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            // The strip lives in the overlay space above the desktops; the popup has to join it or
            // it would be drawn underneath the strip it points from.
            OverlaySpace.shared.adopt(panel)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = store.prefs.duration(.namePopup, 0.09)
                panel.animator().alphaValue = 1
            }
        }
    }

    /// Ends a pinned popup, leaving it up briefly so the final position is readable.
    func endHold() {
        guard !bubbles.isEmpty, !isPrompting else { return }
        scheduleHide(after: min(store.prefs.toastDuration, 0.6))
    }

    private func scheduleHide(after delay: TimeInterval) {
        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.hide() }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func position(for size: NSSize, anchor: NSRect?, side: StripSide) -> NSPoint {
        let margin: CGFloat = 8
        // Clamp to the screen the icon is on, which with a strip on every monitor need not be the
        // main one.
        let screen = anchor.flatMap { anchor in
            NSScreen.screens.first { $0.frame.intersects(anchor) }
        } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero

        guard let anchor else {
            return NSPoint(x: visible.minX + margin, y: visible.midY - size.height / 2)
        }

        // Beside the icon, on the screen side of the strip, and kept on screen near the ends.
        let clampedY = min(max(anchor.midY - size.height / 2, visible.minY + margin),
                           visible.maxY - size.height - margin)
        let clampedX = min(max(anchor.midX - size.width / 2, visible.minX + margin),
                           visible.maxX - size.width - margin)
        switch side {
        case .left: return NSPoint(x: anchor.maxX + margin, y: clampedY)
        case .right: return NSPoint(x: anchor.minX - size.width - margin, y: clampedY)
        case .top: return NSPoint(x: clampedX, y: anchor.minY - size.height - margin)
        case .bottom: return NSPoint(x: clampedX, y: anchor.maxY + margin)
        }
    }

    /// Takes the popup down straight away, for when something else is about to take its place.
    func hideNow() {
        generation += 1
        forgetPictures()
        hideWorkItem?.cancel()
        hideWorkItem = nil
        bubbles.forEach { $0.panel.orderOut(nil) }
    }

    private func forgetPictures() {
        shownWindow = nil
        pictures = [:]
    }

    private func hide() {
        let fading = generation
        let panels = bubbles.map(\.panel).filter(\.isVisible)
        guard !panels.isEmpty else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = store.prefs.duration(.namePopup, 0.13)
            panels.forEach { $0.animator().alphaValue = 0 }
        }, completionHandler: { [weak self] in
            // Shown again while fading: that popup is the one on screen now.
            guard let self, self.generation == fading else { return }
            self.forgetPictures()
            panels.forEach { $0.orderOut(nil) }
        })
    }
}
