import CoreGraphics
import Foundation

/// The window that takes over the selection when the selected one closes has to be brought up
/// too: otherwise the keyboard stays with the app whose window went (or with nothing at all), and
/// a tiled layout the new selection belongs to stays buried, since its raise waits for that app to
/// be frontmost. This decides, on each look, what to do about it.
enum SuccessorBringUp {
    enum Step: Equatable {
        /// The closed window is not gone yet, or macOS may still be moving focus somewhere.
        case wait
        /// Focus the successor now.
        case bringUp
        /// Nothing more to do: focus went elsewhere, is already there, or it took too long.
        case standDown
    }

    struct Look {
        var selectedID: CGWindowID?
        var closedID: CGWindowID
        var successorID: CGWindowID
        var successorPID: pid_t
        /// Whether the WindowServer still shows the closed window.
        var closedOnScreen: Bool
        /// Seconds since the closed window was first seen gone, nil while it is still there.
        var sinceGone: TimeInterval?
        /// Seconds since the close.
        var elapsed: TimeInterval
        var frontmostPID: pid_t?
        /// The frontmost app's focused window.
        var frontFocusedID: CGWindowID?
        /// The user has asked for another desktop since.
        var userLeft = false
        /// The window only went into or out of macOS fullscreen.
        var isFullscreen = false
    }

    /// How long after the window is gone macOS gets to hand focus somewhere itself.
    static let settle: TimeInterval = 0.25
    /// A window that takes longer than this to close (a save prompt, say) is left alone.
    static let timeout: TimeInterval = 3

    static func step(_ look: Look) -> Step {
        guard !look.userLeft, !look.isFullscreen else { return .standDown }
        guard look.selectedID == look.successorID || look.selectedID == look.closedID else { return .standDown }
        if look.frontmostPID == look.successorPID, look.frontFocusedID == look.successorID { return .standDown }
        guard let sinceGone = look.sinceGone, !look.closedOnScreen else {
            return look.elapsed >= timeout ? .standDown : .wait
        }
        return sinceGone >= settle ? .bringUp : .wait
    }
}
