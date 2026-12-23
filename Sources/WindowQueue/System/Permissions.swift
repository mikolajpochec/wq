import AppKit
import ApplicationServices

/// Gates startup on the Accessibility (TCC) permission, which every AX call here needs.
final class Permissions {
    private var timer: Timer?
    private var watchTimer: Timer?
    private let check: () -> Bool

    init(check: @escaping () -> Bool = AXIsProcessTrusted) {
        self.check = check
    }

    /// Tells when access is taken away while the app runs, and when it is given back.
    func watch(every interval: TimeInterval = 2, onChange: @escaping (Bool) -> Void) {
        var last = check()
        watchTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [check] _ in
            let now = check()
            guard now != last else { return }
            last = now
            onChange(now)
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    var isTrusted: Bool { AXIsProcessTrusted() }

    /// Prompts once (unless `prompt` is off — the tour asks in its own words instead), then polls
    /// until the user grants access, calling `onGranted` on the main thread.
    func requestAndWait(prompt: Bool = true, onGranted: @escaping () -> Void) {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            onGranted()
            return
        }

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            self?.timer = nil
            onGranted()
        }
    }

    /// Shows the system's own request, which offers to open the settings at the right switch.
    static func prompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }
}
