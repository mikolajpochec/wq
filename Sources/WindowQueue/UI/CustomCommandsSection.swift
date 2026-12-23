import AppKit
import Combine
import SwiftUI

/// The Commands part of Settings › Shortcuts: shortcuts of the user's own that run a shell
/// command. Every change is written to the commands file straight away, and an edit made to the
/// file elsewhere shows here as it lands.
struct CustomCommandsSection: View {
    @ObservedObject var commands: CustomCommandStore
    @ObservedObject var store: PreferencesStore
    /// Commands whose keys another app holds, as the shortcuts last found them.
    let failedCommands: [CustomCommand]

    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Commands").font(.headline).padding(.top, 12)
            Text("Shortcuts of your own that run a shell command, such as a new terminal window. They are kept in \(displayPath), which you can also edit by hand; a change there applies at once. Write \"super\" for the super key.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Open the File", action: openFile)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([commands.url]) }
            }
            .padding(.vertical, 2)

            if let error = commands.loadError {
                problem("The file could not be read: \(error). Fix it there; until then the commands read before stay on, and they cannot be changed here.")
            }
            if let saveError {
                problem("Could not save: \(saveError)")
            }

            Group {
                ForEach(rows, id: \.command.id) { row in
                    CommandRow(command: row.command, status: row.status,
                               heldElsewhere: failedCommands.contains(row.command),
                               superMask: store.prefs.superModifier.carbonMask,
                               onChange: { replace(row.command, with: $0) },
                               onDelete: { remove(row.command) })
                }
                Button("Add Command") { change { $0 + [CustomCommand(keys: "", run: "")] } }
                    .padding(.top, 4)
            }
            .disabled(commands.loadError != nil)
        }
    }

    private var rows: [(command: CustomCommand, status: CustomCommand.Status)] {
        Array(zip(commands.commands, CustomCommand.statuses(for: commands.commands, prefs: store.prefs)))
    }

    private var displayPath: String {
        (commands.url.path as NSString).abbreviatingWithTildeInPath
    }

    private func problem(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func replace(_ command: CustomCommand, with changed: CustomCommand) {
        var changed = changed
        changed.id = command.id
        change { $0.map { $0.id == command.id ? changed : $0 } }
    }

    private func remove(_ command: CustomCommand) {
        change { $0.filter { $0.id != command.id } }
    }

    private func change(_ edit: ([CustomCommand]) -> [CustomCommand]) {
        do {
            try commands.update(edit)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    /// Opens the file in the app that edits JSON, or in TextEdit when nothing claims it. A file
    /// that does not exist yet is written first, empty, so there is something to open.
    private func openFile() {
        if !FileManager.default.fileExists(atPath: commands.url.path) {
            change { $0 }
        }
        guard NSWorkspace.shared.urlForApplication(toOpen: commands.url) == nil else {
            NSWorkspace.shared.open(commands.url)
            return
        }
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([commands.url], withApplicationAt: textEdit,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}

/// One command: its name, its keys and what it runs, with a line under it when its keys do not
/// work. The text fields are saved when they are submitted or left, not on every key typed.
private struct CommandRow: View {
    let command: CustomCommand
    let status: CustomCommand.Status
    let heldElsewhere: Bool
    let superMask: UInt32
    let onChange: (CustomCommand) -> Void
    let onDelete: () -> Void

    @State private var name = ""
    @State private var run = ""
    @FocusState private var focused: Field?

    private enum Field { case name, run }

    private let leaving = Publishers.Merge3(
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification),
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification),
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification))

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                TextField("Name", text: $name, prompt: Text("Name"))
                    .labelsHidden()
                    .frame(width: 150)
                    .focused($focused, equals: .name)
                    .onSubmit(commit)
                ShortcutRecorder(combo: combo, title: command.name.isEmpty ? "Command" : command.name) { recorded in
                    var changed = command
                    changed.keys = CommandKeys(combo: recorded, superMask: superMask).text
                    onChange(changed)
                }
                .frame(width: 130, height: 24)
                TextField("Command", text: $run, prompt: Text("open -na Ghostty"))
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                    .focused($focused, equals: .run)
                    .onSubmit(commit)
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove this command")
            }
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onAppear(perform: takeCommand)
        .onChange(of: command) { takeCommand() }
        .onChange(of: focused) { commit() }
        // Closing the window, going to another app or quitting leaves no field.
        .onReceive(leaving) { _ in commit() }
    }

    /// The keys as they would fire, or as written when something else holds them.
    private var combo: KeyCombo? {
        if case .live(let combo) = status { return combo }
        return (try? CommandKeys(parsing: command.keys))?.combo(superMask: superMask)
    }

    private var note: String? {
        switch status {
        case .noCommand: return "Type the command to run"
        case .invalid(.empty): return "Click the shortcut box and press the keys"
        case .invalid(let error): return "\"\(command.keys)\": \(error.localizedDescription)"
        case .taken(let owner): return "These keys already belong to “\(owner)”"
        case .live: return heldElsewhere ? "Another app holds these keys" : nil
        }
    }

    private func takeCommand() {
        name = command.name
        run = command.run
    }

    private func commit() {
        guard name != command.name || run != command.run else { return }
        var changed = command
        changed.name = name
        changed.run = run
        onChange(changed)
    }
}
