import Foundation

/// The custom commands, read from and written to `commands.json` in WindowQueue's config folder.
/// The file is the one source of truth: Settings writes it, and an edit made to it elsewhere is
/// picked up while the app runs.
final class CustomCommandStore: ObservableObject {
    let url: URL

    @Published private(set) var commands: [CustomCommand] = []
    /// Why the file could not be read, or nil. The commands read before stay live meanwhile, and
    /// Settings does not write over a file it could not read.
    @Published private(set) var loadError: String?

    enum SaveError: LocalizedError, Equatable {
        /// The file on disk did not parse; saving would throw the user's edit away.
        case fileUnreadable
        /// The file is a link, and what it points to is not there now. A file in the link's place
        /// would hide the commands there once they are back.
        case linkedFileMissing

        var errorDescription: String? {
            switch self {
            case .fileUnreadable: return "The file has a mistake in it, which has to be fixed first"
            case .linkedFileMissing: return "commands.json is a link, and the file it points to is missing"
            }
        }
    }

    init(url: URL = CustomCommandStore.defaultURL()) {
        self.url = url
    }

    /// `$XDG_CONFIG_HOME/windowqueue/commands.json`, or `~/.config/windowqueue/commands.json`.
    static func defaultURL(environment: [String: String] = ProcessInfo.processInfo.environment,
                           home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let configured = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        let folder = configured.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".config", isDirectory: true)
        return folder.appendingPathComponent("windowqueue/commands.json")
    }

    /// Reads the file again. A missing file means no commands.
    func reload() {
        let data: Data
        lastRead = contents()
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            commands = []
            loadError = nil
            return
        } catch {
            loadError = error.localizedDescription
            return
        }
        do {
            commands = keepingIds(in: try CustomCommand.decodeFile(data))
            loadError = nil
        } catch {
            loadError = Self.describe(error)
        }
    }

    /// A command that reads the same as before is the same command, and keeps its id: Settings
    /// names the one it changes by it.
    private func keepingIds(in read: [CustomCommand]) -> [CustomCommand] {
        var known = commands
        return read.map { command in
            guard let index = known.firstIndex(of: command) else { return command }
            return known.remove(at: index)
        }
    }

    /// Where the JSON went wrong, in words, rather than `DecodingError`'s description of itself.
    private static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        switch decoding {
        case .dataCorrupted(let context):
            let reason = (context.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
            return reason ?? "The file is not valid JSON"
        case .keyNotFound(let key, let context):
            return "\(path(context.codingPath)) has no \"\(key.stringValue)\""
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "\(path(context.codingPath)) has the wrong type"
        @unknown default:
            return decoding.localizedDescription
        }
    }

    /// `commands[2]` for the third command, so the user knows which entry to look at.
    private static func path(_ codingPath: [CodingKey]) -> String {
        let parts = codingPath.map { key in key.intValue.map { "[\($0)]" } ?? ".\(key.stringValue)" }
        let joined = parts.joined()
        return joined.hasPrefix(".") ? String(joined.dropFirst()) : (joined.isEmpty ? "The file" : joined)
    }

    /// Writes the commands to the file and takes them as the current ones.
    func save(_ commands: [CustomCommand]) throws {
        guard loadError == nil else { throw SaveError.fileUnreadable }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil,
           !FileManager.default.fileExists(atPath: url.path) { throw SaveError.linkedFileMissing }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = CustomCommand.encodeFile(commands, onto: contents())
        // Through a link to the file it points to: an atomic write would put a file in its place.
        try data.write(to: url.resolvingSymlinksInPath(), options: .atomic)
        lastRead = data
        self.commands = commands
    }

    /// Changes the commands as they are on disk now, so an edit made there a moment ago is built
    /// on rather than written over.
    func update(_ change: ([CustomCommand]) -> [CustomCommand]) throws {
        reloadIfChanged()
        try save(change(commands))
    }

    /// Reloads whenever the file changes on disk, until the store goes away.
    func startWatching() {
        guard !isWatching else { return }
        isWatching = true
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        watchFolder()
        watchFile()
        reloadIfChanged()
    }

    deinit {
        folderWatcher?.cancel()
        fileWatcher?.cancel()
    }

    private var isWatching = false
    /// Sees the file replaced, the way most editors save.
    private var folderWatcher: DispatchSourceFileSystemObject?
    /// Sees the file written into, which leaves its folder as it was. Follows a link to the file.
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?
    /// The bytes last seen, so a change elsewhere in the folder, or the save Settings just made,
    /// does not read the file again for nothing.
    private var lastRead: Data?

    private func watchFolder() {
        let folder = url.deletingLastPathComponent()
        folderWatcher?.cancel()
        folderWatcher = watch(folder, for: [.write, .delete, .rename]) { [weak self] events in
            guard let self else { return }
            if !events.isDisjoint(with: [.delete, .rename]) { self.watchFolder() }
            self.fileMayHaveChanged()
        }
        guard folderWatcher == nil else { return }
        // Gone, perhaps on its way to being put back. Not made here: whoever is putting it back
        // may need the place empty.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.folderWatcher == nil else { return }
            self.watchFolder()
            if self.folderWatcher != nil { self.fileMayHaveChanged() }
        }
    }

    private var isAwaitingLinkedFile = false

    private func watchFile() {
        fileWatcher?.cancel()
        fileWatcher = watch(url, for: [.write, .extend, .delete, .rename]) { [weak self] _ in
            self?.fileMayHaveChanged()
        }
        // A link to a file that is gone. Its return shows neither here nor in the folder.
        guard fileWatcher == nil, !isAwaitingLinkedFile,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil else { return }
        isAwaitingLinkedFile = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.isAwaitingLinkedFile = false
            guard self.fileWatcher == nil else { return }
            self.watchFile()
            if self.fileWatcher != nil { self.fileMayHaveChanged() }
        }
    }

    private func watch(_ target: URL, for events: DispatchSource.FileSystemEvent,
                       handler: @escaping (DispatchSource.FileSystemEvent) -> Void) -> DispatchSourceFileSystemObject? {
        let descriptor = open(target.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler { [unowned source] in handler(source.data) }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    /// Reads the file once it has been still for a moment: written in place it is empty, then half
    /// there, before it is whole.
    private func fileMayHaveChanged() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // The file may be another one by now.
            self.watchFile()
            self.reloadIfChanged()
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func contents() -> Data? {
        try? Data(contentsOf: url)
    }

    private func reloadIfChanged() {
        guard contents() != lastRead else { return }
        reload()
    }
}
