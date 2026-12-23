import AppKit
import Carbon.HIToolbox

/// Registers the global shortcuts with Carbon's hotkey API.
///
/// Carbon hotkeys need no event tap, so the app requires no permission beyond Accessibility.
final class HotkeyManager {
    /// The shortcuts another app holds, watched by Settings: they change with every shortcut set.
    final class Failures: ObservableObject {
        @Published fileprivate(set) var actions: [HotkeyAction] = []
        @Published fileprivate(set) var commands: [CustomCommand] = []
    }

    private var handlerRef: EventHandlerRef?
    private var hotkeyRefs: [EventHotKeyRef?] = []
    private var targetsByID: [UInt32: Target] = [:]
    private var nextHotkeyID: UInt32 = 1

    let failures = Failures()

    /// Invoked on the main thread when a registered shortcut fires.
    var onAction: ((HotkeyAction) -> Void)?
    var onCommand: ((CustomCommand) -> Void)?

    /// Nothing is registered while set: before Accessibility is granted, when the shortcuts could
    /// only swallow keys and do nothing, and while the tour has the keyboard to try them in.
    var isSuspended = false

    private static let signature: OSType = 0x5751_4B45 // 'WQKE'

    init() {
        installHandler()
    }

    deinit {
        unregisterAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    private func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotkeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID)
            guard status == noErr else { return status }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            return manager.dispatch(hotkeyID.id)
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }

    private func dispatch(_ id: UInt32) -> OSStatus {
        guard let target = targetsByID[id] else { return OSStatus(eventNotHandledErr) }
        if Diagnostics.isEnabled { Diagnostics.note("hotkey \(target.name)") }
        DispatchQueue.main.async { [weak self] in
            switch target {
            case .action(let action): self?.onAction?(action)
            case .command(let command): self?.onCommand?(command)
            }
        }
        return noErr
    }

    // MARK: - Registration

    /// Every setting passes through here, not just the shortcuts, and registering afresh leaves a
    /// moment with nothing registered — a key pressed then reaches the app in front as the
    /// character it types, ś for ⌥S. So nothing is touched unless a shortcut actually changed.
    func apply(_ prefs: Preferences, commands: [CustomCommand]) {
        // Without multi-monitor mode the monitor shortcuts leave their keys to other apps.
        // The system switcher keeps ⌘Tab whenever WindowQueue's shortcuts are not live.
        SystemCommandTab.setTakenOver(!isSuspended && prefs.tabCycling == .command)
        guard !isSuspended else {
            if appliedBindings != nil {
                unregisterAll()
                appliedBindings = nil
                Diagnostics.note("hotkeys suspended")
            }
            return
        }
        let wanted = Self.bindings(for: prefs, commands: commands)
        guard wanted != appliedBindings else { return }
        appliedBindings = wanted
        unregisterAll()
        var failedActions: [HotkeyAction] = []
        var failedCommands: [CustomCommand] = []

        for binding in wanted {
            let (target, combo) = (binding.target, binding.combo)
            let id = nextHotkeyID
            nextHotkeyID += 1

            var ref: EventHotKeyRef?
            let hotkeyID = EventHotKeyID(signature: Self.signature, id: id)
            let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hotkeyID,
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                hotkeyRefs.append(ref)
                targetsByID[id] = target
            } else {
                switch target {
                // An extra binding failing says nothing about the action's own shortcut.
                case .action(let action) where !binding.isExtra:
                    failedActions.append(action)
                case .command(let command):
                    failedCommands.append(command)
                case .action:
                    break
                }
                Diagnostics.note("hotkey \(target.name) \(combo.displayString) not registered: \(status)")
            }
        }
        if failures.actions != failedActions { failures.actions = failedActions }
        if failures.commands != failedCommands { failures.commands = failedCommands }
        Diagnostics.note("hotkeys registered: \(hotkeyRefs.count) of \(wanted.count)")
    }

    /// What a shortcut sets off.
    enum Target: Equatable {
        case action(HotkeyAction)
        case command(CustomCommand)

        var name: String {
            switch self {
            case .action(let action): return action.rawValue
            case .command(let command): return "command \"\(command.title)\""
            }
        }
    }

    /// One registration: an action's own shortcut, an extra one a setting adds, or a command's.
    struct Binding: Equatable {
        let target: Target
        let combo: KeyCombo
        let isExtra: Bool
    }

    /// Actions set to keys another action already has, which cannot work for both, and whose they are.
    static func conflicts(in prefs: Preferences) -> [(action: HotkeyAction, owner: HotkeyAction)] {
        var owners: [KeyCombo: HotkeyAction] = [:]
        // One the user's settings have comes before one that only has its default, a new action's.
        let actions = registrable(in: prefs)
        let isSet = { (action: HotkeyAction) in prefs.bindings[action.rawValue] != nil }
        return (actions.filter(isSet) + actions.filter { !isSet($0) }).compactMap { action in
            let combo = prefs.combo(for: action)
            if let owner = owners[combo] { return (action, owner) }
            owners[combo] = action
            return nil
        }
    }

    private static func registrable(in prefs: Preferences) -> [HotkeyAction] {
        HotkeyAction.allCases.filter { prefs.multiMonitorMode || !$0.isMonitorAction }
    }

    /// Everything to register: the actions' shortcuts, the commands whose keys are free, and the
    /// Tab cycling extras on keys nothing else has.
    static func bindings(for prefs: Preferences, commands: [CustomCommand]) -> [Binding] {
        let shadowed = Set(conflicts(in: prefs).map(\.action))
        let actions = registrable(in: prefs).filter { !shadowed.contains($0) }
        var wanted = actions.map { Binding(target: .action($0), combo: prefs.combo(for: $0), isExtra: false) }
        wanted += CustomCommand.live(commands, prefs: prefs).map {
            Binding(target: .command($0.command), combo: $0.combo, isExtra: false)
        }
        if let modifier = tabCyclingModifier(prefs.tabCycling) {
            // A shortcut the user set to the same keys keeps them.
            let taken = Set(wanted.map(\.combo))
            wanted += tabBindings(modifier: modifier).filter { !taken.contains($0.combo) }
        }
        return wanted
    }

    /// What a key pressed in aiming mode sets off. The mode takes every key, so the shortcuts are
    /// matched here rather than by Carbon, and each works with or without its super key.
    static func target(forAimingKey keyCode: Int, flags: CGEventFlags, prefs: Preferences,
                       commands: [CustomCommand]) -> Target? {
        let bare = flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
        // A key bound for aiming mode alone comes first: it is the more specific answer, and it is
        // the one the user set deliberately.
        if bare, let action = prefs.aimBindings["\(keyCode)"] { return .action(action) }
        let live = bindings(for: prefs, commands: commands)
        if let exact = live.first(where: { $0.combo.matches(keyCode: keyCode, flags: flags) }) { return exact.target }
        guard bare else { return nil }
        let withSuper = KeyCombo(keyCode: UInt32(keyCode), modifiers: prefs.superModifier.carbonMask)
        return live.first { !$0.isExtra && $0.combo == withSuper }?.target
    }

    private static func tabCyclingModifier(_ cycling: TabCycling) -> Int? {
        switch cycling {
        case .off: return nil
        case .option: return optionKey
        case .command: return cmdKey
        }
    }

    /// Tab and Shift-Tab with `modifier` cycling, with `Preferences.tabCycling`.
    static func tabBindings(modifier: Int) -> [Binding] {
        [
            Binding(target: .action(.cycleNext), combo: KeyCombo(keyCode: UInt32(kVK_Tab), modifiers: UInt32(modifier)), isExtra: true),
            Binding(target: .action(.cyclePrevious), combo: KeyCombo(keyCode: UInt32(kVK_Tab), modifiers: UInt32(modifier | shiftKey)), isExtra: true),
        ]
    }

    private var appliedBindings: [Binding]?

    private func unregisterAll() {
        for ref in hotkeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        hotkeyRefs = []
        targetsByID = [:]
    }
}
