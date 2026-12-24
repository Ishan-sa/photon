import Foundation

/// Edit ▸ Keyboard Shortcuts ▸ Summarize…: a set's keys as a page to read or print.
public enum PSShortcutSummary {
    /// "New…  ⌘N" for every command; the ones changed from Photon's defaults are marked.
    public static func html(_ map: PSKeymap, set: String) -> String {
        var out = """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(escape(set)): Photon keyboard shortcuts</title>
        <style>
        body { font: 13px/1.45 -apple-system, "Helvetica Neue", sans-serif; margin: 32px auto; max-width: 760px; padding: 0 16px; color: #1d1d1f; background: #fff; }
        h1 { font-size: 22px; margin: 0 0 4px; } h2 { font-size: 16px; margin: 28px 0 6px; }
        table { width: 100%; border-collapse: collapse; } tr { break-inside: avoid; }
        th { text-align: left; font-weight: 600; color: #6e6e73; } td, th { padding: 3px 8px; border-bottom: 1px solid #e5e5ea; vertical-align: top; }
        td:last-child, th:last-child { width: 38%; } .sub { padding-left: 24px; } .group td { font-weight: 600; padding-top: 10px; } .changed { font-weight: 600; } p { color: #6e6e73; margin: 0; }
        </style>
        </head>
        <body>
        <h1>\(escape(set))</h1>
        <p>Compose's keyboard shortcuts. Bold keys differ from \(PSShortcutStore.defaultName).</p>

        """
        for area in PSCommand.Area.allCases {
            let all = PSCommandTable.commands(area)
            var tops: [String] = []
            for c in all where !tops.contains(c.path[0]) { tops.append(c.path[0]) }
            for t in tops {
                out += table(t, head: "Command")
                var sub: [String] = []
                for c in all where c.path[0] == t {
                    let inner = Array(c.path.dropFirst())
                    if inner != sub, !inner.isEmpty { out += "<tr class=\"group\"><td colspan=\"2\">\(escape(inner.joined(separator: " ▸ ")))</td></tr>\n" }
                    sub = inner
                    let keys = map.keys(c.id).map(\.symbol).joined(separator: ", ")
                    let changed = map.keys(c.id) != c.defaults
                    out += "<tr><td\(inner.isEmpty ? "" : " class=\"sub\"")>\(escape(c.title))</td><td\(changed ? " class=\"changed\"" : "")>\(keys.isEmpty ? (changed ? "none" : "") : escape(keys))</td></tr>\n"
                }
                out += "</table>\n"
            }
        }
        out += table("Keys and Gestures That Stay", head: "Action")
        for x in PSShortcutTable.fixed { out += "<tr><td>\(escape(x.title))</td><td>\(escape(x.keysText))</td></tr>\n" }
        return out + "</table>\n</body>\n</html>\n"
    }

    private static func table(_ title: String, head: String) -> String {
        "<h2>\(escape(title))</h2>\n<table>\n<tr><th>\(head)</th><th>Shortcut</th></tr>\n"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}

extension PSShortcutTable {
    /// The rows whose keys can't be changed: gestures, ⌥ keys, digits and the like.
    public static let fixed: [PSShortcut] = {
        let split = ["paint.size", "paint.hardness"]                      // one command a key in PSCommandTable
        return all.filter { !PSCommandTable.isEditable($0.id) && $0.context != "tools" && !split.contains($0.id) }
    }()
}

extension PSShortcut {
    /// Mouse gestures show their row's text; keys their symbols (runs of digits as "1–0").
    public var keysText: String { combos.isEmpty || combos.count >= 8 ? row : combos.map(\.symbol).joined(separator: "  ") }
}
