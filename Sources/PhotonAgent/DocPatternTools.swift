import CoreGraphics
import Foundation
import PhotonCore

/// Patterns and linked / nested smart objects for agents:
/// `doc add-layer --pattern <name|file> [--scale] [--angle]` (the pattern kind of add-layer),
/// `doc patterns [--define <image|doc>]`, `doc place-linked <doc> <file>`, `doc relink <doc> <layer> <file>`,
/// `doc embed <doc> <layer>`, `doc smart-object <doc> <layers…>` and `doc linked <doc> [--update]`.
enum DocPatternTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_patterns", command: "doc patterns",
             summary: "Lists the Patterns library (built-in procedural patterns: checker, stripes, dots, noise, paper; then patterns defined in the app or here). define <image file or .photon document> adds one, like Edit ▸ Define Pattern… (with rect x,y,w,h in px: only that part; a document's composite is used). Use a pattern with doc add-layer --pattern <name>.",
             properties: [
                "define": prop("string", "An image file or a .photon document to define a pattern from."),
                "name": prop("string", "The new pattern's name (default: the file's)."),
                "rect": prop("string", "x,y,w,h in px: define from this part only."),
                "wrap": prop("boolean", "A document's layers that go over an edge come back in on the other side, as with View ▸ Pattern Preview on: the pattern has no seam."),
             ], required: [], positionals: ["define"], aliases: [:], run: patterns),
        Tool(name: "photon_doc_place_linked", command: "doc place-linked",
             summary: "File ▸ Place Linked…: adds an image layer that shows a file from where it is on disk instead of copying it in (a photo with its Photon edits, or another .photon document's composite). When the file changes, the layer updates (the app does it when it notices; doc linked --update does it here). doc embed copies it in; doc relink points it elsewhere.",
             properties: [
                "doc": DocTools.doc, "file": prop("string", "The photo or .photon document to link."),
                "name": prop("string", "Layer name (default: the file's)."), "above": DocTools.layer,
             ], required: ["doc", "file"], positionals: ["doc", "file"], aliases: [:], run: placeLinked),
        Tool(name: "photon_doc_relink", command: "doc relink",
             summary: "Layer ▸ Smart Objects ▸ Relink to File…: points a smart object (linked or embedded image layer) at another file on disk, keeping its placement.",
             properties: ["doc": DocTools.doc, "layer": DocTools.layer, "file": prop("string", "The photo or .photon document to link to.")],
             required: ["doc", "layer", "file"], positionals: ["doc", "layer", "file"], aliases: [:], run: relink),
        Tool(name: "photon_doc_embed", command: "doc embed",
             summary: "Layer ▸ Smart Objects ▸ Embed Linked: copies a linked layer's file into the document so it no longer depends on it.",
             properties: ["doc": DocTools.doc, "layer": DocTools.layer],
             required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: embed),
        Tool(name: "photon_doc_smart_object", command: "doc smart-object",
             summary: "Layer ▸ Smart Objects ▸ Convert to Smart Object: moves the layers (any kinds, groups too) into a nested document embedded in this one and replaces them with one image layer that renders it, named after the topmost. Transform it like any image layer; the nested document keeps everything editable (open it from the app with Edit Contents).",
             properties: ["doc": DocTools.doc,
                          "layers": prop(["array", "string"], "The layers (id, name or #n).", ["items": ["type": "string"]])],
             required: ["doc", "layers"], positionals: ["doc", "layers"], aliases: ["layer": "layers"], run: smartObject),
        Tool(name: "photon_doc_linked", command: "doc linked",
             summary: "Lists the document's linked and nested smart objects with their state (linked, modified, missing, embedded). update brings modified ones up to date from their files. A nested document's `contents` is a document of its own: change it with the photon_doc tools (Edit Contents), then update here. layer with to: Convert to Linked…, which writes an embedded one's file out and links to it.",
             properties: ["doc": DocTools.doc, "update": prop("boolean", "Update every smart object whose file changed."),
                          "layer": prop("string", "Convert to Linked: the embedded smart object (id, name or #n)."),
                          "to": prop("string", "Convert to Linked: the file to write (a file already there is refused).")],
             required: ["doc"], positionals: ["doc"], aliases: [:], run: linked),
    ]

    // MARK: Describing

    static func describe(_ p: PatternFill) -> JSON {
        var o: [String: JSON] = ["name": .string(p.name), "id": .string(p.patternID), "scale": DocOperations.r2(p.scale),
                                 "angle": DocOperations.r2(p.angle)]
        if p.offsetX != 0 || p.offsetY != 0 { o["offset"] = [DocOperations.r2(p.offsetX), DocOperations.r2(p.offsetY)] }
        if let a = p.assetID { o["asset"] = .string(a) }
        return .object(o)
    }

    /// Linked / nested facts for `doc info`.
    static func describe(_ i: ImageContent, into o: inout [String: JSON]) {
        if let p = i.linkedPath { o["linked"] = .string(p) }
        if LinkedAssets.holdsDocument(i) { o["smartObject"] = "document" }
        if let m = i.stackMode { o["stackMode"] = .string(m.cliName) }
    }

    // MARK: add-layer --pattern

    /// A pattern by built-in name, library name/id, or an image file (embedded into the document only).
    static func pattern(_ ref: String, into package: DocumentPackage) throws -> PatternFill {
        if let p = PatternLibrary.shared.find(ref) {
            do { return try PatternLibrary.shared.embed(p, into: package) } catch {
                throw AgentError.badArgument("Couldn't use the pattern “\(ref)”: \(error.localizedDescription)")
            }
        }
        let url = Operations.path(ref)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let names = PatternLibrary.shared.all.map(\.name).joined(separator: ", ")
            throw AgentError.notFound("No pattern “\(ref)”. Use one of \(names), or an image file.")
        }
        guard let tile = PatternTiles.load(url) else { throw AgentError.badArgument("\(url.lastPathComponent) isn't an image.") }
        let id = UUID().uuidString
        let asset: String
        do { asset = tile.carriedInk == nil ? try package.addAsset(image: tile, format: .asGiven) : try package.addPattern(tile: tile, id: id) } catch { throw AgentError.badArgument(error.localizedDescription) }
        return PatternFill(patternID: id, name: url.deletingPathExtension().lastPathComponent, assetID: asset)
    }

    static func patternLayer(_ a: Arguments, package: DocumentPackage, in doc: PhotonDocument) throws -> DocLayer {
        var p = try pattern(try a.string("pattern"), into: package)
        if let s = try a.optDouble("scale") { try Operations.checkRange("scale", s, 1...1000); p.scale = s }
        if let r = try a.optDouble("angle") { try Operations.checkRange("angle", r, -360...360); p.angle = r }
        var l = DocLayer(.fill(FillContent(.pattern(p))), name: DocumentLayerOps.numberedName("Pattern Fill", in: doc))
        l.mask = LayerMask(Mask())
        return l
    }

    // MARK: doc patterns

    static func patterns(_ a: Arguments) throws -> ToolOutput {
        var out: [String: JSON] = [:]
        if let src = try a.optString("define") {
            let url = Operations.path(src)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No file at \(url.path).") }
            var image: CGImage?
            if DocumentPackage.isDocument(url) {
                let p = DocumentPackage(directory: url)
                var d = try p.read()
                if try a.has("wrap") && a.bool("wrap") {
                    guard PatternPreview.canShow(d) else { throw AgentError.badArgument("Pattern Preview (wrap) isn't for documents with artboards.") }
                    d = PatternPreview.wrapped(d, renderer: DocumentRenderer(package: p))
                }
                image = DocOperations.picture(p, d)
            } else {
                if a.has("wrap") { throw AgentError.badArgument("wrap goes with a document: a picture has no layers.") }
                image = PatternTiles.load(url)
            }
            guard var img = image else { throw AgentError.badArgument("Couldn't read \(url.lastPathComponent).") }
            if a.has("rect") {
                let r = try a.numbers(a.raw["rect"]!, "rect")
                guard r.count == 4, r[2] >= 1, r[3] >= 1 else { throw AgentError.badArgument("rect is x,y,w,h in px.") }
                let box = CGRect(x: r[0], y: r[1], width: r[2], height: r[3]).integral
                guard let c = img.keepingInk({ $0.cropping(to: box) }) else {
                    throw AgentError.badArgument("rect is outside the image.")
                }
                img = c
            }
            let name = try a.optString("name") ?? url.deletingPathExtension().lastPathComponent
            let e = try PatternLibrary.shared.add(name: name, image: img)
            out["defined"] = ["id": .string(e.id), "name": .string(e.name), "width": .number(Double(e.width)), "height": .number(Double(e.height))]
        }
        out["patterns"] = .array(BuiltInPattern.allCases.map { ["name": .string($0.rawValue), "label": .string($0.label), "builtIn": true] }
            + PatternLibrary.shared.entries.map { ["name": .string($0.name), "id": .string($0.id), "width": .number(Double($0.width)),
                                                   "height": .number(Double($0.height))] })
        return ToolOutput(.object(out))
    }

    // MARK: Linked smart objects

    static func placeLinked(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let file = Operations.path(try a.string("file"))
        guard FileManager.default.fileExists(atPath: file.path) else { throw AgentError.notFound("No file at \(file.path).") }
        var layer: DocLayer
        do { layer = try LinkedAssets.linkedLayer(for: file, canvas: d.doc.canvas) } catch {
            throw AgentError.badArgument("Couldn't link \(file.lastPathComponent): \(error.localizedDescription)")
        }
        if let n = try a.optString("name") { layer.name = n }
        let above = try a.optString("above").map { try DocOperations.resolve(d.doc, $0) }
        d.doc.insert(layer, above: above?.id)
        try DocOperations.save(d)
        return try DocOperations.result(d, ["added": .string(layer.id.uuidString)], layer: layer.id)
    }

    static func imageLayer(_ d: DocOperations.Doc, _ ref: String) throws -> DocLayer {
        let l = try DocOperations.resolve(d.doc, ref)
        guard case .image = l.content else { throw AgentError.badArgument("“\(l.name)” isn't a smart object (an image layer).") }
        return l
    }

    static func relink(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try imageLayer(d, try a.string("layer"))
        let file = Operations.path(try a.string("file"))
        guard FileManager.default.fileExists(atPath: file.path) else { throw AgentError.notFound("No file at \(file.path).") }
        do { try LinkedAssets.relink(l.id, to: file, in: &d.doc, package: d.package) } catch {
            throw AgentError.badArgument("Couldn't relink to \(file.lastPathComponent): \(error.localizedDescription)")
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["relinked": .string(file.path)], layer: l.id)
    }

    static func embed(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try imageLayer(d, try a.string("layer"))
        guard case .image(let i) = l.content, i.linkedPath != nil else { throw AgentError.badArgument("“\(l.name)” is already embedded.") }
        do { try LinkedAssets.embed(l.id, in: &d.doc, package: d.package) } catch {
            throw AgentError.badArgument("Couldn't embed “\(l.name)”: \(error.localizedDescription)")
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["embedded": .string(l.id.uuidString)], layer: l.id)
    }

    static func smartObject(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let refs = try a.strings("layers")
        guard !refs.isEmpty else { throw AgentError.badArgument("Name the layers to convert.") }
        let ids = try refs.map { try DocOperations.resolve(d.doc, $0).id }
        let id: UUID?
        do { id = try LinkedAssets.convertToSmartObject(ids, in: &d.doc, package: d.package) } catch {
            throw AgentError.badArgument("Couldn't make the smart object: \(error.localizedDescription)")
        }
        guard let id else { throw AgentError.badArgument("Nothing to convert.") }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["smartObject": .string(id.uuidString)], layer: id)
    }

    static func linked(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        var updated: [UUID] = []
        if a.has("layer") || a.has("to") {
            guard a.has("layer"), a.has("to") else { throw AgentError.badArgument("Convert to Linked needs the layer and “to”: the file to write.") }
            let l = try DocOperations.resolve(d.doc, try a.string("layer")), url = Operations.path(try a.string("to"))
            guard case .image(let i) = l.content else { throw AgentError.badArgument("“\(l.name)” isn't a smart object.") }
            guard i.linkedPath == nil else { throw AgentError.badArgument("“\(l.name)” is linked already, to \(i.linkedPath ?? "").") }
            let ext = d.package.assetURL(i.assetID).pathExtension
            let dest = url.pathExtension.lowercased() == ext.lowercased() ? url : url.appendingPathExtension(ext)
            guard !FileManager.default.fileExists(atPath: dest.path) else { throw AgentError.badArgument("\(dest.path) already exists; choose another name.") }
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try LinkedAssets.convertToLinked(l.id, to: url, in: &d.doc, package: d.package) } catch { throw AgentError.badArgument(error.localizedDescription) }
            try DocOperations.save(d)
        }
        if try a.bool("update") {
            updated = LinkedAssets.update(&d.doc, package: d.package)
            if !updated.isEmpty { try DocOperations.save(d) }
        }
        let states = LinkedAssets.states(d.doc, package: d.package)
        let rows: [JSON] = DocOperations.rows(d.doc).compactMap { r in
            guard let s = states[r.layer.id], case .image(let i) = r.layer.content else { return nil }
            var o: [String: JSON] = ["id": .string(r.layer.id.uuidString), "name": .string(r.layer.name), "index": .number(Double(r.index)),
                                     "state": .string(s.rawValue), "document": .bool(LinkedAssets.holdsDocument(i))]
            if let m = i.stackMode { o["stackMode"] = .string(m.cliName) }
            if let p = i.linkedPath { o["file"] = .string(p) } else if LinkedAssets.holdsDocument(i) { o["contents"] = .string(LinkedAssets.url(i, package: d.package).path) }
            return .object(o)
        }
        return ToolOutput(.object(["doc": .string(d.url.path), "smartObjects": .array(rows),
                                   "updated": .array(updated.map { .string($0.uuidString) })]))
    }
}
