import CoreGraphics
import Foundation
import PhotonCore

/// Image ▸ Adjustments and Edit ▸ Sky Replacement for agents: `doc color-lookup`,
/// `doc shadows-highlights`, `doc replace-color`, `doc match-color`, `doc equalize`, `doc apply-image`,
/// `doc calculations`,
/// `doc sky-replace` and `skies`. The dialogs' ranges and defaults apply.
enum DocColorTools {
    static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }
    static func names(_ l: [String]) -> [String: JSON] { ["enum": .array(l.map { .string($0) })] }

    static let selection = prop("string", "Limit it to this area: a path in canvas px (rect:x,y,w,h, ellipse:x,y,w,h, polygon:…, svg:…, path:<saved path>).")
    static let rasterize = prop("boolean", "Turn a smart object, type, shape or fill layer into pixels first (Photoshop asks; without this the command refuses).")

    static let all: [Tool] = [
        Tool(name: "photon_doc_color_lookup", command: "doc color-lookup",
             summary: "A Color Lookup adjustment layer from a 3D LUT file (.cube with 1D and/or 3D tables of any size, or .3dl), as Photoshop's Layer ▸ New Adjustment Layer ▸ Color Lookup. The LUT is checked, copied into the document and applied to the document's own numbers in its profile, with tetrahedral interpolation. With layer naming a Color Lookup layer, changes that one; otherwise adds one above layer (or on top). A PSD export rasterizes these layers and says so.",
             properties: [
                "doc": DocTools.doc, "lut": prop("string", "The .cube or .3dl file."),
                "layer": prop("string", "A Color Lookup layer to change, or the layer to add one above."),
                "dither": prop("boolean", "Dither in 8-bit documents (default true)."),
                "data_order": prop("string", "Data Order: rgb (default) or bgr.", names(["rgb", "bgr"])),
                "table_order": prop("string", "Table Order: which colour is the table's outer loop. Default: the format's own (bgr for .cube, rgb for .3dl).", names(["rgb", "bgr"])),
                "clipped": prop("boolean", "Clip a new layer to the one below."), "name": prop("string", "The new layer's name."),
             ], required: ["doc"], positionals: ["doc", "lut"], aliases: [:], run: colorLookup),
        Tool(name: "photon_doc_shadows_highlights", command: "doc shadows-highlights",
             summary: "Image ▸ Adjustments ▸ Shadows/Highlights, as a smart filter (editable afterwards with doc filter): opens up dark areas and brings down bright ones by what surrounds each pixel, without halos along edges. Amount and tone in %, radius in px; color −100…100 (saturation of what changed), midtone −100…100 (contrast), black_clip / white_clip 0…50 %. On a layer that already has the filter as its last one, changes it.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "shadows": prop("number", "Shadows Amount 0…100 (default 35)."), "shadow_tone": prop("number", "Shadows Tone 0…100 (default 50)."),
                "shadow_radius": prop("number", "Shadows Radius 0…2500 px (default 30)."),
                "highlights": prop("number", "Highlights Amount 0…100 (default 0)."), "highlight_tone": prop("number", "Highlights Tone 0…100 (default 50)."),
                "highlight_radius": prop("number", "Highlights Radius 0…2500 px (default 30)."),
                "color": prop("number", "Color −100…100 (default 20)."), "midtone": prop("number", "Midtone −100…100 (default 0)."),
                "black_clip": prop("number", "Black Clip 0…50 % (default 0.01)."), "white_clip": prop("number", "White Clip 0…50 % (default 0.01)."),
                "selection": selection,
             ], required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: shadowsHighlights),
        Tool(name: "photon_doc_replace_color", command: "doc replace-color",
             summary: "Image ▸ Adjustments ▸ Replace Color: colours near the samples (Fuzziness 0…200) shifted by hue −180…180, saturation and lightness −100…100. Changes a pixel layer's pixels.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "color": prop(["string", "array"], "A colour to replace, #rrggbb; several separated by commas."),
                "at": prop(["string", "array"], "Sample the layer here instead: x,y in canvas px (several pairs separated by spaces)."),
                "subtract": prop(["string", "array"], "Colours to leave out, #rrggbb."), "fuzziness": prop("number", "0…200 (default 40)."),
                "localized": prop("number", "Localized Color Clusters: only within this % (1…100) of the sampled points (needs at)."),
                "hue": prop("number", "−180…180."), "saturation": prop("number", "−100…100."), "lightness": prop("number", "−100…100."),
                "selection": selection, "rasterize": rasterize,
             ], required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: replaceColor),
        Tool(name: "photon_doc_match_color", command: "doc match-color",
             summary: "Image ▸ Adjustments ▸ Match Color: gives a pixel layer the colour statistics of a source: another document (.photon) or image file, or a layer of either. No source: only luminance, intensity, fade and neutralize act. Statistics can be saved to a file and loaded back.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "source": prop("string", "A .photon document or an image file. “self” is this document (with source_layer)."),
                "source_layer": prop("string", "A layer of the source document (default: Merged)."),
                "luminance": prop("number", "1…200 (default 100)."), "intensity": prop("number", "Color Intensity 1…200 (default 100)."),
                "fade": prop("number", "0…100 (default 0)."), "neutralize": prop("boolean", "Remove a colour cast."),
                "source_selection": prop("string", "Use only this area of the source (a path in its px)."),
                "ignore_selection": prop("boolean", "Measure the selection but change the whole layer."),
                "save_statistics": prop("string", "Write the source's statistics to this file."), "load_statistics": prop("string", "Use statistics saved before as the source."),
                "selection": selection, "rasterize": rasterize,
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "source"], aliases: [:], run: matchColor),
        Tool(name: "photon_doc_equalize", command: "doc equalize",
             summary: "Image ▸ Adjustments ▸ Equalize on a pixel layer: the darkest value becomes black, the brightest white, the rest spread evenly. With a selection: equalize only it, or (whole) the entire layer based on it.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer, "selection": selection,
                "whole": prop("boolean", "Equalize the entire image based on the selected area."), "rasterize": rasterize,
             ], required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: equalize),
        Tool(name: "photon_doc_matting", command: "doc matting",
             summary: "Layer ▸ Matting on a cut-out's pixel layer: its transparency stays, the colours of its edge are cleaned. defringe: half-transparent pixels and the solid ones within `width` px of them take the colour further in. decontaminate: half-transparent pixels fade to the nearest solid colour by `amount`. remove-black, remove-white: for a cut-out smoothed against black or white, that colour is taken back out.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "defringe (default), decontaminate, remove-black or remove-white.", ["enum": ["defringe", "decontaminate", "remove-black", "remove-white"]]),
                "width": prop("number", "defringe: 1–200 px (default 1)."), "amount": prop("number", "decontaminate: 0–100 percent (default 100)."),
                "selection": selection, "rasterize": rasterize,
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "action"], aliases: [:], run: matting),
        Tool(name: "photon_doc_apply_image", command: "doc apply-image",
             summary: "Image ▸ Apply Image: blends a layer, the merged image or one channel (of this document, or another .photon document with the same pixel size) into a layer's pixels, or into its layer mask (target mask: a luminosity mask is the merged image with blending normal). Layers are read with their smart filters, without their masks, styles and opacity. Frequency separation: put blurred layer Low under a sharp copy High, then apply Low to High with blending subtract, scale 2, offset 128, and set High to Linear Light.",
             properties: [
                "doc": DocTools.doc, "layer": prop("string", "The layer to change (name, id or number)."),
                "source_layer": prop("string", "The layer to blend in (default: Merged)."),
                "source": prop("string", "Another .photon document to read it from (default: this one)."),
                "channel": prop("string", "rgb (default), red, green, blue, transparency, mask (the source layer's layer mask), or a saved selection's name."),
                "invert": prop("boolean", "Use the source's negative."),
                "blending": prop("string", "A blend mode, or add / subtract, which take scale and offset (default multiply).", names(ApplyImage.Blending.all.map(blendingName))),
                "opacity": prop("number", "0…100 (default 100)."),
                "scale": prop("number", "add and subtract: divides the result, 1…2 (default 1)."),
                "offset": prop("number", "add and subtract: added to the result, −255…255 (default 0)."),
                "preserve_transparency": prop("boolean", "Leave the layer's transparent areas alone."),
                "target": prop("string", "pixels (default) or mask, the layer's own layer mask.", names(["pixels", "mask"])),
                "mask_layer": prop("string", "The dialog's Mask…: limit it by this layer (“merged” for the whole image)."),
                "mask_source": prop("string", "Another .photon document the mask is read from (default: this one)."),
                "mask_channel": prop("string", "The mask's channel, as channel."),
                "mask_invert": prop("boolean", "Use the mask's negative."),
                "selection": selection, "rasterize": rasterize,
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "source_layer"], aliases: [:], run: applyImage),
        Tool(name: "photon_doc_calculations", command: "doc calculations",
             summary: "Image ▸ Calculations: blends two channels, Source 1 over Source 2, into a grey result, saved as a new channel (a saved selection that doc mask, selection and apply-image can use) or, with out, as a new document. Midtones mask: source 1 and 2 both gray, invert2, blending multiply. Sources are this document's merged image unless layer1/2 or source1/2 say otherwise.",
             properties: [
                "doc": DocTools.doc,
                "channel1": prop("string", "Source 1's channel: gray (default), red, green, blue, transparency, mask (the layer's layer mask), or a saved selection's name."),
                "channel2": prop("string", "Source 2's channel, as channel1."),
                "layer1": prop("string", "Source 1's layer (default: Merged)."), "layer2": prop("string", "Source 2's layer (default: Merged)."),
                "source1": prop("string", "Another .photon document with the same pixel size for Source 1."), "source2": prop("string", "The same for Source 2."),
                "invert1": prop("boolean", "Use Source 1's negative."), "invert2": prop("boolean", "Use Source 2's negative."),
                "blending": prop("string", "A blend mode, or add / subtract, which take scale and offset (default multiply).", names(Calculations.blendings.flatMap { $0 }.map(blendingName))),
                "opacity": prop("number", "0…100 (default 100)."),
                "scale": prop("number", "add and subtract: divides the result, 1…2 (default 1)."),
                "offset": prop("number", "add and subtract: added to the result, −255…255 (default 0)."),
                "mask_layer": prop("string", "The dialog's Mask…: limit Source 1 by this layer (“merged” for the whole image)."),
                "mask_source": prop("string", "Another .photon document the mask is read from (default: this one)."),
                "mask_channel": prop("string", "The mask's channel, as channel1."), "mask_invert": prop("boolean", "Use the mask's negative."),
                "name": prop("string", "The new channel's name (default Alpha 1, Alpha 2…)."),
                "out": prop("string", "Make a new .photon document of the result here instead of a channel."),
             ], required: ["doc"], positionals: ["doc", "channel1", "channel2"], aliases: [:], run: calculations),
        Tool(name: "photon_skies", command: "skies",
             summary: "Lists the skies Sky Replacement can use: Photon's presets (Blue Skies, Spectacular, Sunsets) and folders of the user's own. import copies pictures, or a folder of them, into the library (the originals are only read).",
             properties: [
                "import": prop(["string", "array"], "Image files or a folder to add."), "folder": prop("string", "The library folder to add them to (default: the folder's own name, or My Skies)."),
                "remove": prop("string", "One of the user's own skies, by name or id, to move to the Trash (presets stay)."),
             ], required: [], positionals: [], aliases: [:], run: skies),
        Tool(name: "photon_doc_sky_replace", command: "doc sky-replace",
             summary: "Edit ▸ Sky Replacement: finds the sky (roof lines, branches, wires and window panes included) and puts another one in. Output new-layers adds an editable Sky Replacement Group above the layer (Sky with its mask, Sky Brightness / Temperature, Foreground Lighting, Edge Lighting, Foreground Color, and the edge colours with the old sky taken out); duplicate-layer one pixel layer. Look at the result with doc render.",
             properties: [
                "doc": DocTools.doc, "sky": prop("string", "A sky's name or id from skies (e.g. “Clear Blue”), or an image file (used without adding it to the library)."),
                "layer": prop("string", "Work on what is visible up to this layer (default: the top one)."),
                "shift_edge": prop("number", "−100…100 (default 0): + moves the sky into the foreground."), "fade_edge": prop("number", "0…100 (default 0)."),
                "brightness": prop("number", "The sky's, −100…100."), "temperature": prop("number", "The sky's, −100…100."),
                "scale": prop("number", "10…400 % (100 fits the sky)."), "flip": prop("boolean", "Mirror the sky."),
                "move": prop("string", "Sky Move: dx,dy in canvas px."),
                "lighting_mode": prop("string", "multiply (default) or screen.", names(["multiply", "screen"])),
                "foreground_lighting": prop("number", "0…100."), "edge_lighting": prop("number", "0…100."), "color": prop("number", "Color adjustment 0…100."),
                "output": prop("string", "new-layers (default) or duplicate-layer.", names(["new-layers", "duplicate-layer"])),
                "brush": prop(["string", "array"], "Sky Brush strokes: add|remove:x1,y1,x2,y2,…@size (canvas px)."),
                "mask_out": prop("string", "Also write the sky mask to this PNG."),
             ], required: ["doc"], positionals: ["doc", "sky"], aliases: [:], run: skyReplace),
    ]

    // MARK: Helpers

    /// The `selection` path as a canvas selection.
    static func area(_ a: Arguments, _ key: String = "selection", _ d: DocOperations.Doc) throws -> Mask? {
        guard let s = try a.optString(key) else { return nil }
        return DocumentSelection.path(try PathSpec.parse(s, canvas: d.doc.canvas, fractions: false, doc: d.doc), canvas: d.doc.size)
    }

    static func rgb(_ hex: String, _ canvas: DocCanvas) throws -> RGB {
        DocumentPixels.compositorColor(try DocOperations.color(hex), from: canvas.colorSpace)
    }

    static func number(_ a: Arguments, _ key: String, _ d: Double, _ r: ClosedRange<Double>) throws -> Double {
        guard let v = try a.optDouble(key) else { return d }
        try Operations.checkRange(key, v, r)
        return v
    }

    static func words(_ a: Arguments, _ key: String, _ split: String) throws -> [String] {
        if let l = a.raw[key]?.array { return l.compactMap(\.string) }
        guard let s = try a.optString(key) else { return [] }
        return s.split(whereSeparator: { split.contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func rethrow<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
    }

    // MARK: Color Lookup

    static func colorLookup(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let target = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0) }
        var p = ColorLookup()
        var existing: UUID?
        if let t = target, case .adjustment(.colorLookup(let old)) = t.content { p = old; existing = t.id }
        if let f = try a.optString("lut") {
            let dither = p.dither
            p = try rethrow { try ColorLookup.load(Operations.path(f), into: d.package) }
            p.dither = dither
        } else if existing == nil { throw AgentError.badArgument("Give the LUT file (.cube or .3dl).") }
        if a.has("dither") { p.dither = try a.bool("dither") }
        func order(_ k: String) throws -> ColorLUTOrder? {
            guard let s = try a.optString(k) else { return nil }
            guard let o = ColorLUTOrder(rawValue: s.lowercased()) else { throw AgentError.badArgument("\(k) is rgb or bgr.") }
            return o
        }
        if let o = try order("data_order") { p.dataOrder = o }
        if let o = try order("table_order") { p.tableOrder = o }
        let id: UUID
        if let e = existing {
            d.doc.update(e) { $0.content = .adjustment(.colorLookup(p)) }
            id = e
        } else {
            if !Adjustment.Kind.colorLookup.available(in: d.doc.canvas) { throw AgentError.badArgument(ModeLimit.adjustment(.colorLookup, d.doc.canvas).localizedDescription) }
            var l = DocumentLayerOps.makeAdjustmentLayer(.colorLookup, in: d.doc)
            l.content = .adjustment(.colorLookup(p))
            if let n = try a.optString("name") { l.name = n }
            d.doc.insert(l, above: target?.id)
            if try a.bool("clipped") { try DocOperations.clip(&d.doc, l.id, true) }
            id = l.id
        }
        try DocOperations.save(d)
        var o: [String: JSON] = [existing == nil ? "added" : "changed": .string(id.uuidString), "lut": .string(p.name), "profile": .string(d.doc.canvas.colorSpace.profileName)]
        if let lut = ColorLookupRender.lut(p, package: d.package) { o["size"] = .string(lut.sizeLabel); if let t = lut.title { o["title"] = .string(t) } }
        return try DocOperations.result(d, o, layer: id)
    }

    // MARK: Shadows/Highlights

    static func shadowsHighlights(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard l.canHaveSmartFilters else { throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): Shadows/Highlights needs a layer with pixels.") }
        var f = l.filters.last?.kind == .shadowsHighlights ? l.filters.last! : SmartFilter(.shadowsHighlights)
        for (arg, key) in [("shadows", "shadows"), ("shadow_tone", "shadowtone"), ("shadow_radius", "shadowradius"), ("highlights", "highlights"),
                           ("highlight_tone", "highlighttone"), ("highlight_radius", "highlightradius"), ("color", "color"), ("midtone", "midtone"),
                           ("black_clip", "blackclip"), ("white_clip", "whiteclip")] {
            guard let p = SmartFilterKind.shadowsHighlights.param(key) else { continue }
            f[key] = try number(a, arg, f.value(key), p.min...p.max)
        }
        let sel = try area(a, "selection", d)
        let result = f
        d.doc.update(l.id) { x in
            if x.filters.last?.kind == .shadowsHighlights { x.filters[x.filters.count - 1] = result } else { x.filters.append(result) }
            if x.filterMask == nil { x.filterMask = sel.map { LayerMask($0, linked: false) } ?? LayerMask(Mask(base: 1)) }
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["filter": .string(f.kind.label), "values": .object(SmartFilterParams.describe(f).mapValues { .string($0) })], layer: l.id)
    }

    // MARK: Replace Color, Match Color, Equalize

    static func run(_ op: PixelAdjust.Operation, _ a: Arguments, _ d: inout DocOperations.Doc, _ l: DocLayer, _ extra: [String: JSON] = [:]) throws -> ToolOutput {
        let sel = try area(a, "selection", d), rasterize = try a.bool("rasterize")
        let r = DocumentRenderer(package: d.package)
        var doc = d.doc
        do { try PixelAdjust.apply(op, to: l.id, selection: sel, rasterize: rasterize, in: &doc, renderer: r) } catch let e as PixelAdjustError {
            switch e {
            case .smartObject, .mustRasterize: throw AgentError.badArgument("\(e.localizedDescription) Pass rasterize to do that.")
            default: throw AgentError.badArgument(e.localizedDescription)
            }
        } catch { throw AgentError.badArgument(error.localizedDescription) }
        d.doc = doc
        try DocOperations.save(d)
        var o = extra
        o["done"] = .string(op.label)
        return try DocOperations.result(d, o, layer: l.id)
    }

    static func replaceColor(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        var r = ReplaceColor()
        r.samples = try words(a, "color", ",; ").map { try rgb($0, d.doc.canvas) }
        r.subtract = try words(a, "subtract", ",; ").map { try rgb($0, d.doc.canvas) }
        let at = try words(a, "at", " ;")
        if !at.isEmpty {
            let p = PixelAdjust.read(l, in: d.doc, renderer: DocumentRenderer(package: d.package), maxEdge: 2048)
            for w in at {
                let n = w.split(separator: ",").compactMap { Double($0) }
                guard n.count == 2 else { throw AgentError.badArgument("at is x,y in canvas px.") }
                let x = Int((n[0] - Double(p.frame.minX)) * Double(p.scale)), y = Int((n[1] - Double(p.frame.minY)) * Double(p.scale))
                guard x >= 0, y >= 0, x < p.width, y < p.height else { throw AgentError.badArgument("\(w) is outside the canvas.") }
                r.samples.append(p.sample(x, y))
                r.points.append(CurvePoint((Double(x) + 0.5) / Double(p.width), (Double(y) + 0.5) / Double(p.height)))
            }
        }
        guard !r.samples.isEmpty else { throw AgentError.badArgument("Say which colour to replace: color #rrggbb, or at x,y.") }
        r.fuzziness = try number(a, "fuzziness", 40, 0...200)
        r.hue = try number(a, "hue", 0, -180...180); r.saturation = try number(a, "saturation", 0, -100...100); r.lightness = try number(a, "lightness", 0, -100...100)
        if a.has("localized") {
            guard !r.points.isEmpty else { throw AgentError.badArgument("localized needs sampled points (at x,y).") }
            r.localized = true; r.range = try number(a, "localized", 100, 1...100)
        }
        return try run(.replaceColor(r), a, &d, l)
    }

    static func matchColor(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        var m = MatchColor()
        m.luminance = try number(a, "luminance", 100, 1...200); m.intensity = try number(a, "intensity", 100, 1...200); m.fade = try number(a, "fade", 0, 0...100)
        m.neutralize = try a.bool("neutralize"); m.ignoreSelection = try a.bool("ignore_selection")
        var from = "None"
        if let f = try a.optString("load_statistics") {
            guard a.raw["source"] == nil else { throw AgentError.badArgument("Give one of source / load_statistics.") }
            m.source = try rethrow { try JSONDecoder().decode(ColorStatistics.self, from: Data(contentsOf: Operations.path(f))) }
            from = Operations.path(f).lastPathComponent
        } else if let s = try a.optString("source") {
            (m.source, from) = try sourceStatistics(s, a, d)
        }
        if let f = try a.optString("save_statistics") {
            guard let st = m.source else { throw AgentError.badArgument("save_statistics needs a source.") }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(st).write(to: Operations.path(f), options: .atomic)
        }
        return try run(.matchColor(m), a, &d, l, ["source": .string(from)])
    }

    static func sourceStatistics(_ s: String, _ a: Arguments, _ d: DocOperations.Doc) throws -> (ColorStatistics, String) {
        var doc = d.doc, pkg = d.package, name = "this document"
        var pixels: PixelAdjust.Pixels?
        if s.lowercased() != "self" {
            let u = Operations.path(s)
            name = u.lastPathComponent
            if DocumentPackage.isDocument(u) {
                pkg = DocumentPackage(directory: u)
                doc = try rethrow { try pkg.read() }
            } else {
                pixels = try rethrow { try PixelAdjust.read(file: u, maxEdge: ColorStatistics.edge) }
            }
        }
        let r = DocumentRenderer(package: pkg)
        var sel: [Float]?
        if pixels == nil {
            if let ref = try a.optString("source_layer") {
                let l = try DocOperations.resolve(doc, ref)
                name += " / \(l.name)"
                pixels = PixelAdjust.read(l, in: doc, renderer: r, maxEdge: ColorStatistics.edge)
            } else {
                pixels = PixelAdjust.readMerged(doc, renderer: r, maxEdge: ColorStatistics.edge)
            }
            if let p = try a.optString("source_selection") {
                sel = PixelAdjust.selection(DocumentSelection.path(try PathSpec.parse(p, canvas: doc.canvas, fractions: false, doc: doc), canvas: doc.size), over: pixels!, in: doc, package: pkg)
            }
        } else if a.has("source_layer") || a.has("source_selection") { throw AgentError.badArgument("source_layer and source_selection go with a .photon document.") }
        guard let st = ColorStatistics(pixels!, selection: sel) else { throw AgentError.badArgument("The source has no pixels there.") }
        return (st, name)
    }

    static func matting(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard !l.isBackground else { throw AgentError.badArgument("The Background has no transparent edge to clean.") }
        let m: Matting
        switch try a.optString("action") ?? "defringe" {
        case "defringe": m = .defringe(try number(a, "width", 1, Matting.widths))
        case "decontaminate": m = .decontaminate(try number(a, "amount", 100, 0...100) / 100)
        case "remove-black": m = .removeBlackMatte
        case "remove-white": m = .removeWhiteMatte
        default: throw AgentError.badArgument("“action” is defringe, decontaminate, remove-black or remove-white.")
        }
        return try run(.matting(m), a, &d, l)
    }

    static func equalize(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        return try run(.equalize(try a.bool("whole") ? .entireImage : .selectedAreaOnly), a, &d, l)
    }

    // MARK: Apply Image

    static func blendingName(_ b: ApplyImage.Blending) -> String {
        switch b { case .mode(let m): m.rawValue; case .add: "add"; case .subtract: "subtract" }
    }

    /// The arguments of a Source or Mask block.
    private struct Keys {
        var source, layer, channel, invert: String
        static let source = Keys(source: "source", layer: "source_layer", channel: "channel", invert: "invert")
        static let mask = Keys(source: "mask_source", layer: "mask_layer", channel: "mask_channel", invert: "mask_invert")
        static func number(_ n: Int) -> Keys { Keys(source: "source\(n)", layer: "layer\(n)", channel: "channel\(n)", invert: "invert\(n)") }
        func given(_ a: Arguments) -> Bool { [source, layer, channel, invert].contains(where: a.has) }
    }

    /// `gray`: Calculations, whose first channel is Gray.
    private static func picture(_ a: Arguments, _ keys: Keys, _ d: DocOperations.Doc, gray: Bool = false) throws -> (ApplyImage.Picture, ApplyImage.Origin, String) {
        let label = gray ? Calculations.label : ApplyImage.label
        var doc = d.doc, pkg = d.package, name = ""
        if let s = try a.optString(keys.source), s.lowercased() != "self" {
            let u = Operations.path(s)
            guard DocumentPackage.isDocument(u) else { throw AgentError.badArgument("“\(u.lastPathComponent)” isn't a Photon document. Make one from a photo with doc new --from.") }
            pkg = DocumentPackage(directory: u)
            doc = try rethrow { try pkg.read() }
            name = u.lastPathComponent + " / "
        }
        var p = ApplyImage.Picture()
        if let ref = try a.optString(keys.layer), ref.lowercased() != "merged" {
            let l = try DocOperations.resolve(doc, ref)
            p.layer = l.id
            name += l.name
        } else { name += "Merged" }
        if let c = try a.optString(keys.channel) {
            let has = ApplyImage.channels(of: p.layer, in: doc)
            func words(_ x: ApplyImage.Channel) -> [String] { [label(x, doc).lowercased()] + (x == .layerMask ? ["mask", "layer-mask"] : []) }
            guard let hit = has.first(where: { words($0).contains(c.lowercased()) }) else {
                throw AgentError.badArgument("No channel “\(c)” there. There are: " + has.map { $0 == .layerMask ? "mask" : label($0, doc) }.joined(separator: ", ") + ".")
            }
            p.channel = hit
            name += " / " + label(hit, doc)
        }
        p.invert = try a.bool(keys.invert)
        return (p, .init(doc, DocumentRenderer(package: pkg)), name)
    }

    private static func blending(_ a: Arguments, _ command: String, _ has: [ApplyImage.Blending]) throws -> ApplyImage.Blending {
        var out = ApplyImage.Blending.mode(.multiply)
        if let b = try a.optString("blending") {
            switch b.lowercased() {
            case "add": out = .add
            case "subtract": out = .subtract
            default: out = .mode(try DocOperations.blend(b))
            }
            guard has.contains(out) else { throw AgentError.badArgument("\(command) has no \(out.label). It has: " + has.map(blendingName).joined(separator: ", ") + ".") }
        }
        if !out.hasScale, a.has("scale") || a.has("offset") { throw AgentError.badArgument("scale and offset go with blending add or subtract.") }
        return out
    }

    static func calculations(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        var c = Calculations()
        let one: ApplyImage.Origin, two: ApplyImage.Origin, name1: String, name2: String
        (c.source1, one, name1) = try picture(a, .number(1), d, gray: true)
        (c.source2, two, name2) = try picture(a, .number(2), d, gray: true)
        var maskFrom: ApplyImage.Origin?, maskName: String?
        if Keys.mask.given(a) {
            let m = try picture(a, .mask, d, gray: true)
            c.mask = m.0; maskFrom = m.1; maskName = m.2
        }
        c.blending = try blending(a, "Calculations", Calculations.blendings.flatMap { $0 })
        c.opacity = try number(a, "opacity", 100, 0...100)
        c.scale = try number(a, "scale", 1, 1...2)
        c.offset = try number(a, "offset", 0, -255...255)
        var o: [String: JSON] = ["done": "Calculations", "source1": .string(name1), "source2": .string(name2), "blending": .string(c.blending.label)]
        if let maskName { o["mask"] = .string(maskName) }
        let here = ApplyImage.Origin(d.doc, DocumentRenderer(package: d.package))
        guard ApplyImage.fits(one.doc, d.doc) else {
            throw AgentError.badArgument("Calculations needs sources with this document's pixel dimensions, \(d.doc.canvas.width) × \(d.doc.canvas.height).")
        }
        let i = try rethrow { try c.inputs(one, two, mask: maskFrom ?? here) }
        if let p = try a.optString("out") {
            guard !a.has("name") else { throw AgentError.badArgument("name is for a new channel; out makes a document.") }
            var u = Operations.path(p)
            if u.pathExtension.lowercased() != DocumentPackage.pathExtension { u = u.appendingPathExtension(DocumentPackage.pathExtension) }
            guard !FileManager.default.fileExists(atPath: u.path) else { throw AgentError.badArgument("\(u.path) already exists.") }
            let pkg = DocumentPackage(directory: u)
            let new = DocOperations.Doc(package: pkg, doc: try rethrow { try c.document(i, like: d.doc, into: pkg) })
            try DocOperations.save(new)
            return try DocOperations.result(new, o)
        }
        let name = (try a.optString("name") ?? "").trimmingCharacters(in: .whitespaces)
        guard !d.doc.savedSelections.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw AgentError.badArgument("There is a channel “\(name)” already.") }
        let sel = try rethrow { try c.selection(i, into: d.package) }
        let channel = NamedSelection(name: name.isEmpty ? Calculations.channelName(in: d.doc) : name, mask: sel)
        d.doc.savedSelections.append(channel)
        try DocOperations.save(d)
        o["channel"] = .string(channel.name)
        o["savedSelections"] = .array(d.doc.savedSelections.map { .string($0.name) })
        return try DocOperations.result(d, o)
    }

    static func applyImage(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        var c = ApplyImage()
        let from: ApplyImage.Origin, name: String
        (c.source, from, name) = try picture(a, .source, d)
        var maskFrom: ApplyImage.Origin?, maskName: String?
        if Keys.mask.given(a) {
            let m = try picture(a, .mask, d)
            c.mask = m.0; maskFrom = m.1; maskName = m.2
        }
        c.blending = try blending(a, "Apply Image", ApplyImage.Blending.all)
        c.opacity = try number(a, "opacity", 100, 0...100)
        c.scale = try number(a, "scale", 1, 1...2)
        c.offset = try number(a, "offset", 0, -255...255)
        c.preserveTransparency = try a.bool("preserve_transparency")
        let where_ = try a.optString("target")?.lowercased() ?? "pixels"
        guard let target = ApplyImage.Target(rawValue: where_) else { throw AgentError.badArgument("target is pixels or mask.") }
        let sel = try area(a, "selection", d), rasterize = try a.bool("rasterize")
        var doc = d.doc
        do {
            try c.apply(to: l.id, target: target, in: &doc, renderer: DocumentRenderer(package: d.package), source: from, mask: maskFrom, selection: sel, rasterize: rasterize)
        } catch let e as PixelAdjustError {
            switch e {
            case .smartObject, .mustRasterize: throw AgentError.badArgument("\(e.localizedDescription) Pass rasterize to do that.")
            default: throw AgentError.badArgument(e.localizedDescription)
            }
        } catch { throw AgentError.badArgument(error.localizedDescription) }
        d.doc = doc
        try DocOperations.save(d)
        var o: [String: JSON] = ["done": "Apply Image", "source": .string(name), "blending": .string(c.blending.label), "target": .string(where_)]
        if let maskName { o["mask"] = .string(maskName) }
        return try DocOperations.result(d, o, layer: l.id)
    }

    // MARK: Skies

    static func skies(_ a: Arguments) throws -> ToolOutput {
        let lib = SkyLibrary.shared
        var o: [String: JSON] = [:]
        let one = a.raw["import"]?.array == nil ? try a.optString("import") : nil
        let files = a.raw["import"]?.array?.compactMap(\.string) ?? one.map { [$0] } ?? []
        if !files.isEmpty {
            let folder = try a.optString("folder")
            let added = try rethrow { try lib.add(files.map { Operations.path($0) }, into: folder) }
            o["imported"] = .array(added.map { .string("\($0.folder) / \($0.name)") })
        }
        if let r = try a.optString("remove") {
            guard let i = lib.find(r) else { throw AgentError.badArgument("No sky “\(r)” in the library.") }
            guard !i.id.hasPrefix("preset:") else { throw AgentError.badArgument("“\(i.name)” is one of Photon's presets: only your own skies can be removed.") }
            try rethrow { try lib.remove(i) }
            o["removed"] = .string("\(i.folder) / \(i.name)")
        }
        o["skies"] = .array(lib.folders.map { f in
            .object(["folder": .string(f.name), "presets": .bool(f.isPreset), "skies": .array(f.items.map { .object(["name": .string($0.name), "id": .string($0.id)]) })])
        })
        return ToolOutput(.object(o))
    }

    static func skyReplace(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        if !d.doc.canvas.isRGB { throw AgentError.badArgument(NeedsColor("Sky Replacement", in: d.doc.canvas.colorSpace).localizedDescription) }
        let W = Double(d.doc.canvas.width)
        let layer = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id } ?? d.doc.layers.last?.id
        var s = SkySettings()
        var file: URL?
        if let k = try a.optString("sky") {
            if let i = SkyLibrary.shared.find(k) { s.sky = i.id } else {
                let u = Operations.path(k)
                guard FileManager.default.fileExists(atPath: u.path) else { throw AgentError.badArgument("No sky “\(k)”. `skies` lists them; an image file works too.") }
                file = u
            }
        }
        s.shiftEdge = try number(a, "shift_edge", 0, -100...100); s.fadeEdge = try number(a, "fade_edge", 0, 0...100)
        s.brightness = try number(a, "brightness", 0, -100...100); s.temperature = try number(a, "temperature", 0, -100...100)
        s.scale = try number(a, "scale", 100, 10...400); s.flip = try a.bool("flip")
        s.foregroundLighting = try number(a, "foreground_lighting", s.foregroundLighting, 0...100)
        s.edgeLighting = try number(a, "edge_lighting", s.edgeLighting, 0...100); s.colorAdjustment = try number(a, "color", s.colorAdjustment, 0...100)
        if let m = try a.optString("move") {
            let n = m.split(separator: ",").compactMap { Double($0) }
            guard n.count == 2 else { throw AgentError.badArgument("move is dx,dy in canvas px.") }
            s.moveX = n[0] / W; s.moveY = n[1] / W
        }
        if let m = try a.optString("lighting_mode") {
            guard let v = SkyLightingMode(rawValue: m.lowercased()) else { throw AgentError.badArgument("lighting_mode is multiply or screen.") }
            s.lightingMode = v
        }
        switch try a.optString("output")?.lowercased() ?? "new-layers" {
        case "new-layers", "newlayers": s.output = .newLayers
        case "duplicate-layer", "duplicatelayer": s.output = .duplicateLayer
        default: throw AgentError.badArgument("output is new-layers or duplicate-layer.")
        }
        let strokes = try words(a, "brush", ";").map { try stroke($0, d.doc.canvas) }
        let r = DocumentRenderer(package: d.package)
        var doc = d.doc
        let (id, scene) = try rethrow { try SkyReplacement.run(s, file: file, strokes: strokes, active: layer, in: &doc, renderer: r) }
        d.doc = doc
        if let m = try a.optString("mask_out") {
            guard let cg = SelectionBitmap(width: scene.matte.width, height: scene.matte.height, pixels: scene.matte.sky).cgImage else { throw AgentError.badArgument("Couldn't write the mask.") }
            try rethrow { try DocumentPackage.writePNG(cg, to: Operations.path(m)) }
        }
        try DocOperations.save(d)
        var o: [String: JSON] = ["added": .string(id.uuidString), "sky": .string(file?.lastPathComponent ?? s.sky),
                                 "skyShare": .number((scene.found.coverage * 1000).rounded() / 1000)]
        if let n = scene.found.leftOutNote { o["leftOut"] = .string(n.replacingOccurrences(of: "the Sky Brush", with: "brush add:…")) }
        return try DocOperations.result(d, o, layer: id)
    }

    /// "add:x1,y1,x2,y2@80" / "remove:…@80".
    static func stroke(_ s: String, _ c: DocCanvas) throws -> SkyStroke {
        let bad = AgentError.badArgument("brush is add:x1,y1,x2,y2,…@size or remove:… (canvas px).")
        let head = s.split(separator: ":", maxSplits: 1).map(String.init)
        guard head.count == 2, ["add", "remove"].contains(head[0].lowercased()) else { throw bad }
        let tail = head[1].split(separator: "@").map(String.init)
        let n = tail[0].split(separator: ",").compactMap { Double($0) }
        guard n.count >= 2, n.count % 2 == 0, let size = tail.count == 2 ? Double(tail[1]) : Double(c.width) * 0.05, size > 0 else { throw bad }
        let pts = stride(from: 0, to: n.count, by: 2).map { CurvePoint(n[$0] / Double(c.width), n[$0 + 1] / Double(c.height)) }
        return SkyStroke(stroke: BrushStroke(points: pts, size: size / Double(c.width), hardness: 0.5), add: head[0].lowercased() == "add")
    }
}
