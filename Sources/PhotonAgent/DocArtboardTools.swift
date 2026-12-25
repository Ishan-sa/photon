import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc artboard add|resize|list|export` and `doc slice add|list|export` (and their MCP
/// tools): Compose's artboards (Layer ▸ New ▸ Artboard…, the Artboard tool, File ▸ Export ▸
/// Artboards to Files…) and slices (the Slice tool, File ▸ Export ▸ Save for Web (Legacy)…).
enum DocArtboardTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_artboard", command: "doc artboard",
             summary: "Artboards (Photoshop's): top-level groups with their own rectangle; their layers show only inside it, over the artboard's background. The canvas grows so every artboard fits. action add: a new artboard (rect x,y,w,h, or size w,h / preset beside the others; layers: move these layers into it, as Artboard from Layers; group: turn that group into one, as Artboard from Group). resize: set an artboard's rect (its layers stay put), background, preset or name. move: by dx,dy with its layers. list: the artboards. export: each artboard (or the ones named in artboards) as its own file in folder (format png, jpg, tif or psd; quality 0–100; prefix; overlapping includes other layers over it; background false leaves it transparent).",
             properties: [
                "action": prop("string", "add, resize, move, list or export.", ["enum": ["add", "resize", "move", "list", "export"]]),
                "doc": DocTools.doc,
                "artboard": prop("string", "resize / move: the artboard (id, name or #n)."),
                "artboards": prop(["array", "string"], "export: only these artboards.", ["items": ["type": "string"]]),
                "rect": prop(["array", "string"], "x,y,w,h in canvas px.", ["items": ["type": "number"]]),
                "size": prop(["array", "string"], "add: w,h in px (placed beside the other artboards).", ["items": ["type": "number"]]),
                "by": prop(["array", "string"], "move: dx,dy in px.", ["items": ["type": "number"]]),
                "preset": prop("string", "A size preset: \(ArtboardPreset.all.map(\.name).joined(separator: ", "))."),
                "name": prop("string", "The artboard's name (default Artboard N)."),
                "background": prop("string", "white, black, transparent, or a colour #rrggbb."),
                "layers": prop(["array", "string"], "add: layers to move into the new artboard.", ["items": ["type": "string"]]),
                "group": prop("string", "add: a group to turn into the artboard."),
                "folder": prop("string", "export: where the files go."), "existing": ExportArguments.existingProp,
                "format": prop("string", "export: png (default), jpg, tif or psd; pdf: one PDF, a page for each artboard, named after the document or `prefix` (File ▸ Export ▸ Artboards to PDF)."),
                "quality": prop("number", "export: JPEG quality 0–100 (default 90)."),
                "prefix": prop("string", "export: put before each artboard's name."),
                "overlapping": prop("boolean", "export: include other layers overlapping the artboard."),
                "includeBackground": prop("boolean", "export: the artboard's background colour (default true)."),
                "separate": prop("boolean", "export, pdf: a PDF for each artboard."), "reverse": prop("boolean", "export, pdf: the last artboard first."),
                "names": prop("boolean", "export, pdf: each artboard's name above it."), "lossless": prop("boolean", "export, pdf: ZIP rather than JPEG inside."),
             ], required: ["action", "doc"], positionals: ["action", "doc"], aliases: [:], run: artboard),
        Tool(name: "photon_doc_slice", command: "doc slice",
             summary: "Slices (Photoshop's Slice tool): rectangles exported as separate images. User slices are stored in the document; auto slices fill the rest and are numbered with them left to right, top to bottom. action add: a user slice at rect (name, url optional; guides: true replaces every slice with the cells between the guides, as Slices From Guides). list: every slice with its number (user and auto). export: Save for Web (Legacy): the user slices (all: true for every slice) as JPEG (quality 0–100) or PNG into folder, named <document>_<NN> or by the slice's name. set / delete / divide / combine / arrange: change the user slices given in `slices`: set a rect, name, url or type (Slice Options); divide one into rows × columns; combine several into one; arrange front, forward, backward or back. An auto slice named there becomes a user slice first (Promote). clear: remove every slice.",
             properties: [
                "action": prop("string", "add, list, export, set, delete, divide, combine, arrange, promote or clear.", ["enum": ["add", "list", "export", "set", "delete", "divide", "combine", "arrange", "promote", "clear"]]),
                "slices": prop(["array", "string"], "set, delete, divide, combine, arrange, promote: slices by number (as list shows them) or name.", ["items": ["type": ["integer", "string"]]]),
                "rows": prop("integer", "divide: rows (default 1)."), "columns": prop("integer", "divide: columns (default 1)."),
                "type": prop("string", "set: image or noImage (left out of exports).", ["enum": ["image", "noImage"]]),
                "to": prop("string", "arrange: front, forward, backward or back.", ["enum": .array(SliceOps.Arrange.allCases.map { .string($0.rawValue) })]),
                "doc": DocTools.doc,
                "rect": prop(["array", "string"], "add, set: x,y,w,h in canvas px.", ["items": ["type": "number"]]),
                "name": prop("string", "add, set: the slice's name (the exported file's name)."),
                "url": prop("string", "add, set: the slice's URL (Slice Options)."),
                "guides": prop("boolean", "add: Slices From Guides instead."),
                "layer": prop("string", "add: New Layer Based Slice: a slice round this layer (name, id or number) and its effects that follows it. Moving, resizing, dividing, combining and arranging it need promote first."),
                "folder": prop("string", "export: where the images go."), "existing": ExportArguments.existingProp,
                "format": prop("string", "export: jpg (default) or png."),
                "quality": prop("number", "export: JPEG quality 0–100 (default 60, Save for Web's High)."),
                "all": prop("boolean", "export: auto slices too (All Slices)."),
             ], required: ["action", "doc"], positionals: ["action", "doc"], aliases: [:], run: slice),
    ]

    static func numbers(_ a: Arguments, _ k: String, count: Int) throws -> [Double]? {
        guard let v = a.raw[k], !v.isNull else { return nil }
        let n = try a.numbers(v, k)
        guard n.count == count else { throw AgentError.badArgument("“\(k)” takes \(count) numbers, got \(n.count).") }
        return n
    }

    static func rect(_ a: Arguments) throws -> CGRect? {
        guard let r = try numbers(a, "rect", count: 4) else { return nil }
        guard r[2] >= 1, r[3] >= 1 else { throw AgentError.badArgument("rect needs a width and height of at least 1 px.") }
        return CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
    }

    static func background(_ s: String?) throws -> (ArtboardBackgroundKind, RGB)? {
        guard let s = s?.lowercased() else { return nil }
        switch s {
        case "white": return (.white, .white)
        case "black": return (.black, .black)
        case "transparent", "none": return (.transparent, .white)
        default: return (.other, try DocOperations.color(s))
        }
    }

    static func describe(_ l: DocLayer) -> JSON {
        guard let a = l.artboard else { return .null }
        var o: [String: JSON] = ["id": .string(l.id.uuidString), "name": .string(l.name), "rect": DocOperations.rect(a.rect),
                                 "background": .string(a.background.rawValue), "layers": .number(Double(l.children.count))]
        if a.background == .other {
            o["color"] = .string(String(format: "#%02X%02X%02X", Int((a.color.r * 255).rounded()), Int((a.color.g * 255).rounded()), Int((a.color.b * 255).rounded())))
        }
        if let p = a.presetName { o["preset"] = .string(p) }
        if !l.visible { o["hidden"] = true }
        return .object(o)
    }

    static func artboardRef(_ doc: PhotonDocument, _ ref: String) throws -> DocLayer {
        let l = try DocOperations.resolve(doc, ref)
        guard l.isArtboard else { throw AgentError.badArgument("“\(l.name)” isn't an artboard (doc artboard list shows them).") }
        return l
    }

    // MARK: doc artboard

    static func artboard(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        var d = try DocOperations.open(a)
        switch action {
        case "list":
            return try DocOperations.result(d, ["artboards": .array(d.doc.artboards.reversed().map(describe))])
        case "add":
            let bg = try background(a.optString("background")) ?? (.white, .white)
            let preset = try a.optString("preset").map { n -> ArtboardPreset in
                guard let p = ArtboardPreset.named(n) else { throw AgentError.badArgument("No preset “\(n)”. Presets: \(ArtboardPreset.all.map(\.name).joined(separator: ", ")).") }
                return p
            }
            let name = try a.optString("name")
            var id: UUID?
            if let g = try a.optString("group") {
                let l = try DocOperations.resolve(d.doc, g)
                guard l.isGroup, !l.isArtboard else { throw AgentError.badArgument("“\(l.name)” isn't a group.") }
                id = ArtboardOps.fromGroup(l.id, name: name, rect: try rect(a), background: bg.0, color: bg.1, in: &d.doc)
            } else if a.has("layers") {
                let ids = try a.strings("layers").map { try DocOperations.resolve(d.doc, $0).id }
                id = ArtboardOps.fromLayers(ids, name: name, rect: try rect(a), background: bg.0, color: bg.1, in: &d.doc)
                if id == nil { throw AgentError.badArgument("None of those layers can go into an artboard (the Background can't).") }
            } else {
                var r = try rect(a)
                if r == nil {
                    let size: CGSize
                    if let s = try numbers(a, "size", count: 2) { size = CGSize(width: s[0], height: s[1]) }
                    else if let p = preset { size = p.pixels(ppi: d.doc.canvas.ppi) }
                    else { throw AgentError.badArgument("add needs rect, size or preset (or layers / group).") }
                    r = ArtboardOps.nextRect(size: size, in: d.doc)
                }
                id = ArtboardOps.add(r!, name: name, background: bg.0, color: bg.1, preset: preset?.name, to: &d.doc)
            }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["artboard": id.flatMap { d.doc.layer($0) }.map(describe) ?? .null], layer: id)
        case "resize":
            let l = try artboardRef(d.doc, try a.string("artboard"))
            let preset = try a.optString("preset").map { n -> ArtboardPreset in
                guard let p = ArtboardPreset.named(n) else { throw AgentError.badArgument("No preset “\(n)”.") }
                return p
            }
            if let r = try rect(a) {
                ArtboardOps.resize(l.id, to: r, in: &d.doc)
            } else if let p = preset, let old = l.artboardRect {
                ArtboardOps.resize(l.id, to: CGRect(origin: old.origin, size: p.pixels(ppi: d.doc.canvas.ppi)), in: &d.doc)
            }
            if let bg = try background(a.optString("background")) {
                d.doc.update(l.id) { $0.artboard?.background = bg.0; if bg.0 == .other { $0.artboard?.color = bg.1 } }
            }
            if let n = try a.optString("name") { d.doc.update(l.id) { $0.name = n } }
            if let p = preset { d.doc.update(l.id) { $0.artboard?.presetName = p.name } } else if a.has("rect") { d.doc.update(l.id) { $0.artboard?.presetName = nil } }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["artboard": d.doc.layer(l.id).map(describe) ?? .null], layer: l.id)
        case "move":
            let l = try artboardRef(d.doc, try a.string("artboard"))
            guard let by = try numbers(a, "by", count: 2) else { throw AgentError.badArgument("move needs by dx,dy.") }
            ArtboardOps.move(l.id, dx: by[0].rounded(), dy: by[1].rounded(), in: &d.doc)
            try DocOperations.save(d)
            return try DocOperations.result(d, ["artboard": d.doc.layer(l.id).map(describe) ?? .null], layer: l.id)
        case "export":
            guard d.doc.hasArtboards else { throw AgentError.badArgument("The document has no artboards.") }
            let folder = Operations.path(try a.string("folder"))
            let ids = try a.strings("artboards").map { try artboardRef(d.doc, $0).id }
            var type = ArtboardFileType.png, pdf = false
            switch (try a.optString("format") ?? "png").lowercased() {
            case "png": type = .png
            case "jpg", "jpeg": type = .jpeg
            case "tif", "tiff": type = .tiff
            case "psd": type = .psd
            case "pdf": pdf = true
            case let f: throw AgentError.badArgument("format is png, jpg, tif, psd or pdf, not “\(f)”.")
            }
            let q = try a.optInt("quality") ?? 90
            try Operations.checkRange("quality", Double(q), 0...100)
            let scope = ArtboardOps.ExportScope(includeOverlapping: try a.bool("overlapping"),
                                                includeBackground: a.has("includeBackground") ? try a.bool("includeBackground") : true)
            let prefix = try a.optString("prefix") ?? "", existing = try ExportArguments.existing(a)
            var p = ArtboardsToPDF()
            p.quality = Int((Double(q) / 100 * 12).rounded()); p.jpeg = try !a.bool("lossless"); p.multiPage = try !a.bool("separate"); p.reverseOrder = try a.bool("reverse")
            p.includeNames = try a.bool("names"); p.includeOverlapping = scope.includeOverlapping; p.includeBackground = scope.includeBackground
            let sent: (files: [URL?], skipped: [URL])
            do {
                sent = try ExportArguments.deliver(existing, to: folder, madeFrom: d.doc.sourceFiles) {
                    if pdf { return try p.run(d.doc, ids: ids, renderer: DocumentRenderer(package: d.package), to: $0, name: prefix.isEmpty ? d.url.deletingPathExtension().lastPathComponent : prefix) }
                    return try ArtboardOps.exportFiles(d.doc, ids: ids, renderer: DocumentRenderer(package: d.package), to: $0, prefix: prefix, type: type, quality: q, options: scope)
                }
            } catch { throw AgentError.badArgument(error.localizedDescription) }
            var o: [String: JSON] = ["doc": .string(d.url.path), "folder": .string(folder.path), "files": .array(sent.files.compactMap { $0 }.map { .string($0.path) })]
            if !sent.skipped.isEmpty { o["skipped"] = .array(sent.skipped.map { .string($0.path) }) }
            return ToolOutput(.object(o))
        default:
            throw AgentError.badArgument("action is add, resize, move, list or export, not “\(action)”.")
        }
    }

    // MARK: doc slice

    static func describe(_ s: NumberedSlice, _ doc: PhotonDocument, name: String) -> JSON {
        var o: [String: JSON] = ["number": .number(Double(s.number)), "rect": DocOperations.rect(s.rect),
                                 "kind": .string(s.isAuto ? "auto" : doc.slices.first { $0.id == s.userID }?.layer == nil ? "user" : "layer"), "name": .string(SliceOps.name(of: s, in: doc, documentName: name))]
        if let id = s.userID, let u = doc.slices.first(where: { $0.id == id }) {
            o["id"] = .string(id.uuidString)
            if !u.url.isEmpty { o["url"] = .string(u.url) }
            if u.kind == .noImage { o["type"] = "noImage" }
            if let l = u.layer.flatMap({ doc.layer($0) }) { o["layer"] = .string(l.name) }
            if let w = u.web { o["web"] = DocSaveForWebTools.describe(w) }
        }
        return .object(o)
    }

    /// The slices named in `slices`, auto ones made user slices.
    private static func sliceRefs(_ a: Arguments, _ doc: inout PhotonDocument, docName: String) throws -> [UUID] {
        guard let v = a.raw["slices"], !v.isNull else { throw AgentError.badArgument("Name the slices: their numbers or names, as list shows them.") }
        let words = (v.array ?? [v]).flatMap { j in j.number.map { [String(Int($0))] } ?? (j.string ?? "?").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        let now = SliceOps.numbered(doc), before = doc
        let hits = try words.map { w -> NumberedSlice in
            guard let s = now.first(where: { "\($0.number)" == w }) ?? now.first(where: { SliceOps.name(of: $0, in: before, documentName: docName) == w }) else {
                throw AgentError.notFound("No slice “\(w)” (list shows them, 1 to \(now.count)).")
            }
            return s
        }
        return hits.map { s in s.userID ?? SliceOps.promote(s.rect, in: &doc) }
    }

    static func slice(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        var d = try DocOperations.open(a)
        let docName = d.url.deletingPathExtension().lastPathComponent
        func list() -> JSON { .array(SliceOps.numbered(d.doc).map { describe($0, d.doc, name: docName) }) }
        switch action {
        case "list":
            return try DocOperations.result(d, ["slices": list()])
        case "add":
            if try a.bool("guides") {
                guard SliceOps.fromGuides(&d.doc) else { throw AgentError.badArgument("The document has no guides.") }
            } else if let name = try a.optString("layer") {
                let l = try DocOperations.resolve(d.doc, name)
                guard !a.has("rect") else { throw AgentError.badArgument("A layer's slice takes its size from the layer: leave rect out.") }
                guard !l.isBackground else { throw AgentError.badArgument("The Background can't have a layer-based slice.") }
                guard let id = SliceOps.addLayerSlices([l.id], in: &d.doc, renderer: DocumentRenderer(package: d.package)).first,
                      let i = d.doc.slices.firstIndex(where: { $0.id == id }) else { throw AgentError.badArgument("“\(l.name)” shows nothing on the canvas.") }
                if let n = try a.optString("name") { d.doc.slices[i].name = n.isEmpty ? nil : n }
                if let u = try a.optString("url") { d.doc.slices[i].url = u }
            } else {
                guard let r = try rect(a) else { throw AgentError.badArgument("add needs rect x,y,w,h (or layer, or guides: true).") }
                guard d.doc.canvasRect.intersects(r) else { throw AgentError.badArgument("rect is outside the canvas.") }
                var s = DocSlice(rect: r.intersection(d.doc.canvasRect), name: try a.optString("name"))
                s.url = try a.optString("url") ?? ""
                d.doc.slices.append(s)
            }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["slices": list()])
        case "set", "delete", "divide", "combine", "arrange", "promote":
            let ids = try sliceRefs(a, &d.doc, docName: docName)
            if ["divide", "combine", "arrange"].contains(action) || action == "set" && a.has("rect"), !SliceOps.free(ids, in: d.doc) {
                throw AgentError.badArgument("A layer-based slice follows its layer. Promote it first (action promote).")
            }
            switch action {
            case "set":
                guard ids.count == 1, let i = d.doc.slices.firstIndex(where: { $0.id == ids[0] }) else { throw AgentError.badArgument("set changes one slice at a time.") }
                guard ["rect", "name", "url", "type"].contains(where: { a.has($0) }) else { throw AgentError.badArgument("set needs a rect, name, url or type.") }
                if let r = try rect(a) {
                    guard d.doc.canvasRect.intersects(r) else { throw AgentError.badArgument("rect is outside the canvas.") }
                    let n = DocSlice(rect: r.intersection(d.doc.canvasRect), name: nil)
                    d.doc.slices[i].x = n.x; d.doc.slices[i].y = n.y; d.doc.slices[i].width = n.width; d.doc.slices[i].height = n.height
                }
                if let n = try a.optString("name") { d.doc.slices[i].name = n.isEmpty ? nil : n }
                if let u = try a.optString("url") { d.doc.slices[i].url = u }
                if let t = try a.optString("type") {
                    guard let k = SliceKind(rawValue: t) else { throw AgentError.badArgument("type is image or noImage.") }
                    d.doc.slices[i].kind = k
                }
            case "delete": d.doc.slices.removeAll { ids.contains($0.id) }
            case "promote": SliceOps.promote(layerSlices: ids, in: &d.doc)
            case "divide":
                guard ids.count == 1 else { throw AgentError.badArgument("divide works on one slice.") }
                let rows = try a.optInt("rows") ?? 1, columns = try a.optInt("columns") ?? 1
                guard (1...100).contains(rows), (1...100).contains(columns), rows * columns > 1 else { throw AgentError.badArgument("divide needs rows and/or columns, 1–100, more than one piece.") }
                guard !SliceOps.divide(ids[0], rows: rows, columns: columns, in: &d.doc).isEmpty else { throw AgentError.badArgument("That slice is too small to divide so.") }
            case "combine":
                guard ids.count > 1, SliceOps.combine(ids, in: &d.doc) != nil else { throw AgentError.badArgument("combine needs two or more slices.") }
            default:
                guard let how = SliceOps.Arrange(rawValue: (try a.optString("to") ?? "").lowercased()) else { throw AgentError.badArgument("arrange needs “to”: front, forward, backward or back.") }
                SliceOps.arrange(ids, how, in: &d.doc)
            }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["slices": list()])
        case "clear":
            d.doc.slices.removeAll()
            try DocOperations.save(d)
            return try DocOperations.result(d, ["slices": list()])
        case "export":
            let folder = Operations.path(try a.string("folder"))
            let format: SliceOps.Format
            switch (try a.optString("format") ?? "jpg").lowercased() {
            case "jpg", "jpeg": format = .jpeg
            case "png": format = .png
            case let f: throw AgentError.badArgument("format is jpg or png, not “\(f)”.")
            }
            let q = try a.optInt("quality") ?? 60
            try Operations.checkRange("quality", Double(q), 0...100)
            let all = SliceOps.numbered(d.doc)
            let picked = try a.bool("all") ? all : all.filter { !$0.isAuto }
            guard !picked.isEmpty else { throw AgentError.badArgument("The document has no user slices (all: true exports the auto slice).") }
            let r = DocumentRenderer(package: d.package)
            guard let cg = r.cgImage(r.picture(d.doc, scale: 1), colorSpace: .sRGB) else { throw AgentError.badArgument("The document couldn't be rendered.") }
            let existing = try ExportArguments.existing(a)
            var skipped = 0
            let sent: (files: [URL?], skipped: [URL])
            do {
                sent = try ExportArguments.deliver(existing, to: folder, madeFrom: d.doc.sourceFiles) {
                    let res = try SliceOps.export(picked, of: cg, doc: d.doc, documentName: docName, format: format, quality: q, to: $0,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                    skipped = res.skipped
                    return res.files
                }
            } catch { throw AgentError.badArgument(error.localizedDescription) }
            return ToolOutput(["doc": .string(d.url.path), "folder": .string(folder.path), "files": .array(sent.files.compactMap { $0 }.map { .string($0.path) }),
                               "skipped": .number(Double(skipped + sent.skipped.count))])
        default:
            throw AgentError.badArgument("action is add, list, export, set, delete, divide, combine, arrange or clear, not “\(action)”.")
        }
    }
}
