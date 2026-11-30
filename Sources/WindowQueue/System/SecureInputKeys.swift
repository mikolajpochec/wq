import AppKit
import Carbon.HIToolbox

/// Reading keys while another app holds secure input.
///
/// Secure input hides every key press from event taps, so a `KeyboardGrabber` alone hears nothing
/// while a password field or a terminal's secure keyboard entry has the keyboard. Carbon hot keys
/// still fire then. So while a grab is on and secure input is on, every key with every modifier
/// combination is registered as a hot key, and each press is handed to the grab as the key-down
/// event the tap would have seen.
enum SecureInputKeys {
    /// Every key a grab can be asked to read: letters, digits, symbols, editing and navigation
    /// keys, the keypad and the function keys. Not the modifier keys themselves.
    static let keyCodes: [UInt32] = {
        // 0–50: letters, digits, symbols, Return, Tab, Space, the ISO section key and `.
        let main = Array(0...50).map(UInt32.init) + [UInt32(kVK_Delete), UInt32(kVK_Escape)]
        let keypad = [kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus,
                      kVK_ANSI_KeypadClear, kVK_ANSI_KeypadDivide, kVK_ANSI_KeypadEnter,
                      kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadEquals, kVK_ANSI_Keypad0, kVK_ANSI_Keypad1,
                      kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4, kVK_ANSI_Keypad5,
                      kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        let function = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9,
                        kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17,
                        kVK_F18, kVK_F19, kVK_F20]
        let navigation = [kVK_Help, kVK_Home, kVK_PageUp, kVK_ForwardDelete, kVK_End, kVK_PageDown,
                          kVK_LeftArrow, kVK_RightArrow, kVK_DownArrow, kVK_UpArrow]
        return main + (keypad + function + navigation).map(UInt32.init)
    }()

    /// Every combination of ⌘ ⇧ ⌥ ⌃ as a Carbon modifier mask, no modifiers first and Shift
    /// second: they are the ones typing and aiming need at once.
    static let modifierCombos: [UInt32] = {
        let bits = [shiftKey, cmdKey, optionKey, controlKey].map(UInt32.init)
        return (0..<16).map { subset in
            bits.enumerated().reduce(UInt32(0)) { mask, bit in
                subset & (1 << bit.offset) != 0 ? mask | bit.element : mask
            }
        }
    }()

    /// The `CGEventFlags` matching a Carbon modifier mask.
    static func flags(carbonModifiers: UInt32) -> CGEventFlags {
        let pairs: [(Int, CGEventFlags)] = [(cmdKey, .maskCommand), (shiftKey, .maskShift),
                                            (optionKey, .maskAlternate), (controlKey, .maskControl)]
        return pairs.reduce(into: CGEventFlags()) { flags, pair in
            if carbonModifiers & UInt32(pair.0) != 0 { flags.insert(pair.1) }
        }
    }

    /// What the key types with these modifiers in the current keyboard layout.
    static func characters(keyCode: UInt32, carbonModifiers: UInt32) -> String {
        // An input method (Japanese, say) has no layout data of its own; the ASCII-capable layout
        // under it is what its keys type.
        let sources = [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()]
        for source in sources {
            guard let source = source?.takeRetainedValue(),
                  let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
            else { continue }
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
            return data.withUnsafeBytes { raw -> String in
                guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return "" }
                var deadKeys: UInt32 = 0
                var length = 0
                var buffer = [UniChar](repeating: 0, count: 8)
                let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDown),
                                            (carbonModifiers >> 8) & 0xFF, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys,
                                            buffer.count, &length, &buffer)
                guard status == noErr, length > 0 else { return "" }
                return String(utf16CodeUnits: buffer, count: length)
            }
        }
        return ""
    }

    /// The key-down event the tap would have seen for this press.
    static func keyDownEvent(keyCode: UInt32, carbonModifiers: UInt32, characters: String) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true)
        else { return nil }
        event.flags = flags(carbonModifiers: carbonModifiers)
        // Set explicitly: the event is made with no modifiers down, so what it would compute
        // for itself misses Shift and Option.
        let units = Array(characters.utf16)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        return event
    }
}

/// A set of hot keys covering the keyboard. The real one registers with Carbon; tests use a fake.
protocol HotKeySet: AnyObject {
    /// Called with key code and Carbon modifiers for each press.
    var onPress: ((UInt32, UInt32) -> Void)? { get set }
    func register()
    func unregister()
}

/// Hands secure-input key presses to the grab that should have them.
///
/// Several grabs can be on at once (the quick-mark prompt opened while aiming). A tap inserted
/// later sees keys first and swallows them, so the grab that joined last gets each press.
final class SecureInputKeyRouter {
    static let shared = SecureInputKeyRouter(keys: CarbonHotKeySet())

    /// True while the hot keys are registered. Fires before they are registered and after they
    /// are removed, so WindowQueue's own shortcuts can step aside (two registrations of one combo
    /// cannot both hold) and the grab gets every key, as it does through the tap.
    var onActiveChange: ((Bool) -> Void)?

    var isActive: Bool { !entries.isEmpty }

    private let keys: HotKeySet
    private var entries: [(owner: ObjectIdentifier, handler: (UInt32, UInt32) -> Void)] = []

    init(keys: HotKeySet) {
        self.keys = keys
        keys.onPress = { [weak self] code, modifiers in
            self?.entries.last?.handler(code, modifiers)
        }
    }

    /// Starts sending presses to `owner`'s handler; it becomes the one that gets them.
    func add(_ owner: AnyObject, handler: @escaping (UInt32, UInt32) -> Void) {
        guard !contains(owner) else { return }
        let first = entries.isEmpty
        entries.append((ObjectIdentifier(owner), handler))
        if first {
            onActiveChange?(true)
            keys.register()
        }
    }

    /// Stops sending presses to `owner`. Does nothing if it was not added.
    func remove(_ owner: AnyObject) {
        guard contains(owner) else { return }
        entries.removeAll { $0.owner == ObjectIdentifier(owner) }
        if entries.isEmpty {
            keys.unregister()
            onActiveChange?(false)
        }
    }

    func contains(_ owner: AnyObject) -> Bool {
        entries.contains { $0.owner == ObjectIdentifier(owner) }
    }
}

/// The real hot keys. Registered a modifier combination at a time, the first two at once and the
/// rest over the next few turns of the main run loop, so the main thread is not held for the
/// ~100 ms the whole set takes.
final class CarbonHotKeySet: HotKeySet {
    var onPress: ((UInt32, UInt32) -> Void)?

    private static let signature: OSType = 0x5751_5349 // 'WQSI'
    /// Set on every id, so no id can be taken for one of `HotkeyManager`'s small sequential ones.
    private static let idTag: UInt32 = 0x8000_0000

    private var refs: [EventHotKeyRef] = []
    private var handlerRef: EventHandlerRef?
    /// Bumped by each register and unregister, so a chunk still queued from an earlier register
    /// does not land after an unregister.
    private var generation = 0

    deinit {
        unregister()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    func register() {
        installHandler()
        unregister()
        let generation = self.generation
        let combos = SecureInputKeys.modifierCombos
        for modifiers in combos.prefix(2) { register(modifiers) }
        scheduleRest(Array(combos.dropFirst(2)), generation: generation)
    }

    func unregister() {
        generation += 1
        for ref in refs { UnregisterEventHotKey(ref) }
        refs = []
    }

    private func scheduleRest(_ combos: [UInt32], generation: Int) {
        guard let next = combos.first else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation else { return }
            self.register(next)
            self.scheduleRest(Array(combos.dropFirst()), generation: generation)
        }
    }

    private func register(_ modifiers: UInt32) {
        for code in SecureInputKeys.keyCodes {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: Self.idTag | code << 16 | modifiers)
            // A combo another app holds fails here; that key stays with it, nothing else is lost.
            if RegisterEventHotKey(code, modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
               let ref {
                refs.append(ref)
            }
        }
    }

    private func installHandler() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == CarbonHotKeySet.signature
            else { return OSStatus(eventNotHandledErr) }
            let set = Unmanaged<CarbonHotKeySet>.fromOpaque(userData).takeUnretainedValue()
            let id = hotKeyID.id & ~CarbonHotKeySet.idTag
            set.onPress?(id >> 16, id & 0xFFFF)
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }
}
