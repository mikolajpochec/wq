import CoreGraphics
import Foundation

/// Pure decisions behind giving a just-launched window the keyboard and the selection.
///
/// A new process is often activated before it has a window, and its own focus notice comes before
/// anyone can listen to it. Without this the selection stays on the window used before, and the
/// next shortcut acts on that one.
enum LaunchFocus {
    enum Step: Equatable { case wait, bringUp, standDown }

    /// What was going on when the launch was asked for.
    struct Launch: Equatable {
        var selectedID: CGWindowID?
        /// The window a focus request was still steering towards, if any.
        var steeringTo: CGWindowID?
        /// The shortcut itself opens the app (a custom command, a quick mark), rather than a
        /// launcher in which the user may still pick anything or nothing.
        var isDirect: Bool
        /// Windows of other launches that opened while this one was waited for. Going to them is
        /// WindowQueue's doing, not the user's.
        var launched: Set<CGWindowID> = []
    }

    struct State {
        var windowID: CGWindowID
        var windowPID: pid_t
        /// The window's app started after the launch was asked for.
        var isNewProcess: Bool
        var frontmostPID: pid_t?
        var selectedID: CGWindowID?
        var selectedPID: pid_t?
        var steeringTo: CGWindowID?
        var isAiming: Bool
        var sinceLaunch: TimeInterval
        var sinceArrival: TimeInterval
    }

    /// Selection changes this soon after the launch are the pointer or an app settling, not the
    /// user going elsewhere.
    static let settling: TimeInterval = 1
    /// How long an app already running may take to come to the front after making its window.
    static let patience: TimeInterval = 1.5

    static func step(_ state: State, launch: Launch) -> Step {
        if state.isAiming { return .standDown }
        if let steering = state.steeringTo, steering != state.windowID, steering != launch.steeringTo,
           !launch.launched.contains(steering) {
            return .standDown
        }
        if state.frontmostPID == state.windowPID { return .bringUp }
        let movedOn = state.sinceLaunch > settling
            && state.selectedID != nil && state.selectedID != launch.selectedID
            && !(state.selectedID.map(launch.launched.contains) ?? false)
            && state.selectedPID != state.windowPID
        if movedOn { return .standDown }
        if launch.isDirect, state.isNewProcess { return .bringUp }
        return state.sinceArrival > patience ? .standDown : .wait
    }
}
