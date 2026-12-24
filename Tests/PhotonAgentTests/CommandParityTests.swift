import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

/// docs/cli-parity.md against the app's code: every titled command of the app has a tool, or a
/// reason for having none.
@Suite struct CommandParityTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    // MARK: The document

    struct Row { var commands: [String]; var tools: [String]; var note: String; var mode: String; var line: Int }

    static func rows() throws -> [Row] {
        var out: [Row] = [], mode = ""
        let text = try String(contentsOf: root.appendingPathComponent("docs/cli-parity.md"), encoding: .utf8)
        for (n, l) in text.components(separatedBy: "\n").enumerated() {
            if l.hasPrefix("## ") { mode = String(l.dropFirst(3)); continue }
            guard l.hasPrefix("| "), !l.hasPrefix("| App |"), !l.hasPrefix("| ---") else { continue }
            let cells = l.components(separatedBy: "|").dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 3 else { Issue.record("docs/cli-parity.md line \(n + 1) has \(cells.count) columns, not 3"); continue }
            let tools = cells[1].components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
            out.append(Row(commands: cells[0].components(separatedBy: " · ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "` ")) },
                           tools: tools, note: cells[2], mode: mode, line: n + 1))
        }
        return out
    }

    // MARK: The app's code

    static func sources() throws -> [(name: String, mode: String, text: String)] {
        let dir = root.appendingPathComponent("Sources/Photon")
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        var out: [(String, String, String)] = []
        while let u = e?.nextObject() as? URL {
            let n = u.lastPathComponent
            guard n.hasSuffix(".swift"), !n.contains("Harness"), !n.hasPrefix("Perf") else { continue }      // the test rig's own
            out.append((n, u.path.contains("/Photoshop/") ? "Compose" : "Photos", try String(contentsOf: u, encoding: .utf8)))
        }
        return out
    }

    /// The titles in the first argument of each `Button(…)` and `.action(…)`: its string literals,
    /// with `%` for what's interpolated and without the key shown after two spaces.
    static func titles(_ text: String) -> [String] {
        var out: [String] = []
        let c = Array(text)
        for call in ["Button(", ".action("] {
            let k = Array(call)
            var i = 0
            while i + k.count <= c.count {
                guard c[i] == k[0], Array(c[i..<(i + k.count)]) == k, call != "Button(" || i == 0 || !(c[i - 1].isLetter || c[i - 1].isNumber || c[i - 1] == "_") else { i += 1; continue }
                i += k.count
                out += literals(c, from: i)
            }
        }
        return out.compactMap { t in
            let s = (t.components(separatedBy: "  (").first ?? t).trimmingCharacters(in: .whitespaces)
            return s.contains(where: { $0.isLetter || $0.isNumber }) ? s : nil
        }
    }

    /// The string literals from `start` to the end of that argument.
    private static func literals(_ c: [Character], from start: Int) -> [String] {
        var out: [String] = [], depth = 0, i = start
        while i < c.count {
            switch c[i] {
            case "\"":
                var s = ""
                i += 1
                while i < c.count, c[i] != "\"" {
                    if c[i] == "\\", i + 1 < c.count {
                        if c[i + 1] == "(" {
                            var d = 1
                            i += 2
                            while i < c.count, d > 0 { if c[i] == "(" { d += 1 } else if c[i] == ")" { d -= 1 }; i += 1 }
                            s += "%"
                        } else { s.append(c[i + 1]); i += 2 }
                        continue
                    }
                    s.append(c[i])
                    i += 1
                }
                out.append(s)
            case "(", "[", "{": depth += 1
            case ")", "]", "}":
                if depth == 0 { return out }
                depth -= 1
            case ",": if depth == 0 { return out }
            default: break
            }
            i += 1
        }
        return out
    }

    static func matches(_ pattern: String, _ text: String) -> [String] {
        let r = try! NSRegularExpression(pattern: pattern)
        return r.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in Range(m.range(at: 1), in: text).map { String(text[$0]) } }
    }

    /// Compose's commands by id: the shortcut table's actions, and the canvas and slice menus'.
    static func ids(_ files: [(name: String, mode: String, text: String)]) -> [String] {
        files.filter { ["PSShortcutActions.swift", "CanvasContextMenu.swift", "ArtboardCanvasOverlay.swift"].contains($0.name) }.flatMap { f in
            matches(#"case ((?:"[a-zA-Z]+\.\w+"(?:, )?)+)"#, f.text).flatMap { matches(#""([^"]+)""#, $0) } + matches(#""(transform\.\w+)": \."#, f.text)
        }
    }

    /// The titles of the menu commands without a key in Photoshop, which the menus take from
    /// PSCommandTable. The lists' own (adjustments, filters, styles…) are in `listsReachTheTools`.
    static func menuTitles() -> [String] {
        let lists = Set(Adjustment.Kind.allCases.map { "adjustmentLayer.\($0.rawValue)" } + SmartFilterKind.allCases.map { "filter.\($0.rawValue)" }
            + LayerStyleKind.allCases.map { "style.\($0.rawValue)" } + LayerRasterize.Kind.allCases.map { "rasterize.\($0.rawValue)" }
            + TextAntiAlias.allCases.map { "type.aa.\($0.rawValue)" })
        return PSCommandTable.menus.filter { PSShortcutTable.entry($0.id) == nil && !lists.contains($0.id) }.map(\.title)
    }

    static func tools(_ files: [(name: String, mode: String, text: String)]) throws -> [String] {
        let t = try #require(files.first { $0.name == "PSTool.swift" }?.text)
        let start = try #require(t.range(of: "enum PSTool")), end = try #require(t.range(of: "var ", range: start.upperBound..<t.endIndex))
        return matches(#"(?m)^\s*case ([a-zA-Z, ]+)"#, String(t[start.upperBound..<end.lowerBound]))
            .flatMap { $0.components(separatedBy: ",") }.map { "tool:" + $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: Tests

    @Test func everyAppCommandHasAToolOrAReason() throws {
        let files = try Self.sources(), rows = try Self.rows()
        #expect(files.count > 100 && rows.count > 80)
        var app: [String: [String: String]] = ["Compose": [:], "Photos": [:]]            // command → a file it's in
        for f in files { for t in Self.titles(f.text) { app[f.mode]?[t] = f.name } }
        for i in Self.ids(files) { app["Compose"]?[i] = "Compose's command ids" }
        for t in Self.menuTitles() { app["Compose"]?[t] = "PSCommandTable.swift" }
        for t in try Self.tools(files) { app["Compose"]?[t] = "PSTool.swift" }
        #expect(app["Compose"]!.count > 300 && app["Photos"]!.count > 200)               // the scan still finds them
        for (mode, commands) in app {
            let listed = Set(rows.filter { $0.mode == mode }.flatMap(\.commands))
            for (c, file) in commands.sorted(by: { $0.key < $1.key }) where !listed.contains(c) {
                Issue.record("“\(c)” (\(file), \(mode)) isn't in docs/cli-parity.md. Give it a tool in Sources/PhotonAgent and a row there, or a row under Left out with the reason.")
            }
            for c in listed.sorted() where commands[c] == nil {
                Issue.record("docs/cli-parity.md lists “\(c)” under \(mode), and the app has no such command (renamed or gone?).")
            }
        }
    }

    @Test func everyToolNamedExistsAndEveryGapHasAReason() throws {
        for r in try Self.rows() {
            for t in r.tools { #expect(Tools.named(t) != nil, "docs/cli-parity.md line \(r.line): there's no tool \(t)") }
            if r.tools.isEmpty { #expect(r.note.count > 10, "docs/cli-parity.md line \(r.line): say why there's no tool") }
        }
    }

    /// What the app offers from lists (adjustments, filters, styles, blend modes) is in the tools too.
    @Test func listsReachTheTools() async throws {
        _ = Sandbox.ready
        let kinds = try await Sandbox.call("list_layer_kinds", [:]).serialized()
        for k in Adjustment.Kind.allCases where k != .retouch { #expect(kinds.contains("\"\(k.rawValue)\""), "\(k.label)") }
        let filter = try #require(Tools.named("photon_doc_filter")).summary
        for k in SmartFilterKind.allCases { #expect(filter.contains(k.cliName), "\(k.label)") }
        let style = try #require(Tools.named("photon_doc_style")).summary
        for k in LayerStyleKind.allCases { #expect(style.contains(k.cliName), "\(k.label)") }
        let set = try #require(Tools.named("photon_doc_set")).summary
        for b in BlendMode.allCases { #expect(set.contains(b.rawValue), "\(b.label)") }
    }

    /// Every Develop slider's setting can be set with set_settings.
    @Test func slidersAreSettings() throws {
        let tree = try Operations.filled(try JSON(encoding: EditSettings()))
        // shown the other way round from what's stored: set_settings has the stored one, and its help says so
        let stored = ["transform.verticalSlider": "transform.vertical"]
        #expect(try #require(Tools.named("set_settings")).inputSchema.serialized().contains("transform.vertical is the panel's Vertical with the sign turned round"))
        var seen = 0
        for f in try Self.sources() where f.mode == "Photos" {
            for shown in Self.matches(#"SliderRow\([^\n]*?key: \\\.([a-zA-Z.]+)"#, f.text) {
                seen += 1
                let path = stored[shown] ?? shown
                #expect(Operations.value(tree, at: path.components(separatedBy: ".")) != nil, "\(path) (\(f.name)) isn't a setting set_settings reaches")
            }
        }
        #expect(seen > 10)
    }
}
