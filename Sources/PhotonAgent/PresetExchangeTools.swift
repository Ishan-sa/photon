import Foundation
import PhotonCore

/// Edit ▸ Presets, Edit ▸ Menus… and Edit ▸ Toolbar… from the command line and MCP: the libraries, sets
/// and rules of the dialogs. A running Photon takes changes to its menus and tool bar up at once.
///
///     photon-cli compose-presets export "All.photonpresets"
///     photon-cli compose-presets import "All.photonpresets"
///     photon-cli compose-presets add --tool dodge --name "Lift Shadows" --set size=300,opacity=6,range=shadows
///     photon-cli menus hide "Filter ▸ Pixelate"
///     photon-cli toolbar extras "Note Tool,Count Tool"
enum PresetExchangeTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }
    private static func actions(_ a: [String], _ what: String = "") -> JSON {
        prop("string", "\(a[0]) (default), \(a.dropFirst().dropLast().joined(separator: ", ")) or \(a.last!).\(what)", ["enum": .array(a.map { .string($0) })])
    }

    static let presetActions = ["list", "export", "import", "rename", "delete", "move", "options", "add"]
    static let menuActions = ["list", "sets", "hide", "show", "color", "use", "save", "delete", "reset", "load", "export"]
    static let barActions = ["list", "sets", "extras", "toolbar", "group", "clear", "widgets", "shortcuts", "use", "save", "delete", "reset", "load", "export"]
    private static let kinds = PresetKind.allCases.map(\.rawValue).joined(separator: ", ")

    static let all: [Tool] = [
        Tool(name: "photon_compose_presets", command: "compose-presets",
             summary: """
             Compose's preset libraries, as Edit ▸ Presets ▸ Preset Manager… and Export/Import Presets… work on them: \(kinds). \
             list (default); export: all of the user's, or the ones named, to one file (.photonpresets holds every kind; .abr, .grd, .ase and .aco one kind for Photoshop) or, for a path without an extension, a folder with a file for each kind; \
             import: from such a file or folder. Importing only adds: a preset that's there already is skipped, and one with the name of a different one is kept beside it as “Name 2”. \
             rename, delete and move change the user's own (Photon's stay). A tool preset is a tool with its options: options lists what `tool` has, add makes a preset of it, and list with `presets` shows theirs. Brushes and tool presets take their tips along, patterns their tiles, and styles, brushes, tool presets and actions the patterns they use.
             """,
             properties: [
                "action": actions(presetActions),
                "file": prop("string", "export, import: the file or folder."),
                "kind": prop(["string", "array"], "Only these kinds, comma-separated: \(kinds). rename, delete, move: the one kind."),
                "presets": prop(["string", "array"], "Only these presets, by name or by the id from list, comma-separated. rename, delete, move: the ones to change."),
                "to": prop("string", "rename: the new name. add: the preset's name (left out, the tool's name and a number)."),
                "tool": prop("string", "options, add: the tool, by name (Dodge Tool) or id (dodge)."),
                "set": prop(["array", "object", "string"], "add: its options as key=value strings, or an object {key: value}. brush, gradient and customShape take a preset's name; fill and stroke a colour or none. One that's left out stays as it is when the preset is picked.", ["items": ["type": "string"]]),
                "foreground": prop("string", "add: the foreground colour it brings (Include Color), for the tools that paint with it."),
                "background": prop("string", "add: the background colour it brings."),
                "before": prop("string", "move: the preset to put them in front of; left out, they go to the end."),
             ],
             required: [], positionals: ["action", "file"], aliases: ["type": "kind", "preset": "presets", "out": "file", "name": "to"], run: presets),
        Tool(name: "photon_menus", command: "menus",
             summary: """
             Which of Compose's menu commands show, and in which colour, as Edit ▸ Menus… sets it. \
             list (default): the hidden and coloured commands (all or search: every one); hide, show: a command, or everything in a menu or submenu; color: \(MenuColor.allCases.map(\.rawValue).joined(separator: ", ")) or none; \
             sets: Photon Defaults and the user's; use, save, delete (to the Trash): a set; reset: Photon Defaults; load, export: a set as a file. A hidden command keeps its shortcut.
             """,
             properties: [
                "action": actions(menuActions),
                "command": prop(["string", "array"], "The command by its id (edit.fill) or place (Edit ▸ Fill…), or a menu or submenu (Filter ▸ Pixelate). use, save, delete: the set. load, export: the file."),
                "color": prop("string", "color: the colour, or none.", ["enum": .array((MenuColor.allCases.map(\.rawValue) + ["none"]).map { .string($0) })]),
                "search": prop("string", "list: the commands with this in their place."),
                "all": prop("boolean", "list: every command."),
                "replace": prop("boolean", "save: write over another set of that name."),
             ],
             required: [], positionals: ["action", "command", "color"], aliases: ["name": "command", "file": "command"], run: menus),
        Tool(name: "photon_toolbar", command: "toolbar",
             summary: """
             Compose's tool bar, as Edit ▸ Toolbar… arranges it. list (default): its groups, the Extra Tools (behind the bar's “…”), the widgets and the sets; \
             extras: put tools away; toolbar: bring them back; both keep tools in their groups, or start a new one in front of `before`'s; group: put tools into the group `with` is in, before `before` if given, or without `with` in one of their own; \
             clear: every tool to Extra Tools; widgets: the ones to show (\(ToolBarWidget.allCases.map(\.rawValue).joined(separator: ", ")) or none); shortcuts: whether Extra Tools answer to their letters (on or off); \
             use, save, delete (to the Trash): a set; reset: Photon Defaults; load, export: a set as a file.
             """,
             properties: [
                "action": actions(barActions),
                "tools": prop(["string", "array"], "The tools, by name (Note Tool) or id (note), comma-separated. widgets: the widgets. shortcuts: on or off. use, save, delete: the set. load, export: the file."),
                "with": prop("string", "group: a tool of the group they go into."),
                "before": prop("string", "extras, toolbar, group: the tool they go in front of."),
                "replace": prop("boolean", "save: write over another set of that name."),
             ],
             required: [], positionals: ["action", "tools"], aliases: ["name": "tools", "file": "tools"], run: toolbar),
    ]

    private static func action(_ a: Arguments, _ all: [String]) throws -> String {
        let x = try a.optString("action")?.lowercased() ?? all[0]
        guard all.contains(x) else { throw AgentError.badArgument("action is \(all.dropLast().joined(separator: ", ")) or \(all.last!), not “\(x)”.") }
        return x
    }
    private static func words(_ a: Arguments, _ k: String) throws -> [String] {
        try a.strings(k).flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private static func one(_ a: Arguments, _ k: String) throws -> String {
        guard let s = try a.strings(k).first else { throw AgentError.badArgument("Missing “\(k)”.") }
        return s
    }
    private static func checked<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let p as PresetProblem { throw AgentError.badArgument(p.message) }
    }

    // MARK: Presets

    /// The presets the arguments name, by kind; nil: they name none.
    private static func picked(_ a: Arguments, _ kinds: [PresetKind], from s: (PresetKind) -> [PresetItem]) throws -> [PresetKind: [PresetItem]]? {
        let names = try words(a, "presets")
        guard !names.isEmpty else { return nil }
        var out: [PresetKind: [PresetItem]] = [:]
        let all = kinds.map { ($0, s($0)) }
        for n in names {
            var hits = all.flatMap { k, i in i.filter { $0.id == n }.map { (k, $0) } }
            if hits.isEmpty { hits = all.flatMap { k, i in i.filter { $0.name.caseInsensitiveCompare(n) == .orderedSame }.map { (k, $0) } } }
            guard let h = hits.first else { throw AgentError.notFound("There's no preset “\(n)”\(kinds.count == 1 ? " in \(kinds[0].label)" : ""). list shows them.") }
            guard hits.count == 1 else {
                throw AgentError.badArgument("“\(n)” is several presets: \(hits.prefix(6).map { "\($0.0.one) \($0.1.id)" }.joined(separator: ", ")). Say which by its id\(kinds.count > 1 ? " or give its kind" : "").")
            }
            out[h.0, default: []].append(h.1)
        }
        return out
    }

    private static func json(_ i: PresetItem) -> JSON {
        var o: [String: JSON] = ["name": .string(i.name), "id": .string(i.id)]
        if let g = i.group { o["group"] = .string(g) }
        if i.builtIn { o["built_in"] = true }
        return .object(o)
    }

    // MARK: Tool presets

    private static func value(_ v: PresetValue) -> JSON { (try? JSON(encoding: v)) ?? .null }

    /// A tool preset with its options.
    private static func whole(_ i: PresetItem) -> JSON {
        guard case .object(var o) = json(i), let p = (ToolPresetLibrary.shared.saved + ToolPreset.builtIn).first(where: { $0.id == i.id }) else { return json(i) }
        o["group"] = nil
        o["tool"] = .string(p.tool)
        o["options"] = .object(p.settings.mapValues(value))
        if let c = p.foreground { o["foreground"] = .string(DocOperations.hex(c)) }
        if let c = p.background { o["background"] = .string(DocOperations.hex(c)) }
        return .object(o)
    }

    private static func made(_ a: Arguments) throws -> ToolPreset {
        let t = try ToolBarLayout.tool(named: a.string("tool")), all = ToolSettings.of(t), name = ToolBarLayout.name(t)
        guard !all.isEmpty else { throw AgentError.badArgument("The \(name) has no options to keep.") }
        var given: [(String, JSON)] = []
        if case .object(let o)? = a.raw["set"] { given = o.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } } else {
            for w in try words(a, "set") {
                guard let eq = w.firstIndex(of: "=") else { throw AgentError.badArgument("“\(w)”: write key=value.") }
                given.append((w[..<eq].trimmingCharacters(in: .whitespaces), .string(w[w.index(after: eq)...].trimmingCharacters(in: .whitespaces))))
            }
        }
        var set: [String: PresetValue] = [:]
        for (k, v) in given {
            guard let s = all.first(where: { $0.key.lowercased() == k.lowercased() }) else { throw AgentError.badArgument("The \(name) has no “\(k)”. It has \(all.map(\.key).joined(separator: ", ")).") }
            let x = try read(v, for: s)
            guard let y = s.fitted(x), s.kind.isObject || y == x || y.text != nil else { throw AgentError.badArgument("\(s.key) is \(s.says), not \(v.string ?? v.serialized()).") }
            set[s.key] = y
            // a brush brings its own size along
            if s.key == "brush", let b: BrushSettings = y.decoded() {
                for (n, w) in [("size", Optional(b.tip.diameter)), ("hardness", b.tip.sample == nil ? b.tip.hardness * 100 : nil), ("spacing", b.tip.spacing.map { $0 * 100 })] {
                    if let w, let z = all.first(where: { $0.key == n }), !given.contains(where: { $0.0.lowercased() == n }) { set[n] = z.fitted(.number(w)) }
                }
            }
        }
        let fore = try a.optString("foreground").map(DocOperations.color), back = try a.optString("background").map(DocOperations.color)
        if fore != nil || back != nil, !ToolSettings.colored.contains(t) { throw AgentError.badArgument("The \(name) doesn't paint with the foreground colour.") }
        guard !set.isEmpty || fore != nil || back != nil else { throw AgentError.badArgument("add needs `set`: the options to keep, such as \(all[0].key)=…. options lists them.") }
        return ToolPreset(try a.optString("to") ?? ToolPreset.suggestedName(t, among: (ToolPresetLibrary.shared.saved + ToolPreset.builtIn).map(\.name)), tool: t, set, foreground: fore, background: back)
    }

    private static func read(_ v: JSON, for s: ToolSetting) throws -> PresetValue {
        guard let t = v.string else { return PresetValue(encoding: v) }
        switch s.kind {
        case .number: return Double(t).map { .number($0) } ?? .text(t)
        case .flag: return ["true", "on", "yes"].contains(t.lowercased()) ? .flag(true) : ["false", "off", "no"].contains(t.lowercased()) ? .flag(false) : .text(t)
        case .choice: return .text(t)
        case .object: break
        }
        if t.hasPrefix("{") || t.hasPrefix("["), let j = try? JSON.parse(t) { return PresetValue(encoding: j) }
        switch s.key {
        case "brush": return PresetValue(encoding: try BrushTools.find(brush: t, in: nil, BrushLibrary.shared.sheet).brush)
        case "gradient": return GradientChoice.named(t).map(ToolGradient.value) ?? .text(t)
        case "customShape":
            guard let c = CustomShapeLibrary.shared.find(t) else { throw AgentError.notFound("There's no custom shape “\(t)”.") }
            return .text(c.id)
        case "fill", "stroke": return t.lowercased() == "none" ? .null : PresetValue(encoding: FillContent(.solid(try DocOperations.color(t))))
        case "crop": return PresetLibraries.listed(.crops).crops.first { $0.name.caseInsensitiveCompare(t) == .orderedSame }.map { PresetValue(encoding: $0.spec) } ?? .text(t)
        default: return .text(t)
        }
    }

    // MARK: Presets

    private static func presets(_ a: Arguments) throws -> ToolOutput {
        let act = try action(a, presetActions)
        let named = try words(a, "kind").map { n in
            guard let k = PresetKind(named: n) else { throw AgentError.badArgument("“\(n)” isn't a kind of preset. They are \(kinds).") }
            return k
        }
        let which = named.isEmpty ? PresetKind.allCases : named
        return try checked {
            switch act {
            case "list":
                if a.has("file") {
                    let s = try PresetFile.read(Operations.path(try a.string("file")))
                    return ToolOutput(["presets": .object(Dictionary(uniqueKeysWithValues: which.filter { !s.items($0).isEmpty }.map { ($0.rawValue, .array(s.items($0).map(json))) })), "notes": .array(s.notes.map { .string($0) })])
                }
                let only = try picked(a, which) { PresetLibraries.items($0) }
                return ToolOutput(["presets": .object(Dictionary(uniqueKeysWithValues: which.filter { only == nil || only?[$0] != nil }.map { k in
                    (k.rawValue, .array((only?[k] ?? PresetLibraries.items(k)).map { k == .tools && only != nil ? whole($0) : json($0) }))
                }))])
            case "options":
                let t = try ToolBarLayout.tool(named: a.string("tool"))
                return ToolOutput(["tool": .string(ToolBarLayout.name(t)), "id": .string(t), "options": .array(ToolSettings.of(t).map { s in
                    var o: [String: JSON] = ["key": .string(s.key), "label": .string(s.label), "values": .string(s.says)]
                    if let d = s.standard, d != .null { o["default"] = value(d) }
                    return .object(o)
                }), "color": .bool(ToolSettings.colored.contains(t))])
            case "add":
                let p = try ToolPresetLibrary.shared.add(made(a))
                return ToolOutput(["preset": PresetLibraries.items(.tools).first { $0.id == p.id }.map(whole) ?? .null])
            case "export":
                let url = Operations.path(try a.string("file"))
                let choice = try picked(a, which) { PresetLibraries.items($0) }
                let ids = choice ?? Dictionary(uniqueKeysWithValues: which.map { ($0, PresetLibraries.items($0).filter { !$0.builtIn }) })
                let s = PresetLibraries.set(ids.mapValues { Set($0.map(\.id)) }.filter { !$0.value.isEmpty })
                guard !s.isEmpty else { throw AgentError.badArgument("There are no presets of the user's to export.") }
                var files = [url]
                var folder: ObjCBool = false
                if url.pathExtension.isEmpty || FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue { files = try PresetFile.write(s, toFolder: url) } else {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try PresetFile.write(s, to: url)
                }
                return ToolOutput(["files": .array(files.map { .string($0.path) }), "exported": .object(Dictionary(uniqueKeysWithValues: s.kinds.map { ($0.rawValue, .number(Double(s.items($0).count))) }))])
            case "import":
                var s = try PresetFile.read(Operations.path(try a.string("file")))
                let there = s
                if let c = try picked(a, which, from: { there.items($0) }) { s = s.picking(c.mapValues { Set($0.map(\.id)) }) } else if !named.isEmpty { s = s.only(named) }
                let r = try s.merge()
                return ToolOutput(["summary": .string(r.summary), "added": .number(Double(r.added)), "skipped": .number(Double(r.skipped)),
                                   "kinds": .object(Dictionary(uniqueKeysWithValues: r.lines.map { l in
                                       (l.kind.rawValue, ["added": .array(l.added.map { .string($0) }), "skipped": .array(l.skipped.map { .string($0) }),
                                                          "renamed": .array(l.renamed.map { ["from": .string($0.from), "to": .string($0.to)] })])
                                   })), "notes": .array(r.notes.map { .string($0) })])
            default:
                guard which.count == 1 else { throw AgentError.badArgument("\(act) needs `kind`: one of \(kinds).") }
                let k = which[0]
                guard let hits = try picked(a, which, from: { PresetLibraries.items($0) })?[k] else { throw AgentError.badArgument("\(act) needs `presets`: which ones.") }
                if let b = hits.first(where: \.builtIn) { throw AgentError.badArgument("“\(b.name)” is Photon's own and stays as it is.") }
                switch act {
                case "rename":
                    guard hits.count == 1 else { throw AgentError.badArgument("rename takes one preset.") }
                    try PresetLibraries.rename(k, hits[0].id, to: a.string("to"))
                case "delete": try PresetLibraries.delete(k, hits.map(\.id))
                default:
                    let before = try a.optString("before").map { n -> String in
                        let i = PresetLibraries.items(k).filter { !$0.builtIn }
                        guard let b = i.first(where: { $0.id == n }) ?? i.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { throw AgentError.notFound("There's no preset “\(n)” in \(k.label).") }
                        return b.id
                    }
                    try PresetLibraries.move(k, hits.map(\.id), before: before)
                }
                return ToolOutput(["presets": .object([k.rawValue: .array(PresetLibraries.items(k).filter { !$0.builtIn }.map(json))])])
            }
        }
    }

    // MARK: Sets

    /// use, save, delete, reset, load and export, for the menus' sets and the tool bar's. True: it was one.
    private static func sets<V>(_ act: String, _ e: inout NamedSetEditor<V>, _ a: Arguments, _ key: String) throws -> Bool {
        switch act {
        case "use": try e.use(one(a, key))
        case "delete": try e.delete(one(a, key))
        case "reset": e.restoreDefaults()
        case "load": try e.load(Operations.path(one(a, key)))
        case "save":
            let name = try a.strings(key).first ?? e.setName
            let replace = a.has("replace") ? try a.bool("replace") : false
            if !replace, name.caseInsensitiveCompare(e.setName) != .orderedSame, let there = e.sets.keys.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                throw AgentError.badArgument("There's already a set called “\(there)”. Choose another name, or add replace to write over it.")
            }
            try e.save(as: name)
        case "export":
            let url = Operations.path(try one(a, key))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try NamedSetStore<V>.data(e.value, name: e.isUserSet ? e.setName : url.deletingPathExtension().lastPathComponent).write(to: url, options: .atomic)
        default: return false
        }
        return true
    }
    private static func state<V>(_ e: NamedSetEditor<V>) -> [String: JSON] {
        ["set": .string(e.setName), "modified": .bool(e.isModified), "sets": .array(e.names.map { .string($0) })]
    }

    // MARK: Menus

    private static func menus(_ a: Arguments) throws -> ToolOutput {
        let act = try action(a, menuActions)
        return try checked {
            var e = NamedSetEditor(store: MenuLayout.store())
            if try sets(act, &e, a, "command") {
                if e.hasChanges { try e.commit() }
                return ToolOutput(.object(state(e)))
            }
            func json(_ c: PSCommand) -> JSON {
                var o: [String: JSON] = ["id": .string(c.id), "command": .string(c.place), "visible": .bool(!e.value.hidden.contains(c.id))]
                if let x = e.value.colors[c.id] { o["color"] = .string(x.rawValue) }
                return .object(o)
            }
            var out = state(e)
            switch act {
            case "sets": return ToolOutput(.object(out))
            case "list":
                let q = try a.optString("search")?.lowercased(), every = a.has("all") ? try a.bool("all") : q != nil
                let hits = PSCommandTable.commands(.menus).filter { c in
                    (every || e.value.hidden.contains(c.id) || e.value.colors[c.id] != nil) && q.map { c.place.lowercased().contains($0) || c.id.lowercased().contains($0) } ?? true
                }
                out["commands"] = .array(hits.map(json))
            default:
                let refs = try a.strings("command")
                guard !refs.isEmpty else { throw AgentError.badArgument("Missing “command”.") }
                let ids = try refs.flatMap { try MenuLayout.ids(named: $0) }
                if act == "color" {
                    let n = try a.string("color").lowercased(), c = MenuColor(rawValue: n == "grey" ? "gray" : n == "purple" ? "violet" : n)
                    guard c != nil || n == "none" else { throw AgentError.badArgument("“\(n)” isn't a menu colour. They are \(MenuColor.allCases.map(\.rawValue).joined(separator: ", ")) and none.") }
                    e.change { $0.color(c, ids) }
                } else { e.change { $0.show(act == "show", ids) } }
                if e.hasChanges { try e.commit() }
                out = state(e)
                out["commands"] = .array(ids.compactMap(PSCommandTable.command).map(json))
            }
            return ToolOutput(.object(out))
        }
    }

    // MARK: Tool bar

    private static func toolbar(_ a: Arguments) throws -> ToolOutput {
        let act = try action(a, barActions)
        return try checked {
            var e = NamedSetEditor(store: ToolBarLayout.store())
            if try !sets(act, &e, a, "tools") {
                let before = try a.optString("before").map(ToolBarLayout.tool(named:))
                switch act {
                case "extras", "toolbar", "group":
                    let t = try words(a, "tools").map(ToolBarLayout.tool(named:))
                    guard !t.isEmpty else { throw AgentError.badArgument("Missing “tools”.") }
                    let to: ToolBarLayout.List = act == "extras" ? .extras : .toolbar
                    if act == "group" {
                        let mate = try a.optString("with").map(ToolBarLayout.tool(named:))
                        if let mate {
                            guard !t.contains(mate) else { throw AgentError.badArgument("`with` is a tool that isn't being moved.") }
                            if let before, e.value.place(of: before)?.group != e.value.place(of: mate)?.group || e.value.isExtra(before) != e.value.isExtra(mate) { throw AgentError.badArgument("`before` isn't in the same group as `with`.") }
                            e.change { $0.move(t, intoGroupOf: mate, before: before) }
                        } else if let before { e.change { $0.move(t, to: $0.isExtra(before) ? .extras : .toolbar, before: before) } } else { e.change { $0.group(t) } }
                    } else if let before {
                        guard e.value.isExtra(before) == (to == .extras) else { throw AgentError.badArgument("\(ToolBarLayout.name(before)) isn't in the \(to.label).") }
                        e.change { $0.move(t, to: to, before: before) }
                    } else { e.change { $0.send(t, to: to) } }
                case "clear": e.change { $0.clear() }
                case "widgets":
                    let w = try words(a, "tools")
                    guard !w.isEmpty else { throw AgentError.badArgument("Name the widgets to show, or none.") }
                    let on: [ToolBarWidget] = try w == ["none"] ? [] : w.map { n in
                        guard let x = ToolBarWidget.allCases.first(where: { [$0.rawValue.lowercased(), $0.label.lowercased()].contains(n.lowercased()) }) else {
                            throw AgentError.badArgument("“\(n)” isn't a widget. They are \(ToolBarWidget.allCases.map(\.rawValue).joined(separator: ", ")).")
                        }
                        return x
                    }
                    e.change { $0.widgets = Set(on) }
                case "shortcuts":
                    let v = try one(a, "tools").lowercased()
                    guard ["on", "off"].contains(v) else { throw AgentError.badArgument("shortcuts is on or off.") }
                    e.change { $0.disablesExtraShortcuts = v == "off" }
                default: break
                }
            }
            if e.hasChanges { try e.commit() }
            func names(_ g: [[String]]) -> JSON { .array(g.map { .array($0.map { .string(ToolBarLayout.name($0)) }) }) }
            var out = state(e)
            out["toolbar"] = names(e.value.toolbar)
            out["extras"] = names(e.value.extras)
            out["widgets"] = .array(ToolBarWidget.allCases.filter(e.value.widgets.contains).map { .string($0.rawValue) })
            out["extra_shortcuts"] = .string(e.value.disablesExtraShortcuts ? "off" : "on")
            return ToolOutput(.object(out))
        }
    }
}
