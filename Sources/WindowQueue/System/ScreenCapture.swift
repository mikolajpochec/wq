import AppKit
import Combine
import ScreenCaptureKit

/// Recording a window and taking a picture of one.
///
/// Pictures go through `screencapture -l`, which is what macOS itself uses for ⌘⇧4 Space, so the
/// files land where the user's own screenshots land. Recordings have no such tool — `screencapture
/// -v` only does whole displays or rectangles — so they run a ScreenCaptureKit stream filtered to
/// the one window, which keeps other windows, the desktop and the strip out of the video.
final class ScreenCapture: NSObject, ObservableObject, SCStreamDelegate {
    static let shared = ScreenCapture()

    /// A recording is running, which the strip shows in place of the workspace number.
    @Published private(set) var isRecording = false

    private var stream: SCStream?
    private var output: AnyObject?
    private var recordingURL: URL?
    /// Between asking for a recording and it running or failing: a second press must not start
    /// another one beside it, whose stream nothing would ever stop.
    private var isStarting = false

    private override init() {}

    // MARK: - Recording

    /// Starts recording this one window, or stops the recording already running.
    /// - Parameter completion: on the main queue, what happened, for the popup to say; `url` is nil
    ///   when a recording could not be started.
    func toggleRecording(_ window: ManagedWindow?, completion: @escaping (_ started: Bool, _ url: URL?) -> Void) {
        if isRecording {
            let url = recordingURL
            stopRecording { completion(false, url) }
            return
        }
        // Pressed again while the first press is still starting it: that one goes on and has its say.
        guard !isStarting else { return }
        guard let window else { return completion(false, nil) }
        guard #available(macOS 15.0, *) else {
            Diagnostics.note("recording a window needs macOS 15")
            return completion(false, nil)
        }
        let url = destination(name: name(for: window), extension: "mov")
        isStarting = true
        // Not only on-screen windows: the window may sit on another workspace, and a
        // desktop-independent filter records it all the same.
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self else { return }
                let completion = { (started: Bool, url: URL?) in
                    self.isStarting = false
                    completion(started, url)
                }
                guard let target = content?.windows.first(where: { $0.windowID == window.id }) else {
                    Diagnostics.note("recording: window \(window.id) not shareable \(error?.localizedDescription ?? "")")
                    return completion(false, nil)
                }
                self.startRecording(target, to: url, completion: completion)
            }
        }
    }

    @available(macOS 15.0, *)
    private func startRecording(_ window: SCWindow, to url: URL,
                                completion: @escaping (_ started: Bool, _ url: URL?) -> Void) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(2, Int(filter.contentRect.width * scale))
        configuration.height = max(2, Int(filter.contentRect.height * scale))
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.showsCursor = true
        configuration.ignoreShadowsSingleWindow = true

        let recordingConfiguration = SCRecordingOutputConfiguration()
        recordingConfiguration.outputURL = url
        recordingConfiguration.outputFileType = .mov
        let recording = SCRecordingOutput(configuration: recordingConfiguration, delegate: RecordingDelegate.shared)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addRecordingOutput(recording)
        } catch {
            Diagnostics.note("recording failed to start: \(error.localizedDescription)")
            return completion(false, nil)
        }
        self.stream = stream
        output = recording
        recordingURL = url
        stream.startCapture { [weak self] error in
            DispatchQueue.main.async {
                // Gone already when the window closed or the file could not be made meanwhile.
                guard let self, error == nil, self.stream === stream else {
                    Diagnostics.note("recording failed to start: \(error?.localizedDescription ?? "it ended at once")")
                    if self?.stream === stream { self?.reset() }
                    return completion(false, nil)
                }
                self.isRecording = true
                Diagnostics.note("recording window \(window.windowID) to \(url.path)")
                completion(true, url)
            }
        }
    }

    /// A recording ended by itself, with what there is of the file and why.
    var onEnded: ((_ url: URL?, _ reason: String) -> Void)?

    private func endedByItself(_ reason: String) {
        // One that never got going is reported by the start instead.
        let url = isRecording ? recordingURL : nil
        let wasRecording = isRecording
        reset()
        if wasRecording { onEnded?(url, reason) }
    }

    /// The stopped recording whose file is still being written. The stream has to stay around for
    /// that as well.
    private var finishing: (stream: SCStream, output: AnyObject)?

    /// A recording is running, or the file of one is not complete yet.
    var isUnfinished: Bool { isRecording || finishing != nil }

    fileprivate func outputFinished(_ output: AnyObject) {
        if finishing?.output === output { finishing = nil }
    }

    /// Ends the capture and waits for the file to be finished, two seconds at most.
    /// - Parameter completion: not called when the recording is being stopped already.
    func stopRecording(_ completion: @escaping () -> Void = {}) {
        guard let stream, let output else {
            reset()
            return completion()
        }
        guard finishing?.output !== output else { return }
        finishing = (stream, output)
        let isFinished = { [weak self] in self?.finishing?.output !== output }
        stream.stopCapture { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return completion() }
                // The next one cannot have started before this.
                if self.stream === stream { self.reset() }
                Diagnostics.note("recording stopped\(error.map { ": \($0.localizedDescription)" } ?? "")")
                if error != nil { self.outputFinished(output) }
                // The file is written out a little after the capture stops.
                Settling.wait(upTo: 2, until: isFinished) {
                    self.outputFinished(output)
                    completion()
                }
            }
        }
    }

    /// The file could not be written (a full disk, say): the stream goes on without it, showing a
    /// recording that is not one.
    fileprivate func outputFailed(_ failed: AnyObject, _ error: Error) {
        guard output === failed else { return }
        stream?.stopCapture { _ in }
        endedByItself(error.localizedDescription)
    }

    private func reset() {
        stream = nil
        output = nil
        isRecording = false
    }

    /// The stream ends by itself when the window goes away.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            Diagnostics.note("recording ended: \(error.localizedDescription)")
            self.endedByItself(error.localizedDescription)
        }
    }

    // MARK: - Screenshots

    /// Takes a picture of the window on its own — nothing around or over it.
    /// - Parameter completion: on the main queue, the file written, or nil when there is none.
    func screenshot(_ window: ManagedWindow, completion: @escaping (URL?) -> Void) {
        let url = destination(name: name(for: window), extension: "png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -l picks the window by id, -o leaves the drop shadow out, -x keeps it silent.
        process.arguments = ["-l\(window.id)", "-o", "-x", url.path]
        // Not waited for on the main thread: a large window takes a moment, and the strip and
        // every shortcut would stand still for it.
        process.terminationHandler = { process in
            let written = process.terminationStatus == 0 && FileManager.default.fileExists(atPath: url.path)
            if !written { Diagnostics.note("screenshot of \(window.id) produced nothing") }
            DispatchQueue.main.async { completion(written ? url : nil) }
        }
        do {
            try process.run()
        } catch {
            Diagnostics.note("screenshot failed: \(error.localizedDescription)")
            completion(nil)
        }
    }

    // MARK: - Files

    /// Where the user's own screenshots go, which is the Desktop unless they have moved it.
    private var directory: URL {
        let defaults = UserDefaults(suiteName: "com.apple.screencapture")
        if let path = defaults?.string(forKey: "location"), !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }

    private func destination(name: String, extension ext: String) -> URL {
        let stamp = Self.stampFormatter.string(from: Date())
        var url = directory.appendingPathComponent("\(name) \(stamp).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(name) \(stamp) (\(counter)).\(ext)")
            counter += 1
        }
        return url
    }

    private func name(for window: ManagedWindow) -> String {
        Self.fileName(title: window.displayTitle, appName: window.appName)
    }

    /// The window's own name, cut down to something that can be a file name.
    static func fileName(title: String, appName: String) -> String {
        let title = title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A file whose name starts with a dot is hidden from Finder.
        let visible = String(title.drop { $0 == "." || $0 == " " })
        let base = visible.isEmpty ? appName : visible
        return String(base.prefix(60))
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter
    }()
}

@available(macOS 15.0, *)
private final class RecordingDelegate: NSObject, SCRecordingOutputDelegate {
    static let shared = RecordingDelegate()

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Diagnostics.note("recording output started")
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Diagnostics.note("recording output finished")
        DispatchQueue.main.async { ScreenCapture.shared.outputFinished(recordingOutput) }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Diagnostics.note("recording output failed: \(error.localizedDescription)")
        DispatchQueue.main.async { ScreenCapture.shared.outputFailed(recordingOutput, error) }
    }
}
