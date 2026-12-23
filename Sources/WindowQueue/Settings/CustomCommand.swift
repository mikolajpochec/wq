import Foundation

/// A shortcut of the user's own that runs a shell command, such as super+Return opening a new
/// terminal window. Kept in a file of their own (`CustomCommandStore`), not in the preferences.
struct CustomCommand: Codable, Equatable, Identifiable {
    /// Only for telling rows apart while the app runs; never written to the file.
    var id = UUID()
    var name: String
    /// As written in the file, parsed by `CommandKeys`; kept as text so an entry that does not
    /// parse survives a save from Settings unchanged.
    var keys: String
    /// Run by the user's login shell, so it finds what their terminal finds.
    var run: String
    /// Whatever else the entry has in the file, such as a note the user keeps there.
    var extras: [String: JSONValue] = [:]

    init(name: String = "", keys: String, run: String) {
        self.name = name
        self.keys = keys
        self.run = run
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case name, keys, run
    }

    /// The entry as the file has it.
    fileprivate var json: JSONValue {
        var fields = extras
        fields["keys"] = .string(keys)
        fields["run"] = .string(run)
        if !name.isEmpty { fields["name"] = .string(name) }
        return .object(fields)
    }

    func encode(to encoder: Encoder) throws { try json.encode(to: encoder) }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        keys = try container.decode(String.self, forKey: .keys)
        run = try container.decode(String.self, forKey: .run)
        extras = try decoder.singleValueContainer().decode([String: JSONValue].self)
            .filter { CodingKeys(rawValue: $0.key) == nil }
    }

    static func == (lhs: CustomCommand, rhs: CustomCommand) -> Bool {
        lhs.name == rhs.name && lhs.keys == rhs.keys && lhs.run == rhs.run && lhs.extras == rhs.extras
    }

    /// What Settings and popups call it: its name, or the command itself without one.
    var title: String {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? run : name
    }

    /// Where a command's keys stand once read against the settings and the other commands.
    enum Status: Equatable {
        case live(KeyCombo)
        case invalid(CommandKeys.ParseError)
        /// The keys belong to a built-in action, or to a command earlier in the list.
        case taken(by: String)
        /// There is nothing to run yet, so its keys are left alone.
        case noCommand
    }

    /// One status per command, in the same order. Built-in shortcuts come first, then the
    /// commands in the order of the file.
    static func statuses(for commands: [CustomCommand], prefs: Preferences) -> [Status] {
        let superMask = prefs.superModifier.carbonMask
        var owners: [KeyCombo: String] = [:]
        for action in HotkeyAction.allCases where prefs.multiMonitorMode || !action.isMonitorAction {
            let combo = prefs.combo(for: action)
            if owners[combo] == nil { owners[combo] = action.title }
        }
        return commands.map { command in
            let keys: CommandKeys
            do {
                keys = try CommandKeys(parsing: command.keys)
            } catch {
                // `CommandKeys(parsing:)` throws nothing else.
                return .invalid(error as? CommandKeys.ParseError ?? .empty)
            }
            let combo = keys.combo(superMask: superMask)
            if command.run.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noCommand }
            if let owner = owners[combo] { return .taken(by: owner) }
            owners[combo] = command.title
            return .live(combo)
        }
    }

    /// The commands whose keys are live, with the keys they come to.
    static func live(_ commands: [CustomCommand], prefs: Preferences) -> [(command: CustomCommand, combo: KeyCombo)] {
        zip(commands, statuses(for: commands, prefs: prefs)).compactMap { command, status in
            guard case .live(let combo) = status else { return nil }
            return (command, combo)
        }
    }

    /// The file's contents: `{ "commands": [ … ] }`.
    static func decodeFile(_ data: Data) throws -> [CustomCommand] {
        try JSONDecoder().decode(File.self, from: data).commands
    }

    /// Pretty-printed with sorted keys, so a save from Settings changes only what changed.
    /// - Parameter original: the file as it is now, whose other fields are kept.
    static func encodeFile(_ commands: [CustomCommand], onto original: Data? = nil) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // Encoding what was JSON before cannot fail.
        var file = original.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:]
        file["commands"] = .array(commands.map(\.json))
        return (try? encoder.encode(file)) ?? Data()
    }

    private struct File: Decodable {
        var commands: [CustomCommand]

        private enum CodingKeys: String, CodingKey { case commands }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            commands = try container.decodeIfPresent([CustomCommand].self, forKey: .commands) ?? []
        }
    }
}
