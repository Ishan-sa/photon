import CoreGraphics
import Foundation
import PhotonCore

/// What Compose does with a selection (`doc area`), Image ▸ Crop / Trim / Reveal All (`doc crop`),
/// the merges (`doc merge`), Auto Tone / Contrast / Color (`doc auto`), guides (`doc guides`) and
/// the Info panel's readings (`doc sample-color`), with their MCP tools.
enum DocAreaTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_area", command: "doc area",
             summary: "Does something with a selected area of a layer. copy-to-layer: Layer via Copy (⌘J), a copy showing only the area. cut-to-layer: Layer via Cut (⇧⌘J), and the area is hidden on the original. clear: hides the area (Delete; through the layer's mask, so it can come back). mask-reveal / mask-hide: paint the layer's mask white or black there (a brush: selection paints as the Brush does; opacity for grey), made if it has none. fill: Edit ▸ Fill with a colour or pattern. stroke: Edit ▸ Stroke, a line `width` px wide along the area's edge. bucket: the Paint Bucket at `at`, filling pixels like the one there. Fill, stroke and bucket paint a pixel layer, or make a new one above any other kind (on an adjustment or fill layer, fill paints its mask).",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "copy-to-layer, cut-to-layer, clear, mask-reveal, mask-hide, fill, stroke or bucket.", ["enum": ["copy-to-layer", "cut-to-layer", "clear", "mask-reveal", "mask-hide", "fill", "stroke", "bucket"]]),
                "selection": SelectionSpec.prop("The area. Required, except for fill (everything) and bucket (no limit)."),
                "color": prop("string", "fill, stroke, bucket: #rrggbb (default black)."), "pattern": prop("string", "fill, bucket: a pattern (doc patterns lists them) instead of a colour."),
                "opacity": prop("number", "fill, stroke, bucket, mask-…: 0–1 or % (default 1)."), "width": prop("number", "stroke: px, 1–250 (default 3)."),
                "location": prop("string", "stroke: inside, center (default) or outside.", ["enum": ["inside", "center", "outside"]]),
                "preserve_transparency": prop("boolean", "fill: only where the layer has pixels."),
                "at": prop(["array", "string"], "bucket: x,y to click, canvas px.", ["items": ["type": "number"]]),
                "tolerance": prop("number", "bucket: 0–255 (default 32)."), "not_contiguous": prop("boolean", "bucket: similar pixels anywhere."),
                "sample_all": prop("boolean", "bucket: compare all layers, not just this one."),
             ], required: ["doc", "layer", "action"], positionals: ["doc", "layer", "action", "selection"], aliases: [:], run: area),
        Tool(name: "photon_doc_crop", command: "doc crop",
             summary: "Crops the canvas (layers keep what's outside, as with Delete Cropped Pixels off): to rect x,y,w,h, turned by angle degrees clockwise (to straighten), or to a selection's bounds (Image ▸ Crop). trim: takes off the empty edges (Image ▸ Trim). reveal_all: grows the canvas to show everything (Image ▸ Reveal All). Give one.",
             properties: [
                "doc": DocTools.doc, "rect": prop(["array", "string"], "x,y,w,h in canvas px; may go past the canvas to make it larger.", ["items": ["type": "number"]]),
                "angle": prop("number", "With rect: the crop box turned about its centre, degrees clockwise (−180…180)."), "selection": SelectionSpec.prop("Crop to this area's bounds."),
                "trim": prop("string", "transparent (edges with nothing on them) or color (edges the colour of the top-left pixel).", ["enum": ["transparent", "color"]]),
                "reveal_all": prop("boolean", "Reveal All."),
             ], required: ["doc"], positionals: ["doc"], aliases: [:], run: crop),
        Tool(name: "photon_doc_merge", command: "doc merge",
             summary: "Merges layers into pixels. down (⌘E): the layer into the one below; a group into one layer; several `layers` together. visible (⇧⌘E): everything visible into one layer. stamp (⌥⇧⌘E): a merged copy of everything visible on a new layer above `layers` (or the top); nothing else changes. flatten: Flatten Image, one Background (hidden layers go). Can't be undone from here: duplicate the document first with doc save-as if the layers matter.",
             properties: [
                "doc": DocTools.doc, "action": prop("string", "down, visible, stamp or flatten.", ["enum": ["down", "visible", "stamp", "flatten"]]),
                "layers": prop(["array", "string"], "down: the layer, group or layers to merge. stamp: the layer to put it above.", ["items": ["type": "string"]]),
             ], required: ["doc", "action"], positionals: ["doc", "action", "layers"], aliases: ["layer": "layers"], run: merge),
        Tool(name: "photon_doc_auto", command: "doc auto",
             summary: "Image ▸ Auto Tone (each channel stretched to black and white), Auto Contrast (all channels together, so colours stay) or Auto Color (as Tone, with neutral midtones), as a Levels layer clipped to the layer, measured on what's visible. Returns the levels.",
             properties: ["doc": DocTools.doc, "layer": prop("string", "The layer to correct (default the top layer)."),
                          "kind": prop("string", "tone, contrast or color.", ["enum": .array(PSAutoLevels.Kind.allCases.map { .string($0.rawValue) })])],
             required: ["doc", "kind"], positionals: ["doc", "kind", "layer"], aliases: [:], run: auto),
        Tool(name: "photon_doc_guides", command: "doc guides",
             summary: "The document's guides (View ▸ New Guide / Clear Guides): list, add, move (from → to), delete one, or clear them all. doc slice can cut along them.",
             properties: [
                "doc": DocTools.doc, "action": prop("string", "list (default), add, move, delete or clear.", ["enum": ["list", "add", "move", "delete", "clear"]]),
                "vertical": prop(["array", "string"], "Vertical guides at these x positions, canvas px (or 50% of the width). move: from,to.", ["items": ["type": ["number", "string"]]]),
                "horizontal": prop(["array", "string"], "Horizontal guides at these y positions, canvas px (or 50% of the height). move: from,to.", ["items": ["type": ["number", "string"]]]),
             ], required: ["doc"], positionals: ["doc", "action"], aliases: [:], run: guides),
        Tool(name: "photon_doc_sample_color", command: "doc sample-color",
             summary: "The colour at points of the composite, as the Eyedropper, Color Sampler and Info panel read it: hex, RGB 0–255 in the document's colour space, HSB, Lab and opacity.",
             properties: [
                "doc": DocTools.doc, "at": prop(["array", "string"], "x,y or x1,y1,x2,y2,… canvas px (up to 100 points).", ["items": ["type": "number"]]),
                "size": prop("integer", "Sample Size: 1 (default, one pixel), 3, 5, 11, 31, 51 or 101 px square, averaged.", ["enum": [1, 3, 5, 11, 31, 51, 101]]),
             ], required: ["doc", "at"], positionals: ["doc", "at"], aliases: [:], run: sampleColor),
    ]

    private static func refuse(_ a: Arguments, _ keys: [String], _ action: String) throws {
        if let k = keys.first(where: { a.has($0) }) { throw AgentError.badArgument("“\(k)” doesn't go with \(action).") }
    }

    static func area(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let action = try a.string("action").lowercased().replacingOccurrences(of: "_", with: "-")
        let options: [String: [String]] = ["copy-to-layer": [], "cut-to-layer": [], "clear": [], "mask-reveal": ["opacity"], "mask-hide": ["opacity"], "fill": ["color", "pattern", "opacity", "preserve_transparency"],
                                           "stroke": ["color", "opacity", "width", "location"], "bucket": ["color", "pattern", "opacity", "at", "tolerance", "not_contiguous", "sample_all"]]
        guard let takes = options[action] else { throw AgentError.badArgument("“action” is copy-to-layer, cut-to-layer, clear, mask-reveal, mask-hide, fill, stroke or bucket.") }
        try refuse(a, Set(options.values.flatMap { $0 }).subtracting(takes).sorted(), action)
        if l.locks.all { throw AgentError.badArgument("“\(l.name)” is locked (doc set <doc> \"\(l.name)\" locks.all=false).") }
        if ["cut-to-layer"].contains(action) || (["fill", "stroke", "bucket"].contains(action) && { if case .paint = l.content { return true }; return false }()), !l.locks.canPaint {
            throw AgentError.badArgument("“\(l.name)” has its pixels locked (doc set <doc> \"\(l.name)\" locks.pixels=false).")
        }
        let sel = try await SelectionSpec.from(a, in: d)
        if sel == nil, !["fill", "bucket"].contains(action) { throw AgentError.badArgument("\(action) needs a selection: \(SelectionSpec.help).") }
        let area = sel?.mask ?? DocumentSelection.all
        let color = try a.optString("color").map { try DocOperations.color($0) } ?? .black
        var opacity = try a.optDouble("opacity") ?? 1
        if opacity > 1 { opacity /= 100 }
        try Operations.checkRange("opacity", opacity, 0...1)
        var target: UUID? = l.id
        var o: [String: JSON] = ["done": .string(action)]
        let r = DocumentRenderer(package: d.package)
        if a.has("pattern"), a.has("color") { throw AgentError.badArgument("Fill with a color or a pattern, not both.") }
        let pattern = try a.optString("pattern").map { try DocPatternTools.pattern($0, into: d.package) }
        try await DocContentAwareMoveTools.working {
            switch action {
            case "copy-to-layer", "cut-to-layer":
                target = try DocumentSelection.layerVia(cut: action == "cut-to-layer", layer: l.id, selection: area, in: &d.doc, package: d.package)
            case "clear":
                try DocumentSelection.clear(area, layer: l.id, in: &d.doc, package: d.package)
            case "mask-reveal", "mask-hide":
                try DocumentSelection.fillMask(area, color: action == "mask-reveal" ? .white : .black, opacity: opacity, layer: l.id, in: &d.doc, package: d.package)
            case "fill":
                switch l.content {
                case .adjustment, .fill, .group:
                    if pattern != nil { throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): fill paints its mask, with a colour's grey.") }
                    try DocumentSelection.fillMask(area, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package)
                    o["filledMask"] = true
                default:
                    target = try DocumentSelection.paintFill(area, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package, pattern: pattern,
                                                             preserveTransparency: try a.bool("preserve_transparency"))
                }
            case "stroke":
                let w = try a.optDouble("width") ?? 3
                try Operations.checkRange("width", w, 1...250)
                guard let at = StrokeAlignment(rawValue: (try a.optString("location") ?? "center").lowercased()) else { throw AgentError.badArgument("“location” is inside, center or outside.") }
                let band = try DocumentSelection.strokeArea(area, width: w, alignment: at, canvas: d.doc.size, package: d.package)
                target = try DocumentSelection.paintFill(band, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package)
            default:
                guard a.has("at") else { throw AgentError.badArgument("bucket needs “at”: x,y to click (canvas px).") }
                let p = try DocPixelsTools.numbers(a, "at", count: 2), t = try a.optDouble("tolerance") ?? 32
                try Operations.checkRange("tolerance", t, 0...255)
                let opts = PaintBucket.Options(tolerance: Int(t.rounded()), contiguous: !(try a.bool("not_contiguous")), sampleAll: try a.bool("sample_all"))
                guard let m = try PaintBucket.area(at: CGPoint(x: p[0], y: p[1]), layer: l.id, selection: sel?.mask, options: opts, doc: d.doc, renderer: r, package: d.package) else {
                    throw AgentError.badArgument("Nothing to fill at \(p[0]),\(p[1]): it's off the canvas (\(d.doc.canvas.width) × \(d.doc.canvas.height) px) or outside the selection.")
                }
                target = try DocumentSelection.paintFill(m, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package, pattern: pattern)
                o["area"] = .object(SelectionSpec.describe(m, in: d))
            }
        }
        if let sel { o["selection"] = .object(SelectionSpec.describe(sel.mask, in: d)) }
        if let n = sel?.notes, !n.isEmpty { o["notes"] = .array(n.map { .string($0) }) }
        o["newLayer"] = .bool(target != l.id)
        try DocOperations.save(d)
        return try DocOperations.result(d, o, layer: target)
    }

    static func crop(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let before = d.doc.canvas
        let ways = ["rect", "selection", "trim"].filter { a.has($0) } + (try a.bool("reveal_all") ? ["reveal_all"] : [])
        guard ways.count == 1 else {
            throw AgentError.badArgument(ways.isEmpty ? "Say how to crop: rect x,y,w,h, a selection, trim or reveal_all." : "Give one of \(ways.joined(separator: ", ")).")
        }
        if a.has("angle"), ways[0] != "rect" { throw AgentError.badArgument("“angle” goes with rect.") }
        var o: [String: JSON] = [:]
        switch ways[0] {
        case "rect", "selection":
            var rect: CGRect, angle = 0.0
            if ways[0] == "rect" {
                let n = try DocPixelsTools.numbers(a, "rect", count: 4)
                rect = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
                angle = try a.optDouble("angle") ?? 0
                try Operations.checkRange("angle", angle, -180...180)
            } else {
                let sel = try await SelectionSpec.make(try a.strings("selection"), in: d)
                rect = DocumentSelection.bounds(sel.mask, canvas: d.doc.size, rasters: DocumentSelection.rasters(d.package))?.integral ?? .null
            }
            guard rect.width >= 1, rect.height >= 1, rect.width <= 30000, rect.height <= 30000 else { throw AgentError.badArgument("The crop is 1…30000 px a side, got \(Int(max(0, rect.width))) × \(Int(max(0, rect.height))).") }
            guard angle != 0 || rect.intersects(d.doc.canvasRect) else { throw AgentError.badArgument("That's off the canvas (\(before.width) × \(before.height) px): nothing would be left.") }
            d.doc = DocumentOps.crop(d.doc, to: rect, angle: angle)
            o["cropped"] = DocOperations.rect(rect)
        case "trim":
            let t = try a.string("trim").lowercased()
            guard let basis: TrimBasis = ["transparent": .transparent, "color": .topLeftColor, "colour": .topLeftColor][t] else { throw AgentError.badArgument("“trim” is transparent or color.") }
            guard let r = DocumentOps.trimRect(d.doc, renderer: DocumentRenderer(package: d.package), basis: basis) else {
                return try DocOperations.result(d, ["changed": false, "note": .string(basis == .transparent ? "No empty edges to trim: the picture reaches every side, or there's nothing on the canvas." : "No edges the colour of the top-left pixel to trim.")])
            }
            o["cropped"] = DocOperations.rect(r)
            d.doc = DocumentOps.crop(d.doc, to: r)
        default:
            guard let remap = DocumentOps.revealAllRemap(d.doc) else { return try DocOperations.result(d, ["changed": false, "note": "Every layer is inside the canvas already."]) }
            d.doc = remap.apply(to: d.doc)
        }
        try DocOperations.save(d)
        o["before"] = DocOperations.canvasJSON(before)
        return try DocOperations.result(d, o)
    }

    static func merge(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let action = try a.string("action").lowercased()
        let ids = try a.strings("layers").map { try DocOperations.resolve(d.doc, $0).id }
        let r = DocumentRenderer(package: d.package), count = d.doc.allLayers.count
        var made: UUID?
        do {
            switch action {
            case "down", "layers", "group":
                guard !ids.isEmpty else { throw AgentError.badArgument("down needs the layer (or layers) to merge.") }
                guard DocumentLayerOps.mergePlan(ids, in: d.doc) != nil else {
                    throw AgentError.badArgument("Those layers can't merge: Merge Down needs a visible layer right below in the same group that takes pixels, with neither locked.")
                }
                made = try DocumentLayerOps.merge(ids, in: &d.doc, renderer: r)
            case "visible": try noLayers(ids, action); made = try DocumentLayerOps.mergeVisible(in: &d.doc, renderer: r)
            case "stamp":
                guard ids.count <= 1 else { throw AgentError.badArgument("stamp goes above one layer.") }
                made = try DocumentLayerOps.stampVisible(active: ids.first ?? d.doc.layers.last?.id, in: &d.doc, renderer: r)
            case "flatten": try noLayers(ids, action); made = try DocumentLayerOps.flatten(in: &d.doc, renderer: r)
            default: throw AgentError.badArgument("“action” is down, visible, stamp or flatten.")
            }
        } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
        guard made != nil else { throw AgentError.badArgument("There's nothing to merge.") }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["merged": .string(action), "layersBefore": .number(Double(count)), "layersAfter": .number(Double(d.doc.allLayers.count))], layer: made)
    }

    private static func noLayers(_ ids: [UUID], _ action: String) throws {
        if !ids.isEmpty { throw AgentError.badArgument("\(action) works on the whole document: leave layers out.") }
    }

    static func auto(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        guard let kind = PSAutoLevels.Kind(rawValue: try a.string("kind").lowercased()) else { throw AgentError.badArgument("“kind” is tone, contrast or color.") }
        let l = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0) } ?? d.doc.layers.last
        guard let l, let h = PSAutoLevels.histograms(of: d.doc, renderer: DocumentRenderer(package: d.package)) else { throw AgentError.badArgument("The document has no layers.") }
        let id = DocumentLayerOps.insertClippedAdjustment(.levels(PSAutoLevels.levels(kind, h)), kind: .levels, name: kind.label, active: l.id, in: &d.doc)
        try DocOperations.save(d)
        return try DocOperations.result(d, ["added": .string(kind.label), "to": .string(l.name)], layer: id)
    }

    static func guides(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let action = (try a.optString("action") ?? "list").lowercased()
        /// Positions in px, from numbers or percents.
        func positions(_ k: String, _ length: Int) throws -> [Double] {
            guard let v = a.raw[k], !v.isNull else { return [] }
            var words: [String] = []
            for j in v.array ?? [v] {
                if let s = j.string { words += s.split(separator: ",").map(String.init) } else { words.append(j.number.map { String($0) } ?? "?") }
            }
            return try words.map { (w: String) -> Double in
                let t = w.trimmingCharacters(in: .whitespaces), pc = t.hasSuffix("%")
                guard let n = Double(pc ? String(t.dropLast()) : t), n.isFinite, abs(n) < 1e6 else { throw AgentError.badArgument("“\(k)”: “\(t)” isn't a position (px or %).") }
                return pc ? n / 100 * Double(length) : n
            }
        }
        let v = try positions("vertical", d.doc.canvas.width), h = try positions("horizontal", d.doc.canvas.height)
        let given = v.map { DocGuide(vertical: true, position: $0) } + h.map { DocGuide(vertical: false, position: $0) }
        func index(_ g: DocGuide) throws -> Int {
            let near = d.doc.guides.indices.filter { d.doc.guides[$0].vertical == g.vertical && abs(d.doc.guides[$0].position - g.position) <= 1 }
            guard let i = near.min(by: { abs(d.doc.guides[$0].position - g.position) < abs(d.doc.guides[$1].position - g.position) }) else {
                throw AgentError.notFound("No \(g.vertical ? "vertical" : "horizontal") guide at \(g.position) px (list shows them).")
            }
            return i
        }
        switch action {
        case "list": try refuse(a, ["vertical", "horizontal"], "list")
        case "add":
            guard !given.isEmpty else { throw AgentError.badArgument("add needs vertical and/or horizontal positions.") }
            for g in given where !d.doc.guides.contains(g) { d.doc.guides.append(g) }
        case "delete":
            guard !given.isEmpty else { throw AgentError.badArgument("delete needs the guide's position (clear removes them all).") }
            for g in given { d.doc.guides.remove(at: try index(g)) }
        case "move":
            guard given.count == 2, v.count != 1 else { throw AgentError.badArgument("move takes one guide: vertical from,to or horizontal from,to.") }
            d.doc.guides[try index(given[0])].position = given[1].position
        case "clear": try refuse(a, ["vertical", "horizontal"], "clear"); d.doc.guides.removeAll()
        default: throw AgentError.badArgument("“action” is list, add, move, delete or clear.")
        }
        if action != "list" { try DocOperations.save(d) }
        func list(_ vertical: Bool) -> JSON { .array(d.doc.guides.filter { $0.vertical == vertical }.map { DocOperations.r2($0.position) }) }
        return ToolOutput(["doc": .string(d.url.path), "vertical": list(true), "horizontal": list(false), "canvas": DocOperations.canvasJSON(d.doc.canvas)])
    }

    static func sampleColor(_ a: Arguments) throws -> ToolOutput {
        let d = try DocOperations.open(a)
        let n = try a.numbers(a.raw["at"] ?? .null, "at")
        guard n.count >= 2, n.count % 2 == 0, n.count <= 200 else { throw AgentError.badArgument("“at” takes 1 to 100 points: x1,y1,x2,y2,… canvas px.") }
        let size = try a.optInt("size") ?? 1
        guard [1, 3, 5, 11, 31, 51, 101].contains(size) else { throw AgentError.badArgument("“size” is 1, 3, 5, 11, 31, 51 or 101.") }
        let r = DocumentRenderer(package: d.package)
        let rows: [JSON] = Swift.stride(from: 0, to: n.count, by: 2).map { i in
            var o: [String: JSON] = ["x": .number(n[i]), "y": .number(n[i + 1])]
            guard let s = DocInfo.sample(d.doc, renderer: r, at: CGPoint(x: n[i], y: n[i + 1]), size: size) else { o["error"] = "Off the canvas."; return .object(o) }
            let c = s.eightBit, hsb = DocInfo.hsb(s.rgb), lab = DocInfo.lab(s.rgb)
            o["hex"] = .string(DocOperations.hex(s.rgb))
            o["rgb"] = [.number(Double(c.r)), .number(Double(c.g)), .number(Double(c.b))]
            o["hsb"] = [.number(Double(hsb.h)), .number(Double(hsb.s)), .number(Double(hsb.b))]
            o["lab"] = [.number(Double(lab.l)), .number(Double(lab.a)), .number(Double(lab.b))]
            o["opacity"] = DocOperations.r2(s.alpha)
            return .object(o)
        }
        return ToolOutput(["doc": .string(d.url.path), "colorSpace": .string(d.doc.canvas.colorSpace.rawValue), "samples": .array(rows)])
    }
}
