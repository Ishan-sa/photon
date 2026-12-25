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
             summary: "Does something with a selected area of a layer. copy-to-layer: Layer via Copy (⌘J), a copy showing only the area. cut-to-layer: Layer via Cut (⇧⌘J), and the area is hidden on the original. clear: hides the area (Delete; through the layer's mask, so it can come back). The Background can't have a hole: clear and cut-to-layer leave the background colour there. mask-reveal / mask-hide: paint the layer's mask white or black there (a brush: selection paints as the Brush does; opacity for grey), made if it has none. fill: Edit ▸ Fill with a colour or pattern. stroke: Edit ▸ Stroke, a line `width` px wide along the area's edge. bucket: the Paint Bucket at `at`, filling pixels like the one there. Fill, stroke and bucket paint a pixel layer, or make a new one above any other kind (on an adjustment or fill layer, fill paints its mask). On an alpha channel (layer channel:<name> or mask:<layer>) fill, stroke, bucket and clear paint its greys.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "copy-to-layer, cut-to-layer, clear, mask-reveal, mask-hide, fill, stroke or bucket.", ["enum": ["copy-to-layer", "cut-to-layer", "clear", "mask-reveal", "mask-hide", "fill", "stroke", "bucket"]]),
                "selection": SelectionSpec.prop("The area. Required, except for fill (everything) and bucket (no limit)."),
                "channels": DocChannelTools.channelsProp,
                "color": prop("string", "fill, stroke, bucket: #rrggbb (default black). clear and cut-to-layer on the Background: what the hole takes, the background colour (default white)."), "pattern": prop("string", "fill, bucket: a pattern (doc patterns lists them) instead of a colour."),
                "opacity": prop("number", "fill, stroke, bucket, mask-…: 0–1 or % (default 1)."), "width": prop("number", "stroke: px, 1–250 (default 3)."),
                "location": prop("string", "stroke: inside, center (default) or outside.", ["enum": ["inside", "center", "outside"]]),
                "preserve_transparency": prop("boolean", "fill, stroke: only where the layer has pixels."),
                "mode": prop("string", "fill, stroke, bucket: how it mixes with the layer's own pixels: any of doc blend-modes (default normal), behind (only where the layer is transparent) or clear (takes the pixels away). On a layer that gets a new one above it, the new layer's blend mode."),
                "at": prop(["array", "string"], "bucket: x,y to click, canvas px.", ["items": ["type": "number"]]),
                "tolerance": prop("number", "bucket: 0–255 (default 32)."), "not_contiguous": prop("boolean", "bucket: similar pixels anywhere."),
                "sample_all": prop("boolean", "bucket: compare all layers, not just this one."),
             ], required: ["doc", "layer", "action"], positionals: ["doc", "layer", "action", "selection"], aliases: [:], run: area),
        Tool(name: "photon_doc_crop", command: "doc crop",
             summary: "Crops the canvas, as the Crop tool does. Where: rect x,y,w,h (turned by angle), a selection's bounds (Image ▸ Crop), or neither: the whole canvas, or the largest box of the ratio, size or preset, centred. angle or straighten turns it; without a rect it stays on the picture, so there are no empty corners. size with resolution resamples the result. trim takes off empty edges (Image ▸ Trim), reveal_all grows the canvas to show everything. corners squares up something seen at an angle (the Perspective Crop tool). Layers keep what's outside unless delete_pixels.",
             properties: [
                "doc": DocTools.doc, "rect": prop(["array", "string"], "x,y,w,h in canvas px; may go past the canvas to make it larger.", ["items": ["type": "number"]]),
                "angle": prop("number", "The crop box turned about its centre, degrees clockwise (−180…180)."), "selection": SelectionSpec.prop("Crop to this area's bounds."),
                "straighten": prop(["array", "string"], "x1,y1,x2,y2 along something that should be level or upright: sets the angle.", ["items": ["type": "number"]]),
                "corners": prop(["array", "string"], "Perspective Crop: x1,y1,…,x4,y4, the four corners (canvas px, any order) of something that's really a rectangle, such as a painting or a screen. It becomes the whole canvas; size, resolution or preset set the finished size.", ["items": ["type": "number"]]),
                "ratio": prop("string", "w:h, such as 16:9 or 4:5. With rect or selection: the largest box of it inside."),
                "size": prop("string", "The finished size, such as 1200x800, 8.5x11in or 1200x (the other side follows); px, in, cm, mm or pt."),
                "resolution": prop("number", "Pixels per inch, 1–30000: with size the crop is resampled to it."),
                "preset": prop("string", "A preset from the options bar: Original Ratio, 1:1, 4:5, 5:7, 2:3, 16:9, Front Image, 4x5in300ppi, 8.5x11in300ppi, … or a saved one."),
                "swap": prop("boolean", "Swap the width and height of the ratio, size or preset."),
                "delete_pixels": prop("boolean", "Delete Cropped Pixels: pixel layers lose what's outside for good."),
                "color": prop("string", "What the Background takes where the canvas grows past it, with fill background and reveal_all: #rrggbb (default white). Other layers are see-through there."),
                "fill": prop("string", "Where the crop reaches past the picture: background (default: the Background takes `color`, other layers are left empty), content-aware (filled, on a new layer) or generative-expand (Generative Expand: a Generative Layer with variations, made by `engine`).", ["enum": ["background", "content-aware", "generative-expand"]]),
                "prompt": prop("string", "generative-expand: what to put there (default: carry the picture on). Needs an engine that takes a prompt."),
                "engine": DocGenerativeTools.engineProp, "count": DocGenerativeTools.countProp,
                "trim": prop("string", "transparent (edges with nothing on them), color (edges the colour of the top-left pixel) or bottom-right (of the bottom-right pixel).", ["enum": ["transparent", "color", "bottom-right"]]),
                "trim_sides": prop(["array", "string"], "Trim Away: top, bottom, left, right (default all four).", ["items": ["type": "string"]]),
                "reveal_all": prop("boolean", "Reveal All."),
                "presets": prop("boolean", "Only list the crop presets."),
                "save_preset": prop("string", "Save the ratio or size given as a crop preset with this name; nothing is cropped."),
                "delete_preset": prop("string", "Delete the saved crop preset with this name; nothing is cropped."),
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
             summary: "The document's guides (View ▸ New Guide / Clear Guides): list, add, move (from → to), delete one, or clear them all. layout is New Guide Layout…: columns, rows and margins over the canvas, an artboard or layers (what isn't given is worked out: columns alone share the width, a column_width alone makes as many as fit). from-shape is New Guides From Shape: the four sides of what each layer shows. doc slice can cut along them.",
             properties: [
                "doc": DocTools.doc, "action": prop("string", "list (default), add, move, delete, clear, layout or from-shape.", ["enum": ["list", "add", "move", "delete", "clear", "layout", "from-shape"]]),
                "vertical": prop(["array", "string"], "Vertical guides at these x positions, canvas px (or 50% of the width). move: from,to.", ["items": ["type": ["number", "string"]]]),
                "horizontal": prop(["array", "string"], "Horizontal guides at these y positions, canvas px (or 50% of the height). move: from,to.", ["items": ["type": ["number", "string"]]]),
                "layers": prop(["array", "string"], "from-shape: the layers (default the top one). layout: lay it over these layers or artboards instead of the canvas.", ["items": ["type": "string"]]),
                "preset": prop("string", "layout: default, 8 column, 12 column, 16 column or 24 column (20 px gutters)."),
                "columns": prop("integer", "layout: how many columns."), "column_width": prop("number", "layout: each column's width, px."), "column_gutter": prop("number", "layout: px between columns."),
                "rows": prop("integer", "layout: how many rows."), "row_height": prop("number", "layout: each row's height, px."), "row_gutter": prop("number", "layout: px between rows."),
                "margin": prop(["string", "number"], "layout: px from the edges, one number for all sides or top,left,bottom,right."),
                "center": prop("boolean", "layout: Center Columns."), "clear": prop("boolean", "layout: Clear Existing Guides first."),
             ], required: ["doc"], positionals: ["doc", "action"], aliases: [:], run: guides),
        Tool(name: "photon_doc_sample_color", command: "doc sample-color",
             summary: "The colour at points of the composite, as the Eyedropper, Color Sampler and Info panel read it: hex, RGB 0–255 in the document's colour space, HSB, Lab and opacity, K (0–100% ink) in a Grayscale document, the four inks (cmyk, percent) and totalInk in a CMYK one. printable: whether the working CMYK profile can show the colour (Gamut Warning).",
             properties: [
                "doc": DocTools.doc, "at": prop(["array", "string"], "x,y or x1,y1,x2,y2,… canvas px (up to 100 points).", ["items": ["type": "number"]]),
                "size": prop("integer", "Sample Size: 1 (default, one pixel), 3, 5, 11, 31, 51 or 101 px square, averaged.", ["enum": [1, 3, 5, 11, 31, 51, 101]]),
             ], required: ["doc", "at"], positionals: ["doc", "at"], aliases: [:], run: sampleColor),
        Tool(name: "photon_doc_measure", command: "doc measure",
             summary: "The Ruler tool: a line's start, size, length and angle, and level_by, the turn in degrees clockwise that makes it level (or upright, if that's nearer); doc rotate takes it. straighten turns those layers by it (Straighten Layer), leaving the canvas as it is; a Background becomes Layer 0.",
             properties: [
                "doc": DocTools.doc, "line": prop(["array", "string"], "x1,y1,x2,y2 canvas px; with x3,y3 a second line from x1,y1, and the angle is the one between them.", ["items": ["type": "number"]]),
                "straighten": prop(["array", "string"], "Straighten Layer: the layer or layers to turn.", ["items": ["type": "string"]]),
             ], required: ["doc", "line"], positionals: ["doc", "line"], aliases: [:], run: measure),
        Tool(name: "photon_doc_align", command: "doc align",
             summary: "Layer ▸ Align and Distribute: lines layers up by an edge or their centres (one layer alone: with the canvas), or spaces three or more evenly between the outermost two. A group moves as one. Locked layers and the Background stay put.",
             properties: [
                "doc": DocTools.doc, "layers": prop(["array", "string"], "The layers: names, ids or #rows.", ["items": ["type": "string"]]),
                "align": prop("string", "Line up: \(alignEdges.map(\.0).joined(separator: ", ")).", ["enum": .array(alignEdges.map { .string($0.0) })]),
                "distribute": prop("string", "Space evenly by: \(alignEdges.map(\.0).joined(separator: ", ")); or horizontally / vertically, the same gap between neighbours.",
                                   ["enum": .array((alignEdges.map(\.0) + ["horizontally", "vertically"]).map { .string($0) })]),
                "to": prop("string", "Align To: selection (default, the box round the layers) or canvas.", ["enum": ["selection", "canvas"]]),
             ], required: ["doc", "layers"], positionals: ["doc", "layers"], aliases: [:], run: align),
    ]

    private static let alignEdges: [(String, AlignEdge)] = [("left", .left), ("horizontal-centers", .horizontalCenter), ("right", .right),
                                                            ("top", .top), ("vertical-centers", .verticalCenter), ("bottom", .bottom)]

    private static func refuse(_ a: Arguments, _ keys: [String], _ action: String) throws {
        if let k = keys.first(where: { a.has($0) }) { throw AgentError.badArgument("“\(k)” doesn't go with \(action).") }
    }

    static func area(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let alpha = try DocChannelTools.target(try a.string("layer"), in: &d), channels = try DocChannelTools.colors(a, in: d)
        var l = try alpha == nil ? DocOperations.resolve(d.doc, try a.string("layer")) : DocChannelTools.standIn(in: d.doc)
        let action = try a.string("action").lowercased().replacingOccurrences(of: "_", with: "-")
        let options: [String: [String]] = ["copy-to-layer": [], "cut-to-layer": ["color"], "clear": ["color"], "mask-reveal": ["opacity"], "mask-hide": ["opacity"], "fill": ["color", "pattern", "opacity", "preserve_transparency", "mode"],
                                           "stroke": ["color", "opacity", "width", "location", "preserve_transparency", "mode"], "bucket": ["color", "pattern", "opacity", "mode", "at", "tolerance", "not_contiguous", "sample_all"]]
        guard let takes = options[action] else { throw AgentError.badArgument("“action” is copy-to-layer, cut-to-layer, clear, mask-reveal, mask-hide, fill, stroke or bucket.") }
        try refuse(a, Set(options.values.flatMap { $0 }).subtracting(takes).sorted(), action)
        if alpha != nil {
            guard ["fill", "stroke", "bucket", "clear"].contains(action) else { throw AgentError.badArgument("\(action) is for a layer; on an alpha channel use fill, stroke, bucket or clear.") }
            try refuse(a, ["channels", "preserve_transparency", "sample_all"], "an alpha channel")
        }
        if alpha == nil, ["fill", "stroke", "bucket"].contains(action), l.isPlainBackground {        // it is pixels, as in Photoshop
            DocumentLayerOps.paintableBackground(l.id, in: &d.doc)
            l = d.doc.layer(l.id) ?? l
        }
        if channels != nil {
            guard ["fill", "stroke", "bucket"].contains(action) else { throw AgentError.badArgument("“channels” goes with fill, stroke and bucket.") }
            if ["fill"].contains(action) { switch l.content { case .adjustment, .fill, .group: throw AgentError.badArgument("“channels” is for pixels: fill paints the mask of “\(l.name)”."); default: break } }
        }
        if ["clear", "cut-to-layer"].contains(action), a.has("color"), alpha != nil || !l.takesBackgroundColor {
            throw AgentError.badArgument("“color” with \(action) is for the Background; any other layer is see-through there.")
        }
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
        let how = try fillMode(a, layer: l, channel: alpha != nil, in: d.doc)
        var target: UUID? = l.id
        var o: [String: JSON] = ["done": .string(action)]
        if how != .normal, let m = try a.optString("mode") { o["mode"] = .string(BlendMode.parse(m)?.rawValue ?? m.lowercased()) }
        let r = DocumentRenderer(package: d.package)
        if a.has("pattern"), a.has("color") { throw AgentError.badArgument("Fill with a color or a pattern, not both.") }
        let pattern = try a.optString("pattern").map { try DocPatternTools.pattern($0, into: d.package) }
        try await DocContentAwareMoveTools.working {
            if let alpha {
                try paint(alpha.id, action, mode: how, area: area, limit: sel?.mask, color: color, pattern: pattern, opacity: opacity, a, in: &d)
                return
            }
            switch action {
            case "copy-to-layer", "cut-to-layer":
                target = try DocumentSelection.layerVia(cut: action == "cut-to-layer", layer: l.id, selection: area, in: &d.doc, package: d.package, background: a.has("color") ? color : .white)
            case "clear":
                // the Background can't be transparent: white, Photoshop's default background colour, unless told
                try DocumentSelection.clear(area, layer: l.id, in: &d.doc, package: d.package, background: a.has("color") ? color : .white)
            case "mask-reveal", "mask-hide":
                try DocumentSelection.fillMask(area, color: action == "mask-reveal" ? .white : .black, opacity: opacity, layer: l.id, in: &d.doc, package: d.package)
            case "fill":
                switch l.content {
                case .adjustment, .fill, .group:
                    if pattern != nil || how != .normal { try onMask(l.id, area, color, pattern, opacity, how, in: &d, r) } else { try DocumentSelection.fillMask(area, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package) }
                    o["filledMask"] = true
                default:
                    target = try DocumentSelection.paintFill(area, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package, pattern: pattern,
                                                             preserveTransparency: try a.bool("preserve_transparency"), channels: channels, how: how)
                }
            case "stroke":
                let line = try band(a, area, in: d)
                switch l.content {
                case .adjustment, .fill, .group:
                    try onMask(l.id, line, color, nil, opacity, how, in: &d, r)
                    o["filledMask"] = true
                default:
                    target = try DocumentSelection.paintFill(line, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package,
                                                             preserveTransparency: try a.bool("preserve_transparency"), channels: channels, how: how)
                }
            default:
                let m = try bucket(a, l.id, limit: sel?.mask, in: d.doc, renderer: r)
                target = try DocumentSelection.paintFill(m, color: color, opacity: opacity, layer: l.id, in: &d.doc, package: d.package, pattern: pattern, channels: channels, how: how)
                o["area"] = .object(SelectionSpec.describe(m, in: d))
            }
        }
        if let sel { o["selection"] = .object(SelectionSpec.describe(sel.mask, in: d)) }
        if let n = sel?.notes, !n.isEmpty { o["notes"] = .array(n.map { .string($0) }) }
        if let alpha {
            try DocOperations.save(d)
            o["channel"] = d.doc.alpha(alpha.id).map { DocChannelTools.describe($0, in: d) } ?? .null
            return DocChannelTools.answer(o, d)
        }
        o["newLayer"] = .bool(target != l.id)
        try DocOperations.save(d)
        return try DocOperations.result(d, o, layer: target)
    }

    /// Fill and Stroke's Mode.
    static func fillMode(_ a: Arguments, layer l: DocLayer, channel: Bool, in d: PhotonDocument) throws -> FillMode {
        guard let m = try a.optString("mode") else { return .normal }
        guard let how = FillMode.parse(m) else { throw AgentError.badArgument("Unknown mode “\(m)”. Use behind, clear or a blend mode (doc blend-modes lists them).") }
        if case .blend(let b) = how, !channel { try DocOperations.has(b, in: d) }
        guard how.needsTransparency else { return how }
        if channel { throw AgentError.badArgument("Behind and Clear aren't available on a channel: it has no transparent pixels.") }
        guard case .paint = l.content else { throw AgentError.badArgument("Behind and Clear are for pixel layers; “\(l.name)” is a \(l.kindLabel.lowercased()).") }
        if l.locks.transparency { throw AgentError.badArgument("Behind and Clear aren't available: “\(l.name)” has its transparent pixels locked (doc set \(l.name) locks.transparency=false).") }
        return how
    }

    private static func onMask(_ id: UUID, _ area: Mask, _ color: RGB, _ pattern: PatternFill?, _ opacity: Double, _ how: FillMode, in d: inout DocOperations.Doc, _ r: DocumentRenderer) throws {
        guard case .blend(let mode) = how else { throw FillMode.Refusal.needsTransparency }
        try DocumentChannels.fillMask(of: id, in: &d.doc, renderer: r) {
            try DocumentChannels.fill($0, with: color, pattern: pattern, opacity: opacity, mode: mode, selection: area, in: &$1, package: r.package)
        }
    }

    /// Edit ▸ Stroke's line along the area's edge.
    private static func band(_ a: Arguments, _ area: Mask, in d: DocOperations.Doc) throws -> Mask {
        let w = try a.optDouble("width") ?? 3
        try Operations.checkRange("width", w, 1...250)
        guard let at = StrokeAlignment(rawValue: (try a.optString("location") ?? "center").lowercased()) else { throw AgentError.badArgument("“location” is inside, center or outside.") }
        return try DocumentSelection.strokeArea(area, width: w, alignment: at, canvas: d.doc.size, package: d.package)
    }

    /// The pixels the Paint Bucket fills.
    private static func bucket(_ a: Arguments, _ layer: UUID?, limit: Mask?, in doc: PhotonDocument, renderer r: DocumentRenderer) throws -> Mask {
        guard a.has("at") else { throw AgentError.badArgument("bucket needs “at”: x,y to click (canvas px).") }
        let p = try DocPixelsTools.numbers(a, "at", count: 2), t = try a.optDouble("tolerance") ?? 32
        try Operations.checkRange("tolerance", t, 0...255)
        let opts = PaintBucket.Options(tolerance: Int(t.rounded()), contiguous: !(try a.bool("not_contiguous")), sampleAll: try a.bool("sample_all"))
        guard let m = try PaintBucket.area(at: CGPoint(x: p[0], y: p[1]), layer: layer, selection: limit, options: opts, doc: doc, renderer: r, package: r.package) else {
            throw AgentError.badArgument("Nothing to fill at \(p[0]),\(p[1]): it's off the canvas (\(doc.canvas.width) × \(doc.canvas.height) px) or outside the selection.")
        }
        return m
    }

    /// The same on an alpha channel. Clear is black, nothing selected (the app uses the background colour).
    private static func paint(_ id: UUID, _ action: String, mode how: FillMode, area: Mask, limit: Mask?, color: RGB, pattern: PatternFill?, opacity: Double, _ a: Arguments, in d: inout DocOperations.Doc) throws {
        guard case .blend(let mode) = how else { throw FillMode.Refusal.needsTransparency }
        var area = area
        if action == "stroke" { area = try band(a, area, in: d) }
        if action == "bucket" {
            let own = try DocumentChannels.document(of: id, in: d.doc, package: d.package)
            area = try bucket(a, own.layers.first?.id, limit: limit, in: own, renderer: DocumentRenderer(package: d.package))
        }
        try DocumentChannels.fill(id, with: action == "clear" ? .black : color, pattern: pattern, opacity: action == "clear" ? 1 : opacity, mode: mode, selection: area, in: &d.doc, package: d.package)
    }

    static func measure(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        guard let v = a.raw["line"] else { throw AgentError.badArgument("Missing “line”.") }
        let n = try a.numbers(v, "line")
        guard n.count == 4 || n.count == 6 else { throw AgentError.badArgument("“line” is x1,y1,x2,y2 or, for a protractor, x1,y1,x2,y2,x3,y3; got \(n.count) numbers.") }
        let r = RulerMeasure(CGPoint(x: n[0], y: n[1]), CGPoint(x: n[2], y: n[3]), arm: n.count == 6 ? CGPoint(x: n[4], y: n[5]) : nil)
        guard r.start != r.end, r.arm != r.start else { throw AgentError.badArgument("The line starts and ends at the same point.") }
        func round3(_ v: Double) -> JSON { .number((v * 1000).rounded() / 1000) }
        var o: [String: JSON] = ["x": round3(r.start.x), "y": round3(r.start.y), "angle": round3(r.angle), "length": round3(r.length), "level_by": round3(r.leveling)]
        if let s = r.size { o["width"] = round3(s.width); o["height"] = round3(s.height) }
        if let l = r.armLength { o["length2"] = round3(l) }
        guard a.has("straighten") else { return try DocOperations.result(d, o) }
        let ids = try a.strings("straighten").map { try DocOperations.resolve(d.doc, $0).id }
        let turned = DocumentOps.turnLayers(ids, degrees: r.leveling, renderer: DocumentRenderer(package: d.package), in: &d.doc)
        guard !turned.isEmpty else { throw AgentError.badArgument("Nothing there can turn: the layer is locked, or is an adjustment or a fill.") }
        try DocOperations.save(d)
        o["straightened"] = .array(turned.compactMap { d.doc.layer($0).map { .string($0.name) } })
        return try DocOperations.result(d, o)
    }

    static func align(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let how = try a.optString("align"), spread = try a.optString("distribute"), to = try a.optString("to") ?? "selection"
        guard (how == nil) != (spread == nil) else { throw AgentError.badArgument("Give “align” or “distribute”, one of them.") }
        guard ["selection", "canvas"].contains(to) else { throw AgentError.badArgument("“to” is selection or canvas.") }
        if spread != nil { try refuse(a, ["to"], "distribute") }
        func edge(_ s: String, _ key: String, _ more: String = "") throws -> AlignEdge {
            guard let e = alignEdges.first(where: { $0.0 == s.lowercased() })?.1 else {
                throw AgentError.badArgument("“\(key)” is \(alignEdges.map(\.0).joined(separator: ", "))\(more); got “\(s)”.")
            }
            return e
        }
        let seen = DocumentRenderer(package: d.package)
        var items: [(id: UUID, bounds: CGRect)] = []
        for ref in try a.strings("layers") {
            let l = try DocOperations.resolve(d.doc, ref)
            guard !items.contains(where: { $0.id == l.id }) else { continue }
            guard !l.isBackground, l.locks.canMove else { throw AgentError.badArgument("“\(l.name)” can't move: it's \(l.isBackground ? "the Background" : "locked").") }
            guard let b = seen.visibleBounds(of: l, in: d.doc) else {
                throw AgentError.badArgument("“\(l.name)” \(l.content.transform == nil && !l.isGroup ? "covers the whole canvas" : "is empty"): there's nothing to line up.")
            }
            items.append((l.id, b))
        }
        guard !items.isEmpty else { throw AgentError.badArgument("“layers” is empty.") }
        let offsets: [UUID: CGPoint]
        if let how {
            offsets = LayerArrange.align(items, to: try edge(how, "align"), canvas: d.doc.canvasRect, toCanvas: to == "canvas")
        } else {
            let by = (spread ?? "").lowercased()
            let even = by == "horizontally" || by == "vertically" ? nil : try edge(by, "distribute", ", horizontally or vertically")
            guard items.count >= 3 else { throw AgentError.badArgument("Distribute needs three layers or more; got \(items.count).") }
            offsets = even.map { LayerArrange.distribute(items, by: $0) } ?? LayerArrange.distributeSpacing(items, horizontal: by == "horizontally")
        }
        for (id, o) in offsets where o != .zero {
            d.doc.transformLayers(d.doc.movableLayers(for: [id]), by: CGAffineTransform(translationX: o.x, y: o.y))
        }
        if offsets.values.contains(where: { $0 != .zero }) { try DocOperations.save(d) }
        func round2(_ v: CGFloat) -> JSON { .number((Double(v) * 100).rounded() / 100) }
        let rows: [JSON] = items.map { it in
            let b = d.doc.layer(it.id).flatMap { seen.visibleBounds(of: $0, in: d.doc) } ?? it.bounds, o = offsets[it.id] ?? .zero
            return ["layer": .string(d.doc.layer(it.id)?.name ?? ""), "moved": [round2(o.x), round2(o.y)], "box": [round2(b.minX), round2(b.minY), round2(b.width), round2(b.height)]]
        }
        return try DocOperations.result(d, ["layers": .array(rows)])
    }

    static func crop(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let before = d.doc.canvas
        if try a.bool("presets") || a.has("save_preset") || a.has("delete_preset") { return try cropPresets(a, d) }
        var ways = ["rect", "selection", "trim", "corners"].filter { a.has($0) } + (try a.bool("reveal_all") ? ["reveal_all"] : [])
        let shape = ["ratio", "size", "resolution", "preset", "angle", "straighten"].filter { a.has($0) }
        if ways.isEmpty, !shape.isEmpty { ways = ["canvas"] }
        guard ways.count == 1 else {
            throw AgentError.badArgument(ways.isEmpty ? "Say how to crop: rect x,y,w,h, a selection, corners, ratio, size, preset, angle, straighten, trim or reveal_all." : "Give one of \(ways.joined(separator: ", ")).")
        }
        if ["trim", "reveal_all"].contains(ways[0]), let extra = (shape + ["swap", "delete_pixels", "fill"].filter { a.has($0) }).first {
            throw AgentError.badArgument("“\(extra)” doesn't go with \(ways[0]).")
        }
        if ways[0] == "corners", let extra = ["ratio", "angle", "straighten", "delete_pixels", "fill"].first(where: { a.has($0) }) {
            throw AgentError.badArgument("“\(extra)” doesn't go with corners.")
        }
        var o: [String: JSON] = [:]
        switch ways[0] {
        case "corners":
            let n = try DocPixelsTools.numbers(a, "corners", count: 8)
            guard let quad = PerspectiveCrop.ordered((0..<4).map { CGPoint(x: n[$0 * 2], y: n[$0 * 2 + 1]) }) else {
                throw AgentError.badArgument(PerspectiveCrop.Failure.shape.localizedDescription)
            }
            let spec = try cropSpec(a, canvas: before)
            guard spec.isEmpty || spec.mode == .size else { throw AgentError.badArgument("That preset is a ratio; corners takes a size, a resolution or a size preset.") }
            let c = PerspectiveCrop(quad, spec: spec.isEmpty ? CropSpec(.size) : spec), natural = PerspectiveCrop.naturalSize(quad), out = c.output(ppi: before.ppi)
            guard max(natural.width, natural.height) <= 30000, out.width <= 30000, out.height <= 30000 else { throw AgentError.badArgument("That would be \(out.width) × \(out.height) px; the most is 30000 a side.") }
            let r: PerspectiveCrop.Result
            do { r = try c.apply(to: d.doc, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument("Couldn't crop: \(error.localizedDescription)") }
            d.doc = r.doc
            o["corners"] = .array(quad.map { .array([.number(DocOperations.r2(Double($0.x)).number ?? 0), .number(DocOperations.r2(Double($0.y)).number ?? 0)]) })
            if !r.rasterized.isEmpty { o["rasterizedLayers"] = .array(r.rasterized.map { .string($0.uuidString) }) }
        case "rect", "selection", "canvas":
            let spec = try cropSpec(a, canvas: before), fill = try cropFill(a)
            if fill != .generativeExpand, let k = ["prompt", "engine", "count"].first(where: a.has) { throw AgentError.badArgument("“\(k)” goes with fill generative-expand.") }
            guard !(a.has("angle") && a.has("straighten")) else { throw AgentError.badArgument("Give angle or straighten, not both.") }
            var angle = try a.optDouble("angle") ?? 0
            try Operations.checkRange("angle", angle, -180...180)
            if a.has("straighten") {
                let n = try DocPixelsTools.numbers(a, "straighten", count: 4)
                guard let x = CropBoxGeometry.straightenAngle(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3])) else {
                    throw AgentError.badArgument("“straighten” needs two different points.")
                }
                angle = x
            }
            var rect: CGRect
            switch ways[0] {
            case "rect":
                let n = try DocPixelsTools.numbers(a, "rect", count: 4)
                rect = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
            case "selection":
                let sel = try await SelectionSpec.make(try a.strings("selection"), in: d)
                rect = DocumentSelection.bounds(sel.mask, canvas: d.doc.size, rasters: DocumentSelection.rasters(d.package))?.integral ?? .null
            default:
                // as the tool does it: the box stays on the picture as it turns, unless the corners get filled
                rect = CropBoxGeometry.turned(CropBoxGeometry.start(spec, canvas: before), to: angle, canvas: d.doc.canvasRect,
                                           keepSize: fill.fills).uprightRect
            }
            guard rect.width >= 1, rect.height >= 1, rect.width <= 30000, rect.height <= 30000 else { throw AgentError.badArgument("The crop is 1…30000 px a side, got \(Int(max(0, rect.width))) × \(Int(max(0, rect.height))).") }
            guard angle != 0 || rect.intersects(d.doc.canvasRect) else { throw AgentError.badArgument("That's off the canvas (\(before.width) × \(before.height) px): nothing would be left.") }
            if ways[0] != "canvas", let k = spec.aspect(ppi: before.ppi) { rect = CropBoxGeometry.largest(aspect: k, in: rect) }
            let out = spec.output(boxWidth: rect.width, boxHeight: rect.height, ppi: before.ppi)
            guard out.width <= 30000, out.height <= 30000 else { throw AgentError.badArgument("That would be \(out.width) × \(out.height) px; the most is 30000 a side.") }
            let made = fill == .generativeExpand ? try DocGenerativeTools.request(a) : nil
            let c = CropCommit(rect: rect, angle: angle, spec: spec, deletePixels: try a.bool("delete_pixels"), fill: fill, generative: made,
                               background: try a.optString("color").map { try DocOperations.color($0) } ?? .white)
            let r: CropCommit.Result
            do { r = c.isSlow ? try await c.apply(to: d.doc, renderer: DocumentRenderer(package: d.package)) : c.geometry(d.doc, renderer: DocumentRenderer(package: d.package)) } catch {
                throw AgentError.badArgument("Couldn't crop: \(error.localizedDescription)")
            }
            d.doc = r.doc
            o["cropped"] = DocOperations.rect(rect)
            if angle != 0 { o["angle"] = DocOperations.r2(angle) }
            if c.deletePixels { o["trimmedLayers"] = .array(r.trimmed.map { .string($0.uuidString) }) }
            if fill.fills { o["fillLayer"] = r.fillLayer.map { .string($0.uuidString) } ?? .null }
            if let made, r.fillLayer != nil { o["sentTo"] = GenerativeEngines.destination(made.engine).map { .string($0) } ?? .null }
        case "trim":
            let t = try a.string("trim").lowercased()
            guard let basis: TrimBasis = ["transparent": .transparent, "color": .topLeftColor, "colour": .topLeftColor, "top-left": .topLeftColor, "bottom-right": .bottomRightColor][t] else { throw AgentError.badArgument("“trim” is transparent, color or bottom-right.") }
            var sides: TrimSides = a.has("trim_sides") ? [] : .all
            for s in try a.strings("trim_sides").flatMap({ $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }) {
                guard let v: TrimSides = ["top": .top, "bottom": .bottom, "left": .left, "right": .right][s] else { throw AgentError.badArgument("“trim_sides” is top, bottom, left and right.") }
                sides.insert(v)
            }
            guard let r = DocumentOps.trimRect(d.doc, renderer: DocumentRenderer(package: d.package), basis: basis, sides: sides) else {
                return try DocOperations.result(d, ["changed": false, "note": .string(basis == .transparent ? "No empty edges to trim: the picture reaches every side, or there's nothing on the canvas." : "No edges the colour of the \(basis == .topLeftColor ? "top-left" : "bottom-right") pixel to trim.")])
            }
            o["cropped"] = DocOperations.rect(r)
            d.doc = DocumentOps.crop(d.doc, to: r)
        default:
            guard let remap = DocumentOps.revealAllRemap(d.doc) else { return try DocOperations.result(d, ["changed": false, "note": "Every layer is inside the canvas already."]) }
            d.doc = remap.apply(to: d.doc)
            try DocumentLayerOps.extendBackground(in: &d.doc, after: remap, color: try a.optString("color").map { try DocOperations.color($0) } ?? .white, renderer: DocumentRenderer(package: d.package))
        }
        try DocOperations.save(d)
        o["before"] = DocOperations.canvasJSON(before)
        return try DocOperations.result(d, o)
    }

    /// The options bar's preset and fields: ratio, size + resolution, or a preset, then ⇄.
    private static func cropSpec(_ a: Arguments, canvas: DocCanvas) throws -> CropSpec {
        let given = ["ratio", "size", "preset"].filter { a.has($0) }
        guard given.count <= 1 else { throw AgentError.badArgument("Give one of \(given.joined(separator: ", ")).") }
        var spec = CropSpec()
        func sides(_ k: String, _ t: String, by: Set<Character>) throws -> [String] {
            let p = t.lowercased().replacingOccurrences(of: "×", with: "x").split(omittingEmptySubsequences: false) { by.contains($0) }.map(String.init)
            guard p.count == 2 else { throw AgentError.badArgument(k == "ratio" ? "“ratio” is w:h, such as 16:9." : "“size” is WxH, such as 1200x800 or 8.5x11in.") }
            return p
        }
        if let t = try a.optString("ratio") {
            let p = try sides("ratio", t, by: [":", "x", "/"])
            guard let w = CropLength.parse(p[0]), let h = CropLength.parse(p[1]), w.unit == .px, h.unit == .px, (0.001...1000).contains(w.value / h.value) else {
                throw AgentError.badArgument("“ratio” is w:h, such as 16:9, got “\(t)”.")
            }
            spec = CropSpec(.ratio, width: w, height: h)
        } else if let t = try a.optString("size") {
            let p = try sides("size", t, by: ["x"]).map { $0.trimmingCharacters(in: .whitespaces) }
            let h = p[1].isEmpty ? nil : CropLength.parse(p[1])
            // "8.5x11in": the unit at the end is for both
            let w = p[0].isEmpty ? nil : CropLength.parse(p[0], unit: h?.unit ?? .px)
            guard w != nil || h != nil, p[0].isEmpty || w != nil, p[1].isEmpty || h != nil else {
                throw AgentError.badArgument("“size” is WxH, such as 1200x800 or 8.5x11in, got “\(t)”.")
            }
            spec = CropSpec(.size, width: w, height: h)
        } else if let t = try a.optString("preset") {
            guard let p = CropPreset.named(t, canvas: canvas, saved: CropPresetLibrary.shared.saved) else {
                throw AgentError.badArgument("There's no crop preset “\(t)”. presets=true lists them.")
            }
            spec = p.spec
        }
        if let r = try a.optDouble("resolution") {
            try Operations.checkRange("resolution", r, 1...30000)
            guard spec.mode == .size || spec.isEmpty else { throw AgentError.badArgument("“resolution” goes with size, not with a ratio.") }
            spec.mode = .size; spec.resolution = r
        }
        if try a.bool("swap") {
            guard spec.width != nil || spec.height != nil else { throw AgentError.badArgument("“swap” needs a ratio, size or preset.") }
            spec = spec.swapped
        }
        return spec
    }

    private static func cropFill(_ a: Arguments) throws -> CropFill {
        guard let t = try a.optString("fill") else { return .background }
        guard let f = CropFill(rawValue: t.lowercased()) else { throw AgentError.badArgument("“fill” is background, content-aware or generative-expand.") }
        return f
    }

    private static func cropPresets(_ a: Arguments, _ d: DocOperations.Doc) throws -> ToolOutput {
        let lib = CropPresetLibrary.shared
        if let n = try a.optString("save_preset")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !n.isEmpty else { throw AgentError.badArgument("The preset needs a name.") }
            let s = try cropSpec(a, canvas: d.doc.canvas)
            guard !s.isEmpty else { throw AgentError.badArgument("Give the ratio, or the size (and resolution), to save.") }
            try lib.add(CropPreset(n, s))
        } else if let n = try a.optString("delete_preset") {
            guard lib.saved.contains(where: { $0.name == n }) else { throw AgentError.badArgument("There's no saved crop preset “\(n)”.") }
            try lib.remove(n)
        }
        func list(_ p: [CropPreset]) -> JSON {
            .array(p.map { p in
                var o: [String: JSON] = ["name": .string(p.name), "kind": .string(p.spec.mode.rawValue)]
                if let w = p.spec.width { o["width"] = .string(p.spec.mode == .size ? w.text : w.numberText) }
                if let h = p.spec.height { o["height"] = .string(p.spec.mode == .size ? h.text : h.numberText) }
                if let r = p.spec.resolution { o["resolution"] = .number(r) }
                return .object(o)
            })
        }
        let c = d.doc.canvas
        return ToolOutput(.object([
            "builtIn": list([CropPreset("Original Ratio", CropPreset.original(c))] + CropPreset.ratios + [CropPreset("Front Image", CropPreset.frontImage(c))] + CropPreset.sizes),
            "saved": list(lib.saved),
        ]))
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
        if kind == .color, !d.doc.canvas.isRGB { throw AgentError.badArgument(NeedsColor(kind.label, in: d.doc.canvas.colorSpace).localizedDescription) }
        guard let l, let h = PSAutoLevels.histograms(of: d.doc, renderer: DocumentRenderer(package: d.package)) else { throw AgentError.badArgument("The document has no layers.") }
        let id = DocumentLayerOps.insertClippedAdjustment(.levels(PSAutoLevels.levels(kind, h, gray: d.doc.canvas.isGray)), kind: .levels, name: kind.label, active: l.id, in: &d.doc)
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
        let forLayout = ["preset", "columns", "column_width", "column_gutter", "rows", "row_height", "row_gutter", "margin", "center", "clear"]
        if action != "layout" { try refuse(a, forLayout, action) }
        if action != "layout", action != "from-shape" { try refuse(a, ["layers"], action) }
        switch action {
        case "list": try refuse(a, ["vertical", "horizontal"], "list")
        case "layout":
            try refuse(a, ["vertical", "horizontal"], action)
            let areas = a.has("layers") ? try boxes(a, in: d) : [d.doc.canvasRect]
            let was = d.doc.guides, layout = try guideLayout(a)
            layout.apply(to: &d.doc, over: areas)
            if d.doc.guides == was { throw AgentError.badArgument("The layout has no guides to add: give preset, columns, column_width, rows, row_height or margin (and see that they fit).") }
        case "from-shape":
            try refuse(a, ["vertical", "horizontal"], action)
            GuideLayout.add(GuideLayout.round(try boxes(a, in: d)), to: &d.doc)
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
        default: throw AgentError.badArgument("“action” is list, add, move, delete, clear, layout or from-shape.")
        }
        if action != "list" { try DocOperations.save(d) }
        func list(_ vertical: Bool) -> JSON { .array(d.doc.guides.filter { $0.vertical == vertical }.map { DocOperations.r2($0.position) }) }
        return ToolOutput(["doc": .string(d.url.path), "vertical": list(true), "horizontal": list(false), "canvas": DocOperations.canvasJSON(d.doc.canvas)])
    }

    /// What each of `layers` shows (an artboard: all of it), canvas px.
    private static func boxes(_ a: Arguments, in d: DocOperations.Doc) throws -> [CGRect] {
        let names = a.has("layers") ? try a.strings("layers") : []
        let layers = try names.isEmpty ? [d.doc.layers.last].compactMap { $0 } : names.map { try DocOperations.resolve(d.doc, $0) }
        let r = DocumentRenderer(package: d.package)
        return try layers.map { l in
            guard let b = l.artboardRect ?? (l.isBackground ? d.doc.canvasRect : r.visibleBounds(of: l, in: d.doc)) else { throw AgentError.badArgument("“\(l.name)” shows nothing to put guides round.") }
            return b
        }
    }

    private static func guideLayout(_ a: Arguments) throws -> GuideLayout {
        func px(_ k: String, over least: Double = 0) throws -> Double? {
            guard let v = try a.optDouble(k) else { return nil }
            guard v.isFinite, v >= least, v <= 300_000 else { throw AgentError.badArgument("“\(k)” is \(least == 0 ? "0" : "more than 0") to 300000 px.") }
            return v
        }
        func count(_ k: String) throws -> Int? {
            guard let n = try a.optInt(k) else { return nil }
            guard (1...1000).contains(n) else { throw AgentError.badArgument("“\(k)” is 1 to 1000.") }
            return n
        }
        func bands(_ n: String, _ size: String, _ gutter: String, _ was: GuideLayout.Bands?) throws -> GuideLayout.Bands? {
            guard a.has(n) || a.has(size) || a.has(gutter) else { return was }
            return GuideLayout.Bands(number: try count(n) ?? (a.has(size) ? nil : was?.number), size: try px(size, over: 0.01), gutter: try px(gutter) ?? was?.gutter)
        }
        var l = GuideLayout()
        if let p = try a.optString("preset") {
            guard let known = GuideLayout.preset(p) else { throw AgentError.badArgument("“preset” is \(GuideLayout.presets.map { $0.name.lowercased() }.joined(separator: ", ")).") }
            l = known
        }
        l.columns = try bands("columns", "column_width", "column_gutter", l.columns)
        l.rows = try bands("rows", "row_height", "row_gutter", nil)
        if let m = a.raw["margin"], !m.isNull {
            let v = try m.number.map { [$0] } ?? a.numbers(m, "margin")
            guard v.count == 1 || v.count == 4, v.allSatisfy({ $0.isFinite && abs($0) <= 300_000 }) else { throw AgentError.badArgument("“margin” is one number of px, or top,left,bottom,right.") }
            l.margin = v.count == 1 ? .init(top: v[0], left: v[0], bottom: v[0], right: v[0]) : .init(top: v[0], left: v[1], bottom: v[2], right: v[3])
        }
        l.centerColumns = try a.has("center") && a.bool("center")
        l.clears = try a.has("clear") && a.bool("clear")
        return l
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
            if let l = s.light { o["light"] = .array([l.r, l.g, l.b].map { .number(($0 * 1e5).rounded() / 1e5) }) }
            if let l = s.ink?.lab {
                o["lab"] = [DocOperations.r2(l.l), DocOperations.r2(l.a), DocOperations.r2(l.b)]
            } else if let i = s.ink {
                o["cmyk"] = .array(i.values.map { DocOperations.r2($0 * 100) })
                o["totalInk"] = DocOperations.r2(i.values.reduce(0, +) * 100)
            }
            if d.doc.canvas.isRGB { o["printable"] = .bool(InkProfile.working.holds(DocumentPixels.compositorColor(s.rgb, from: d.doc.canvas.colorSpace))) }
            if d.doc.canvas.isGray { o["k"] = .number(Double(DocumentPixels.inkPercent(number: s.r))) }
            o["opacity"] = DocOperations.r2(s.alpha)
            return .object(o)
        }
        return ToolOutput(["doc": .string(d.url.path), "colorSpace": .string(d.doc.canvas.colorSpace.rawValue), "samples": .array(rows)])
    }
}
