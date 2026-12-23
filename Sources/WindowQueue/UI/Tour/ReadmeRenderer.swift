import AppKit

/// The keys of each feature in the README as SVG keycaps. Uses the default settings, not the user's,
/// so the pictures match a fresh install. The animations are drawn by Scripts/readme-pictures/draw.py.
/// Run as `WindowQueue --render readme <dir>`, or everything with Scripts/make-readme-assets.sh.
enum ReadmeRenderer {
    /// One picture of keys: a row per shortcut, the keys on the left and what they do on the right.
    struct Keys {
        struct Row {
            /// Keys held together; several groups are alternatives, shown with a slash between.
            let groups: [[String]]
            let text: String
        }
        let name: String
        let rows: [Row]
    }

    static var prefs: Preferences {
        var prefs = Preferences()
        prefs.superModifier = .option
        prefs.bindings = Preferences.defaultBindings(superMask: SuperModifier.option.carbonMask)
        return prefs
    }

    /// In the order of the README.
    static var keys: [Keys] {
        let prefs = self.prefs
        func caps(_ action: HotkeyAction) -> [String] {
            let combo = prefs.combo(for: action)
            return combo.modifierSymbols.map(String.init) + [KeyCombo.keyName(for: combo.keyCode)]
        }
        typealias Row = Keys.Row
        let superKey = prefs.superModifier.symbol
        return [
            Keys(name: "queue", rows: [
                Row(groups: [caps(.cyclePrevious), caps(.cycleNext)], text: "Previous / next window"),
                Row(groups: [caps(.moveLeft), caps(.moveRight)], text: "Move the window earlier / later"),
            ]),
            Keys(name: "tiling", rows: [
                Row(groups: [["⇧", "]"]], text: "While aiming: aim at windows"),
                Row(groups: [["→"]], text: "Go to the layouts"),
                Row(groups: [["↩"]], text: "Tile"),
                Row(groups: [caps(.moveLeft), caps(.moveRight)], text: "Move a window; the tiles follow"),
            ]),
            Keys(name: "shortcuts", rows: [
                Row(groups: [[superKey, superKey]], text: "Double tap to open Raycast, Spotlight or Alfred"),
                Row(groups: [[superKey, "↩"]], text: "A command of your own, such as a new terminal"),
            ]),
            Keys(name: "aiming", rows: [
                Row(groups: [[superKey]], text: "Tap on its own to start aiming"),
                Row(groups: [["["], ["]"]], text: "Move the aim"),
                Row(groups: [["⇧", "]"]], text: "Aim at more windows"),
                Row(groups: [["↩"]], text: "Focus the aimed window"),
                Row(groups: [[caps(.closeWindow).last ?? ""]], text: "Close every aimed window"),
            ]),
            Keys(name: "workspaces", rows: [
                Row(groups: [caps(.space1) + ["…9"]], text: "Go to workspace 1–9"),
                Row(groups: [caps(.moveToSpace1) + ["…9"]], text: "Take the window there"),
                Row(groups: [caps(.goToEmptySpace)], text: "Go to an empty workspace"),
            ]),
            Keys(name: "groups", rows: [
                Row(groups: [[superKey]], text: "Tap on its own to start aiming"),
                Row(groups: [["⇧", "]"]], text: "Aim at more windows"),
                Row(groups: [["G"]], text: "Group them"),
                Row(groups: [caps(.toggleGroupLock)], text: "Lock cycling to the group"),
            ]),
        ]
    }

    static func render(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for keys in keys {
            try? svg(keys).write(to: directory.appendingPathComponent("keys-\(keys.name).svg"), atomically: true, encoding: .utf8)
        }
    }

    /// Small keycaps, one per key, and what the keys do beside them. The text is a mid grey that
    /// reads on GitHub's light and dark pages alike.
    static func svg(_ keys: Keys) -> String {
        let cap: CGFloat = 26, gap: CGFloat = 4, rowHeight: CGFloat = 34, pad: CGFloat = 2
        let capFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        let textFont = NSFont.systemFont(ofSize: 14)
        func width(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        func capWidth(_ key: String) -> CGFloat {
            key.hasPrefix("…") ? width(key, capFont) : max(cap, width(key.count > 1 ? key.lowercased() : key, capFont) + 14)
        }
        func rowWidth(_ row: Keys.Row) -> CGFloat {
            let slash = width("/", capFont) + 2 * gap
            return row.groups.map { group in group.map(capWidth).reduce(0, +) + gap * CGFloat(group.count - 1) }
                .reduce(0, +) + slash * CGFloat(row.groups.count - 1)
        }
        let keysWidth = keys.rows.map(rowWidth).max() ?? 0
        let textX = pad + keysWidth + 14
        let textWidth = keys.rows.map { width($0.text, textFont) }.max() ?? 0
        let total = (textX + textWidth + pad).rounded(.up)
        let height = (CGFloat(keys.rows.count) * rowHeight + 2 * pad).rounded(.up)

        var body = ""
        for (r, row) in keys.rows.enumerated() {
            let top = pad + CGFloat(r) * rowHeight + (rowHeight - cap) / 2
            let baseline = top + cap / 2 + 4.5
            var x = pad
            for (g, group) in row.groups.enumerated() {
                if g > 0 {
                    let w = width("/", capFont)
                    body += "<text x='\(x + gap + w / 2)' y='\(baseline)' font-size='13' fill='#8b949e' text-anchor='middle'>/</text>"
                    x += w + 2 * gap
                }
                for key in group {
                    let w = capWidth(key)
                    if key.hasPrefix("…") {
                        body += "<text x='\(x + w / 2)' y='\(baseline)' font-size='13' fill='#8b949e' text-anchor='middle'>\(escape(key))</text>"
                    } else {
                        let label = key.count > 1 ? key.lowercased() : key
                        body += "<rect x='\(x)' y='\(top + 2)' width='\(w)' height='\(cap - 2)' rx='6' fill='#b9bdc4'/>"
                        body += "<rect x='\(x)' y='\(top)' width='\(w)' height='\(cap - 2.5)' rx='6' fill='url(#cap)' stroke='#c4c8ce'/>"
                        body += "<text x='\(x + w / 2)' y='\(baseline - 1)' font-size='13' font-weight='500' fill='#24292f' text-anchor='middle'>\(escape(label))</text>"
                    }
                    x += w + gap
                }
                x -= gap
            }
            body += "<text x='\(textX)' y='\(baseline)' font-size='14' fill='#8b949e'>\(escape(row.text))</text>"
        }
        let family = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', 'Segoe UI Symbol', 'Helvetica Neue', Arial, sans-serif"
        return """
        <svg xmlns='http://www.w3.org/2000/svg' width='\(Int(total))' height='\(Int(height))' viewBox='0 0 \(Int(total)) \(Int(height))' font-family="\(family)">
        <defs><linearGradient id='cap' x1='0' y1='0' x2='0' y2='1'><stop offset='0' stop-color='#ffffff'/><stop offset='1' stop-color='#eef0f3'/></linearGradient></defs>
        \(body)
        </svg>

        """
    }
}
