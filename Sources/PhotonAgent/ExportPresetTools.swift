import Foundation
import PhotonCore

/// The Export dialog's presets from the command line and MCP; `export --preset` uses them.
///
///     photon-cli export-presets
///     photon-cli export-presets save "Maple MLS" --from "MLS and Portals (2048 px)" --set '{"naming":{"pattern":"{text}-{seq:2}","text":"Maple","start":1}}'
///     photon-cli export ~/shoot --preset "MLS and Portals (2048 px)" --preset "Print, Full Size"
enum ExportPresetTools {
    /// Swapped by the tests.
    nonisolated(unsafe) static var store = ExportPresetStore()

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "show", "save", "rename", "remove", "import", "export"]

    static let all: [Tool] = [
        Tool(name: "photon_export_presets", command: "export-presets",
             summary: """
             The Export dialog's presets (Lightroom Classic's): Photon's own for property listings and social media, and the user's. \
             list (default); show one with all its settings; save a new one, or change one of the user's, from another preset and `set`; rename; remove; import from or export to a .photonexport file. Use them with export's `preset`.
             """,
             properties: [
                "action": prop("string", "list (default), show, save, rename, remove, import or export.", ["enum": .array(actions.map { .string($0) })]),
                "name": prop("string", "The preset."), "to": prop("string", "rename: the new name."),
                "from": prop("string", "save: start from this preset's settings (default: the preset itself when it's there, else plain JPEG)."),
                "set": prop("object", "save: settings to change, as show lists them under options: {\"quality\": 85, \"resize\": \"longEdge\", \"resizeValue\": 2048}."),
                "folder": prop("string", "save: always export to this folder. photos: a folder beside the photos (default)."),
                "subfolder": prop("string", "save: the folder inside it, Exports/MLS say."),
                "file": prop("string", "import: the file to read. export: the file to write."),
             ],
             required: [], positionals: ["action", "name"], aliases: [:], run: run),
    ]

    static func named(_ names: [String]) throws -> [ExportPreset] {
        var out: [ExportPreset] = []
        for n in names {
            let p = try preset(n)
            guard !out.contains(where: { $0.id == p.id }) else { throw AgentError.badArgument("“\(p.name)” is there twice.") }
            out.append(p)
        }
        return out
    }

    private static func preset(_ name: String) throws -> ExportPreset {
        guard let p = store.named(name) else {
            throw AgentError.notFound("There's no export preset “\(name)”. There are: \((ExportPreset.builtIns + store.list()).map { "“\($0.name)”" }.joined(separator: ", ")).")
        }
        return p
    }

    private static func mine(_ name: String) throws -> ExportPreset {
        let p = try preset(name)
        guard !p.isBuiltIn else { throw AgentError.badArgument("“\(p.name)” is one of Photon's own and stays as it is. Save a new one from it.") }
        return p
    }

    private static func json(_ p: ExportPreset, full: Bool) throws -> JSON {
        var o: [String: JSON] = ["name": .string(p.name), "builtIn": .bool(p.isBuiltIn)]
        let d = p.destination
        o["folder"] = .string(d.base == .photos ? "photos" : d.base == .folder ? d.path : "asked for each time")
        o["subfolder"] = .string(d.subfolder)
        if full { o["options"] = try full_(p.options) } else {
            o["format"] = .string(p.options.format.rawValue)
            let s = p.options
            o["size"] = .string(s.resize == .original ? "original" : s.resize == .megapixels ? "\(s.megapixels) MP" : s.resize == .percentage ? "\(s.percentage)%"
                                : [.widthHeight, .dimensions].contains(s.resize) ? "\(s.resizeValue)x\(s.resizeHeight) px" : "\(s.resize.rawValue) \(s.resizeValue) px")
        }
        return .object(o)
    }

    /// The settings with the ones that are off named too, so `set` can turn them on.
    private static func full_(_ o: ExportOptions) throws -> JSON {
        var j = try JSON(encoding: o).object ?? [:]
        for k in Mirror(reflecting: o).children.compactMap(\.label) where j[k] == nil { j[k] = .null }
        return .object(j)
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.optString("action")?.lowercased() ?? "list"
        func file() throws -> URL { Operations.path(try a.string("file")) }
        do {
            switch action {
            case "list": return ToolOutput(["presets": .array(try (ExportPreset.builtIns + store.list()).map { try json($0, full: false) })])
            case "show": return ToolOutput(try json(try preset(try a.string("name")), full: true))
            case "save":
                let name = try a.string("name"), had = store.named(name)
                if let had, had.isBuiltIn { _ = try mine(name) }
                var p = try a.optString("from").map(preset) ?? had ?? ExportPreset(name: name, options: ExportOptions(), destination: ExportDestination())
                p.id = had?.id ?? UUID()
                p.name = had?.name ?? name
                if let s = a.raw["set"], !s.isNull {
                    let patch = try s.string.map(JSON.parse) ?? s
                    guard patch.object != nil else { throw AgentError.badArgument("“set” is an object of settings.") }
                    let whole = try full_(p.options)
                    for k in (patch.object ?? [:]).keys where whole[k] == nil { throw AgentError.badArgument("There's no export setting “\(k)”. They are: \((whole.object ?? [:]).keys.sorted().joined(separator: ", ")).") }
                    let merged = whole.merging(patch)
                    p.options = try merged.decode(ExportOptions.self)
                    // a value it couldn't take is said, not dropped
                    let kept = try full_(p.options)
                    for (k, v) in patch.object ?? [:] where kept[k] != merged[k] { throw AgentError.badArgument("“\(k)” can't be \(v.serialized()).") }
                    if let why = p.options.naming?.problem { throw AgentError.badArgument(why) }
                }
                if let f = try a.optString("folder") { p.destination = f == "photos" ? ExportDestination(.photos, subfolder: p.destination.subfolder) : ExportDestination(.folder, path: Operations.path(f).path, subfolder: a.has("subfolder") ? "" : p.destination.base == .folder ? p.destination.subfolder : "") }
                if let s = try a.optString("subfolder") { p.destination.subfolder = s }
                return ToolOutput(try json(try store.save(p), full: true))
            case "rename":
                var p = try mine(try a.string("name"))
                p.name = try a.string("to")
                return ToolOutput(try json(try store.save(p), full: false))
            case "remove":
                let p = try mine(try a.string("name"))
                try store.delete(p.id)
                return ToolOutput(["removed": .string(p.name)])
            case "import": return ToolOutput(try json(try store.add(from: try file()), full: true))
            case "export":
                let p = try preset(try a.string("name"))
                var u = try file()
                if u.pathExtension.isEmpty { u.appendPathExtension(ExportPresetStore.fileExtension) }
                guard !FileManager.default.fileExists(atPath: u.path) else { throw AgentError.badArgument("\(u.lastPathComponent) is there already. Choose another name.") }
                try store.export(p, to: u)
                return ToolOutput(["name": .string(p.name), "file": .string(u.path)])
            default: throw AgentError.badArgument("The action is \(actions.joined(separator: ", ")), not “\(action)”.")
            }
        } catch let e as ExportPresetStore.StoreError { throw AgentError.badArgument(e.localizedDescription) }
    }
}
