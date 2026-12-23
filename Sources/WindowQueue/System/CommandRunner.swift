import Foundation

/// Runs the shell command of a custom shortcut.
enum CommandRunner {
    /// Exit status reported when the shell itself could not be started.
    static let notStarted: Int32 = -1

    /// Runs `command` in a login shell, so it sees the PATH a terminal would, without waiting for
    /// it. `finished` gets its exit status on the main queue, `128 + n` when signal n ended it.
    static func run(_ command: String, shell: String = loginShell,
                    finished: @escaping (Int32) -> Void = { _ in }) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = arguments(for: command, in: shell)
        // Nothing to read from or write to: a command that waits on input would wait forever.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.terminationHandler = { process in
            let status = process.terminationStatus + (process.terminationReason == .uncaughtSignal ? signalBase : 0)
            DispatchQueue.main.async { finished(status) }
        }
        do {
            try process.run()
        } catch {
            Diagnostics.note("command could not start \(shell): \(error.localizedDescription)")
            DispatchQueue.main.async { finished(notStarted) }
        }
    }

    /// Whether that status means the user, or something acting for them, ended the command.
    static func wasStopped(_ status: Int32) -> Bool {
        [SIGHUP, SIGINT, SIGKILL, SIGTERM].contains(status - signalBase)
    }

    /// A command ended by a signal reports its number on top of this, as shells do.
    private static let signalBase: Int32 = 128

    private static func arguments(for command: String, in shell: String) -> [String] {
        // csh and tcsh take `-l` only on its own. They read .cshrc without it.
        let isCShell = ["csh", "tcsh"].contains((shell as NSString).lastPathComponent)
        return (isCShell ? [] : ["-l"]) + ["-c", command]
    }

    /// The user's own shell from their account, not `$SHELL`, which apps started from the Dock
    /// or at login may not have.
    static var loginShell: String {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return "/bin/zsh" }
        return String(cString: shell)
    }
}
