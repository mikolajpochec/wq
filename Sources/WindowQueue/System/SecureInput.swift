import AppKit
import Carbon.HIToolbox

/// Secure keyboard entry, which macOS turns on while a password field has the keyboard (and which
/// apps such as terminals can switch on themselves). While it is on, no event tap sees key presses,
/// so the grabs that read keys switch to hot keys while it is on (`SecureInputKeys`).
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

}
