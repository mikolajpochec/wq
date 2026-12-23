import AppKit

/// macOS offers to quit and reopen the app once Screen Recording is switched on for it, and may fail
/// to reopen it: for some seconds after the quit it still takes the app for running and asks the process
/// that is gone to open. So the app sees to it itself that it comes back.
enum SettingsRelaunch {
    /// Whether the quit was asked for by System Settings, given the path of the process that sent it.
    static func isAskedFor(by senderPath: String?) -> Bool {
        guard let senderPath else { return false }
        return ["/System Settings.app/", "/SecurityPrivacyExtension.appex/"].contains { senderPath.contains($0) }
    }

    /// The path of the process whose quit event is being handled; nil when the app quits of its own accord.
    static var quitSenderPath: String? {
        guard let pid = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Brings the app back once it has quit, unless macOS does: `pid target tries wait [grace]`. macOS is
    /// left the `grace` to do it first. `open` fails for as long as macOS takes the app for running.
    static let script = """
        pid="$1"; target="$2"; tries="$3"; wait="$4"; grace="${5:-0}"
        left="$tries"
        while kill -0 "$pid" 2>/dev/null; do
            left=$((left - 1))
            if [ "$left" -lt 0 ]; then exit 1; fi
            sleep "$wait"
        done
        sleep "$grace"
        while [ "$tries" -gt 0 ]; do
            if ps -axo comm= | grep -qF "$target/Contents/MacOS/"; then exit 0; fi
            open "$target"
            tries=$((tries - 1))
            sleep "$wait"
        done
        """

    /// Hands the relaunch to a shell that outlives this process.
    static func prepare() {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script, "sh", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath,
                           "30", "1", "4"]
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        do {
            try shell.run()
            Diagnostics.note("quit by System Settings, coming back")
        } catch {
            Diagnostics.note("quit by System Settings, cannot come back: \(error.localizedDescription)")
        }
    }
}
