import SwiftUI

/// A click in a panel that never becomes key. `Button` and tap gestures are unreliable there, so a
/// drag of no distance stands in for the click. Like a button, it only counts when the pointer is
/// let go over the thing that was pressed.
enum PanelClick {
    static func counts(releasedAt location: CGPoint, in size: CGSize) -> Bool {
        CGRect(origin: .zero, size: size).contains(location)
    }
}

extension View {
    /// Runs `action` on a click, in a panel that is never key.
    func onPanelClick(perform action: @escaping () -> Void) -> some View {
        modifier(PanelClickModifier(action: action))
    }
}

private struct PanelClickModifier: ViewModifier {
    let action: () -> Void
    @State private var size = CGSize.zero

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { size = proxy.size }
                    .onChange(of: proxy.size) { _, new in size = new }
            })
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                if PanelClick.counts(releasedAt: value.location, in: size) { action() }
            })
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}
