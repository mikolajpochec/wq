import SwiftUI

/// The Bound keys part of Settings › Shortcuts: every window and app put on a key, open or not,
/// each with a button that takes it off.
struct QuickMarksSection: View {
    @ObservedObject var store: PreferencesStore
    @ObservedObject var marks = QuickMarkStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Bound keys").font(.headline).padding(.top, 12)
            Text("\(keys(.bindWindowKey)) then a key binds a window, \(keys(.bindAppKey)) an app; \(keys(.jumpToKey)) then the key goes there. To unbind one, remove it here, or press \(keys(.jumpToKey)), ⌫ and the key.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if marks.marks.isEmpty {
                Text("No keys bound yet.").foregroundStyle(.secondary)
            }
            ForEach(marks.marks.sorted { Self.name($0.key).localizedStandardCompare(Self.name($1.key)) == .orderedAscending }, id: \.key) { keyCode, mark in
                HStack {
                    Text(Self.name(keyCode))
                        .frame(width: 60, alignment: .leading)
                        .font(.system(.body, design: .monospaced))
                    Text(mark.title).lineLimit(1).truncationMode(.tail)
                    Text(mark.kind == .app ? "App" : mark.appName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer()
                    Button(role: .destructive) {
                        marks.unbind(keyCode: keyCode)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Unbind")
                }
            }
        }
    }

    private static func name(_ keyCode: Int) -> String { KeyCombo.keyName(for: UInt32(keyCode)) }

    private func keys(_ action: HotkeyAction) -> String {
        store.prefs.combo(for: action).displayString
    }
}
