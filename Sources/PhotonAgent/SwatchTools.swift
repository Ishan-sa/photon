import Foundation
import PhotonCore

/// Window ▸ Swatches from the command line and MCP: the same swatches and groups as the panel.
///
///     photon-cli swatches
///     photon-cli swatches add "Brand Blue" --color "#1463ff" --group Client
///     photon-cli swatches import ~/Desktop/client.ase
///     photon-cli swatches export ~/Desktop/client.aco --group Client
enum SwatchTools {
    static let actions = ["list", "add", "rename", "move", "delete", "new-group", "import", "export", "append-defaults"]

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_swatches", command: "swatches",
             summary: """
             Compose's Swatches panel: named colours in groups. list (default): all of them, or one group's; add: a colour, in a group (made if it isn't there) or in none; \
             rename: a swatch, or with only a group the group; move: a swatch to another group (no group: out of them), before another swatch if named; delete: a swatch, or with only a group the group and what's in it; \
             new-group: an empty one; import: an .aco or .ase file, its loose swatches in a group named after it; export: every swatch, or a group's, to .aco (no groups) or .ase; append-defaults: Photon's own set again. \
             RGB in files is sRGB. CMYK and Lab swatches stay CMYK and Lab, in and out; gray ones come in as RGB.
             """,
             properties: [
                "action": prop("string", "list (default), add, rename, move, delete, new-group, import, export or append-defaults.", ["enum": .array(actions.map { .string($0) })]),
                "name": prop("string", "The swatch (its name, any case, or its id from list); import, export: the file."),
                "color": prop("string", "add: #rrggbb, white or black (sRGB), cmyk(c/m/y/k) in percent, or lab(L/a/b)."),
                "group": prop("string", "The group: where a swatch goes or is; alone with rename and delete, the group itself; export and list: only this one."),
                "to": prop("string", "rename: the new name."),
                "before": prop("string", "move: the swatch it goes in front of."),
             ],
             required: [], positionals: ["action", "name"], aliases: ["file": "name", "colour": "color"], run: run),
    ]

    @Sendable static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.optString("action")?.lowercased() ?? "list", library = SwatchLibrary.shared
        let name = try trimmed(a, "name"), group = try trimmed(a, "group")
        func need(_ v: String?, _ what: String) throws -> String {
            guard let v else { throw AgentError.badArgument("\(action) needs \(what).") }
            return v
        }
        switch action {
        case "list": return json(library.sheet, try group.map { try find(group: $0, library.sheet).id })
        case "add":
            let c = try DocOperations.color(try need(try trimmed(a, "color"), "the color: #rrggbb")), n = try need(name, "a name")
            let s = Swatch(n, c)
            try library.change { x in x.add(s, to: try group.map { try find(group: $0, &x) }) }
            return result(["added": swatch(s)])
        case "new-group":
            let n = try need(group ?? name, "a name")
            try library.change { x in
                if x.groups.contains(where: { same($0.name, n) }) { throw AgentError.badArgument("There's already a group “\(n)”.") }
                x.groups.append(SwatchGroup(n))
            }
            return result(["group": .string(n)])
        case "rename":
            let to = try need(try trimmed(a, "to"), "“to”: the new name")
            let was = try library.change { x in
                let i = try item(name, group, x)
                x.rename(i.id, to: to)
                return i.name
            }
            return result(["renamed": .string(was), "to": .string(to)])
        case "delete":
            let was = try library.change { x in
                let i = try item(name, group, x)
                x.remove(i.id)
                return i.name
            }
            return result(["deleted": .string(was)])
        case "move":
            let n = try need(name, "the swatch"), before = try trimmed(a, "before")
            try library.change { x in
                let s = try find(swatch: n, in: nil, x)
                if let before { x.move(s.id, before: try find(swatch: before, in: group, x).id) } else { x.move(s.id, before: try group.map { try find(group: $0, &x) }) }
            }
            return result(["moved": .string(n)])
        case "append-defaults":
            try library.change { $0.append(.standard, name: "Swatches") }
            return result([:])
        case "import":
            let url = Operations.path(try need(name, "the file: .aco or .ase"))
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No file at \(url.path).") }
            let s = try library.importFile(url)
            return result(["imported": .number(Double(s.all.count)), "file": .string(url.path)])
        case "export":
            let url = Operations.path(try need(name, "the file to write: .aco or .ase"))
            guard let f = SwatchFile.Format(rawValue: url.pathExtension.lowercased()) else { throw AgentError.badArgument("Name the file .aco (Color Swatch) or .ase (Swatch Exchange).") }
            let sheet = library.sheet, s = try group.map { SwatchSheet(groups: [try find(group: $0, sheet)]) } ?? sheet
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try SwatchFile.write(s, to: url, as: f)
            return ToolOutput(["exported": .number(Double(s.all.count)), "file": .string(url.path), "format": .string(f.rawValue)])
        default: throw AgentError.badArgument("action is \(actions.dropLast().joined(separator: ", ")) or \(actions.last!), not “\(action)”.")
        }
    }

    private static func trimmed(_ a: Arguments, _ k: String) throws -> String? {
        let s = try a.optString(k)?.trimmingCharacters(in: .whitespaces)
        return s?.isEmpty == false ? s : nil
    }
    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    // MARK: Finding

    private static func find(group n: String, _ x: SwatchSheet) throws -> SwatchGroup {
        if let g = x.groups.first(where: { $0.id.uuidString == n }) ?? x.groups.first(where: { same($0.name, n) }) { return g }
        throw AgentError.notFound("No group “\(n)”. There are: \(x.groups.map(\.name).joined(separator: ", ")).")
    }
    /// The group, made when it isn't there.
    private static func find(group n: String, _ x: inout SwatchSheet) throws -> UUID {
        if let g = try? find(group: n, x) { return g.id }
        let g = SwatchGroup(n)
        x.groups.append(g)
        return g.id
    }

    private static func find(swatch n: String, in group: String?, _ x: SwatchSheet) throws -> Swatch {
        let all = try group.map { try find(group: $0, x).swatches } ?? x.all
        if let s = all.first(where: { $0.id.uuidString == n }) { return s }
        let hits = all.filter { same($0.name, n) }
        if hits.count == 1 { return hits[0] }
        if hits.isEmpty { throw AgentError.notFound("No swatch “\(n)”\(group.map { " in “\($0)”" } ?? "").") }
        throw AgentError.badArgument("\(hits.count) swatches are called “\(n)”: name the group, or use the id from list (\(hits.map(\.id.uuidString).joined(separator: ", "))).")
    }

    /// What rename and delete act on: the swatch, or the group when no swatch is named.
    private static func item(_ name: String?, _ group: String?, _ x: SwatchSheet) throws -> (id: UUID, name: String) {
        if let name { let s = try find(swatch: name, in: group, x); return (s.id, s.name) }
        guard let group else { throw AgentError.badArgument("Name the swatch, or the group.") }
        let g = try find(group: group, x)
        return (g.id, g.name)
    }

    // MARK: Answers

    private static func swatch(_ s: Swatch) -> JSON {
        var o: [String: JSON] = ["name": .string(s.name), "color": .string(DocOperations.hex(s.color)), "id": .string(s.id.uuidString)]
        // its own numbers, written as `color` takes them
        func n(_ v: Double) -> String { let r = (v * 100).rounded() / 100; return r == r.rounded() ? String(Int(r)) : String(r) }
        if let l = s.color.ink?.lab { o["lab"] = .string("lab(" + [l.l, l.a, l.b].map(n).joined(separator: "/") + ")") }
        else if let i = s.color.ink { o["cmyk"] = .string("cmyk(" + i.values.map { n($0 * 100) }.joined(separator: "/") + ")") }
        return .object(o)
    }

    private static func json(_ x: SwatchSheet, _ only: UUID? = nil) -> ToolOutput {
        var o: [String: JSON] = ["groups": .array(x.groups.filter { only == nil || $0.id == only }.map {
            ["name": .string($0.name), "swatches": .array($0.swatches.map(swatch))]
        })]
        if only == nil { o["ungrouped"] = .array(x.loose.map(swatch)) }
        return ToolOutput(.object(o))
    }

    /// A change, and what there is now: the groups with how many are in each.
    private static func result(_ o: [String: JSON]) -> ToolOutput {
        let x = SwatchLibrary.shared.sheet
        return ToolOutput(.object(o.merging(["groups": .array(x.groups.map { ["name": .string($0.name), "count": .number(Double($0.swatches.count))] }),
                                             "ungrouped": .number(Double(x.loose.count))]) { y, _ in y }))
    }
}
