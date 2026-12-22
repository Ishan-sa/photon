import Foundation
import PhotonCore

/// `doc comp` / photon_doc_layer_comp: Window ▸ Layer Comps, and File ▸ Export ▸ Layer Comps to
/// Files… and Layer Comps to PDF….
enum DocLayerCompTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "add", "apply", "next", "previous", "restore", "update", "set", "duplicate", "move", "delete", "export"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_layer_comp", command: "doc comp",
             summary: "Layer comps (Photoshop's Window ▸ Layer Comps): saved versions of a document's layers, for showing two or three looks of one picture. A comp keeps which layers show (visibility), where they are (position) and their blending and styles (appearance); not pixels, text or masks. action add: from the layers as they are. apply: put the layers as the comp has them (next / previous: the one after or before; restore: Last Document State, the layers as they were before a comp was applied). update: the comp takes the layers as they are now (parts: only those). set: its name, comment or parts. duplicate, move (to: place in the list, from 1), delete. list: every comp, the one shown, and missing layers. export: a file per comp into folder (format jpg, png, tif or psd), or one PDF with a page per comp (format pdf, folder: the PDF's path).",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "doc": DocTools.doc,
                "comp": prop(["string", "array"], "Which comp: its id, name or #n in the list (delete and export take several; export: default all).", ["items": ["type": "string"]]),
                "name": prop("string", "add, set, duplicate: the name (default Layer Comp N)."),
                "comment": prop("string", "add, set: a note about it."),
                "parts": prop(["array", "string"], "add, set: what it covers; update: what to take again: visibility, position, appearance (default all).",
                              ["items": ["type": "string", "enum": ["visibility", "position", "appearance"]]]),
                "to": prop("integer", "move: its new place in the list, from 1."),
                "folder": prop("string", "export: where the files go (format pdf: the PDF file)."), "existing": ExportArguments.existingProp,
                "format": prop("string", "export: jpg (default), png, tif, psd or pdf.", ["enum": ["jpg", "png", "tif", "psd", "pdf"]]),
                "quality": prop("number", "export: JPEG quality 0–100 (default 90)."),
                "prefix": prop("string", "export: how the files' names start (default the document's name)."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "comp"], aliases: ["comps": "comp"], run: run),
    ]

    static func parts(_ a: Arguments) throws -> LayerComp.Parts? {
        guard a.has("parts") else { return nil }
        var p: LayerComp.Parts = []
        for s in try a.strings("parts").flatMap({ $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }) {
            switch s.lowercased() {
            case "visibility": p.insert(.visibility)
            case "position": p.insert(.position)
            case "appearance": p.insert(.appearance)
            case "all": p = .all
            default: throw AgentError.badArgument("parts are visibility, position and appearance, not “\(s)”.")
            }
        }
        return p
    }

    static func resolve(_ doc: PhotonDocument, _ ref: String) throws -> LayerComp {
        let r = ref.trimmingCharacters(in: .whitespaces)
        if r.hasPrefix("#"), let n = Int(r.dropFirst()) {
            guard doc.comps.indices.contains(n - 1) else { throw AgentError.notFound("There's no layer comp \(r); the document has \(doc.comps.count).") }
            return doc.comps[n - 1]
        }
        if let id = UUID(uuidString: r), let c = doc.comp(id) { return c }
        let named = doc.comps.filter { $0.name == r }
        if named.count > 1 { throw AgentError.badArgument("\(named.count) layer comps are called “\(r)”; use an id or #n.") }
        guard let c = named.first else {
            throw AgentError.notFound("No layer comp “\(r)”. " + (doc.comps.isEmpty ? "The document has none (doc comp add)." : "It has: \(doc.comps.map(\.name).joined(separator: ", ")).") )
        }
        return c
    }

    static func describe(_ c: LayerComp, _ doc: PhotonDocument) -> JSON {
        var parts: [JSON] = []
        if c.visibility { parts.append("visibility") }
        if c.position { parts.append("position") }
        if c.appearance { parts.append("appearance") }
        var o: [String: JSON] = ["id": .string(c.id.uuidString), "name": .string(c.name), "parts": .array(parts), "shown": .bool(doc.currentComp == c.id)]
        if !c.comment.isEmpty { o["comment"] = .string(c.comment) }
        let gone = c.missing(in: doc)
        if gone > 0 { o["missingLayers"] = .number(Double(gone)) }
        return .object(o)
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        guard actions.contains(action) else { throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.") }
        var d = try DocOperations.open(a)
        func one() throws -> LayerComp {
            let refs = try a.strings("comp")
            guard refs.count == 1 else { throw AgentError.badArgument("\(action) needs one layer comp: its id, name or #n.") }
            return try resolve(d.doc, refs[0])
        }
        func index(_ c: LayerComp) -> Int { d.doc.comps.firstIndex { $0.id == c.id }! }
        func done(_ id: UUID? = nil, save: Bool = true) throws -> ToolOutput {
            if save { try DocOperations.save(d) }
            var o: [String: JSON] = ["comps": .array(d.doc.comps.map { describe($0, d.doc) }), "lastState": .bool(d.doc.lastState != nil)]
            if let c = d.doc.comp(id) { o["comp"] = describe(c, d.doc) }
            return try DocOperations.result(d, o)
        }
        switch action {
        case "list": return try done(save: false)
        case "add":
            let p = try parts(a) ?? .all
            return try done(d.doc.addComp(name: try a.optString("name"), comment: try a.optString("comment") ?? "", parts: p))
        case "apply":
            let c = try one()
            d.doc.applyComp(c.id)
            return try done(c.id)
        case "next", "previous":
            guard let id = d.doc.comp(after: d.doc.appliedComp, by: action == "next" ? 1 : -1) else { throw AgentError.badArgument("The document has no layer comps.") }
            d.doc.applyComp(id)
            return try done(id)
        case "restore":
            guard d.doc.restoreLastState() else { throw AgentError.badArgument("No layer comp has been applied over other changes, so there's no last document state.") }
            return try done()
        case "update":
            let c = try one(), p = try parts(a) ?? .all
            d.doc.updateComps([c.id], p)
            return try done(c.id)
        case "set":
            let c = try one(), i = index(c)
            guard a.has("name") || a.has("comment") || a.has("parts") else { throw AgentError.badArgument("set needs a name, comment or parts.") }
            if let n = try a.optString("name") {
                guard !n.trimmingCharacters(in: .whitespaces).isEmpty else { throw AgentError.badArgument("A layer comp needs a name.") }
                d.doc.comps[i].name = n
            }
            if let s = try a.optString("comment") { d.doc.comps[i].comment = s }
            if let p = try parts(a) { d.doc.comps[i].parts = p }
            return try done(c.id)
        case "duplicate":
            var c = try one()
            let i = index(c)
            c.id = UUID(); c.name = try a.optString("name") ?? c.name + " copy"
            d.doc.comps.insert(c, at: i + 1)
            return try done(c.id)
        case "move":
            let c = try one()
            guard let n = try a.optInt("to") else { throw AgentError.badArgument("move needs its new place, to.") }
            guard (1...d.doc.comps.count).contains(n) else { throw AgentError.badArgument("to is 1…\(d.doc.comps.count).") }
            d.doc.comps.insert(d.doc.comps.remove(at: index(c)), at: n - 1)
            return try done(c.id)
        case "delete":
            let refs = try a.strings("comp")
            guard !refs.isEmpty else { throw AgentError.badArgument("delete needs the layer comps to delete.") }
            let ids = Set(try refs.map { try resolve(d.doc, $0).id })
            d.doc.comps.removeAll { ids.contains($0.id) }
            return try done()
        default:
            return try export(a, d)
        }
    }

    private static func export(_ a: Arguments, _ d: DocOperations.Doc) throws -> ToolOutput {
        guard !d.doc.comps.isEmpty else { throw AgentError.badArgument("The document has no layer comps.") }
        let ids = try a.strings("comp").map { try resolve(d.doc, $0).id }
        let q = try a.optInt("quality") ?? 90
        try Operations.checkRange("quality", Double(q), 0...100)
        let existing = try ExportArguments.existing(a), format = (try a.optString("format") ?? "jpg").lowercased()
        let types: [String: ArtboardFileType] = ["jpg": .jpeg, "jpeg": .jpeg, "png": .png, "tif": .tiff, "tiff": .tiff, "psd": .psd]
        guard format == "pdf" || types[format] != nil else { throw AgentError.badArgument("format is jpg, png, tif, psd or pdf, not “\(format)”.") }
        var to = Operations.path(try a.string("folder"))
        let prefix = try a.optString("prefix") ?? d.url.deletingPathExtension().lastPathComponent
        var name = ""
        if format == "pdf" {
            if to.pathExtension.lowercased() != "pdf" { to.appendPathExtension("pdf") }
            name = to.lastPathComponent
            to.deleteLastPathComponent()
        }
        let renderer = DocumentRenderer(package: d.package)
        let sent: (files: [URL?], skipped: [URL])
        do {
            sent = try ExportArguments.deliver(existing, to: to, madeFrom: d.doc.sourceFiles) { folder in
                if let t = types[format] { return try LayerCompExport.files(d.doc, ids: ids, renderer: renderer, to: folder, prefix: prefix, type: t, quality: q) }
                let u = folder.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                _ = try LayerCompExport.pdf(d.doc, ids: ids, renderer: renderer, to: u, quality: q)
                return [u]
            }
        } catch { throw AgentError.badArgument(error.localizedDescription) }
        var o: [String: JSON] = ["doc": .string(d.url.path), "files": .array(sent.files.compactMap { $0 }.map { .string($0.path) })]
        if !sent.skipped.isEmpty { o["skipped"] = .array(sent.skipped.map { .string($0.path) }) }
        return ToolOutput(.object(o))
    }
}
