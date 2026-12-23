import AppKit
import SwiftUI

/// The settings' tabs, shown as the window's toolbar the way macOS settings windows are. Each tab
/// is one area of the app: what the queue holds, how the strip looks, aiming, focus, tiling.
enum SettingsTab: String, CaseIterable {
    case general, queue, strip, aiming, focus, tiling, shortcuts, animations

    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .queue: return "list.number"
        case .strip: return "sidebar.left"
        case .aiming: return "scope"
        case .focus: return "cursorarrow.rays"
        case .tiling: return "rectangle.split.2x2"
        case .shortcuts: return "keyboard"
        case .animations: return "wand.and.stars"
        }
    }
}

/// One tab of the settings.
struct SettingsView: View {
    @ObservedObject var store: PreferencesStore
    let commands: CustomCommandStore
    let tab: SettingsTab
    @ObservedObject var failures: HotkeyManager.Failures
    let spacesAvailable: Bool
    var showTour: () -> Void = {}
    var checkForUpdates: () -> Void = {}

    /// Set before the views are made to draw the Advanced sections open (offscreen renders).
    static var opensAdvanced = false

    @State private var asksToReset = false
    /// As the system has it; read again on coming back from System Settings.
    @State private var loginItem = LoginItem.state
    @State private var showsAdvanced = SettingsView.opensAdvanced
    @State private var newAimAction: HotkeyAction = .toggleRecording
    /// The custom launcher command being typed, or nil while it is only shown.
    @State private var commandDraft: String?

    var body: some View {
        Group {
            switch tab {
            case .general: general
            case .queue: queue
            case .strip: strip
            case .aiming: aiming
            case .focus: focus
            case .tiling: tiling
            case .shortcuts: shortcuts
            case .animations: animations
            }
        }
    }

    // MARK: - Building blocks

    /// Every slider is the same length with its value in a fixed column, so they line up down the
    /// page whatever their labels say.
    private func sliderRow(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>,
                           step: Double, format: @escaping (Double) -> String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Slider(value: value, in: range, step: step)
                    .labelsHidden()
                    .frame(width: 200)
                Text(format(value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func percent(_ value: Double) -> String { String(format: "%.0f%%", value * 100) }
    private static func points(_ value: Double) -> String { "\(Int(value)) pt" }
    private static func seconds(_ value: Double) -> String { String(format: "%.2g s", value) }

    // MARK: - General

    /// Permissions, updates and startup: the app itself rather than how it handles windows.
    private var general: some View {
        Form {
            Section("Getting started") {
                // Polled: the grant happens in System Settings, which tells nobody.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if AXIsProcessTrusted() {
                        Label("Accessibility access is granted", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        HStack {
                            Label("WindowQueue needs Accessibility access to see and move windows; its shortcuts stay off until then.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Grant Access…") {
                                Permissions.prompt()
                                Permissions.openAccessibilitySettings()
                            }
                        }
                    }
                }
                HStack {
                    caption("A short tour of focusing, aiming, tiling and groups, with a pretend desktop to try them in.")
                    Spacer()
                    Button("Show the Tour") { showTour() }
                }
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $store.prefs.checkForUpdates)
                HStack {
                    caption("Version \(UpdateChecker.currentVersion). WindowQueue looks for a new release on GitHub once a day and offers to install it; nothing is installed without your OK.")
                    Spacer()
                    Button("Check Now") { checkForUpdates() }
                }
            }

            Section("Startup") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Launch at login", isOn: $store.prefs.launchAtLogin)
                        .disabled(!LoginItem.isInstalled)
                    if let note = loginItemNote {
                        HStack(spacing: 8) {
                            caption(note)
                            if loginItem == .needsApproval {
                                Button("Open Login Items") { LoginItem.openSystemSettings() }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }

            Section("Window titles") {
                caption(titlesExplanation)
                if !ScreenRecordingAccess.isGranted {
                    Button("Grant Screen Recording…") {
                        ScreenRecordingAccess.request()
                        ScreenRecordingAccess.openSettings()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem = LoginItem.state
        }
        .onChange(of: store.prefs.launchAtLogin) {
            // Applied by the app right after the setting changes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { loginItem = LoginItem.state }
        }
    }

    // MARK: - Queue

    private var queue: some View {
        Form {
            Section("Contents") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Each strip lists", selection: queueContents) {
                        ForEach(QueueContents.allCases) { Text($0.title).tag($0) }
                    }
                    caption(queueContents.wrappedValue.explanation)
                }
                if !spacesAvailable {
                    Text("Workspace support is unavailable on this macOS version, because the private Spaces API could not be loaded. Workspace switching and the per-workspace queue are disabled.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }

            Section("Cycling") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Cycle with Tab", selection: $store.prefs.tabCycling) {
                        ForEach(TabCycling.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    caption(tabCyclingExplanation)
                }
            }

            Section("Order") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Keep each workspace's windows together", isOn: $store.prefs.autoSortByWorkspace)
                    caption("The queue stays ordered by workspace number, and a new window joins the others on its workspace. Moving a window by hand turns this off, and the sort shortcut turns it back on.")
                }
            }

            advanced {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("A queue for each monitor", isOn: queuePerMonitor)
                    caption("Each monitor's strip lists its own windows and cycling stays on the monitor you are on. It also switches on the shortcuts that go to another monitor or take a window there. Off, every strip shows the queue of the monitor in use.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Wrap around at the ends of the queue", isOn: $store.prefs.cycleWrapsAround)
                    caption("Going past the last window comes back to the first, and the other way round, when cycling and when moving the aim. Off, the steps stop at the ends.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Switch workspace by", selection: $store.prefs.spaceSwitchMethod) {
                        ForEach([SpaceSwitchMethod.privateAPI, .focusWindow, .systemShortcut]) { Text($0.title).tag($0) }
                    }
                    caption(store.prefs.spaceSwitchMethod.explanation)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The one choice the Queue tab offers for what a strip lists; it writes every setting behind
    /// it in a single change.
    private var queueContents: Binding<QueueContents> {
        Binding(
            get: { QueueContents(prefs: store.prefs) },
            set: { contents in
                var prefs = store.prefs
                contents.apply(to: &prefs)
                store.prefs = prefs
            }
        )
    }

    /// Multi-monitor mode. The per-workspace choice is stored differently with it on and off, so
    /// it is written again after the switch and stays what it was.
    private var queuePerMonitor: Binding<Bool> {
        Binding(
            get: { store.prefs.multiMonitorMode },
            set: { on in
                var prefs = store.prefs
                let contents = QueueContents(prefs: prefs)
                prefs.multiMonitorMode = on
                if contents == .workspace { contents.apply(to: &prefs) }
                store.prefs = prefs
            }
        )
    }

    // MARK: - Tiling

    private var tiling: some View {
        Form {
            Section("Gaps") {
                sliderRow("Screen gap", value: $store.prefs.tileOuterGap, in: 0...40, step: 1, format: Self.points)
                sliderRow("Gap between windows", value: $store.prefs.tileInnerGap, in: 0...40, step: 1, format: Self.points)
                caption("Room left around windows that WindowQueue places, whether tiled from aiming mode, maximized or sent fullscreen.")
            }

            Section("Fullscreen windows") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("A fullscreen window takes over its workspace", isOn: $store.prefs.focusMaximizedWindow)
                    caption("While a window is fullscreen (WindowQueue's own, not the macOS full screen), cycling skips the windows it covers, until it is restored. In a group or a tiled layout it covers only that group or layout. Plain maximizing never does this.")
                }
            }

            advanced {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Fold the covered windows into one tile", isOn: $store.prefs.collapseCoveredWindows)
                        .disabled(!store.prefs.focusMaximizedWindow)
                    caption("The windows a fullscreen one covers share one tile beside it in the strip. Off, they keep a row each and are tinted instead.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Tile on a separate workspace", isOn: $store.prefs.tileOnSeparateWorkspace)
                    caption("When other windows share the workspace, the tiled windows move to one holding nothing else. Off, they are gathered on the first aimed window's workspace.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Respect window size limits", isOn: $store.prefs.respectWindowSizeLimits)
                    caption("Windows with a minimum, maximum or fixed size, or a fixed aspect ratio (the iOS Simulator), are sized to fit and centred in their place, and the others take the room they leave. A window's limits are learnt the first time it refuses a size, which makes it flicker once.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Show a placeholder for a window too big for its place", isOn: $store.prefs.tilePlaceholders)
                        .disabled(!store.prefs.respectWindowSizeLimits)
                    caption("The placeholder takes the window's place in the layout and says why. The window waits behind it until you click the placeholder or focus the window.")
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Aiming

    /// The launcher command is shown, not typed into, so a stored deeplink is easy to spot (it
    /// takes over the double tap and its shortcut from the launcher picked above). Edit opens it
    /// for typing; Clear hands those shortcuts back to that launcher.
    @ViewBuilder
    private var customCommandRow: some View {
        if let draft = commandDraft {
            LabeledContent("Custom command") {
                HStack(spacing: 8) {
                    TextField("Custom command", text: Binding(get: { draft }, set: { commandDraft = $0 }),
                              prompt: Text("A link to open"))
                        .labelsHidden()
                        .onSubmit(saveCommandDraft)
                    Button("Cancel") { commandDraft = nil }
                    Button("Save", action: saveCommandDraft)
                        .keyboardShortcut(.defaultAction)
                }
            }
        } else {
            let command = store.prefs.raycastCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            LabeledContent("Custom command") {
                HStack(spacing: 8) {
                    Text(command.isEmpty ? "None, opens \(store.prefs.launcher.title)" : command)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(command)
                    Button(command.isEmpty ? "Set…" : "Edit…") { commandDraft = store.prefs.raycastCommand }
                    if !command.isEmpty {
                        Button("Clear") { store.prefs.raycastCommand = "" }
                    }
                }
            }
        }
    }

    private func saveCommandDraft() {
        if let draft = commandDraft {
            store.prefs.raycastCommand = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        commandDraft = nil
    }

    private var aiming: some View {
        Form {
            Section("Aiming mode") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Aiming mode", isOn: $store.prefs.aimingEnabled)
                    caption("Tap the super key on its own to pick a window without focusing it. The strip grows, the screens dim behind it, the aimed icon turns orange, and [ / ] or the arrows move the aim. Tapping the super key again focuses the window; so do Return and Space. Escape leaves everything as it was.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Open without delay", isOn: $store.prefs.instantAiming)
                    caption("Aiming mode opens on the first tap, with no opening animation and no wait for a possible second tap. With a double tap action set below, the mode shows for an instant before that action takes over.")
                }
                .disabled(!store.prefs.aimingEnabled)
                sliderRow("Dim the screens", value: $store.prefs.aimingDimOpacity, in: 0...0.85, step: 0.05) {
                    $0 == 0 ? "off" : Self.percent($0)
                }
                .disabled(!store.prefs.aimingEnabled)
            }

            Section("Double tap") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Double tap of the super key", selection: $store.prefs.superDoubleTapAction) {
                        Text("Nothing extra").tag(HotkeyAction?.none)
                        ForEach(HotkeyAction.doubleTapActions) { action in
                            Text(action.title).tag(HotkeyAction?.some(action))
                        }
                    }
                    caption("Two quick taps of the super key. Normally the second tap just confirms the aim, like any tap in aiming mode. With an action chosen, the double tap leaves aiming mode and runs it instead.")
                }
                .disabled(!store.prefs.aimingEnabled)
            }

            Section("Launcher") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Open with", selection: $store.prefs.launcher) {
                        ForEach(LauncherApp.allCases) { launcher in
                            Text(launcher.isAvailable ? launcher.title : "\(launcher.title) (not installed)")
                                .tag(launcher)
                        }
                    }
                    caption("What the launcher shortcut opens, in aiming mode as well as outside it. A launcher that is not installed falls back to Spotlight. While a custom command is set, \"Run a launcher command\" and a double tap bound to it run that command instead.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    customCommandRow
                    caption("The link that \"Run a launcher command\" opens, from its shortcut or the double tap above. Any link an installed app handles works, such as a Raycast deeplink (Copy Deeplink, ⌘⇧C on a command), an Alfred trigger (alfred://runtrigger/…) or a Shortcut (shortcuts://run-shortcut?name=…). Left empty, it opens the launcher chosen above.")
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Focus

    private var focus: some View {
        Form {
            Section("Pointer") {
                Toggle("Move the pointer to windows focused from the keyboard", isOn: $store.prefs.warpCursorToWindow)
                Toggle("Focus the window under the pointer", isOn: $store.prefs.focusFollowsMouse)
            }

            Section("Outlines") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Outline the window focus lands on", isOn: $store.prefs.flashFocusedWindow)
                    caption("A brief outline around the window that just took focus, in the selection colour, the same mark aiming mode draws around what it is pointing at.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Frame the monitor switched to", isOn: $store.prefs.flashMonitorOnSwitch)
                    caption("When a shortcut takes you to another monitor, its edges light up for a moment in the selection colour.")
                }
            }

            Section("Name popup") {
                Toggle("Show the window name after a change", isOn: $store.prefs.toastEnabled)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Show a picture of the window", isOn: $store.prefs.showWindowPreview)
                        .disabled(!store.prefs.toastEnabled)
                    caption("Needs Screen Recording access, and only windows on the workspace in view can be pictured.")
                }
            }

            advanced {
                sliderRow("Hover delay", value: $store.prefs.focusFollowsMouseDelay, in: 0...1.0, step: 0.05,
                          format: Self.seconds)
                    .disabled(!store.prefs.focusFollowsMouse)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Also bring the hovered window to the front", isOn: $store.prefs.focusFollowsMouseRaises)
                    caption("Off, the window under the pointer takes the keyboard but stays behind any window covering it.")
                }
                .disabled(!store.prefs.focusFollowsMouse)
                sliderRow("Outline holds for", value: $store.prefs.flashFocusedWindowDuration,
                          in: 0.05...1, step: 0.05, format: Self.seconds)
                    .disabled(!store.prefs.flashFocusedWindow)
                sliderRow("Name popup stays for", value: $store.prefs.toastDuration, in: 0.5...10, step: 0.5,
                          format: Self.seconds)
                    .disabled(!store.prefs.toastEnabled)
            }
        }
        .formStyle(.grouped)
    }


    private var loginItemNote: String? {
        switch loginItem {
        case .notInstalled:
            return "Available once WindowQueue is in the Applications folder."
        case .needsApproval:
            return "Waiting for approval in the system's login item settings."
        case .enabled, .disabled:
            return nil
        }
    }

    private var titlesExplanation: String {
        if ScreenRecordingAccess.isGranted {
            return "Screen Recording access is granted, so window titles are shown for every workspace."
        }
        return "Windows on other workspaces show only their app name. macOS hides window titles from apps without Screen Recording access; granting it fills them in. Everything else works without it."
    }

    // MARK: - Shortcuts

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Super key", selection: Binding(
                    get: { store.prefs.superModifier },
                    set: { store.setSuperModifier($0) }
                )) {
                    ForEach(SuperModifier.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 300)
                Spacer()
                Button("Reset all") { asksToReset = true }
                    .confirmationDialog("Reset every shortcut to its default?", isPresented: $asksToReset) {
                        Button("Reset", role: .destructive) { store.resetBindingsToDefaults() }
                    } message: {
                        Text("Shortcuts you have changed are lost.")
                    }
            }
            Text("Changing the super key changes it in every shortcut that has it.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(HotkeyManager.conflicts(in: store.prefs), id: \.action) { conflict in
                Text("“\(conflict.action.title)” has the same shortcut as “\(conflict.owner.title)” and does nothing until one of them changes.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !failures.actions.isEmpty {
                Text("macOS did not accept the shortcuts of \(failures.actions.map(\.title).joined(separator: ", ")). Try others.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    section("Queue", actions: HotkeyAction.queueActions)
                    section("Workspaces", actions: HotkeyAction.spaceActions)
                    section("Move to workspace", actions: HotkeyAction.moveToSpaceActions)
                    if store.prefs.multiMonitorMode {
                        section("Monitors", actions: HotkeyAction.monitorActions)
                    }
                    aimBindings
                    QuickMarksSection(store: store)
                    CustomCommandsSection(commands: commands, store: store, failedCommands: failures.commands)
                }
            }
        }
        .padding()
    }

    /// Keys that mean something only while aiming mode is open, on top of the shortcuts it already
    /// answers to without their super key.
    private var aimBindings: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Extra keys for aiming mode").font(.headline).padding(.top, 12)
            Text("While aiming, every shortcut above already works without its super key. Keys added here work only while aiming, and win when the same key is in both lists.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(store.prefs.aimBindings.sorted { Self.name($0.key).localizedStandardCompare(Self.name($1.key)) == .orderedAscending }, id: \.key) { entry in
                HStack {
                    Text(Self.name(entry.key))
                        .frame(width: 60, alignment: .leading)
                        .font(.system(.body, design: .monospaced))
                    Picker("What \(Self.name(entry.key)) does", selection: Binding(
                        get: { store.prefs.aimBindings[entry.key] ?? entry.value },
                        set: { store.prefs.aimBindings[entry.key] = $0 }
                    )) {
                        ForEach(HotkeyAction.queueActions) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    .labelsHidden()
                    Button(role: .destructive) {
                        store.prefs.aimBindings.removeValue(forKey: entry.key)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this key")
                }
            }

            HStack {
                Text("Add a key")
                ShortcutRecorder(combo: nil, title: "Key to add", allowsBareKey: true) { combo in
                    // Only the key matters here: aiming mode has the keyboard to itself, so its own
                    // keys are bare ones.
                    store.prefs.aimBindings["\(combo.keyCode)"] = newAimAction
                }
                .frame(width: 130, height: 24)
                Picker("What it does", selection: $newAimAction) {
                    ForEach(HotkeyAction.queueActions) { action in
                        Text(action.title).tag(action)
                    }
                }
                .labelsHidden()
            }
            .padding(.top, 4)
        }
    }

    private static func name(_ aimKey: String) -> String { KeyCombo.keyName(for: UInt32(aimKey) ?? 0) }

    private func section(_ title: String, actions: [HotkeyAction]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).padding(.top, 8)
            ForEach(actions) { action in
                HStack {
                    Text(action.title)
                    Spacer()
                    ShortcutRecorder(combo: store.prefs.combo(for: action), title: action.title) { combo in
                        store.setCombo(combo, for: action)
                    }
                    .frame(width: 130, height: 24)
                }
            }
        }
    }

    private var groupStripPlacementExplanation: String {
        let (before, after) = store.prefs.stripSide.isVertical ? ("above", "below") : ("left of", "right of")
        switch store.prefs.groupStripPlacement {
        case .automatic:
            return "A group's windows open in a second strip \(before) the main one when it is aligned to the end, and \(after) it otherwise."
        case .before: return "A group's windows open in a second strip \(before) the main one."
        case .after: return "A group's windows open in a second strip \(after) the main one."
        case .replace: return "While you are inside a group, its windows take the main strip's place; the main strip comes back when you leave it."
        case .overGroup: return "A group's windows open in a strip laid over the main one, centred on the group's own entry."
        }
    }

    private var tabCyclingExplanation: String {
        switch store.prefs.tabCycling {
        case .off: return "Only the cycle shortcuts step through the queue."
        case .option: return "⌥Tab selects the next window and ⌥⇧Tab the previous one, as well as their own shortcuts. Apps no longer get these keys."
        case .command: return "⌘Tab selects the next window and ⌘⇧Tab the previous one, in place of the macOS app switcher, which comes back when WindowQueue quits."
        }
    }

    private var groupExitDoorsExplanation: String {
        switch store.prefs.groupExitDoors {
        case .always:
            return "A group's strip has a door at each end, where cycling past its first or last window leaves the group. The door the next step goes through lights up, and clicking either one leaves the group (in place of the back button, when the group strip replaces the main one)."
        case .atEnds:
            return "On a group's first or last window, a door appears in the next window's place: the next step leaves the group. Click it to leave the group."
        case .off: return "Cycling leaves a group without a sign in its strip."
        }
    }

    private var reservationExplanation: String {
        let gap = StripMetrics.reservedWidth(for: store.prefs)
        return "Windows that macOS or an app sizes to the screen (zoom, Fill, the system's tiling) stop \(gap) pt short of the strip's edge. It works while the Dock hides itself, on the menu bar screen, in apps opened after WindowQueue started. Windows WindowQueue places itself always stay clear."
    }


    // MARK: - Animations

    private var animations: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Animate the interface", isOn: $store.prefs.animationsEnabled)
                    caption("Off, the strip, aiming mode, outlines and popups change at once. Animations macOS runs itself, like switching workspaces, are not WindowQueue's to turn off.")
                }
            }

            advanced {
                animationToggle(.stripLayout)
                animationToggle(.groupStrip)
                animationToggle(.aimingMode)
                animationToggle(.aimCursor)
                animationToggle(.windowOutlines)
                animationToggle(.namePopup)
            }
        }
        .formStyle(.grouped)
    }

    /// The rarely touched settings of a tab, folded away at its end.
    private func advanced<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        Section {
            Button {
                showsAdvanced.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(showsAdvanced ? 90 : 0))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("Advanced")
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Rows of the section itself, so they get the form's own spacing and separators.
            if showsAdvanced {
                content()
            }
        }
    }

    /// One animation's own switch, greyed out while the main switch is off.
    private func animationToggle(_ kind: AnimationKind) -> some View {
        Toggle(kind.title, isOn: animationBinding(kind))
            .disabled(!store.prefs.animationsEnabled)
    }

    /// On while the animation is not switched off on its own; the main switch is shown separately.
    private func animationBinding(_ kind: AnimationKind) -> Binding<Bool> {
        Binding(
            get: { !store.prefs.disabledAnimations.contains(kind) },
            set: { on in
                if on {
                    store.prefs.disabledAnimations.remove(kind)
                } else {
                    store.prefs.disabledAnimations.insert(kind)
                }
            }
        )
    }

    // MARK: - Strip

    private var strip: some View {
        Form {
            Section("Visibility") {
                Picker("Show the strip on", selection: $store.prefs.stripDisplay) {
                    ForEach(StripDisplayMode.allCases) { Text($0.title).tag($0) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Invisible mode", isOn: $store.prefs.invisibleStrip)
                    caption("The strip is drawn only while aiming mode is open. The queue works as it always does; outside aiming, a change is announced by the name popup alone, and no screen space is reserved.")
                }
                Toggle("Hide over apps in macOS full screen", isOn: $store.prefs.hideInFullscreen)
            }

            Section("Position") {
                Picker("Side", selection: $store.prefs.stripSide) {
                    ForEach(StripSide.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Alignment", selection: $store.prefs.stripAlignment) {
                    ForEach(StripAlignment.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section("Appearance") {
                sliderRow("Icon size", value: $store.prefs.iconSize, in: 16...48, step: 2, format: Self.points)
                Toggle("Show workspace number", isOn: $store.prefs.showSpaceBadge)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Show window titles on the icons", isOn: $store.prefs.showWindowLabels)
                    caption("Tells apart several windows of the same application. The title is drawn over the foot of the icon, so the strip stays the same size.")
                }
            }

            Section("Groups") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("A group's windows open", selection: $store.prefs.groupStripPlacement) {
                        ForEach(GroupStripPlacement.allCases) { Text($0.title).tag($0) }
                    }
                    caption(groupStripPlacementExplanation)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Mark a group's exits", selection: $store.prefs.groupExitDoors) {
                        ForEach(GroupExitDoors.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    caption(groupExitDoorsExplanation)
                }
            }

            Section("Screen space") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Keep windows clear of the strip", isOn: $store.prefs.reserveScreenSpace)
                    caption(reservationExplanation)
                }
            }

            advanced {
                Toggle("In invisible mode, peek when the pointer rests at the edge", isOn: $store.prefs.peekInvisibleStrip)
                    .disabled(!store.prefs.invisibleStrip)
                sliderRow("Peek after", value: $store.prefs.stripPeekDelay, in: 0.1...1.0, step: 0.05,
                          format: Self.seconds)
                    .disabled(!store.prefs.invisibleStrip || !store.prefs.peekInvisibleStrip)
                sliderRow("Opacity", value: $store.prefs.stripOpacity, in: 0.2...1.0, step: 0.05, format: Self.percent)
                sliderRow("Opacity on other monitors", value: $store.prefs.inactiveStripOpacity, in: 0.1...1.0, step: 0.05,
                          format: Self.percent)
                    .disabled(store.prefs.stripDisplay != .highlightActiveScreen)
                sliderRow("Margin", value: $store.prefs.stripMargin, in: 0...40, step: 1, format: Self.points)
                VStack(alignment: .leading, spacing: 4) {
                    sliderRow("Focus after scrolling stops for", value: $store.prefs.scrollFocusDelay, in: 0.1...2.0, step: 0.1,
                              format: Self.seconds)
                    caption("Scrolling over the strip steps through the queue. The window is focused once the wheel has rested this long, so the ones passed on the way are not.")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Also pull back windows that end up under the strip", isOn: $store.prefs.trimWindowsOutsideReservation)
                        .disabled(!store.prefs.reserveScreenSpace)
                    caption("Covers what the reservation cannot reach, which is other monitors and apps that were already open when WindowQueue started. A window resized flush against the strip's screen edge is trimmed right after.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// What each strip lists, as the Queue tab offers it. One choice stands for three stored settings:
/// the scope, multi-monitor mode and the monitor scope's workspace filter.
enum QueueContents: String, CaseIterable, Identifiable {
    case everything, monitor, workspace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .everything: return "All windows"
        case .monitor: return "The windows on its monitor"
        case .workspace: return "The windows on the workspace in view"
        }
    }

    var explanation: String {
        switch self {
        case .everything:
            return "One queue of every window, on every workspace and monitor."
        case .monitor:
            return "Each monitor has its own queue of the windows on it, whatever workspace they are on."
        case .workspace:
            return "The queue holds only the windows on the workspace in view, so switching workspace switches the queue. With several monitors, each has its own."
        }
    }

    init(prefs: Preferences) {
        switch prefs.effectiveScope {
        case .global: self = .everything
        case .currentSpace: self = .workspace
        case .monitor: self = prefs.monitorScopeByWorkspace ? .workspace : .monitor
        }
    }

    /// Writes the choice. A queue per monitor needs multi-monitor mode, so choosing it turns the
    /// mode on; the workspace queue is the monitor scope narrowed to its workspace with the mode
    /// on, and the plain workspace scope without it.
    func apply(to prefs: inout Preferences) {
        switch self {
        case .everything:
            prefs.scope = .global
        case .monitor:
            prefs.multiMonitorMode = true
            prefs.scope = .monitor
            prefs.monitorScopeByWorkspace = false
        case .workspace:
            if prefs.multiMonitorMode {
                prefs.scope = .monitor
                prefs.monitorScopeByWorkspace = true
            } else {
                prefs.scope = .currentSpace
            }
        }
    }
}

/// Hosts `SettingsView` in a normal window; the app is an accessory, so it activates on demand.
final class SettingsWindowController: NSWindowController {
    static let size = NSSize(width: 600, height: 560)

    private let store: PreferencesStore
    private let tabs: NSTabViewController

    /// A tab view controller in toolbar style: the tabs are the window's toolbar, and its title
    /// follows the tab: the standard macOS settings window, which a SwiftUI `TabView` in a plain
    /// window is not (on macOS 26 that draws as a blank segmented bar).
    init(store: PreferencesStore, commands: CustomCommandStore, failures: HotkeyManager.Failures,
         spacesAvailable: Bool,
         showTour: @escaping () -> Void, checkForUpdates: @escaping () -> Void = {}) {
        self.store = store
        tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let view = SettingsView(store: store, commands: commands, tab: tab, failures: failures,
                                    spacesAvailable: spacesAvailable, showTour: showTour,
                                    checkForUpdates: checkForUpdates)
            let hosting = NSHostingController(rootView: view)
            // The window takes its title from the tab on show.
            hosting.title = tab.title
            let item = NSTabViewItem(viewController: hosting)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.setContentSize(Self.size)
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unsupported") }

    /// Draws every tab of the settings window, title bar and toolbar included, into PNGs without
    /// putting it on screen. Run as `WindowQueue --render settings <dir>`.
    static func render(store: PreferencesStore, commands: CustomCommandStore, to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        render(store: store, commands: commands, to: directory, suffix: "")
        SettingsView.opensAdvanced = true
        render(store: store, commands: commands, to: directory, suffix: "-advanced")
        SettingsView.opensAdvanced = false
    }

    private static func render(store: PreferencesStore, commands: CustomCommandStore, to directory: URL, suffix: String) {
        let controller = SettingsWindowController(store: store, commands: commands, failures: HotkeyManager.Failures(),
                                                  spacesAvailable: true, showTour: {})
        guard let window = controller.window else { return }
        // Tall enough to show a whole tab, which the real window scrolls.
        window.setContentSize(NSSize(width: size.width, height: 1500))
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderBack(nil)
        for (index, tab) in SettingsTab.allCases.enumerated() {
            controller.tabs.selectedTabViewItemIndex = index
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            guard let frame = window.contentView?.superview else { continue }
            if let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: directory.appendingPathComponent("settings-\(index)-\(tab.rawValue)\(suffix).png"))
            }
        }
        window.orderOut(nil)
    }

    func present() {
        showWindow(nil)
        if let window { OwnWindows.present(window) }
    }
}
