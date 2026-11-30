import AppKit
import Carbon.HIToolbox

/// Secure keyboard entry, which macOS turns on while a password field has the keyboard (and which
/// apps such as terminals can switch on themselves). While it is on, no event tap sees key presses,
/// so aiming, the quick-mark prompt and search cannot read a single key: they open and then sit
/// there deaf, which looks as if WindowQueue's shortcuts had stopped working at random.
enum SecureInput {
    /// The process holding secure input, read from a session dictionary
    /// (`CGSessionCopyCurrentDictionary`). Nil when nobody holds it.
    static func ownerPID(in session: [String: Any]?) -> pid_t? {
        guard let value = session?["kCGSSessionSecureInputPID"] as? NSNumber else { return nil }
        let pid = value.int32Value
        return pid > 0 ? pid : nil
    }

    /// The process holding secure input right now (0 when it is on but nobody is named), or nil.
    static func currentOwnerPID() -> pid_t? {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if let pid = ownerPID(in: session) { return pid }
        // On but with no owner named: still on, just anonymous.
        return IsSecureEventInputEnabled() ? 0 : nil
    }

    /// The popup telling the user why the keys are not getting through.
    static func notice(appName: String?) -> (title: String, subtitle: String) {
        let who = appName ?? "Another app"
        return ("\(who) is holding the keyboard",
                "Secure input hides keys from WindowQueue. Leave the password field.")
    }
}
