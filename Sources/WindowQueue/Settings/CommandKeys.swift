import Carbon.HIToolbox
import Foundation

/// The keys of a custom command as its file spells them: modifiers and one key joined by `+`,
/// such as `super+shift+T`. `super` stands for the super key chosen in Settings and follows it
/// when it changes. Letters and punctuation name keys by their place on a US keyboard.
struct CommandKeys: Equatable {
    var keyCode: UInt32
    /// Carbon modifiers held besides the super key.
    var modifiers: UInt32
    var usesSuper: Bool

    enum ParseError: Error, Equatable {
        case empty
        case missingKey
        case severalKeys
        case unknownKey(String)
        case missingModifier
    }

    init(keyCode: UInt32, modifiers: UInt32, usesSuper: Bool) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.usesSuper = usesSuper
    }

    init(parsing text: String) throws {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.contains(where: { !$0.isEmpty }) else { throw ParseError.empty }
        var modifiers: UInt32 = 0
        var usesSuper = false
        var keyCode: UInt32?
        for part in parts {
            let name = part.lowercased()
            if name == "super" {
                usesSuper = true
            } else if let modifier = Self.modifierNames[name] {
                modifiers |= modifier
            } else if part.isEmpty {
                continue
            } else if let code = Self.keyCodes[name] ?? Self.code(from: name) {
                guard keyCode == nil else { throw ParseError.severalKeys }
                keyCode = code
            } else {
                throw ParseError.unknownKey(part)
            }
        }
        guard let keyCode else { throw ParseError.missingKey }
        guard usesSuper || modifiers != 0 else { throw ParseError.missingModifier }
        self.init(keyCode: keyCode, modifiers: modifiers, usesSuper: usesSuper)
    }

    /// A recorded combo, with the super key's modifiers written as `super` when all of them are held.
    init(combo: KeyCombo, superMask: UInt32) {
        let usesSuper = superMask != 0 && combo.modifiers & superMask == superMask
        self.init(keyCode: combo.keyCode,
                  modifiers: usesSuper ? combo.modifiers & ~superMask : combo.modifiers,
                  usesSuper: usesSuper)
    }

    /// The canonical spelling: modifiers in a fixed order, lower case, then the key.
    var text: String {
        var parts = usesSuper ? ["super"] : []
        parts += Self.modifierOrder.filter { modifiers & $0.mask != 0 }.map(\.name)
        parts.append(Self.keyNames[keyCode] ?? "#\(keyCode)")
        return parts.joined(separator: "+")
    }

    func combo(superMask: UInt32) -> KeyCombo {
        KeyCombo(keyCode: keyCode, modifiers: modifiers | (usesSuper ? superMask : 0))
    }

    /// The code in `#82`, which is how `text` writes a key without a name.
    private static func code(from name: String) -> UInt32? {
        guard name.hasPrefix("#"), let code = UInt32(name.dropFirst()), code < 128 else { return nil }
        return code
    }

    // MARK: - Names

    /// The order `text` writes them in, the order of their symbols: ⌃⌥⇧⌘.
    private static let modifierOrder: [(name: String, mask: UInt32)] = [
        ("ctrl", UInt32(controlKey)), ("alt", UInt32(optionKey)),
        ("shift", UInt32(shiftKey)), ("cmd", UInt32(cmdKey)),
    ]

    private static let modifierNames: [String: UInt32] = [
        "ctrl": UInt32(controlKey), "control": UInt32(controlKey),
        "alt": UInt32(optionKey), "opt": UInt32(optionKey), "option": UInt32(optionKey),
        "shift": UInt32(shiftKey),
        "cmd": UInt32(cmdKey), "command": UInt32(cmdKey),
    ]

    /// Each key under the name `text` writes, the first of its names.
    private static let namedKeys: [(names: [String], code: Int)] = {
        var keys: [(names: [String], code: Int)] = [
            (["Return", "Enter"], kVK_Return), (["Space"], kVK_Space), (["Tab"], kVK_Tab),
            (["Escape", "Esc"], kVK_Escape), (["Delete", "Backspace"], kVK_Delete),
            (["ForwardDelete"], kVK_ForwardDelete), (["Home"], kVK_Home), (["End"], kVK_End),
            (["PageUp"], kVK_PageUp), (["PageDown"], kVK_PageDown),
            (["Left"], kVK_LeftArrow), (["Right"], kVK_RightArrow), (["Up"], kVK_UpArrow), (["Down"], kVK_DownArrow),
            (["["], kVK_ANSI_LeftBracket), (["]"], kVK_ANSI_RightBracket), (["-"], kVK_ANSI_Minus),
            (["="], kVK_ANSI_Equal), ([";"], kVK_ANSI_Semicolon), (["'"], kVK_ANSI_Quote),
            ([","], kVK_ANSI_Comma), (["."], kVK_ANSI_Period), (["/"], kVK_ANSI_Slash),
            (["\\"], kVK_ANSI_Backslash), (["`"], kVK_ANSI_Grave),
        ]
        let letters = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
                       kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
                       kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
                       kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
        for (letter, code) in zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ", letters) {
            keys.append(([String(letter)], code))
        }
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                      kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (digit, code) in digits.enumerated() {
            keys.append(([String(digit)], code))
        }
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
                            kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (index, code) in functionKeys.enumerated() {
            keys.append((["F\(index + 1)"], code))
        }
        return keys
    }()

    private static let keyCodes: [String: UInt32] = Dictionary(
        namedKeys.flatMap { key in key.names.map { ($0.lowercased(), UInt32(key.code)) } },
        uniquingKeysWith: { first, _ in first })

    private static let keyNames: [UInt32: String] = Dictionary(
        namedKeys.map { (UInt32($0.code), $0.names[0]) },
        uniquingKeysWith: { first, _ in first })
}

extension CommandKeys.ParseError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .empty: return "No keys given"
        case .missingKey: return "No key after the modifiers"
        case .severalKeys: return "More than one key that is not a modifier"
        case .unknownKey(let name): return "Unknown key \"\(name)\""
        case .missingModifier: return "Needs a modifier, such as super"
        }
    }
}
