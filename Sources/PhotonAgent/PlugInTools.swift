import Foundation
import PhotonCore

/// Filter ▸ Plug-ins… for agents: Photon's own plug-ins, a folder with a `plugin.json` and a filter or a `.cube` table.
///
///     photon-cli plugins                                   what's installed, and which are on
///     photon-cli plugins check ~/Desktop/duotone           reads and compiles one that isn't installed
///     photon-cli plugins install ~/Desktop/duotone --on    installs it (or a newer version) and turns it on
///     photon-cli plugins off com.example.duotone
///     photon-cli doc filter poster.photon Photo add com.example.duotone amount=60
enum PlugInTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_plugins", command: "plugins",
             summary: """
             Filter ▸ Plug-ins…: Photon's own plug-ins, which appear under Filter and run as Smart Filters (photon_doc_filter add <identifier>). A plug-in is a folder with a plugin.json (format 1, identifier, name, version, kind filter or lut, file, reach, parameters) and the one file it names: a filter in a small, checked part of Metal, or a .cube table. Photon runs it itself, so it can't read files or use the network. \
             list (default): what is installed, whether it's on, and why one can't be used. check: reads and compiles a folder without installing it. install: copies a folder in, or updates the one with the same identifier; it is off unless `on` is given. on, off: turns one on (it's compiled first) or off. remove: deletes Photon's copy; documents that use it keep its last result. \
             list also gives imageUnits (Core Image plug-ins in the Image Units folders of /Library/Graphics and ~/Library/Graphics) and photoshopPlugIns (which Photon can't run, with why). An Image Unit is another maker's program: nothing of it is loaded until `on <its identifier>`, which runs its code in a process without files or network.
             """,
             properties: [
                "action": prop("string", "What to do.", ["enum": ["list", "check", "install", "on", "off", "remove"]]),
                "plugin": prop("string", "check, install: the plug-in's folder. on, off, remove: its identifier, or its name; on and off also take an Image Unit's."),
                "on": prop("boolean", "install: turn it on too."),
                "older": prop("boolean", "install: also when a newer version is installed."),
             ], required: [], positionals: ["action", "plugin"], aliases: [:], run: run),
    ]

    static func describe(_ p: PlugInLibrary.Installed) -> JSON {
        var o: [String: JSON] = ["identifier": .string(p.id), "on": .bool(p.enabled)]
        if let m = p.manifest { o.merge(manifest(m)) { a, _ in a } }
        if let why = p.problem { o["problem"] = .string(why) }
        if p.changed { o["changed"] = .string("Its files have changed since it was turned on, so it's off.") }
        return .object(o)
    }

    static func describe(_ u: PlugInLibrary.FoundUnit) -> JSON {
        var o: [String: JSON] = ["identifier": .string(u.id), "name": .string(u.unit.name), "version": .string(u.unit.version), "path": .string(u.unit.url.path), "on": .bool(u.enabled), "classes": .array(u.unit.filters.map { .string($0) })]
        if u.enabled { o["filters"] = .array(u.filters.map { .object(manifest($0)) }) }
        if !u.left.isEmpty { o["left"] = .array(u.left.map { .string($0) }) }
        if let why = u.unit.problem { o["problem"] = .string(why) }
        if u.changed { o["changed"] = .string("Its files have changed since it was turned on, so it's off.") }
        return .object(o)
    }

    static func manifest(_ m: PlugInManifest) -> [String: JSON] {
        var o: [String: JSON] = ["identifier": .string(m.identifier), "name": .string(m.name), "version": .string(m.version), "kind": .string(m.kind.rawValue)]
        for (k, v) in [("author", m.author), ("license", m.license), ("description", m.description)] { if let v { o[k] = .string(v) } }
        o["settings"] = .array(m.settings.map { p in
            var s: [String: JSON] = ["key": .string(p.key), "label": .string(p.label), "default": .string(p.param.format(p.defaultValue))]
            if let c = p.choices { s["choices"] = .array(c.map { .string($0) }) } else if p.toggle != true { s["min"] = .number(p.min); s["max"] = .number(p.max) }
            if let u = p.unit { s["unit"] = .string(u) }
            return .object(s)
        })
        return o
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = (try a.optString("action") ?? "list").lowercased(), lib = PlugInLibrary.current
        func which() throws -> String {
            guard let s = try a.optString("plugin"), !s.isEmpty else { throw AgentError.badArgument("\(action) needs the plug-in.") }
            return s
        }
        do {
            switch action {
            case "list":
                lib.refresh()
                let ps = lib.photoshopPlugIns()
                return ToolOutput(["folder": .string(lib.folder.path), "plugins": .array(lib.installed().map(describe)),
                                   "imageUnits": .array(lib.units().map(describe)), "imageUnitFolders": .array(lib.unitFolders.map { .string($0.path) }),
                                   "photoshopPlugIns": .array(ps.map { ["name": .string($0.name), "path": .string($0.url.path), "why": .string($0.why)] })])
            case "check":
                let p = try PlugInLibrary.check(Operations.path(which()))
                var o = manifest(p.manifest)
                o["ok"] = true
                if let s = p.source { o["samples"] = .number(Double(s.samples)); o["work"] = .number(Double(s.work)) }
                return ToolOutput(.object(o))
            case "install":
                let r = try lib.install(from: Operations.path(which()), allowOlder: try a.bool("older"))
                let now = try a.bool("on") ? lib.enable(r.plugIn.id) : r.plugIn
                guard case .object(var o) = describe(now) else { return ToolOutput(.null) }
                if let old = r.replaced { o["replaced"] = JSON.string(old) }
                return ToolOutput(.object(o))
            case "on", "enable", "off", "disable":
                let on = action == "on" || action == "enable", w = try which()
                if (try? lib.named(w)) == nil || w.lowercased().hasPrefix("unit."), let u = try? lib.unit(named: w) { return ToolOutput(describe(on ? try lib.enable(unit: u.id) : try lib.disable(unit: u.id))) }
                return ToolOutput(describe(on ? try lib.enable(w) : try lib.disable(w)))
            case "remove": let p = try lib.remove(which()); return ToolOutput(["removed": .string(p.id), "name": .string(p.name)])
            default: throw AgentError.badArgument("“\(action)”: say list, check, install, on, off or remove.")
            }
        } catch let e as PlugInError { throw AgentError.badArgument(e.message) }
    }

    // MARK: In a document

    /// A plug-in's filter for `doc filter add`, by identifier or name; nil when it's none.
    static func filter(_ name: String, in d: PhotonDocument) throws -> SmartFilter? {
        let lib = PlugInLibrary.current
        guard let p = try? lib.named(name) else {
            // of an Image Unit that's off, so that nobody knows its filters yet
            if let u = lib.units().first(where: { name.lowercased().hasPrefix($0.id) }) { throw AgentError.badArgument("The Image Unit “\(u.unit.name)” is turned off. plugins on \(u.id) runs its program and turns it on.") }
            return nil
        }
        if let why = PlugInLibrary.refusal(for: d.canvas.colorSpace) { throw AgentError.badArgument(why) }
        guard let m = p.manifest else { throw AgentError.badArgument("“\(p.name)” can't be used: \(p.problem ?? "it can't be read.")") }
        guard p.enabled else { throw AgentError.badArgument("“\(p.name)” is turned off. Turn it on with plugins on \(p.id).") }
        if case .broken(let why) = lib.status(PlugInUse(m)) { throw AgentError.badArgument("“\(p.name)” can't run: \(why)") }
        return SmartFilter(plugIn: m)
    }

    /// `update=on`: the version that's installed now.
    static func updated(_ f: SmartFilter, _ pairs: [(String, String)]) throws -> (SmartFilter, [(String, String)]) {
        guard f.kind == .plugIn, let i = pairs.firstIndex(where: { $0.0 == "update" }) else { return (f, pairs) }
        var rest = pairs; let v = rest.remove(at: i).1
        guard try SmartFilterParams.bool(v) else { return (f, rest) }
        guard let id = f.plugIn?.identifier, let m = PlugInLibrary.current.find(id)?.manifest else { throw AgentError.badArgument(f.plugInNotice ?? "The plug-in isn't installed.") }
        return (f.updated(to: m), rest)
    }

    static func describe(_ f: SmartFilter) -> JSON {
        guard let u = f.plugIn else { return .null }
        var o: [String: JSON] = ["identifier": .string(u.identifier), "name": .string(u.name), "version": .string(u.version)]
        if let n = f.plugInNotice { o["cantRun"] = .string(n) } else { o["runs"] = true }
        return .object(o)
    }
}
