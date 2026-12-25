import CoreGraphics
import CoreImage
import Foundation
import PhotonCore
import UniformTypeIdentifiers

/// Photoshop-mode documents (`.photon` packages) for agents: the operations behind
/// `photon-cli doc …` and the `photon_doc_*` MCP tools.
///
/// Every write saves `document.json` (and a fresh `preview.jpg`), so a document open in the app
/// reloads with the change. Layers are named by id, exact name, or `#n` in Layers-panel order
/// (`#1` is the top row; a group's rows follow it).
public enum DocOperations {
    /// Long edge of the preview.jpg written after each change.
    static let previewEdge: CGFloat = 640

    // MARK: Opening and saving

    /// A document named by an agent: its package and what's in it.
    struct Doc {
        let package: DocumentPackage
        var doc: PhotonDocument
        /// As it was read, so its layer comps can follow what changed.
        var opened: PhotonDocument?
        var url: URL { package.directory }
    }

    static func open(_ a: Arguments, _ key: String = "doc") throws -> Doc {
        let url = Operations.path(try a.string(key))
        guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No document at \(url.path).") }
        guard DocumentPackage.isDocument(url) else {
            throw AgentError.badArgument("\(url.lastPathComponent) isn't a Photon document (a .photon package). Make one with doc new.")
        }
        let p = DocumentPackage(directory: url)
        Seen.current?[document: url] = SafeFiles.stamp(p.documentURL)
        do { let doc = try p.read(); return Doc(package: p, doc: doc, opened: doc) } catch { throw AgentError.badArgument(error.localizedDescription) }
    }

    /// Writes document.json and refreshes preview.jpg.
    static func save(_ d: Doc) throws {
        var d = d
        try DocChannelTools.putMasksBack(in: &d)
        if d.doc.allLayers.contains(where: { $0.backgroundFills != nil && !$0.isBackground }) { try DocumentLayerOps.settleBackgroundFills(in: &d.doc, renderer: DocumentRenderer(package: d.package)) }
        SliceOps.follow(&d.doc, renderer: DocumentRenderer(package: d.package))
        try SpecialModes.settle(&d.doc, renderer: DocumentRenderer(package: d.package))
        try DocFloatTools.check(d.doc, from: d.opened)
        if let o = d.opened { d.doc.followComps(from: o) }
        let preview = preview(d.package, d.doc, maxEdge: previewEdge, flatten: true)
        try FileLock.hold(d.package.documentURL) {
            // saved in the app (or by another program) since it was opened here: that work stays
            if let seen = Seen.current?[document: d.url], seen != SafeFiles.stamp(d.package.documentURL) {
                throw AgentError.badArgument("\(d.url.lastPathComponent) was saved by another program while this ran. Nothing was changed; run it again.")
            }
            try d.package.write(d.doc, preview: preview)
            Seen.current?[document: d.url] = SafeFiles.stamp(d.package.documentURL)
        }
        DocumentRenderer(package: d.package).keepPlugInResults(of: d.doc)
    }

    /// The composite as a CGImage, long edge at most `maxEdge` (nil = full size). `flatten` puts it on white.
    static func preview(_ p: DocumentPackage, _ doc: PhotonDocument, maxEdge: CGFloat?, flatten: Bool) -> CGImage? {
        let long = CGFloat(max(doc.canvas.width, doc.canvas.height))
        let scale = maxEdge.map { min(1, $0 / long) } ?? 1
        let r = DocumentRenderer(package: p)
        var img = r.picture(doc, scale: scale)
        let extent = CGRect(x: 0, y: 0, width: (CGFloat(doc.canvas.width) * scale).rounded(), height: (CGFloat(doc.canvas.height) * scale).rounded())
        img = img.cropped(to: extent)
        if flatten { img = img.composited(over: CIImage(color: .white).cropped(to: extent)) }
        return r.cgImage(img, colorSpace: doc.canvas.lookSpace)
    }

    /// A document's flattened picture at full size, carrying its inks when it has them.
    static func picture(_ p: DocumentPackage, _ doc: PhotonDocument) -> CGImage? {
        guard doc.canvas.hasPlanes else { return preview(p, doc, maxEdge: nil, flatten: false) }
        let r = DocumentRenderer(package: p), all = CGRect(x: 0, y: 0, width: doc.canvas.width, height: doc.canvas.height)
        return DocumentPixels.cgImage(r.render(doc, scale: 1).keepingInk { $0.cropped(to: all) }, doc.canvas.pixelFormat)
    }

    // MARK: Addressing layers

    struct Row { let layer: DocLayer; let index: Int; let depth: Int; let parent: UUID? }

    /// Layers-panel order: top row first, a group followed by its children (top first).
    static func rows(_ doc: PhotonDocument) -> [Row] {
        var out: [Row] = []
        func walk(_ ls: [DocLayer], _ depth: Int, _ parent: UUID?) {
            for l in ls.reversed() {
                out.append(Row(layer: l, index: out.count + 1, depth: depth, parent: parent))
                if l.isGroup { walk(l.children, depth + 1, l.id) }
            }
        }
        walk(doc.layers, 0, nil)
        return out
    }

    /// A layer by id, exact name (then a unique case-insensitive name), or `#n` (top = #1).
    static func resolve(_ doc: PhotonDocument, _ ref: String) throws -> DocLayer {
        let r = ref.trimmingCharacters(in: .whitespaces)
        let all = rows(doc)
        if r.hasPrefix("#"), let n = Int(r.dropFirst()) {
            guard (1...max(1, all.count)).contains(n), all.indices.contains(n - 1) else {
                throw AgentError.notFound("No layer #\(n): the document has \(all.count) (#1 is the top row).")
            }
            return all[n - 1].layer
        }
        if let l = all.first(where: { $0.layer.id.uuidString.caseInsensitiveCompare(r) == .orderedSame }) { return l.layer }
        var named = all.filter { $0.layer.name == r }
        if named.isEmpty { named = all.filter { $0.layer.name.caseInsensitiveCompare(r) == .orderedSame } }
        if named.count == 1 { return named[0].layer }
        if named.isEmpty {
            throw AgentError.notFound("No layer “\(r)”. Name it by id, exact name or #n (top = #1); doc info lists them.")
        }
        throw AgentError.badArgument("Several layers are called “\(r)” (\(named.map { "#\($0.index)" }.joined(separator: ", "))); use #n or the id.")
    }


    // MARK: Describing

    static func hex(_ c: RGB) -> String {
        func b(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(c.r), b(c.g), b(c.b))
    }

    /// `#rrggbb`, `#rgb`, `rrggbb`, white or black; `cmyk(0/0/0/100)`, inks in percent, which a CMYK
    /// document keeps as they are; `lab(50/20/-30)`, which a Lab document keeps as it is.
    /// "+2" after any of them: stops of light above it, for a 32 Bits/Channel document (Color Picker ▸ Intensity).
    static func color(_ s: String) throws -> RGB {
        if let x = ColorIntensity.parse(s) {
            guard ColorIntensity.range.contains(x.stops) else { throw AgentError.badArgument("“\(s)”: the intensity is -20 to +20 stops.") }
            return ColorIntensity.apply(x.stops, to: try color(x.color), in: .sRGB)
        }
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        do { if let own = try InkProfile.color(text: s) { return own } } catch { throw AgentError.badArgument(error.localizedDescription) }
        if t == "white" { return .white }
        if t == "black" { return .black }
        var h = t.hasPrefix("#") ? String(t.dropFirst()) : t
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { throw AgentError.badArgument("“\(s)” isn't a colour: write #rrggbb (or cmyk(c/m/y/k), in percent, or lab(L/a/b)), with +2 after it for two stops brighter in a 32-bit document.") }
        return RGB(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    static func r2(_ v: Double) -> JSON { .number((v * 100).rounded() / 100) }
    static func rect(_ r: CGRect) -> JSON { [r2(r.minX), r2(r.minY), r2(r.width), r2(r.height)] }

    static func kindName(_ c: LayerContent) -> String {
        switch c {
        case .image: "image"
        case .paint: "paint"
        case .adjustment: "adjustment"
        case .fill: "fill"
        case .text: "text"
        case .shape: "shape"
        case .group: "group"
        }
    }

    /// Canvas px bounds of a layer: its transformed content (a pixel layer's pixels, with a
    /// `renderer` to find them; nil when it has none), or the canvas for full-canvas kinds.
    static func bounds(_ l: DocLayer, _ doc: PhotonDocument, _ renderer: DocumentRenderer? = nil) -> CGRect? {
        if let renderer, case .paint = l.content { return renderer.visibleBounds(of: l, in: doc) }
        return DocumentRenderer.bounds(of: l, in: doc) ?? CGRect(x: 0, y: 0, width: doc.canvas.width, height: doc.canvas.height)
    }

    /// One layer as JSON (children nested for groups). `full` adds develop settings and paths.
    static func describe(_ l: DocLayer, _ doc: PhotonDocument, index: [UUID: Int], full: Bool = false, renderer: DocumentRenderer? = nil) throws -> JSON {
        var o: [String: JSON] = [
            "index": .number(Double(index[l.id] ?? 0)), "id": .string(l.id.uuidString), "name": .string(l.name),
            "kind": .string(kindName(l.content)), "kindLabel": .string(l.kindLabel),
            "visible": .bool(l.visible), "opacity": r2(l.opacity), "fill": r2(l.fill), "blend": .string(l.blend.rawValue),
            "clipped": .bool(l.clipped),
        ]
        if l.isBackground { o["background"] = true }
        if l.locks.any { o["locks"] = try JSON(encoding: l.locks) }
        if l.colorLabel != .none { o["colorLabel"] = .string(l.colorLabel.rawValue) }
        if let m = l.mask {
            o["mask"] = ["spec": .string(MaskSpec.describe(m.mask, recipes: m.recipes)), "enabled": .bool(m.enabled), "linked": .bool(m.linked),
                         "feather": r2(m.feather), "density": r2(m.mask.density)]
        }
        if let v = l.vectorMask {
            o["vectorMask"] = ["bounds": rect(v.path.bounds), "points": .number(Double(v.path.subpaths.map(\.nodes.count).reduce(0, +))),
                               "enabled": .bool(v.enabled), "linked": .bool(v.linked), "invert": .bool(v.invert), "feather": r2(v.feather)]
        }
        if let f = l.frame, let r = FrameOps.rect(of: l, in: doc) { o["frame"] = ["shape": .string(f.shape.rawValue), "rect": rect(r), "empty": .bool(l.isEmptyFrame)] }
        if let g = DocGenerativeTools.json(l) { o["generative"] = g }
        if !l.styles.isEmpty { o["styles"] = .number(Double(l.styles.count)) }
        if l.blendIf != nil { o["blendIf"] = true }
        if let b = l.advancedBlending {
            // Blending Options ▸ Advanced Blending, shown when any differs from Photoshop's defaults
            o["blending"] = .object(Dictionary(uniqueKeysWithValues: b.described.map { ($0.0, JSON.string($0.1)) }))
        }
        if let t = l.content.transform {
            o["transform"] = ["x": r2(t.x), "y": r2(t.y), "scaleX": .number((t.scaleX * 10000).rounded() / 10000),
                              "scaleY": .number((t.scaleY * 10000).rounded() / 10000), "rotation": r2(t.rotation)]
        }
        if let b = bounds(l, doc, renderer) { o["bounds"] = rect(b) } else { o["empty"] = true }
        describePhase3(l, doc, into: &o)
        switch l.content {
        case .image(let i):
            o["image"] = ["asset": .string(i.assetID), "originalName": i.originalName.map { .string($0) } ?? .null,
                          "pixelWidth": .number(Double(i.pixelWidth)), "pixelHeight": .number(Double(i.pixelHeight)),
                          "edited": .bool(!i.settings.isDefault), "erased": .number(Double(i.erase.count))]
            DocPatternTools.describe(i, into: &o)
            if full { o["develop"] = try JSON(encoding: i.settings) }
        case .paint(let p):
            o["paint"] = ["items": .number(Double(p.items.count)), "strokes": .number(Double(p.strokes.count)), "fills": .number(Double(p.fills.count)),
                          "bitmap": .bool(p.bitmapAssetID != nil)]
        case .adjustment(let a):
            o["adjustment"] = .string(a.kind.rawValue)
            o["params"] = try Operations.payload(of: a).payload
        case .fill(let f):
            switch f.kind {
            case .solid(let c): o["color"] = .string(hex(c))
            case .gradient(let g): o["gradient"] = try JSON(encoding: g)
            case .pattern(let p): o["pattern"] = DocPatternTools.describe(p)
            }
        case .text(let t):
            o["text"] = .string(t.plainText)
        case .shape(let s):
            o["shapeBounds"] = rect(s.path.bounds)
        case .group(let g):
            o["passThrough"] = .bool(g.passThrough)
            o["children"] = .array(try g.children.reversed().map { try describe($0, doc, index: index, full: full, renderer: renderer) })
        }
        if full, let v = l.vectorMask { o["vectorMaskPath"] = try JSON(encoding: v.path) }
        if full, let m = l.mask { o["maskObject"] = try JSON(encoding: m.mask) }
        return .object(o)
    }

    static func indexMap(_ doc: PhotonDocument) -> [UUID: Int] {
        Dictionary(rows(doc).map { ($0.layer.id, $0.index) }, uniquingKeysWith: { a, _ in a })
    }

    /// The stack as short lines, for results: "#1 Curves (adjustment)", children indented.
    static func stack(_ doc: PhotonDocument) -> JSON {
        .array(rows(doc).map { r in
            let l = r.layer
            var s = String(repeating: "  ", count: r.depth) + "#\(r.index) \(l.name) (\(kindName(l.content)))"
            if !l.visible { s += " hidden" }
            if l.clipped { s += " clipped" }
            if l.mask != nil { s += " masked" }
            return .string(s)
        })
    }

    static func result(_ d: Doc, _ fields: [String: JSON], layer: UUID? = nil) throws -> ToolOutput {
        var o = fields
        o["doc"] = .string(d.url.path)
        o["canvas"] = canvasJSON(d.doc.canvas)
        o["stack"] = stack(d.doc)
        if let id = layer, let l = d.doc.layer(id) { o["layer"] = try describe(l, d.doc, index: indexMap(d.doc), renderer: DocumentRenderer(package: d.package)) }
        return ToolOutput(.object(o))
    }

    static func canvasJSON(_ c: DocCanvas) -> JSON {
        ["width": .number(Double(c.width)), "height": .number(Double(c.height)), "ppi": .number(c.ppi), "colorSpace": .string(c.colorSpace.rawValue),
         "bitDepth": .number(Double(c.bitDepth)), "mode": .string(c.modeLabel)]
    }

    // MARK: doc new

    static func new(_ a: Arguments) throws -> ToolOutput {
        let from = try a.optString("from")
        var out: URL
        if let p = try a.optString("doc") { out = Operations.path(p) }
        else if let from {
            out = DocumentFactory.documentURL(besides: try PhotoRef.resolve(from).master)
        } else { throw AgentError.badArgument("Name the new document (e.g. poster.photon), or give “from” a photo.") }
        if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out = out.appendingPathExtension(DocumentPackage.pathExtension) }
        let fm = FileManager.default
        if fm.fileExists(atPath: out.path) {
            guard try a.bool("replace") else { throw AgentError.badArgument("\(out.path) already exists; pass replace to start it over (the old one goes to the Trash).") }
            try fm.trashItem(at: out, resultingItemURL: nil)
        }
        let package = DocumentPackage(directory: out)
        var doc: PhotonDocument
        var note: String?
        let bits = try a.optInt("bits")
        if let bits, ![8, 16, 32].contains(bits) { throw AgentError.badArgument("bits is 8, 16 or 32.") }
        var space: DocColorSpace? = try a.optString("color_space").map { s in
            guard let v = DocColorSpace.parse(s) else {
                throw AgentError.badArgument("“color_space” is sRGB, displayP3, adobeRGB or proPhotoRGB (grayGamma22 or grayGamma18 for a Grayscale document; lab for a Lab one; cmyk, or an installed CMYK profile's name, for a CMYK one).")
            }
            return v
        }
        if let mode = try DocModeTools.colorMode(a, "mode") {
            if let s = space, s.modeName != mode.modeName { throw AgentError.badArgument("\(s.profileName) isn't a profile for \(mode.modeCommand).") }
            space = space ?? mode
        }
        if from == nil, a.has("smart_object") { throw AgentError.badArgument("“smart_object” goes with “from”.") }
        if let from {
            for k in ["width", "height", "background", "ppi", "preset", "artboards"] where a.has(k) {
                throw AgentError.badArgument("“\(k)” doesn't go with “from”: the document takes the photo's size.")
            }
            if try a.bool("smart_object") {
                for k in ["color_space", "mode", "bits"] where a.has(k) { throw AgentError.badArgument("“\(k)” doesn't go with smart_object: the document takes the picture's own; change it afterwards.") }
                let file = Operations.path(from), layered = ["psd", "psb"].contains(file.pathExtension.lowercased())
                let ref = layered ? nil : try PhotoRef.resolve(from)
                do { doc = try DocumentFactory.openedAsSmartObject(ref?.master ?? file, settings: try ref?.settings() ?? EditSettings(), into: package) } catch {
                    try? fm.removeItem(at: out)
                    throw AgentError.badArgument("Couldn't open \(file.lastPathComponent) as a smart object: \(error.localizedDescription)")
                }
                let d = Doc(package: package, doc: doc)
                try save(d)
                return try result(d, ["created": true])
            }
            let light = Operations.path(from), isLight = FloatFiles.opens(light) && fm.fileExists(atPath: light.path)
            let ref = isLight ? nil : try PhotoRef.resolve(from), file = ref?.master ?? light
            if isLight, space != nil { try? fm.removeItem(at: out); throw AgentError.badArgument("\(light.lastPathComponent) brings its own colours: make the document, then doc convert-profile.") }
            let editing = isLight || space == nil && (bits == nil || bits == 32) ? nil : ComposeEditing(colorSpace: space, bitDepth: bits ?? 8)
            do {
                doc = try DocumentFactory.fromFile(file, settings: try ref?.settings() ?? EditSettings(), into: package, editing: editing)
                if isLight, let bits { try DocumentMode.setBitDepth(&doc, to: bits, package: package) }
            } catch {
                try? fm.removeItem(at: out)
                throw AgentError.badArgument("Couldn't make a document from \(file.lastPathComponent): \(error.localizedDescription)")
            }
            if bits == 32, !doc.canvas.isFloat {
                try? fm.removeItem(at: out)
                throw AgentError.badArgument("bits 32 with “from” is for OpenEXR, Radiance, PFM and floating-point TIFF files, which open that way by themselves; for another photo, make the document and then doc mode --bits 32.")
            }
            note = ref?.note
        } else {
            if bits == 32, space?.hasPlanes == true { throw AgentError.badArgument(FloatDocumentError.mode(space!.modeName).localizedDescription) }
            var w = try a.optInt("width"), h = try a.optInt("height")
            var ppi = try a.optDouble("ppi")
            if let name = try a.optString("preset") {
                guard let p = DocumentPreset.all.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    throw AgentError.badArgument("No preset “\(name)”. Use \(DocumentPreset.all.map(\.name).joined(separator: ", ")).")
                }
                w = w ?? p.width; h = h ?? p.height; ppi = ppi ?? p.ppi
            }
            guard let w, let h else { throw AgentError.badArgument("Give width and height (px), a preset, or “from” a photo.") }
            guard (1...30000).contains(w), (1...30000).contains(h) else { throw AgentError.badArgument("width and height are 1…30000 px.") }
            if let ppi, !(1...10000).contains(ppi) { throw AgentError.badArgument("ppi is 1…10000.") }
            let bg = try a.optString("background") ?? "white"
            var background = DocumentBackground.white, c = RGB.white
            switch bg.lowercased() {
            case "white": background = .white
            case "black": background = .black; c = .black
            case "transparent", "none": background = .transparent
            default: background = .color; c = try color(bg)
            }
            doc = try a.bool("artboards")      // File ▸ New's Artboards checkbox: one artboard holding Layer 1
                ? DocumentFactory.blankArtboard(width: w, height: h, ppi: ppi ?? 300, background: background, color: c,
                                                colorSpace: space ?? .sRGB, bitDepth: bits ?? 8)
                : DocumentFactory.blank(width: w, height: h, ppi: ppi ?? 300, background: background, color: c, colorSpace: space ?? .sRGB,
                                        bitDepth: bits ?? 8)
        }
        let d = Doc(package: package, doc: doc)
        try save(d)
        var o: [String: JSON] = ["created": true]
        if let note { o["note"] = .string(note) }
        return try result(d, o)
    }

    // MARK: doc info

    static func info(_ a: Arguments) throws -> ToolOutput {
        let d = try open(a)
        let idx = indexMap(d.doc), seen = DocumentRenderer(package: d.package)
        if let ref = try a.optString("layer") {
            let l = try resolve(d.doc, ref)
            return ToolOutput(["doc": .string(d.url.path), "layer": try describe(l, d.doc, index: idx, full: true, renderer: seen)])
        }
        if let words = try a.optString("filter") {
            guard let f = LayerFilter(words) else { throw AgentError.badArgument("“filter” is \(LayerFilter.help).") }
            let found = DocumentLayerOps.displayOrder(d.doc).compactMap { d.doc.layer($0) }.filter { f.matches($0, in: d.doc, package: d.package) }
            return ToolOutput(["doc": .string(d.url.path), "count": .number(Double(found.count)), "layers": .array(try found.map { l in
                guard case .object(var o) = try describe(l, d.doc, index: idx, renderer: seen) else { return .null }
                o["children"] = nil                     // a group's layers are listed when they match themselves
                return .object(o)
            })])
        }
        var o: [String: JSON] = [
            "doc": .string(d.url.path), "canvas": canvasJSON(d.doc.canvas),
            "layerCount": .number(Double(d.doc.allLayers.count)),
            "layers": .array(try d.doc.layers.reversed().map { try describe($0, d.doc, index: idx, renderer: seen) }),
        ]
        if let s = d.doc.source { o["source"] = .string(s) }
        if !d.doc.guides.isEmpty { o["guides"] = try JSON(encoding: d.doc.guides) }
        if !d.doc.savedSelections.isEmpty { o["savedSelections"] = .array(d.doc.savedSelections.map { .string($0.name) }) }
        o["note"] = "Layers are top first; index is the #n to name a layer by (Layers-panel order, a group's children after it). Bounds and transforms are canvas px, top-left origin; a pixel layer's bounds are round its pixels, and one with none is “empty”."
        return ToolOutput(.object(o))
    }

    // MARK: doc add-layer

    static func blend(_ s: String) throws -> BlendMode {
        guard let b = BlendMode.parse(s) else {
            throw AgentError.badArgument("Unknown blend “\(s)”. Use \(BlendMode.allCases.map(\.rawValue).joined(separator: ", ")) (passThrough for groups).")
        }
        return b
    }
    /// A mode this document has: Lab ones are without Darken, Lighten, Difference and the like, which
    /// the app dims.
    @discardableResult
    static func has(_ m: BlendMode, in d: PhotonDocument) throws -> BlendMode {
        guard m.available(in: d.canvas) else { throw AgentError.badArgument(ModeLimit.blend(m, d.canvas).localizedDescription) }
        return m
    }
    /// The modes among a style's or a filter's key=value pairs.
    static func has(modesIn pairs: [(String, String)], _ d: PhotonDocument) throws {
        for (k, v) in pairs where k.lowercased().contains("blend") || k.lowercased().contains("mode") { if let m = BlendMode.parse(v) { try has(m, in: d) } }
    }

    static func addLayer(_ a: Arguments) throws -> ToolOutput {
        var d = try open(a)
        // with --shape, --fill is the shape's own fill
        for k in ["paint", "group"] { _ = try a.bool(k) }         // true or false, not some other word
        let kinds = ["image", "adjustment", "fill", "group", "paint", "text", "shape", "pattern", "gradient"]
            .filter { a.has($0) && (a.raw[$0]?.bool != false) && !($0 == "fill" && a.has("shape")) }
        guard kinds.count == 1 else {
            throw AgentError.badArgument(kinds.isEmpty ? "Say what to add: image <file>, adjustment <kind>, fill <#hex>, paint, group, text \"…\" or shape rect|ellipse|triangle|polygon|line:x,y,w,h."
                                                       : "Add one kind at a time (got \(kinds.joined(separator: ", "))).")
        }
        var layer: DocLayer
        var notes: [String] = []
        switch kinds[0] {
        case "image":
            let p = try a.string("image")
            var file = Operations.path(p)
            var settings: EditSettings?
            if let ref = try? PhotoRef.resolve(p) {
                file = ref.master
                let e = try ref.settings()
                if !e.isDefault { settings = e; notes.append("The image keeps its Photon edits (\(ref.id.lastPathComponent)'s sidecar); change them with doc set develop.<setting>.") }
                if let n = ref.note { notes.append(n) }
            } else if !FileManager.default.fileExists(atPath: file.path) {
                throw AgentError.notFound("No file at \(file.path).")
            }
            do { layer = try DocumentFactory.imageLayer(for: file, canvas: d.doc.canvas, into: d.package, settings: settings) } catch {
                throw AgentError.badArgument("Couldn't place \(file.lastPathComponent): \(error.localizedDescription)")
            }
        case "adjustment":
            let k = try a.string("adjustment")
            guard let kind = Adjustment.Kind(rawValue: k) ?? Adjustment.Kind.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(k) == .orderedSame }),
                  kind != .retouch else {
                throw AgentError.badArgument("Unknown adjustment “\(k)”. Use one of \(Adjustment.Kind.allCases.filter { $0 != .retouch }.map(\.rawValue).joined(separator: ", ")).")
            }
            guard kind.available(in: d.doc.canvas) else { throw AgentError.badArgument(ModeLimit.adjustment(kind, d.doc.canvas).localizedDescription) }
            // as the app makes them: "Curves 1", with a white mask
            layer = DocumentLayerOps.makeAdjustmentLayer(kind, in: d.doc)
            layer.content = .adjustment(try Operations.adjustment(kind.defaultAdjustment, params: a.raw["params"]))
        case "fill":
            layer = DocumentLayerOps.makeFillLayer(.solid(try color(try a.string("fill"))), in: d.doc)
        case "gradient":
            var g = GradientFill()
            if a.raw["gradient"]?.bool == nil { g.stops = try DocTypeTools.gradientStops(try a.string("gradient")) }
            layer = DocumentLayerOps.makeFillLayer(.gradient(g), in: d.doc)
            for k in ["style", "angle", "scale", "reverse"] where a.has(k) {
                try DocTypeTools.setFill(&layer, ["gradient", k], a.raw[k] ?? .null, rawKey: k, package: d.package)
            }
        case "group":
            layer = DocumentLayerOps.makeGroup(in: d.doc)
        case "paint":
            layer = DocumentLayerOps.makePixelLayer(in: d.doc)
        case "text":
            layer = try textLayer(a, in: d.doc)
        case "pattern":
            layer = try DocPatternTools.patternLayer(a, package: d.package, in: d.doc)
        default:
            layer = try shapeLayer(a, in: d.doc)
        }
        // options that belong to one kind
        let own: [String: [String]] = ["text": ["font", "size", "color", "at", "box", "align"],
                                       "shape": ["stroke", "radius", "sides", "weight"], "pattern": ["scale", "angle"],
                                       "gradient": ["style", "reverse", "scale", "angle"]]
        for (kind, keys) in own where kinds[0] != kind && !(["pattern", "gradient"].contains(kinds[0]) && ["pattern", "gradient"].contains(kind)) {
            if let k = keys.first(where: { a.has($0) }) { throw AgentError.badArgument("“\(k)” goes with a \(kind) layer.") }
        }
        if kinds[0] != "adjustment", a.has("params") { throw AgentError.badArgument("“params” goes with an adjustment layer.") }
        if let n = try a.optString("name") { layer.name = n }
        if let o = try a.optDouble("opacity") { try Operations.checkRange("opacity", o, 0...1); layer.opacity = o }
        if let b = try a.optString("blend") {
            if b == "passThrough" {
                guard layer.isGroup else { throw AgentError.badArgument("Pass Through is for groups.") }
            } else {
                layer.blend = try has(blend(b), in: d.doc)
                if case .group(var g) = layer.content { g.passThrough = false; layer.content = .group(g) }
            }
        }
        let above = try a.optString("above").map { try resolve(d.doc, $0) }
        let below = try a.optString("below").map { try resolve(d.doc, $0) }
        let group = try a.optString("in_group").map { try resolve(d.doc, $0) }
        if let group, !group.isGroup { throw AgentError.badArgument("“\(group.name)” isn't a group.") }
        if let above, let group, d.doc.location(of: above.id)?.parent != group.id {
            throw AgentError.badArgument("“\(above.name)” isn't in “\(group.name)”; give one of above / in_group.")
        }
        if let below {
            // Photoshop's ⌘-click on New Layer: just under it (under a group, outside it; joins a
            // clipping mask it lands in; never under the Background, where it goes above)
            guard above == nil, group == nil else { throw AgentError.badArgument("Give one of above / below / in_group.") }
            DocumentLayerOps.insertNewBelow(layer, active: below.id, in: &d.doc)
        } else {
            d.doc.insert(layer, above: above?.id, inGroup: group?.id)
        }
        if try a.bool("clipped") { try clip(&d.doc, layer.id, true) }
        try save(d)
        var o: [String: JSON] = ["added": .string(layer.id.uuidString)]
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return try result(d, o, layer: layer.id)
    }

    /// `selection:<shape>` (a path) or any other selection (saved:<name>, subject, wand:…) as mask items.
    static func selectionItems(_ spec: String, _ op: MaskOp, units: String, space: DocumentMaskSpace, in d: Doc) async throws -> [MaskItem] {
        let fractions = units.hasPrefix("fraction"), kind = spec.split(separator: ":").first.map { $0.lowercased() } ?? ""
        if ["rect", "rectangle", "ellipse", "polygon", "svg", "path"].contains(kind) || spec.first.map({ $0.isNumber || "Mm".contains($0) && !spec.hasPrefix("mask") && !spec.hasPrefix("midtones") }) == true {
            return [MaskItem(op, space.shape(canvasPath: try PathSpec.parse(spec, canvas: d.doc.canvas, fractions: fractions, doc: d.doc)))]
        }
        var o = SelectionSpec.Options()
        o.fractions = fractions
        let made = try await SelectionSpec.make([spec], in: d, options: o)
        if DocumentSelection.isAll(made.mask) { return [MaskItem(op, space.shape(canvasPath: .rectangle(d.doc.canvasRect)))] }
        // drawn as pixels first, so inverses and subtractions stay inside this one item
        var sel = made.mask
        if !DocumentSelection.isUnion(sel) {
            let r = DocumentSelection.rasterSize(canvas: d.doc.size)
            sel = try DocumentSelection.frozenSelection(DocumentSelection.image(sel, width: r.width, height: r.height, rasters: DocumentSelection.rasters(d.package)), into: d.package)
        }
        var m = Mask(base: 0)
        try DocumentSelection.paint(sel, op, onto: &m, space: space, canvas: d.doc.size, package: d.package)
        return m.items
    }

    /// Items that add, as the one item a mask is intersected with.
    static func intersecting(_ items: [MaskItem], space: DocumentMaskSpace, in d: Doc) throws -> [MaskItem] {
        var one = items
        if items.count > 1 {
            let r = DocumentSelection.rasterSize(canvas: space.size)
            one = try DocumentSelection.frozenSelection(DocumentSelection.image(Mask(base: 0, items: items), width: r.width, height: r.height,
                                                                                rasters: DocumentSelection.rasters(d.package)), into: d.package).items
        }
        return one.map { var i = $0; i.join = .intersect; return i }
    }

    // MARK: doc set

    /// Keys of DocLayer that `set` may reach by path (content has its own keys).
    static let layerKeys = ["name", "visible", "opacity", "fill", "blend", "clipped", "locks", "colorLabel", "isBackground", "mask", "vectorMask"]
    static let keyAliases = ["background": "isBackground", "label": "colorLabel", "hidden": "visible"]

    static func percent(_ v: JSON) -> JSON {
        if let s = v.string, s.hasSuffix("%"), let n = Double(s.dropLast()) { return .number(n / 100) }
        return v
    }

    static func set(_ a: Arguments) throws -> ToolOutput {
        var d = try open(a)
        var l = try resolve(d.doc, try a.string("layer"))
        let sets = try Operations.assignments(a)
        guard !sets.isEmpty else { throw AgentError.badArgument("Give key=value pairs, e.g. opacity=0.5 blend=multiply transform.x=400 develop.exposure=0.3.") }
        var develop: [(String, JSON)] = [], params: JSON = .object([:])
        var transform: JSON?
        var tree = try JSON(encoding: l)
        var leaves: [[String]] = []
        var notes: [String] = []
        var blending: AdvancedBlending?          // Blending Options ▸ Advanced Blending (AdvancedBlending.swift)
        for (rawKey, rawValue) in sets {
            var parts = rawKey.trimmingCharacters(in: .whitespaces).split(separator: ".").map(String.init)
            guard let head = parts.first else { throw AgentError.badArgument("Empty key.") }
            var v = rawValue
            switch head {
            case "develop":
                guard case .image = l.content else { throw AgentError.badArgument("develop.* is for image layers; “\(l.name)” is a \(l.kindLabel).") }
                guard parts.count > 1 else { throw AgentError.badArgument("Write develop.<setting>, e.g. develop.exposure=0.3 or develop.light.contrast=20.") }
                develop.append((parts.dropFirst().joined(separator: "."), v))
            case "params", "adjustment":
                guard case .adjustment = l.content else { throw AgentError.badArgument("params.* is for adjustment layers; “\(l.name)” is a \(l.kindLabel).") }
                if parts.count == 1 {
                    guard let o = try Operations.objectArgument(v, "params") else { throw AgentError.badArgument("params needs a JSON object.") }
                    params = params.merging(o)
                } else {
                    var patch = v
                    for k in parts.dropFirst().reversed() { patch = .object([k: patch]) }
                    params = params.merging(patch)
                }
            case "transform":
                guard let t = l.content.transform else {
                    throw AgentError.badArgument("“\(l.name)” has no transform (\(l.kindLabel)s cover the whole canvas).")
                }
                var tj = try transform ?? JSON(encoding: t)
                let rest = Array(parts.dropFirst())
                if rest.isEmpty {
                    guard let o = v.object else { throw AgentError.badArgument("transform needs an object, or write transform.x=…") }
                    try tj.checkKeys(of: .object(o)); tj = tj.merging(.object(o))
                } else {
                    guard rest.count == 1, ["x", "y", "scaleX", "scaleY", "rotation"].contains(rest[0]) else {
                        throw AgentError.badArgument("Transform keys are transform.x, transform.y (centre, canvas px), transform.scaleX, transform.scaleY (1 = 100%, negative flips) and transform.rotation (degrees).")
                    }
                    guard let n = v.number ?? percent(v).number.map({ $0 }) else { throw AgentError.badArgument("\(rawKey) must be a number.") }
                    tj = try tj.setting(rest, to: .number(n))
                }
                transform = tj
            case "text":
                guard parts.count == 2 || (parts.count == 4 && parts[1].hasPrefix("paragraph")) else {
                    throw AgentError.badArgument("Write text.content=…, text.size=…, text.font=…, text.color=#rrggbb, text.tracking, text.leading, text.align (every paragraph) or text.paragraph.<n>.align (one paragraph).")
                }
                try setText(&l, key: parts.dropFirst().joined(separator: "."), value: v, rawKey: rawKey, in: d.doc)
            case "shape":
                guard parts.count == 2 else { throw AgentError.badArgument("Write shape.fill=#rrggbb|none, shape.stroke=#rrggbb,width[,align]|none or shape.radius=px.") }
                try setShape(&l, key: parts[1], value: v, rawKey: rawKey)
            case "passThrough", "collapsed":
                guard case .group(var g) = l.content else { throw AgentError.badArgument("\(head) is for groups.") }
                guard let b = v.bool else { throw AgentError.badArgument("\(head) is true or false.") }
                if head == "passThrough" { g.passThrough = b } else { g.collapsed = b }
                l.content = .group(g)
            case let k where k == "blending" || (parts.count == 1 && AdvancedBlending.key(k) != nil):
                guard k != "blending" || parts.count == 2 else {
                    throw AgentError.badArgument("Write blending.<option>=…, or the option alone: \(AdvancedBlending.keys.joined(separator: ", ")).")
                }
                let name = k == "blending" ? parts[1] : k
                let text = v.string ?? v.bool.map { $0 ? "on" : "off" } ?? v.number.map { $0 == 0 ? "off" : "on" } ?? ""
                var b = blending ?? l.blending
                do { try b.set(name, text) } catch let e as AdvancedBlending.BadValue { throw AgentError.badArgument(e.description) }
                blending = b
            case "gradient", "pattern":
                try DocTypeTools.setFill(&l, parts, v, rawKey: rawKey, package: d.package)
            case "color":
                guard case .fill = l.content else { throw AgentError.badArgument("color is for fill layers.") }
                guard let s = v.string else { throw AgentError.badArgument("color is #rrggbb.") }
                l.content = .fill(FillContent(.solid(try color(s))))
            default:
                if let alias = keyAliases[head] {
                    parts[0] = alias
                    if head == "hidden", let b = v.bool ?? ["on": true, "off": false][v.string?.lowercased() ?? ""] { v = .bool(!b) }
                }
                let key = parts[0]
                guard layerKeys.contains(key) else {
                    throw AgentError.badArgument("Unknown key “\(rawKey)”. Use name, visible, opacity, fill, blend, clipped, the blending options (\(AdvancedBlending.keys.joined(separator: ", "))), transform.x/y/scaleX/scaleY/rotation, locks.position (…transparency, pixels, all), colorLabel, mask.enabled/linked/feather/density/invert, vectorMask.enabled/invert/feather/density, passThrough and collapsed (groups), color (fill layers), text.content/size/font/color/tracking/leading, text.align/indentLeft/indentRight/indentFirst/spaceBefore/spaceAfter/hyphenate (every paragraph) or text.paragraph.<n>.<key> (one paragraph) (text layers), shape.fill/stroke/radius (shape layers), develop.<setting> (image layers) or params.<field> (adjustment layers).")
                }
                if key == "name" { v = .string(v.string ?? (v.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? rawValue.serialized())) }
                if key == "opacity" || key == "fill" { v = percent(v); if let n = v.number { try Operations.checkRange(key, n, 0...1) } }
                if key == "blend", let s = v.string {
                    if s == "passThrough" {
                        guard case .group(var g) = l.content else { throw AgentError.badArgument("Pass Through is for groups.") }
                        g.passThrough = true; l.content = .group(g)
                        continue
                    }
                    v = .string(try has(blend(s), in: d.doc).rawValue)
                    if case .group(var g) = l.content, g.passThrough {
                        g.passThrough = false; l.content = .group(g)
                        notes.append("“\(l.name)” is no longer Pass Through: its blend mode now applies to the group as a whole.")
                    }
                }
                if key == "colorLabel", let s = v.string, LayerColorLabel(rawValue: s) == nil {
                    throw AgentError.badArgument("colorLabel is one of \(LayerColorLabel.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                if key == "mask", parts.count > 1 {
                    guard l.mask != nil else { throw AgentError.badArgument("“\(l.name)” has no layer mask; add one with doc mask.") }
                    // Mask's own fields sit one level down
                    if ["invert", "density"].contains(parts[1]) { parts.insert("mask", at: 1) }
                    if parts.last == "density" || parts.last == "feather" { v = percent(v) }
                    if parts.last == "density", let n = v.number { try Operations.checkRange("mask.density", n, 0...1) }
                    if parts.last == "feather", let n = v.number { try Operations.checkRange("mask.feather", n, 0...1000) }
                }
                if key == "vectorMask", parts.count > 1 {
                    guard l.vectorMask != nil else { throw AgentError.badArgument("“\(l.name)” has no vector mask; add one with doc vector-mask.") }
                    if parts.last == "density", let n = v.number { try Operations.checkRange("vectorMask.density", n, 0...1) }
                }
                if key == "mask" || key == "vectorMask", parts.count == 1 {
                    throw AgentError.badArgument("Change masks with doc mask / doc vector-mask, or a field such as mask.enabled=false.")
                }
                // a switch also takes on / off, as the filter and style commands do
                if let word = v.string?.lowercased(), ["on", "off"].contains(word), Operations.value(tree, at: parts)?.bool != nil { v = .bool(word == "on") }
                tree = try tree.setting(parts, to: v, shown: rawKey)
                if v.object == nil && v.array == nil { leaves.append(parts) }
            }
        }
        // plain layer fields, decoded and checked: the decoder falls back quietly on wrong types
        if !leaves.isEmpty {
            var o = tree.object ?? [:]
            o["content"] = try JSON(encoding: l.content)
            tree = .object(o)
            let back: DocLayer
            do { back = try tree.decode(DocLayer.self) } catch { throw AgentError.badArgument("The layer couldn't be read back: \(Operations.describe(error))") }
            let check = try JSON(encoding: back)
            for p in leaves where Operations.value(tree, at: p) != Operations.value(check, at: p) {
                throw AgentError.badArgument("“\(p.joined(separator: "."))” can't be \(Operations.value(tree, at: p)?.serialized() ?? "null") (Photon read it as \(Operations.value(check, at: p)?.serialized() ?? "nothing")).")
            }
            // linking or unlinking a mask keeps it where it is on the canvas, as doc mask link does
            var linked = back
            if let was = l.mask?.linked, let now = back.mask?.linked, was != now {
                linked.mask?.linked = was
                do { try DocumentMaskOps.setMaskLinked(now, layer: &linked, in: d.doc, package: d.package) } catch { throw AgentError.badArgument(error.localizedDescription) }
            }
            if let was = l.vectorMask?.linked, let now = back.vectorMask?.linked, was != now {
                linked.vectorMask?.linked = was
                do { try DocumentMaskOps.setVectorMaskLinked(now, layer: &linked, in: d.doc) } catch { throw AgentError.badArgument(error.localizedDescription) }
            }
            l = linked
        }
        if let blending { l.blending = blending }
        if let tj = transform {
            let t: LayerTransform
            do { t = try tj.decode(LayerTransform.self) } catch { throw AgentError.badArgument("transform: \(Operations.describe(error))") }
            guard [t.x, t.y, t.scaleX, t.scaleY, t.rotation].allSatisfy(\.isFinite), t.scaleX != 0, t.scaleY != 0 else {
                throw AgentError.badArgument("transform values must be finite, and scales not 0.")
            }
            if !l.locks.canMove { notes.append("“\(l.name)” has its position locked in the app; the agent moved it anyway.") }
            l.content.transform = t
        }
        if params != .object([:]), case .adjustment(let adj) = l.content {
            l.content = .adjustment(try Operations.adjustment(adj, params: params))
        }
        if !develop.isEmpty, case .image(var i) = l.content {
            i = try developImage(i, develop, package: d.package)
            l.content = .image(i)
        }
        if l.isBackground && l.clipped { throw AgentError.badArgument("The Background layer can't be clipped.") }
        let wasClipped = d.doc.layer(l.id)?.clipped ?? false
        d.doc.update(l.id) { $0 = l }
        if l.clipped != wasClipped { d.doc.update(l.id) { $0.clipped = wasClipped }; try clip(&d.doc, l.id, l.clipped) }
        try save(d)
        var o: [String: JSON] = [:]
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return try result(d, o, layer: l.id)
    }

    /// Changes an image layer's Camera Raw settings through the same setter as set_settings.
    static func developImage(_ i: ImageContent, _ sets: [(String, JSON)], package: DocumentPackage) throws -> ImageContent {
        var tree = try Operations.filled(try JSON(encoding: i.settings))
        var leaves: [[String]] = []
        for (k, v) in sets {
            let p = try Operations.settingPath(k)
            tree = try tree.setting(p, to: v, shown: "develop.\(k)")
            if v.object == nil && v.array == nil { leaves.append(p) }
        }
        try Operations.checkRanges(tree)
        try Operations.checkDevelopRanges(tree)
        let e = try Operations.decodeSettings(tree, checking: leaves)
        try Operations.validate(e)
        var out = i
        out.settings = e
        // the developed size follows crop, 90° turns and the geometry transform
        if e.crop != i.settings.crop || e.quarterTurns != i.settings.quarterTurns || e.transform != i.settings.transform {
            let url = package.assetURL(i.assetID)
            if let src = try? SourceImage(url: url, isRAW: PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased())) {
                let s = Pipeline.outputSize(src, e)
                out.pixelWidth = max(1, Int(s.width)); out.pixelHeight = max(1, Int(s.height))
            }
        }
        return out
    }

    // MARK: doc mask

    /// Words `doc mask` takes besides mask specs.
    static let maskActions: Set<String> = ["enable", "disable", "link", "unlink", "apply", "delete", "remove", "none", "clear", "invert", "from-transparency"]

    /// `doc mask <doc> <layer> …`: specs (reveal, hide, mask specs, selection:<shape>) make a new
    /// mask; actions (enable, disable, link, unlink, invert, density=…, feather=…) change it; apply
    /// bakes it into a pixel layer; delete removes it.
    static func mask(_ a: Arguments) async throws -> ToolOutput {
        var d = try open(a)
        let engine = try SubjectTools.choice(a, "subject_engine")
        var l = try resolve(d.doc, try a.string("layer"))
        var notes: [String] = []
        var specs: [String] = []
        var object: JSON?
        if let v = a.raw["spec"], !v.isNull {
            if v.object != nil { object = v } else { specs = try a.strings("spec") }
        }
        // split the words: actions, key=value switches, and specs
        var actions: [String] = []
        var density = try a.optDouble("density"), feather = try a.optDouble("feather")
        var shapes: [String] = []
        for w in specs {
            let lw = w.lowercased()
            if maskActions.contains(lw) { actions.append(lw == "remove" || lw == "none" || lw == "clear" ? "delete" : lw); continue }
            if let eq = w.firstIndex(of: "="), case let key = w[..<eq].lowercased(), ["density", "feather"].contains(key) {
                let raw = String(w[w.index(after: eq)...])
                var v = Double(raw.replacingOccurrences(of: "%", with: ""))
                if raw.hasSuffix("%"), let x = v { v = x / 100 }
                guard let v else { throw AgentError.badArgument("“\(w)”: \(key) needs a number.") }
                if key == "density" { density = v } else { feather = v }
                continue
            }
            shapes.append(w)
        }
        if actions.contains("from-transparency") {
            guard actions == ["from-transparency"], shapes.isEmpty, object == nil else { throw AgentError.badArgument("from-transparency makes the whole mask; it goes alone.") }
            if d.doc.canvas.isFloat { throw FloatDocumentError.command("From Transparency") }
            do { try PixelAdjust.maskFromTransparency(l.id, in: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
            try save(d)
            return try result(d, ["fromTransparency": true], layer: l.id)
        }
        if actions.contains("delete") {
            guard actions == ["delete"], shapes.isEmpty, object == nil else { throw AgentError.badArgument("delete removes the mask; it goes alone.") }
            guard l.mask != nil else { throw AgentError.badArgument("“\(l.name)” has no layer mask.") }
            l.mask = nil
            d.doc.update(l.id) { $0 = l }
            try save(d)
            return try result(d, ["deleted": true], layer: l.id)
        }
        let words = shapes.map { $0.lowercased() }
        let units = try a.optString("units") ?? "px"
        guard ["px", "pixels", "fraction", "fractions"].contains(units) else { throw AgentError.badArgument("“units” is px (default) or fraction.") }
        if !shapes.isEmpty || object != nil {
            if l.isBackground { throw AgentError.badArgument("The Background layer can't have a mask; make it a normal layer first (doc set <doc> \"\(l.name)\" isBackground=false).") }
            let old = l.mask
            let linked = old?.linked ?? true
            var m: Mask
            if words.count == 1, ["reveal", "white", "all"].contains(words[0]) { m = Mask(base: 1) }
            else if words.count == 1, ["hide", "black"].contains(words[0]) { m = Mask(base: 0) }
            else if let object { m = try MaskSpec.from(object, invert: false) }
            else {
                // selection:<shape> items are canvas paths, mapped into the mask's space; the rest are mask specs
                let space = DocumentMaskSpace(layer: l, in: d.doc, linked: linked)
                var items: [MaskItem] = []
                var plain: [String] = []
                func flushPlain() throws {
                    guard !plain.isEmpty else { return }
                    items += try MaskSpec.parse(plain).items
                    plain = []
                }
                for w in shapes {
                    var body = w, op = MaskOp.add
                    let within = body.hasPrefix("&")
                    if body.hasPrefix("-") { op = .subtract; body.removeFirst() } else if within || body.hasPrefix("+") { body.removeFirst() }
                    let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
                    guard parts.count == 2, ["selection", "select", "sel"].contains(parts[0].lowercased()) else { plain.append(w); continue }
                    try flushPlain()
                    let made = try await selectionItems(parts[1], op, units: units, space: space, in: d)
                    items += within ? try intersecting(made, space: space, in: d) : made
                }
                try flushPlain()
                m = Mask(items)
            }
            var lm = LayerMask(m, linked: linked)
            if let old { lm.feather = old.feather; lm.enabled = old.enabled }
            let ai = m.items.contains { item in
                switch item.shape { case .sky, .people, .object: true; default: false }
            }
            if ai { notes.append("Sky, people and object masks are stored as recipes here; Apple Vision works them out when the document renders.") }
            l.mask = lm
        } else if l.mask == nil {
            throw AgentError.badArgument("“\(l.name)” has no layer mask. Give one: reveal, hide, selection:<shape>, \(MaskSpec.help).")
        }
        guard var lm = l.mask else { throw AgentError.badArgument("“\(l.name)” has no layer mask.") }
        // switches, flags first (MCP), then words
        if a.has("enabled") { lm.enabled = try a.bool("enabled") }
        if try a.bool("invert") { lm.mask.invert.toggle() }
        if let f = feather { try Operations.checkRange("feather", f, 0...1000); lm.feather = f }
        if let v = density { try Operations.checkRange("density", v, 0...1); lm.mask.density = v }
        for act in actions {
            switch act {
            case "enable": lm.enabled = true
            case "disable": lm.enabled = false
            case "invert": lm.mask.invert.toggle()
            default: break
            }
        }
        l.mask = lm
        var link: Bool? = a.has("linked") ? try a.bool("linked") : nil
        if actions.contains("link") { link = true }
        if actions.contains("unlink") { link = false }
        if actions.contains("link") && actions.contains("unlink") { throw AgentError.badArgument("link or unlink, not both.") }
        if let link, link != lm.linked {
            if shapes.isEmpty && object == nil {
                // an existing mask: keep it where it is on the canvas
                do { try DocumentMaskOps.setMaskLinked(link, layer: &l, in: d.doc, package: d.package) } catch { throw AgentError.badArgument(error.localizedDescription) }
                if l.content.transform == nil { notes.append("“\(l.name)” covers the whole canvas, so its mask is on the canvas either way.") }
            } else {
                // a new mask given in fractions: they are fractions of the space asked for
                l.mask?.linked = link
            }
        }
        // Select Subject / Background: worked out now with the Select Subject engine and frozen
        var subjectFields: [String: JSON] = [:]
        if !shapes.isEmpty || object != nil || engine != nil {
            subjectFields = try await freezeSubject(&l, in: d, engine: engine, rerun: shapes.isEmpty && object == nil)
            if let n = subjectFields.removeValue(forKey: "note")?.string { notes.append(n) }
        }
        if actions.contains("apply") {
            d.doc.update(l.id) { $0 = l }
            if let why = DocumentMaskOps.applyRefusal(l) { throw AgentError.badArgument(why) }
            do { try DocumentMaskOps.apply(l.id, in: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch {
                throw AgentError.badArgument(error.localizedDescription)
            }
            try save(d)
            return try result(d, subjectFields.merging(["applied": true]) { $1 }, layer: l.id)
        }
        if let lm = l.mask, !shapes.isEmpty || object != nil {
            notes.append(lm.linked ? "Mask spec coordinates are fractions (0–1) of the layer's own content, before its transform (a linked mask moves with the layer); selection:<shape> is in canvas px."
                                   : "Mask spec coordinates are fractions (0–1) of the canvas (an unlinked mask stays put when the layer moves); selection:<shape> is in canvas px.")
        }
        d.doc.update(l.id) { $0 = l }
        try save(d)
        var fields = subjectFields
        if !notes.isEmpty { fields["notes"] = .array(notes.map { .string($0) }) }
        return try result(d, fields, layer: l.id)
    }

    /// `doc mask`'s Select Subject / Background items, worked out with the Select Subject engine
    /// (`engine`, or Photon's setting) and frozen into the package with their recipes, as the
    /// app's Select ▸ Subject on a mask does; with only Apple Vision to run they stay live recipes.
    /// `rerun` (an engine named for an existing mask): frozen subject items run again too.
    /// Returns subjectEngine / subjectEngineName / subjectNote (a fallback) and a note.
    static func freezeSubject(_ l: inout DocLayer, in d: Doc, engine: SubjectEngineChoice?, rerun: Bool) async throws -> [String: JSON] {
        guard var lm = l.mask else { return [:] }
        if rerun {
            // frozen subject / background items go back to their recipes, to be worked out again
            for i in lm.mask.items.indices {
                if case .raster(let id) = lm.mask.items[i].shape, let r = lm.recipes[id], DocumentMasks.usesSubject(r) {
                    lm.mask.items[i].shape = r
                    lm.recipes[id] = nil
                }
            }
            l.mask = lm
        }
        guard lm.mask.items.contains(where: { DocumentMasks.usesSubject($0.shape) }) else {
            return engine == nil ? [:] : ["note": "The mask doesn't use the subject, so no Select Subject engine ran."]
        }
        let out: (LayerMask, DocumentSubjectFreeze)?
        do { out = try await DocumentMasks.freezeSubjectItems(of: l, in: d.doc, package: d.package, choice: engine ?? .auto) }
        catch { throw AgentError.badArgument(error.localizedDescription) }
        guard let (mask, run) = out else { return [:] }
        l.mask = mask
        var o: [String: JSON] = ["subjectEngine": .string(run.engine), "subjectEngineName": .string(run.engineName)]
        if let n = run.notice { o["subjectNote"] = .string(n) }
        o["note"] = .string(run.frozen > 0
            ? "Select Subject ran with \(run.engineName) and its result is frozen into the document's masks/; the recipe is kept, so the app's Recompute runs it again."
            : "Subject / background stay live recipes: Apple Vision works them out when the document renders (Photon's Select Subject setting runs on this Mac with Apple Vision).")
        return o
    }

    // MARK: doc vector-mask

    static func vectorMask(_ a: Arguments) throws -> ToolOutput {
        var d = try open(a)
        var l = try resolve(d.doc, try a.string("layer"))
        let spec = try a.optString("spec")
        if let spec, ["none", "remove", "delete", "clear"].contains(spec.lowercased()) {
            guard l.vectorMask != nil else { throw AgentError.badArgument("“\(l.name)” has no vector mask.") }
            l.vectorMask = nil
        } else {
            if l.isBackground { throw AgentError.badArgument("The Background layer can't have a vector mask; make it a normal layer first (isBackground=false).") }
            var vm: VectorMask
            if let spec {
                let units = try a.optString("units") ?? "px"
                guard ["px", "pixels", "fraction", "fractions"].contains(units) else { throw AgentError.badArgument("“units” is px (default) or fraction.") }
                let canvasPath: VectorPath
                switch spec.lowercased() {
                case "reveal", "reveal-all", "white": canvasPath = VectorPath()
                case "hide", "hide-all", "black": canvasPath = VectorPath()
                default: canvasPath = try PathSpec.parse(spec, canvas: d.doc.canvas, fractions: units.hasPrefix("fraction"), doc: d.doc)
                }
                // linked, like Photoshop: stored in the layer's own content space
                var path = canvasPath
                if let t = l.content.transform {
                    path = canvasPath.applying(t.homography(content: DocumentRenderer.contentSize(of: l, in: d.doc)).inverse())
                }
                vm = VectorMask(path: path)
                if let old = l.vectorMask { vm.feather = old.feather; vm.density = old.density; vm.enabled = old.enabled }
                // Photoshop's Reveal All is an empty path shown inverted (nothing hidden); Hide All an empty path
                if ["reveal", "reveal-all", "white"].contains(spec.lowercased()) { vm.invert = true }
            } else {
                guard let old = l.vectorMask else { throw AgentError.badArgument("Give a shape: \(PathSpec.help), reveal, hide or none.") }
                vm = old
            }
            if try a.bool("invert") { vm.invert.toggle() }
            if a.has("enabled") { vm.enabled = try a.bool("enabled") }
            if let f = try a.optDouble("feather") { try Operations.checkRange("feather", f, 0...1000); vm.feather = f }
            if let v = try a.optDouble("density") { try Operations.checkRange("density", v, 0...1); vm.density = v }
            l.vectorMask = vm
            if a.has("linked") {
                do { try DocumentMaskOps.setVectorMaskLinked(try a.bool("linked"), layer: &l, in: d.doc) } catch { throw AgentError.badArgument(error.localizedDescription) }
            }
        }
        d.doc.update(l.id) { $0 = l }
        try save(d)
        return try result(d, [:], layer: l.id)
    }

    // MARK: doc path

    /// The Paths panel: saved paths (canvas px) and the Work Path.
    static func path(_ a: Arguments) throws -> ToolOutput {
        var d = try open(a)
        let action = (try a.optString("action") ?? "list").lowercased()
        // a path's outline can run to thousands of points: short ones, or the one asked for by name
        let asked = (try a.optString("name") ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        func describe(_ name: String, _ p: VectorPath, work: Bool = false) -> JSON {
            var o: [String: JSON] = ["name": .string(name), "bounds": rect(p.bounds),
                                     "subpaths": .number(Double(p.subpaths.count)),
                                     "points": .number(Double(p.subpaths.map(\.nodes.count).reduce(0, +)))]
            let svg = PathSpec.svgData(p)
            if svg.count <= 600 || (action == "list" && (name.lowercased() == asked || (work && asked == "work"))) { o["svg"] = .string(svg) }
            if work { o["work"] = true }
            return .object(o)
        }
        func list() -> JSON {
            var out = d.doc.paths.map { describe($0.name, $0.path) }
            if let w = d.doc.workPath, !w.isEmpty { out.append(describe("Work Path", w, work: true)) }
            return .array(out)
        }
        let isWork = { (n: String) in ["work", "work path", "workpath"].contains(n.lowercased()) }
        switch action {
        case "list", "info":
            return ToolOutput(["doc": .string(d.url.path), "paths": list(), "canvas": canvasJSON(d.doc.canvas),
                               "note": "Paths are canvas px, top-left origin. svg is the path as SVG path data; a long one shows when you name it (list <name>)."])
        case "add", "set", "save":
            let name = try a.string("name").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw AgentError.badArgument("Name the path.") }
            let data = try a.strings("data").joined(separator: " ")
            guard !data.isEmpty else { throw AgentError.badArgument("Give the path: \(PathSpec.help), SVG path data, or points like 10,10 90,10 50,80.") }
            let units = try a.optString("units") ?? "px"
            guard ["px", "pixels", "fraction", "fractions"].contains(units) else { throw AgentError.badArgument("“units” is px (default) or fraction.") }
            let p = try PathSpec.parse(data, canvas: d.doc.canvas, fractions: units.hasPrefix("fraction"), doc: d.doc)
            if isWork(name) {
                d.doc.workPath = p
            } else if let i = d.doc.paths.firstIndex(where: { $0.name == name }) {
                guard try a.bool("replace") || action == "set" else {
                    throw AgentError.badArgument("There's already a path “\(name)”; pass replace to change it.")
                }
                d.doc.paths[i].path = p
            } else {
                d.doc.paths.append(NamedPath(name: name, path: p))
            }
            try save(d)
            return ToolOutput(["doc": .string(d.url.path), "path": describe(isWork(name) ? "Work Path" : name, p, work: isWork(name)), "paths": list()])
        case "fill", "stroke", "rename", "duplicate":
            let done = try DocPathTools.run(action, a, &d)
            try save(d)
            if let id = done.layer { return try result(d, done.fields, layer: id) }
            return ToolOutput(.object(done.fields.merging(["doc": .string(d.url.path), "paths": list()]) { x, _ in x }))
        case "delete", "remove":
            let name = try a.string("name").trimmingCharacters(in: .whitespaces)
            if isWork(name) {
                guard d.doc.workPath != nil else { throw AgentError.notFound("The document has no Work Path.") }
                d.doc.workPath = nil
            } else {
                guard let i = d.doc.paths.firstIndex(where: { $0.name == name }) ?? d.doc.paths.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                    _ = try PathSpec.saved(name, in: d.doc)        // the not-found message, with the names
                    throw AgentError.notFound("No path “\(name)”.")
                }
                d.doc.paths.remove(at: i)
            }
            try save(d)
            return ToolOutput(["doc": .string(d.url.path), "deleted": .string(name), "paths": list()])
        default:
            throw AgentError.badArgument("“action” is list, add, delete, rename, duplicate, fill or stroke.")
        }
    }

    // MARK: doc arrange: move, group, ungroup, delete, duplicate, forward/backward/front/back

    /// The arrange actions, through the app's layer commands (`DocumentLayerOps`), so agents and
    /// the Layers panel follow the same Photoshop rules.
    static func arrange(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action")
        var refs = try a.strings("layers")
        if let one = try a.optString("layer") { refs.insert(one, at: 0) }
        var d = try open(a)
        if action == "delete-hidden" {
            guard refs.isEmpty else { throw AgentError.badArgument("delete-hidden deletes every hidden layer; name none.") }
            let ids = DocumentLayerOps.hiddenLayers(in: d.doc)
            guard !ids.isEmpty else { throw AgentError.badArgument("No layer is hidden.") }
            refs = ids.map(\.uuidString)
        }
        guard !refs.isEmpty else { throw AgentError.badArgument("Name the layer(s) to \(action).") }
        let layers = try refs.map { try resolve(d.doc, $0) }
        let ids = layers.map(\.id)
        var o: [String: JSON] = [:]
        var focus: UUID?
        switch action {
        case "move":
            guard layers.count == 1 else { throw AgentError.badArgument("Move one layer at a time (or group them first).") }
            try move(&d.doc, layers[0], a)
            focus = layers[0].id
        case "group":
            if let b = layers.first(where: \.isBackground) { throw AgentError.badArgument("“\(b.name)” is the Background layer; it can't go into a group.") }
            if let b = layers.first(where: \.isArtboard) { throw AgentError.badArgument("“\(b.name)” is an artboard; artboards can't go into a group.") }
            guard let g = DocumentLayerOps.group(ids, in: &d.doc) else { throw AgentError.badArgument("Nothing to group.") }
            if let n = try a.optString("name") { d.doc.update(g) { $0.name = n } }
            o["group"] = .string(g.uuidString)
            focus = g
        case "ungroup":
            if let l = layers.first(where: { !$0.isGroup }) { throw AgentError.badArgument("“\(l.name)” isn't a group.") }
            o["ungrouped"] = .array(DocumentLayerOps.ungroup(ids, in: &d.doc).map { .string($0.uuidString) })
        case "delete", "delete-hidden":
            guard DocumentLayerOps.canDelete(ids, in: d.doc) else {
                throw AgentError.badArgument("A document keeps at least one layer, as in Photoshop; add another before deleting these.")
            }
            let top = Set(DocumentLayerOps.topmost(ids, in: d.doc))
            var seen = Set<UUID>()
            o["deleted"] = .array(layers.filter { top.contains($0.id) && seen.insert($0.id).inserted }.map { .string($0.name) })
            DocumentLayerOps.delete(ids, in: &d.doc)
        case "duplicate":
            // with above / below / top / bottom / into: the copies land there (Photoshop's ⌥-drag);
            // without, just above each original (⌘J)
            let made: [UUID]
            if let (parent, index) = try placement(d.doc, layers[0], a, copying: true) {
                if parent != nil, let b = layers.first(where: \.isArtboard) { throw AgentError.badArgument("“\(b.name)” is an artboard; artboards can't go into a group.") }
                made = DocumentLayerOps.duplicate(ids, into: parent, at: index, in: &d.doc)
                guard !made.isEmpty else { throw AgentError.badArgument("A group can't be copied into itself.") }
            } else {
                made = DocumentLayerOps.duplicate(ids, in: &d.doc)
            }
            if let n = try a.optString("name") { for id in made { d.doc.update(id) { $0.name = n } } }
            o["duplicated"] = .array(made.map { .string($0.uuidString) })
            focus = made.last
        case "unite", "subtract-front", "intersect", "exclude":
            let op: PathOperation = switch action { case "unite": .combine; case "subtract-front": .subtract; case "intersect": .intersect; default: .exclude }
            guard let made = DocumentLayerOps.combineShapes(ids, op, in: &d.doc) else {
                throw AgentError.badArgument("Combine Shapes takes two or more unlocked shape layers of the same group.")
            }
            o["combined"] = .number(Double(Set(ids).count))
            focus = made
        case "forward", "backward", "front", "back", "reverse":
            if action == "reverse", !DocumentLayerOps.canReverse(ids, in: d.doc) { throw AgentError.badArgument("reverse needs two or more layers of the same group.") }
            if let b = layers.first(where: \.isBackground) { throw AgentError.badArgument("“\(b.name)” is the Background layer; it stays at the bottom.") }
            let move: DocumentLayerOps.Arrange = switch action {
            case "forward": .forward
            case "backward": .backward
            case "front": .front
            case "reverse": .reverse
            default: .back
            }
            DocumentLayerOps.arrange(ids, move, in: &d.doc)
            focus = ids.count == 1 ? ids[0] : nil
        default:
            throw AgentError.badArgument("“action” is move, group, ungroup, delete, delete-hidden, duplicate, forward, backward, front, back, reverse, unite, subtract-front, intersect or exclude.")
        }
        try save(d)
        return try result(d, o, layer: focus)
    }

    /// Moves one layer above or below another, to the top or bottom of its group, or into a group.
    static func move(_ doc: inout PhotonDocument, _ l: DocLayer, _ a: Arguments) throws {
        if l.isBackground { throw AgentError.badArgument("The Background layer stays at the bottom; make it a normal layer first (isBackground=false).") }
        guard let (parent, index) = try placement(doc, l, a, copying: false) else {
            throw AgentError.badArgument("Say where: above <layer>, below <layer>, top, bottom, or into <group> (optionally with top/bottom).")
        }
        DocumentLayerOps.move([l.id], into: parent, at: index, in: &doc)
    }

    /// Where above <layer>, below <layer>, top, bottom or into <group> put layer `l`: a list and an
    /// index in it (bottom to top, counted before any move); nil when none is given. `copying`: a
    /// copy may go just above or below `l` itself (only into its own group is refused).
    static func placement(_ doc: PhotonDocument, _ l: DocLayer, _ a: Arguments, copying: Bool) throws -> (parent: UUID?, index: Int)? {
        let above = try a.optString("above").map { try resolve(doc, $0) }
        let below = try a.optString("below").map { try resolve(doc, $0) }
        let top = try a.bool("top"), bottom = try a.bool("bottom")
        var into: DocLayer?? = nil      // .some(nil) = the top level
        if let s = try a.optString("into") {
            if ["root", "top-level", "toplevel", "/", "document"].contains(s.lowercased()) { into = .some(nil) }
            else {
                let g = try resolve(doc, s)
                guard g.isGroup else { throw AgentError.badArgument("“\(g.name)” isn't a group.") }
                into = .some(g)
            }
        }
        let given = [above != nil, below != nil, top, bottom].filter { $0 }.count
        if given == 0 && into == nil { return nil }
        guard given <= 1, !(into != nil && (above != nil || below != nil)) else {
            throw AgentError.badArgument("Say where: above <layer>, below <layer>, top, bottom, or into <group> (optionally with top/bottom).")
        }
        if copying {
            if let g = into ?? nil, DocumentLayerOps.isInside(g.id, l.id, in: doc) { throw AgentError.badArgument("A group can't be copied into itself.") }
        } else {
            for t in [above, below, into ?? nil].compactMap({ $0 }) where DocumentLayerOps.isInside(t.id, l.id, in: doc) {
                throw AgentError.badArgument("A layer can't move relative to itself or into its own group.")
            }
        }
        guard let from = doc.location(of: l.id) else { return nil }
        // where it goes: a list and an index in it, counted before the move
        let parent: UUID?, index: Int
        if let t = above ?? below, let loc = doc.location(of: t.id) {
            if below != nil, t.isBackground { throw AgentError.badArgument("Nothing goes below the Background layer.") }
            parent = loc.parent
            index = above != nil ? loc.index + 1 : loc.index
        } else {
            parent = into.map { $0?.id } ?? from.parent
            index = bottom ? 0 : doc.children(of: parent).count
        }
        if l.isArtboard, parent != nil { throw AgentError.badArgument("“\(l.name)” is an artboard; artboards can't go into a group.") }
        return (parent, index)
    }

    // MARK: doc clip

    /// Photoshop's Create / Release Clipping Mask on one layer. Create clips it to the layer below
    /// (not the Background, not the bottom layer of its group). Release takes it and the clipped
    /// layers above it out of the set; on a clipping base it releases the base's set. Returns the
    /// layers that changed.
    @discardableResult
    static func clip(_ doc: inout PhotonDocument, _ id: UUID, _ on: Bool) throws -> [UUID] {
        guard let l = doc.layer(id), let loc = doc.location(of: id) else { throw AgentError.notFound("No such layer.") }
        let sibs = doc.children(of: loc.parent)
        if on {
            if l.isBackground { throw AgentError.badArgument("The Background layer can't be clipped.") }
            guard loc.index > 0 else {
                throw AgentError.badArgument("“\(l.name)” is the bottom layer\(loc.parent == nil ? "" : " of its group"): there's nothing below it to clip to.")
            }
            guard !l.clipped else { return [] }
            doc.update(id) { $0.clipped = true }
            return [id]
        }
        var changed: [UUID] = []
        var i = loc.index
        if !l.clipped {
            guard DocumentLayerOps.isClippingBase(id, in: doc) else { throw AgentError.badArgument("“\(l.name)” isn't clipped.") }
            i += 1
        }
        while i < sibs.count, sibs[i].clipped {
            doc.update(sibs[i].id) { $0.clipped = false }
            changed.append(sibs[i].id)
            i += 1
        }
        return changed
    }

    static func clipCommand(_ a: Arguments) throws -> ToolOutput {
        var d = try open(a)
        let l = try resolve(d.doc, try a.string("layer"))
        let state: Bool
        if let b = a.raw["state"]?.bool { state = b } else {
            switch (try a.optString("state") ?? "toggle").lowercased() {
            case "on", "true", "yes", "clip", "create": state = true
            case "off", "false", "no", "release", "unclip": state = false
            case "toggle": state = !l.clipped
            case let s: throw AgentError.badArgument("“\(s)”: say on (clip to the layer below), off (release) or toggle.")
            }
        }
        let changed = try clip(&d.doc, l.id, state)
        try save(d)
        var o: [String: JSON] = ["changed": .array(changed.compactMap { d.doc.layer($0).map { .string($0.name) } })]
        if let base = d.doc.clippingBase(of: l.id), d.doc.layer(l.id)?.clipped == true { o["base"] = .string(base.name) }
        return try result(d, o, layer: l.id)
    }

    // MARK: doc canvas: canvas size, image size, rotate

    private static func checkPPI(_ v: Double) throws { try Operations.checkRange("ppi", v, 1...10000) }

    static func canvas(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action")
        var d = try open(a)
        let before = d.doc.canvas
        let grown = try a.optString("color").map(color) ?? .white            // the Background's new area
        switch action.replacingOccurrences(of: "-", with: "_") {
        case "canvas_size":
            let w = try a.optInt("width") ?? before.width, h = try a.optInt("height") ?? before.height
            guard (1...30000).contains(w), (1...30000).contains(h) else { throw AgentError.badArgument("width and height are 1…30000 px.") }
            let name = try a.optString("anchor") ?? "center"
            guard let anchor = CanvasAnchor(rawValue: name) ?? CanvasAnchor.allCases.first(where: { $0.rawValue.lowercased() == name.lowercased().replacingOccurrences(of: "-", with: "") }) else {
                throw AgentError.badArgument("“anchor” is one of \(CanvasAnchor.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            let m = DocumentOps.canvasSizeRemap(d.doc, width: w, height: h, anchor: anchor)
            d.doc = m.apply(to: d.doc)
            try DocumentLayerOps.extendBackground(in: &d.doc, after: m, color: grown, renderer: DocumentRenderer(package: d.package))
        case "image_size":
            var w = try a.optInt("width"), h = try a.optInt("height")
            if let p = try a.optDouble("percent") {
                guard p > 0 else { throw AgentError.badArgument("“percent” must be above 0.") }
                w = Int((Double(before.width) * p / 100).rounded()); h = Int((Double(before.height) * p / 100).rounded())
            }
            if w == nil, h == nil, let ppi = try a.optDouble("ppi") {
                // Resample off: only the print size changes
                try checkPPI(ppi)
                d.doc.canvas.ppi = ppi
                try save(d)
                return try result(d, ["before": canvasJSON(before)])
            }
            guard w != nil || h != nil else { throw AgentError.badArgument("Give width and/or height (px; one keeps the aspect ratio), percent, or ppi.") }
            let ratio = Double(before.width) / Double(before.height)
            let W = w ?? Int((Double(h!) * ratio).rounded()), H = h ?? Int((Double(w!) / ratio).rounded())
            guard (1...30000).contains(W), (1...30000).contains(H) else { throw AgentError.badArgument("width and height are 1…30000 px.") }
            d.doc = DocumentOps.resizeImage(d.doc, width: W, height: H)
            if let ppi = try a.optDouble("ppi") { try checkPPI(ppi); d.doc.canvas.ppi = ppi }
        case "rotate":
            let dir = (try a.optString("direction") ?? "").lowercased()
            switch dir {
            case "cw", "right", "90": d.doc = DocumentOps.rotateCanvas(d.doc, quarterTurns: 1)
            case "ccw", "left", "-90", "270": d.doc = DocumentOps.rotateCanvas(d.doc, quarterTurns: 3)
            case "180": d.doc = DocumentOps.rotateCanvas(d.doc, quarterTurns: 2)
            case "flip-h", "fliph", "horizontal", "flip_h": d.doc = DocumentOps.rotateCanvas(d.doc, quarterTurns: 0, flipHorizontal: true)
            case "flip-v", "flipv", "vertical", "flip_v": d.doc = DocumentOps.rotateCanvas(d.doc, quarterTurns: 0, flipVertical: true)
            default:
                // Image Rotation ▸ Arbitrary
                guard let deg = Double(dir), deg.isFinite else { throw AgentError.badArgument("“direction” is cw, ccw, 180, flip-h, flip-v or degrees clockwise, such as -2.5.") }
                try Operations.checkRange("direction", deg, -360...360)
                let m = DocumentOps.arbitraryRotateRemap(d.doc, degrees: deg)
                d.doc = m.apply(to: d.doc)
                try DocumentLayerOps.extendBackground(in: &d.doc, after: m, color: grown, renderer: DocumentRenderer(package: d.package))
            }
        default:
            throw AgentError.badArgument("“action” is canvas_size, image_size or rotate.")
        }
        try save(d)
        return try result(d, ["before": canvasJSON(before)])
    }

    // MARK: doc render / export

    static func format(_ a: Arguments, out: URL?, default def: ExportOptions.Format) throws -> ExportOptions.Format {
        if let f = try a.optString("format") {
            guard let v = ExportOptions.Format(rawValue: f.lowercased() == "jpg" ? "jpeg" : f.lowercased() == "tif" ? "tiff" : f.lowercased()) else {
                throw AgentError.badArgument("“format” is jpeg, png, tiff, heic, avif or pdf, or exr, hdr or pfm for a 32 Bits/Channel document.")
            }
            return v
        }
        switch out?.pathExtension.lowercased() {
        case "png": return .png
        case "tif", "tiff": return .tiff
        case "heic": return .heic
        case "pdf": return .pdf
        case "avif": return .avif
        case "jpg", "jpeg": return .jpeg
        case "exr": return .exr
        case "hdr": return .hdr
        case "pfm": return .pfm
        case "psd", "psb": throw AgentError.badArgument("doc export-psd (photon_doc_export_psd) writes Photoshop files.")
        case let e?:
            // another kind of picture isn't written as a JPEG with its name; “Living room 1.2” is only a name
            guard let t = UTType(filenameExtension: e), t.isDeclared, t.conforms(to: .image) || t.conforms(to: .movie) else { return def }
            throw AgentError.badArgument("Photon doesn't write .\(e) here: name the file .jpg, .png, .tif, .heic, .avif or .pdf (.exr, .hdr or .pfm for a 32 Bits/Channel document), or give “format”.")
        case nil: return def
        }
    }

    static let mimeTypes = ["jpeg": "image/jpeg", "png": "image/png", "heic": "image/heic", "avif": "image/avif", "tiff": "image/tiff", "pdf": "application/pdf"]

    /// `doc render`'s Pattern Preview and proof.
    struct DocumentLook {
        var across = 1, down = 1
        var tiled = false
        var proof: SoftProofSettings?

        /// nil when neither is asked for.
        init?(_ a: Arguments, _ doc: PhotonDocument) throws {
            if a.has("tile") {
                let words = (a.raw["tile"]?.string ?? a.raw["tile"]?.number.map { String(Int(max(-1, min($0, 1e6)))) } ?? "").lowercased().split(omittingEmptySubsequences: false, whereSeparator: { "x×,".contains($0) })
                let n = words.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard n.count == words.count, n.count == 1 || n.count == 2, n.allSatisfy({ (1...20).contains($0) }) else { throw AgentError.badArgument("“tile” is how often the document repeats: 3, or 3x2 (1 to 20).") }
                guard PatternPreview.canShow(doc) else { throw AgentError.badArgument("Pattern Preview (tile) isn't for documents with artboards.") }
                across = n[0]; down = n[n.count - 1]; tiled = true
            }
            let name = try a.optString("proof")
            if a.has("intent"), name == nil { throw AgentError.badArgument("“intent” goes with proof.") }
            if let name {
                var s = SoftProofSettings(), id = InkProfile.working.id
                if case .cmyk = doc.canvas.colorSpace, let own = doc.canvas.colorSpace.ink { id = own.id }
                func one(_ p: ProofProfile) throws -> SoftProofSettings {
                    var s = SoftProofSettings()
                    s.profile = p
                    if let i = try a.optString("intent") {
                        guard let v = ProofIntent(rawValue: i) else { throw AgentError.badArgument("“intent” is relative or perceptual.") }
                        s.intent = v
                    }
                    return s
                }
                switch name.lowercased() {
                case "cmyk": s = try one(.cmyk(id: id))
                case "protanopia", "deuteranopia": s = try one(.colorBlind(ColorBlindness(rawValue: name.lowercased())!))
                case "mac": s = try one(.screen(.legacyMac))
                case let n where ProofPlates(rawValue: n) != nil: s = try one(.plates(id: id, ProofPlates(rawValue: n)!))
                case "srgb", "p3", "displayp3", "display-p3", "adobe", "adobergb": s = try Operations.proofSettings(a)!
                case let n where n.contains("/") || n.contains("."): s = try Operations.proofSettings(a)!
                default: throw AgentError.badArgument("“proof” is cmyk, cyan, magenta, yellow, black, cmy, protanopia, deuteranopia, mac, srgb, p3, adobe or the path of an ICC output profile.")
                }
                s.numbers = doc.canvas.colorSpace
                proof = s
            }
            if !tiled, proof == nil { return nil }
        }
    }

    private static func encode(_ d: Doc, size: Int?, format: ExportOptions.Format, quality: Int, look: DocumentLook?) throws -> (data: Data, width: Int, height: Int) {
        guard let look else { return try encode(d, size: size, format: format, quality: quality) }
        if let size { guard (16...30000).contains(size) else { throw AgentError.badArgument("“size” is 16…30000 px (the long edge).") } }
        guard (1...100).contains(quality) else { throw AgentError.badArgument("“quality” is 1…100.") }
        if format == .pdf { throw AgentError.badArgument("doc export writes PDF; render makes a picture.") }
        let r = DocumentRenderer(package: d.package), w = CGFloat(d.doc.canvas.width * look.across), h = CGFloat(d.doc.canvas.height * look.down)
        let scale = size.map { min(1, CGFloat($0) / max(w, h)) } ?? 1
        let proofed: ((CIImage) -> CIImage)? = look.proof.map { p in { SoftProof.apply(d.doc.canvas.look($0), p) } }
        var img = look.tiled ? PatternPreview.tiled(d.doc, renderer: r, across: look.across, down: look.down, scale: scale, look: proofed)
            : proofed.map { $0(r.render(d.doc, scale: scale)) } ?? r.picture(d.doc, scale: scale)
        let extent = CGRect(x: 0, y: 0, width: max(1, img.extent.width.rounded(.down)), height: max(1, img.extent.height.rounded(.down)))
        img = img.cropped(to: extent)
        if format.isLossy { img = img.composited(over: CIImage(color: .white).cropped(to: extent)) }
        guard let cg = r.cgImage(img, colorSpace: look.proof == nil ? d.doc.canvas.lookSpace : .sRGB) else { throw AgentError.badArgument("Couldn't render \(d.url.lastPathComponent).") }
        return (ImageWriter.encode(cg, format: format, quality: quality, metadata: [:]), cg.width, cg.height)
    }

    static func encode(_ d: Doc, size: Int?, format: ExportOptions.Format, quality: Int) throws -> (data: Data, width: Int, height: Int) {
        if let size { guard (16...30000).contains(size) else { throw AgentError.badArgument("“size” is 16…30000 px (the long edge).") } }
        guard (1...100).contains(quality) else { throw AgentError.badArgument("“quality” is 1…100.") }
        // JPEG and HEIC have no transparency: they go on white, like Photoshop's flattened export
        if format == .pdf { throw AgentError.badArgument("doc export writes PDF; render makes a picture.") }
        guard let cg = preview(d.package, d.doc, maxEdge: size.map { CGFloat($0) }, flatten: format.isLossy) else {
            throw AgentError.badArgument("Couldn't render \(d.url.lastPathComponent).")
        }
        let meta: [CFString: Any] = [kCGImagePropertyDPIWidth: d.doc.canvas.ppi, kCGImagePropertyDPIHeight: d.doc.canvas.ppi]
        return (ImageWriter.encode(cg, format: format, quality: quality, metadata: meta), cg.width, cg.height)
    }

    static func write(_ data: Data, to url: URL, madeFrom sources: [URL] = []) throws {
        try SafeFiles.checkOutput(url, madeFrom: sources)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    static func render(_ a: Arguments) throws -> ToolOutput {
        let d = try open(a)
        let out = try a.optString("out").map(Operations.path)
        let fmt = try format(a, out: out, default: .jpeg)
        let look = try DocumentLook(a, d.doc)
        let (data, w, h) = try encode(d, size: try a.optInt("size") ?? 1024, format: fmt, quality: try a.optInt("quality") ?? 85, look: look)
        var o: [String: JSON] = ["doc": .string(d.url.path), "width": .number(Double(w)), "height": .number(Double(h)),
                                 "bytes": .number(Double(data.count)), "canvas": canvasJSON(d.doc.canvas), "stack": stack(d.doc)]
        if let p = look?.proof { o["proof"] = .string(p.profile.label) }
        if let look, look.across * look.down > 1 { o["tiles"] = .string("\(look.across)x\(look.down)") }
        if let out { try ExportArguments.checkPreview(out, madeFrom: d.doc.sourceFiles); try write(data, to: out, madeFrom: d.doc.sourceFiles); o["path"] = .string(out.path) }
        return ToolOutput(.object(o), image: data, mimeType: mimeTypes[fmt.rawValue])
    }

    /// Layer ▸ Quick Export as PNG and Export As….
    private static func exportLayers(_ a: Arguments, _ d: Doc, out: URL?) throws -> ToolOutput {
        let ids = try a.strings("layers").map { try resolve(d.doc, $0).id }
        guard !ids.isEmpty else { throw AgentError.badArgument("Name the layers.") }
        guard !d.doc.canvas.isFlat else { throw AgentError.badArgument("A \(d.doc.canvas.modeLabel) document has no layers to export.") }
        let one = out.flatMap { ids.count == 1 && !$0.pathExtension.isEmpty && !$0.hasDirectoryPath ? $0 : nil }
        var o = ExportOptions()
        o.format = try format(a, out: one, default: .png)
        try ExportArguments.apply(a, longEdge: "size", to: &o)
        let existing = try ExportArguments.existing(a), renderer = DocumentRenderer(package: d.package)
        do {
            if let one {
                try SafeFiles.checkOutput(one, madeFrom: d.doc.sourceFiles)
                guard let alone = LayerExport.document(for: ids[0], in: d.doc, renderer: renderer) else { throw AgentError.badArgument("Nothing of the layer shows, so there is nothing to export.") }
                guard let url = ExportArguments.place(one, existing) else {
                    return ToolOutput(["doc": .string(d.url.path), "skipped": [.string(one.path)], "files": []])
                }
                let size = try DocExporter.write(alone, renderer: renderer, options: o, to: url)
                return ToolOutput(["doc": .string(d.url.path), "files": [file(url, size)], "format": .string(o.format.rawValue)])
            }
            let folder = out ?? d.url.deletingLastPathComponent().appendingPathComponent(d.url.deletingPathExtension().lastPathComponent + "-layers")
            var sizes: [CGSize] = []
            let done = try ExportArguments.deliver(existing, to: folder, madeFrom: d.doc.sourceFiles) { tmp in
                let made = try LayerExport.files(ids, of: d.doc, renderer: renderer, options: o, to: tmp)
                sizes = made.map(\.size)
                return made.map(\.url)
            }
            var r: [String: JSON] = ["doc": .string(d.url.path), "folder": .string(folder.path), "format": .string(o.format.rawValue),
                                     "files": .array(zip(done.files, sizes).compactMap { u, s in u.map { file($0, s) } })]
            if !done.skipped.isEmpty { r["skipped"] = .array(done.skipped.map { .string($0.path) }) }
            if sizes.count < ids.count { r["note"] = .string("\(ids.count - sizes.count) of the layers show nothing and were left out.") }
            return ToolOutput(.object(r))
        } catch let e as DocExporter.Failure { throw AgentError.badArgument(e.localizedDescription) }
    }

    private static func file(_ url: URL, _ size: CGSize) -> JSON {
        ["path": .string(url.path), "width": .number(Double(size.width)), "height": .number(Double(size.height))]
    }

    static func export(_ a: Arguments) throws -> ToolOutput {
        let d = try open(a)
        let out = try a.optString("out").map(Operations.path)
        if a.has("layers") { return try exportLayers(a, d, out: out) }
        var o = ExportOptions()
        o.format = try format(a, out: out, default: .jpeg)
        try ExportArguments.apply(a, longEdge: "size", to: &o)
        let wanted = out ?? d.url.deletingPathExtension().appendingPathExtension(o.format.fileExtension)
        let existing = try ExportArguments.existing(a)
        try SafeFiles.checkOutput(wanted, madeFrom: d.doc.sourceFiles)      // naming an original is a mistake, not a name to number
        guard let url = ExportArguments.place(wanted, existing, separator: out == nil ? "-" : " ") else {
            return ToolOutput(["doc": .string(d.url.path), "skipped": true, "path": .string(wanted.path), "note": "A file with this name is already there, so nothing was exported."])
        }
        let data: Data, size: CGSize
        do { (data, size) = try DocExporter.encoded(d.doc, renderer: DocumentRenderer(package: d.package), options: o) } catch { throw AgentError.badArgument(error.localizedDescription) }
        try write(data, to: url, madeFrom: d.doc.sourceFiles)
        var r: [String: JSON] = ["doc": .string(d.url.path), "path": .string(url.path), "format": .string(o.format.rawValue), "colorProfile": .string(d.doc.canvas.isGray ? d.doc.canvas.colorSpace.rawValue : d.doc.canvas.isCMYK && o.format.holdsInk && o.convertsInk != true ? d.doc.canvas.colorSpace.profileName : o.colorProfile.rawValue),
                                 "width": .number(Double(size.width)), "height": .number(Double(size.height)), "bytes": .number(Double(data.count))]
        if url != wanted { r["note"] = .string("\(wanted.lastPathComponent) was already there and is kept; this export is \(url.lastPathComponent).") }
        return ToolOutput(.object(r))
    }
}
