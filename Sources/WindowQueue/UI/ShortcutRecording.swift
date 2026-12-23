import Combine

/// Whether a shortcut is being recorded somewhere. WindowQueue's own shortcuts let go of their
/// keys meanwhile: otherwise recording one that is already in use would run it instead.
final class ShortcutRecording: ObservableObject {
    static let shared = ShortcutRecording()

    @Published var isActive = false
}
