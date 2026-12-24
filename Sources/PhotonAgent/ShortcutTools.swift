import Foundation
import PhotonCore

/// Edit ▸ Keyboard Shortcuts… from the command line and MCP: the same sets and rules as the dialog
/// (PhotonCore's PSShortcutEditor). A running Photon takes the change up at once.
///
///     photon-cli shortcuts --search layer
///     photon-cli shortcuts set "Layer ▸ Flatten Image" ctrl+cmd+f
///     photon-cli shortcuts set "Brush Tool" p --replace
///     photon-cli shortcuts save "My Keys"
enum ShortcutTools {
    static let actions = ["list", "sets", "set", "add", "remove", "default", "use", "save", "delete", "reset", "summarize"]

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_shortcuts", command: "shortcuts",
             summary: """
             Compose's keyboard shortcuts, as Edit ▸ Keyboard Shortcuts… changes them (Photos' stay as they are). \
             list (default): the commands and tools with their keys; sets: Photon Defaults and the user's; set: give a command this key in place of the ones it has; \
             add: one more key; remove: one key, or all; default: Photon's own keys for it; use: a set; save: the keys as they are now, as the user's set; delete: a set, to the Trash; \
             reset: the set's own keys again; summarize: an HTML list. A key that's in use is reported and nothing changes, unless `replace` is on. \
             Menu keys have ⌘ in them or are function keys; a tool has one letter, which only its own group may share.
             """,
             properties: [
                "action": prop("string", "list (default), sets, set, add, remove, default, use, save, delete, reset or summarize.", ["enum": .array(actions.map { .string($0) })]),
                "command": prop("string", "The command or tool: its id from list (layer.flatten, tool:brush), its name (Flatten Image, Brush Tool) or its place (Layer ▸ Flatten Image). use, save, delete: the set."),
                "key": prop("string", "The key: shift+cmd+n, ⇧⌘N, F5; for a tool a letter."),
                "replace": prop("boolean", "set, add, default: take the key from the command that has it. save: write over another set of that name."),
                "name": prop("string", "use, save, delete: the set (save: the one in use when left out)."),
                "search": prop("string", "list: only commands, menus or keys with this in them."),
                "all": prop("boolean", "list: also the commands without a key."),
                "out": prop("string", "summarize: the HTML file to write."),
             ],
             required: [], positionals: ["action", "command", "key"], aliases: ["file": "out"], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.optString("action")?.lowercased() ?? "list"
        var e = PSShortcutEditor()
        do {
            switch action {
            case "list": return try list(e, a)
            case "sets": break
            case "set", "add":
                let c = try command(a), text = try a.string("key")
                guard let key = PSKeyCombo(parsing: text) else {
                    throw AgentError.badArgument("“\(text)” isn't a key. Write it like shift+cmd+n, ⇧⌘N or F5; a tool's is a letter.")
                }
                if action == "set", e.map.keys(c.id) != [key] { try e.remove(from: c.id) }
                return try accept(e.propose(key, for: c.id), &e, a)
            case "default": return try accept(e.proposeDefault(for: command(a).id), &e, a)
            case "remove":
                let c = try command(a)
                var key: PSKeyCombo?
                if let text = try a.optString("key") {
                    guard let k = PSKeyCombo(parsing: text), e.map.keys(c.id).contains(k) else {
                        let has = e.map.keys(c.id).map(\.symbol).joined(separator: ", ")
                        throw AgentError.badArgument("\(c.place) doesn't have \(text). \(has.isEmpty ? "It has no key." : "It has \(has).")")
                    }
                    key = k
                }
                try e.remove(key, from: c.id)
                try e.commit()
                return ToolOutput(["set": .string(e.title), "shortcut": json(c, e.map)])
            case "use": try e.use(try set(a))
            case "reset": e.reset()
            case "save":
                let name = try optSet(a) ?? e.setName
                if !(try on(a, "replace")), name.caseInsensitiveCompare(e.setName) != .orderedSame,
                   let there = e.sets.keys.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                    throw AgentError.badArgument("There's already a set called “\(there)”. Choose another name, or add replace to write over it.")
                }
                try e.save(as: name)
            case "delete": try e.delete(try set(a))
            case "summarize":
                let url = Operations.path(try a.string("out"))
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(PSShortcutSummary.html(e.map, set: e.title).utf8).write(to: url, options: .atomic)
                return ToolOutput(["set": .string(e.title), "file": .string(url.path)])
            default: throw AgentError.badArgument("action is \(actions.dropLast().joined(separator: ", ")) or \(actions.last!), not “\(action)”.")
            }
            if e.hasChanges { try e.commit() }
            return ToolOutput(["set": .string(e.setName), "modified": .bool(e.isModified), "sets": .array(e.names.map { .string($0) })])
        } catch let p as PSShortcutProblem { throw AgentError.badArgument(p.message) }
    }

    /// Applies what was asked, or says who has the key.
    private static func accept(_ p: PSShortcutEditor.Proposal, _ e: inout PSShortcutEditor, _ a: Arguments) throws -> ToolOutput {
        if !p.conflicts.isEmpty, !(try on(a, "replace")) {
            let uses = p.conflicts.map { "\($0.key.symbol) is already in use by \($0.command.place)" }.joined(separator: "; ")
            throw AgentError.badArgument("\(uses). Nothing was changed: choose another key, or add replace to take it from there.")
        }
        e.accept(p)
        try e.commit()
        return ToolOutput(["set": .string(e.title), "shortcut": json(p.command, e.map),
                           "removed_from": .array(p.conflicts.map { ["key": .string($0.key.symbol), "command": .string($0.command.place), "id": .string($0.command.id)] })])
    }

    private static func json(_ c: PSCommand, _ m: PSKeymap) -> JSON {
        var o: [String: JSON] = ["id": .string(c.id), "command": .string(c.place), "keys": .array(m.keys(c.id).map { .string($0.symbol) })]
        if m.keys(c.id) != c.defaults { o["default"] = .array(c.defaults.map { .string($0.symbol) }) }
        return .object(o)
    }

    private static func list(_ e: PSShortcutEditor, _ a: Arguments) throws -> ToolOutput {
        let q = (try a.optString("search") ?? a.optString("command"))?.lowercased(), every = try a.has("all") ? a.bool("all") : q != nil
        let hits = PSCommandTable.all.filter { c in
            let keys = e.map.keys(c.id)
            guard every || !keys.isEmpty || keys != c.defaults else { return false }
            return q.map { q in c.place.lowercased().contains(q) || c.id.lowercased().contains(q) || keys.contains { $0.symbol.lowercased().contains(q) } } ?? true
        }
        return ToolOutput(["set": .string(e.setName), "modified": .bool(e.isModified), "shortcuts": .array(hits.map { json($0, e.map) })])
    }

    private static func on(_ a: Arguments, _ k: String) throws -> Bool { a.has(k) ? try a.bool(k) : false }
    private static func optSet(_ a: Arguments) throws -> String? { try a.optString("name") ?? a.optString("command") }
    private static func set(_ a: Arguments) throws -> String { try optSet(a) ?? a.string("name") }

    /// By id, by place ("Layer ▸ Flatten Image", "Layer > Flatten Image") or by name.
    private static func command(_ a: Arguments) throws -> PSCommand {
        let text = try a.string("command")
        if let c = PSCommandTable.command(text) { return c }
        func plain(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: ">", with: "▸").replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
                .components(separatedBy: "▸").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ▸ ")
        }
        let q = plain(text)
        var hits = PSCommandTable.all.filter { plain($0.place) == q }
        if hits.isEmpty { hits = PSCommandTable.all.filter { plain($0.title) == q || $0.tool != nil && plain($0.title) == q + " tool" } }
        if hits.count == 1 { return hits[0] }
        if hits.isEmpty {
            if let x = PSShortcutTable.fixed.first(where: { $0.id == text || plain($0.title) == q }) { throw AgentError.badArgument("The keys of “\(x.title)” can't be changed.") }
            throw AgentError.notFound("There's no command “\(text)”. shortcuts list --search finds them.")
        }
        throw AgentError.badArgument("“\(text)” is several commands: \(hits.map { "\($0.place) (\($0.id))" }.joined(separator: ", ")). Say which by its id.")
    }
}
