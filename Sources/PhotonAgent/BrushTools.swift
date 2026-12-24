import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import PhotonCore

/// Compose's brushes from the command line and MCP: the Brushes panel's presets, .abr files, Brush
/// Settings in words, and the Background and Magic Erasers.
///
///     photon-cli brushes
///     photon-cli brushes import ~/Desktop/leaves.abr
///     photon-cli brushes add "Dry Leaf" --from Spatter --settings "size=80, scatter=150, hue=20"
///     photon-cli brushes define "Logo" --image logo.png
///     photon-cli doc paint art.photon Paint stroke 10,10,400,300 --brush "Dry Leaf" --color "#224466"
///     photon-cli doc background-eraser art.photon Photo 20,20,400,30 --size 60 --tolerance 30
///     photon-cli doc magic-eraser art.photon Background 12,8
enum BrushTools {
    static let actions = ["list", "show", "add", "define", "rename", "move", "delete", "new-group", "import", "load", "export", "restore-defaults"]

    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let brushProp = prop("string", "A brush from the Brushes panel (its name, Group/Name or id; brushes lists them). size overrides its size, hardness and spacing theirs.")
    static let settingsProp = prop("string", "Brush Settings in words, on top of the brush, e.g. “roundness=40, size-jitter=50, scatter=120, wet-edges” (photon_brushes' `settings` lists them all).")

    static let all: [Tool] = [
        Tool(name: "photon_brushes", command: "brushes",
             summary: """
             Compose's Brushes panel (Window ▸ Brushes): brush presets in groups. list (default): the groups and their brushes; show: one brush with its settings; add: a new preset, from another one or a round tip, with settings; \
             define: a sampled tip out of a picture's dark parts, from an image file or from a document (with a selection, only that: Edit ▸ Define Brush Preset…); rename: a brush, or with only a group the group; move: to another group, before another brush if named; \
             delete: a brush, or with only a group the group and what's in it; new-group: an empty one; import: an .abr file's brushes after the others (versions 1, 2, 6 to 10), its loose ones in a group named after it; load: the same in place of all there are; \
             export: every brush, or a group's, or one, to an .abr (version 6.2); restore-defaults: Photon's own set, in place of all there are. Textures in an .abr go to the Patterns panel.
             """,
             properties: [
                "action": prop("string", "list (default), show, add, define, rename, move, delete, new-group, import, load, export or restore-defaults.", ["enum": .array(actions.map { .string($0) })]),
                "name": prop("string", "The brush (its name, any case, Group/Name, or its id from list); import, load, export: the .abr file."),
                "group": prop("string", "The group: where a brush goes or is; alone with rename and delete, the group itself; list and export: only this one."),
                "to": prop("string", "rename: the new name."), "before": prop("string", "move: the brush it goes in front of."),
                "from": prop("string", "add: start with this brush. Default a round tip."), "settings": prop("string", "add: Brush Settings in words: \(BrushWords.help)"),
                "brush": prop("string", "export: only this brush."),
                "no_size": prop("boolean", "add: picking it leaves the size alone (Capture Brush Size in Preset off)."),
                "color": prop("string", "add: #rrggbb it paints in (Include Color)."),
                "image": prop("string", "define: the picture file."), "doc": prop("string", "define: the document."),
                "selection": SelectionSpec.prop("define: only this part of the document."),
                "png": prop("string", "show: also draws a stroke of it to this .png."),
             ],
             required: [], positionals: ["action", "name"], aliases: ["file": "name", "colour": "color"], run: run),
        Tool(name: "photon_doc_background_eraser", command: "doc background-eraser",
             summary: """
             The Background Eraser: a stroke that makes the colour under the brush's centre transparent and leaves what is unlike it. On a pixel or image layer; a Background becomes “Layer 0” first, and nothing is lost (the pixels stay in the document). \
             points x1,y1,x2,y2,… in canvas px, strokes separated by ';'. sampling: continuous (the colour under the centre all along, default), once (where the stroke begins) or background (the background color). \
             limits: contiguous (joined to the centre, default), discontiguous (anywhere under the brush) or find-edges (joined, stopping sharply at edges).
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer, "points": prop(["array", "string"], "x1,y1,x2,y2,… canvas px.", ["items": ["type": "string"]]),
                "size": prop("number", "Brush diameter, px (default 40)."), "hardness": prop("number", "0–100 (default 100)."), "spacing": prop("number", "Dab spacing, % of the size (default 25)."),
                "tolerance": prop("number", "How unlike the sampled colour can be and still go, 1–100 % (default 50)."),
                "sampling": prop("string", "continuous, once or background.", ["enum": ["continuous", "once", "background"]]),
                "limits": prop("string", "contiguous, discontiguous or find-edges.", ["enum": ["contiguous", "discontiguous", "find-edges"]]),
                "protect": prop("string", "#rrggbb: colours like it stay (Protect Foreground Color)."),
                "background": prop("string", "#rrggbb: what sampling background erases (default white)."),
                "pressure": prop("string", "Pen pressure for the size, 0–1 per point, or start,end for a ramp."),
                "selection": SelectionSpec.prop("Only inside this area."),
             ], required: ["doc", "layer", "points"], positionals: ["doc", "layer", "points"], aliases: [:], run: backgroundEraser),
        Tool(name: "photon_doc_magic_eraser", command: "doc magic-eraser",
             summary: """
             The Magic Eraser: makes the pixels like the one at x,y (canvas px) transparent, on a pixel or image layer. A Background becomes “Layer 0” first; a layer whose transparent pixels are locked gets the background color instead. Nothing is lost: the pixels stay in the document.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer, "at": prop("string", "x,y in canvas px."),
                "tolerance": prop("number", "0–255 (default 32)."), "everywhere": prop("boolean", "Similar pixels anywhere, not only joined to the one clicked (Contiguous off)."),
                "no_antialias": prop("boolean", "A hard edge."), "sample_all": prop("boolean", "Look at the merged picture (Sample All Layers); still erases this layer."),
                "opacity": prop("number", "0–1 (or %), default 1."), "background": prop("string", "#rrggbb (default white), for a layer with locked transparent pixels."),
                "selection": SelectionSpec.prop("Only inside this area."),
             ], required: ["doc", "layer", "at"], positionals: ["doc", "layer", "at"], aliases: [:], run: magicEraser),
    ]

    // MARK: The library

    @Sendable static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.optString("action")?.lowercased() ?? "list", library = BrushLibrary.shared
        let name = try trimmed(a, "name"), group = try trimmed(a, "group")
        func need(_ v: String?, _ what: String) throws -> String {
            guard let v else { throw AgentError.badArgument("\(action) needs \(what).") }
            return v
        }
        func file(_ what: String) throws -> URL { Operations.path(try need(name, what)) }
        switch action {
        case "list":
            let x = library.sheet, only = try group.map { try find(group: $0, x).id }
            var o: [String: JSON] = ["groups": .array(x.groups.filter { only == nil || $0.id == only }.map { ["name": .string($0.name), "brushes": .array($0.brushes.map(line))] })]
            if only == nil { o["ungrouped"] = .array(x.loose.map(line)); o["recent"] = .array(library.recent.map { .string($0.name) }) }
            return ToolOutput(.object(o))
        case "show":
            let p = try find(brush: need(name, "the brush"), in: group, library.sheet)
            var o: [String: JSON] = ["brush": line(p), "settings": .string(BrushWords.describe(p.brush))]
            if let png = try trimmed(a, "png") {
                let url = Operations.path(png)
                guard let cg = p.brush.strokePicture(width: 600, height: 160), let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
                    throw AgentError.badArgument("Couldn't draw “\(p.name)” to \(url.path).")
                }
                CGImageDestinationAddImage(d, cg, nil)
                guard CGImageDestinationFinalize(d) else { throw AgentError.badArgument("Couldn't write \(url.path).") }
                o["file"] = .string(url.path)
            }
            return ToolOutput(.object(o))
        case "add":
            let n = try need(name, "a name"), x = library.sheet
            let from = try trimmed(a, "from").map { try find(brush: $0, in: nil, x) }
            var p = BrushPreset(n, from?.brush ?? BrushSettings())
            p.color = try a.optString("color").map(DocOperations.color)
            p.keepsSize = !(try a.bool("no_size"))
            if let w = try a.optString("settings") { try BrushWords.apply(w, to: &p.brush) }
            return try add(p, group)
        case "define":
            let n = try need(name, "a name")
            let (picture, note) = try await picture(a)
            guard let p = BrushPreset.define(n, from: picture) else { throw AgentError.badArgument("Nothing there is dark enough to paint with: a brush is made of a picture's dark parts.") }
            return try add(p, group, note.map { ["note": .string($0)] } ?? [:])
        case "new-group":
            let n = try need(group ?? name, "a name")
            try library.change { x in
                if x.groups.contains(where: { same($0.name, n) }) { throw AgentError.badArgument("There's already a group “\(n)”.") }
                x.groups.append(BrushGroup(n))
            }
            return result(["group": .string(n)])
        case "rename":
            let to = try need(try trimmed(a, "to"), "“to”: the new name")
            let was = try library.change { x in let i = try item(name, group, x); x.rename(i.id, to: to); return i.name }
            return result(["renamed": .string(was), "to": .string(to)])
        case "delete":
            let was = try library.change { x in let i = try item(name, group, x); x.remove(i.id); return i.name }
            return result(["deleted": .string(was)])
        case "move":
            let n = try need(name, "the brush"), before = try trimmed(a, "before")
            try library.change { x in
                let p = try find(brush: n, in: nil, x)
                if let before { x.move(p.id, before: try find(brush: before, in: group, x).id) } else { x.move(p.id, before: try group.map { try find(orMake: $0, &x) }) }
            }
            return result(["moved": .string(n)])
        case "restore-defaults":
            try library.change { $0 = .standard }
            return result([:])
        case "import", "load":
            let url = try file("the .abr file")
            guard FileManager.default.fileExists(atPath: url.path) else { throw AgentError.notFound("No file at \(url.path).") }
            let c = try library.importFile(url, replacing: action == "load")
            var o: [String: JSON] = ["imported": .number(Double(c.sheet.all.count)), "version": .number(Double(c.version)), "patterns": .number(Double(c.patterns.count)), "file": .string(url.path)]
            if let s = c.summary { o["note"] = .string(s) }
            return result(o)
        case "export":
            let url = try file("the .abr file to write"), x = library.sheet
            guard url.pathExtension.lowercased() == "abr" else { throw AgentError.badArgument("Name the file .abr.") }
            var s = try group.map { BrushSheet(groups: [try find(group: $0, x)]) } ?? x
            if let one = try trimmed(a, "brush") { s = BrushSheet(loose: [try find(brush: one, in: group, x)]) }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try BrushFile.write(s, to: url)
            return ToolOutput(["exported": .number(Double(s.all.count)), "file": .string(url.path)])
        default: throw AgentError.badArgument("action is \(actions.dropLast().joined(separator: ", ")) or \(actions.last!), not “\(action)”.")
        }
    }

    private static func add(_ p: BrushPreset, _ group: String?, _ more: [String: JSON] = [:]) throws -> ToolOutput {
        try BrushLibrary.shared.change { x in x.add(p, to: try group.map { try find(orMake: $0, &x) }) }
        return result(["added": line(p)].merging(more) { a, _ in a })
    }

    /// What define is made from: an image file, or a document (its selection's bounds).
    private static func picture(_ a: Arguments) async throws -> (CGImage, String?) {
        if let i = try trimmed(a, "image") {
            let url = Operations.path(i)
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let cg = CGImageSourceCreateImageAtIndex(s, 0, nil) else { throw AgentError.notFound("No picture at \(url.path).") }
            return (cg, nil)
        }
        guard a.has("doc") else { throw AgentError.badArgument("define needs an image file, or a doc.") }
        let d = try DocOperations.open(a), r = DocumentRenderer(package: d.package), c = d.doc.canvas
        let canvas = CGRect(x: 0, y: 0, width: c.width, height: c.height)
        var img = r.render(d.doc, scale: 1).cropped(to: canvas), box = canvas
        if let sel = try await SelectionSpec.from(a, in: d)?.mask {
            let loader = DocumentSelection.rasters(d.package)
            guard let b = DocumentSelection.bounds(sel, canvas: d.doc.size, rasters: loader)?.integral.intersection(canvas), !b.isEmpty else { throw AgentError.badArgument("The selection is empty.") }
            box = CGRect(x: b.minX, y: canvas.height - b.maxY, width: b.width, height: b.height)
            // outside the selection there is no paint
            let m = DocumentSelection.image(sel, width: c.width, height: c.height, rasters: loader)
            img = img.composited(over: CIImage(color: .white).cropped(to: canvas))
                .applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": CIImage(color: .white).cropped(to: canvas), "inputMaskImage": m])
        }
        guard let cg = r.cgImage(img.cropped(to: box), colorSpace: .sRGB) else { throw AgentError.badArgument("Couldn't read the document's picture.") }
        return (cg, max(box.width, box.height) > CGFloat(BrushTipImage.maxSide) ? "Made smaller: a tip is at most \(BrushTipImage.maxSide) px." : nil)
    }

    // MARK: Painting with one

    /// The properties of a tool that paints with a brush.
    static let strokeProps: [String: JSON] = [
        "brush": brushProp, "brush_settings": settingsProp,
        "pressure": prop("string", "With a brush: pen pressure 0–1, one value, start,end for a ramp, or one per point."),
        "tilt_x": prop("string", "Pen tilt left to right, −100…100 %: one value, start,end for a ramp, or one per point (for brush controls by tilt)."),
        "tilt_y": prop("string", "Pen tilt up to down, the same way."),
        "rotation": prop("string", "Pen rotation in degrees, the same way."),
        "wheel": prop("string", "Stylus wheel, 0–100 %, the same way."),
        "seed": prop("number", "A whole number: the same jitter every time (default: another one each stroke)."),
    ]

    /// A stroke's brush out of `brush`, `brush_settings`, `size`, `hardness` and `spacing`; nil when it's a tool's
    /// plain round one, asked for as ever.
    static func held(_ a: Arguments, size def: Double) throws -> BrushSettings? {
        guard a.has("brush") || a.has("brush_settings") else {
            if let k = ["tilt_x", "tilt_y", "rotation", "wheel", "seed"].first(where: { a.has($0) }) { throw AgentError.badArgument("“\(k)” goes with a brush or brush_settings.") }
            return nil
        }
        var s = BrushSettings(tip: BrushTip(diameter: def, spacing: 0.1))
        if let n = try trimmed(a, "brush") { s = try find(brush: n, in: nil, BrushLibrary.shared.sheet).brush }
        if let size = try a.optDouble("size") { try Operations.checkRange("size", size, 1...5000); s = s.sized(size) }
        if let h = try a.optDouble("hardness") { s.tip.hardness = min(max(h > 1 ? h / 100 : h, 0), 1) }
        if let g = try a.optDouble("spacing") { s.tip.spacing = min(max(g > 10 ? g / 100 : g, 0.01), 10) }
        if let w = try a.optString("brush_settings") { try BrushWords.apply(w, to: &s) }
        return s
    }

    /// What tools leave out of it, as the app does. nil: a round one is left, which strokes draw by themselves.
    enum Use { case brush, pencil, tone, wet }
    static func mark(_ s: BrushSettings?, _ use: Use, _ a: Arguments, background: RGB = .white, in d: DocOperations.Doc) throws -> BrushMark? {
        guard var s, !s.isPlain else { return nil }
        if use == .pencil { s.tip.hardness = 1; s.wetEdges = false; s.buildUp = false; s.noise = false }
        if use == .tone || use == .wet { s.color = nil }
        if use == .wet { s.wetEdges = false; s.texture = nil; s.dual = nil; s.buildUp = false }
        let kept = d.package.embed(s), back = s.color == nil ? nil : background
        guard let n = try a.optDouble("seed") else { return BrushMark(kept, background: back) }
        try Operations.checkRange("seed", n, 1...4_000_000_000)
        return BrushMark(kept, seed: UInt32(n), background: back)
    }

    /// What the pen did at `n` points, from tilt_x, tilt_y, rotation, wheel (and `pressure` where a stroke has nowhere else for it).
    static func pen(_ a: Arguments, points n: Int, pressure: Bool = false) throws -> PenTrack? {
        func values(_ k: String, _ r: ClosedRange<Double>, _ unit: Double) throws -> [Double]? {
            guard let s = try trimmed(a, k) else { return nil }
            var v = try DocOperations.numberList(s, k)
            if v.count == 1 { v = Array(repeating: v[0], count: n) } else if v.count == 2, n != 2 {
                let (p, q) = (v[0], v[1])
                v = (0..<n).map { p + (q - p) * Double($0) / Double(max(n - 1, 1)) }
            }
            guard v.count == n else { throw AgentError.badArgument("“\(k)” is one value, start,end for a ramp, or one per point (\(n)).") }
            for x in v { try Operations.checkRange(k, x, r) }
            return v.map { $0 / unit }
        }
        let t = PenTrack(pressure: pressure ? try values("pressure", 0...1, 1) : nil, tiltX: try values("tilt_x", -100...100, 100), tiltY: try values("tilt_y", -100...100, 100),
                         rotation: try values("rotation", -360...360, 1), wheel: try values("wheel", 0...100, 100))
        return t.isEmpty ? nil : t
    }

    /// Puts it in a stroke.
    static func dress(_ s: inout BrushStroke, _ mark: BrushMark?, _ pen: PenTrack?) { if let mark { s.brush = mark; s.pen = pen } }

    // MARK: Erasers

    private static func strokes(_ a: Arguments, _ k: String) throws -> [[CGPoint]] {
        let all: [[CGPoint]] = try a.strings(k).joined(separator: ",").split(separator: ";").map { part in
            let n = try DocOperations.numberList(String(part).trimmingCharacters(in: CharacterSet(charactersIn: ", ")), k)
            guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("\(k): x1,y1,x2,y2,… in canvas px (strokes separated by ';').") }
            return stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        }
        guard !all.isEmpty else { throw AgentError.badArgument("\(k): x1,y1,x2,y2,… in canvas px.") }
        return all
    }

    private static func num(_ a: Arguments, _ k: String, _ def: Double, _ r: ClosedRange<Double>) throws -> Double {
        let v = try a.optDouble(k) ?? def
        try Operations.checkRange(k, v, r)
        return v
    }

    @Sendable static func backgroundEraser(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer")), size = try num(a, "size", 40, 1...5000)
        var o = BackgroundEraser.Options()
        o.hardness = try num(a, "hardness", 100, 0...100)
        o.tolerance = try num(a, "tolerance", 50, 1...100)
        switch try a.optString("sampling")?.lowercased() ?? "continuous" {
        case "continuous": o.sampling = .continuous
        case "once": o.sampling = .once
        case "background", "background-swatch": o.sampling = .backgroundSwatch
        case let s: throw AgentError.badArgument("sampling is continuous, once or background, not “\(s)”.")
        }
        switch try a.optString("limits")?.lowercased() ?? "contiguous" {
        case "contiguous": o.limits = .contiguous
        case "discontiguous": o.limits = .discontiguous
        case "find-edges", "findedges", "find edges": o.limits = .findEdges
        case let s: throw AgentError.badArgument("limits is contiguous, discontiguous or find-edges, not “\(s)”.")
        }
        if let c = try a.optString("protect") { o.protectForeground = true; o.foreground = try DocOperations.color(c) }
        o.background = try a.optString("background").map(DocOperations.color) ?? .white
        let sel = try await SelectionSpec.from(a, in: d)?.mask, r = DocumentRenderer(package: d.package), was = l.isBackground
        var hit = 0
        for pts in try strokes(a, "points") {
            var pressures: [Double]?
            if let ps = try a.optString("pressure") {
                var v = try DocOperations.numberList(ps, "pressure")
                if v.count == 2, pts.count != 2 { let (p, q) = (v[0], v[1]); v = pts.indices.map { p + (q - p) * Double($0) / Double(max(pts.count - 1, 1)) } }
                guard v.count == pts.count, v.allSatisfy({ (0...1).contains($0) }) else { throw AgentError.badArgument("pressure is 0–1 per point (\(pts.count) values) or start,end for a ramp.") }
                pressures = v
            }
            let s = BackgroundEraser.Stroke(points: pts, radius: size / 2, pressures: pressures, spacing: try num(a, "spacing", 25, 1...1000) / 100)
            do { if try DocumentErasers.backgroundErase(s, options: o, layer: l.id, selection: sel, in: &d.doc, renderer: r, package: d.package) { hit += 1 } }
            catch let e as DocumentErasers.Refusal { throw AgentError.badArgument(e.localizedDescription) }
        }
        return try erased(hit, was, l.id, d, "No stroke found anything to erase: it is off the layer, or over transparent pixels.")
    }

    @Sendable static func magicEraser(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer")), n = try DocOperations.numberList(try a.strings("at").joined(separator: ","), "at")
        guard n.count == 2 else { throw AgentError.badArgument("at: x,y in canvas px.") }
        var opacity = try a.optDouble("opacity") ?? 1
        if opacity > 1 { opacity /= 100 }
        try Operations.checkRange("opacity", opacity, 0.01...1)
        let o = PaintBucket.Options(tolerance: Int(try num(a, "tolerance", 32, 0...255)), contiguous: !(try a.bool("everywhere")), antiAlias: !(try a.bool("no_antialias")),
                                    sampleAll: try a.bool("sample_all"))
        let was = l.isBackground, sel = try await SelectionSpec.from(a, in: d)?.mask, hit: Bool
        do {
            hit = try DocumentErasers.magicErase(at: CGPoint(x: n[0], y: n[1]), options: o, opacity: opacity, layer: l.id, background: try a.optString("background").map(DocOperations.color) ?? .white,
                                                 selection: sel, in: &d.doc, renderer: DocumentRenderer(package: d.package), package: d.package)
        } catch let e as DocumentErasers.Refusal { throw AgentError.badArgument(e.localizedDescription) }
        return try erased(hit ? 1 : 0, was, l.id, d, "\(n[0]),\(n[1]) is off the canvas, or outside the selection.")
    }

    private static func erased(_ hits: Int, _ wasBackground: Bool, _ id: UUID, _ d: DocOperations.Doc, _ nothing: String) throws -> ToolOutput {
        guard hits > 0 else { throw AgentError.badArgument(nothing) }
        try DocOperations.save(d)
        var o: [String: JSON] = ["erased": .number(Double(hits))]
        if wasBackground, let l = d.doc.layer(id) { o["note"] = .string("The Background is an ordinary layer now, “\(l.name)”: it has to be to be transparent.") }
        return try DocOperations.result(d, o, layer: id)
    }

    // MARK: Finding

    private static func trimmed(_ a: Arguments, _ k: String) throws -> String? {
        let s = try a.optString(k)?.trimmingCharacters(in: .whitespaces)
        return s?.isEmpty == false ? s : nil
    }
    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    private static func find(group n: String, _ x: BrushSheet) throws -> BrushGroup {
        if let g = x.groups.first(where: { $0.id.uuidString == n }) ?? x.groups.first(where: { same($0.name, n) }) { return g }
        throw AgentError.notFound("No group “\(n)”. There are: \(x.groups.map(\.name).joined(separator: ", ")).")
    }
    private static func find(orMake n: String, _ x: inout BrushSheet) throws -> UUID {
        if let g = try? find(group: n, x) { return g.id }
        let g = BrushGroup(n)
        x.groups.append(g)
        return g.id
    }

    static func find(brush n: String, in group: String?, _ x: BrushSheet) throws -> BrushPreset {
        let all = try group.map { try find(group: $0, x).brushes } ?? x.all
        if let p = all.first(where: { $0.id.uuidString == n }) { return p }
        let hits = all.filter { same($0.name, n) }
        if hits.count == 1 { return hits[0] }
        if hits.isEmpty {
            if group == nil, let p = x.named(n) { return p }
            throw AgentError.notFound("No brush “\(n)”\(group.map { " in “\($0)”" } ?? ""). There are: \(all.map(\.name).joined(separator: ", ")).")
        }
        throw AgentError.badArgument("\(hits.count) brushes are called “\(n)”: name the group, or use the id from list (\(hits.map(\.id.uuidString).joined(separator: ", "))).")
    }

    private static func item(_ name: String?, _ group: String?, _ x: BrushSheet) throws -> (id: UUID, name: String) {
        if let name { let p = try find(brush: name, in: group, x); return (p.id, p.name) }
        guard let group else { throw AgentError.badArgument("Name the brush, or the group.") }
        let g = try find(group: group, x)
        return (g.id, g.name)
    }

    // MARK: Answers

    private static func line(_ p: BrushPreset) -> JSON {
        var o: [String: JSON] = ["name": .string(p.name), "size": .number(p.brush.tip.diameter.rounded()), "id": .string(p.id.uuidString), "tip": .string(p.brush.tip.sample == nil ? "round" : "sampled")]
        let on = BrushWords.sections(p.brush)
        if !on.isEmpty { o["uses"] = .array(on.map { .string($0) }) }
        if let c = p.color { o["color"] = .string(DocOperations.hex(c)) }
        return .object(o)
    }

    private static func result(_ o: [String: JSON]) -> ToolOutput {
        let x = BrushLibrary.shared.sheet
        return ToolOutput(.object(o.merging(["groups": .array(x.groups.map { ["name": .string($0.name), "count": .number(Double($0.brushes.count))] }),
                                             "ungrouped": .number(Double(x.loose.count))]) { y, _ in y }))
    }
}

/// Brush Settings as `key=value` words, in Photoshop's units (percent, degrees, px).
enum BrushWords {
    /// key, what it is, how it is read and set.
    private struct Word {
        let key: String, range: ClosedRange<Double>
        let get: (BrushSettings) -> Double?, set: (inout BrushSettings, Double) -> Void
        init(_ key: String, _ range: ClosedRange<Double>, _ get: @escaping (BrushSettings) -> Double?, _ set: @escaping (inout BrushSettings, Double) -> Void) {
            self.key = key; self.range = range; self.get = get; self.set = set
        }
    }

    private static func shape(_ s: inout BrushSettings, _ f: (inout ShapeDynamics) -> Void) { var x = s.shape ?? { var n = ShapeDynamics(); n.size = BrushDynamic(); return n }(); f(&x); s.shape = x }
    private static func scatter(_ s: inout BrushSettings, _ f: (inout BrushScatter) -> Void) { var x = s.scatter ?? BrushScatter(); f(&x); s.scatter = x }
    private static func texture(_ s: inout BrushSettings, _ f: (inout BrushTexture) -> Void) { var x = s.texture ?? BrushTexture(PatternFill(.noise)); f(&x); s.texture = x }
    private static func dual(_ s: inout BrushSettings, _ f: (inout DualBrush) -> Void) { var x = s.dual ?? DualBrush(BrushTip(diameter: s.tip.diameter, sample: BuiltInBrushTip.grit.image.id)); f(&x); s.dual = x }
    private static func color(_ s: inout BrushSettings, _ f: (inout ColorDynamics) -> Void) { var x = s.color ?? ColorDynamics(); f(&x); s.color = x }
    private static func transfer(_ s: inout BrushSettings, _ f: (inout BrushTransfer) -> Void) { var x = s.transfer ?? BrushTransfer(); f(&x); s.transfer = x }
    private static func pose(_ s: inout BrushSettings, _ f: (inout BrushPose) -> Void) { var x = s.pose ?? BrushPose(); f(&x); s.pose = x }

    private static let numbers: [Word] = [
        Word("size", 1...5000, { $0.tip.diameter }) { s, v in s = s.sized(v) },
        Word("hardness", 0...100, { $0.tip.sample == nil ? $0.tip.hardness * 100 : nil }) { $0.tip.hardness = $1 / 100 },
        Word("angle", -360...360, { $0.tip.angle }) { $0.tip.angle = $1 },
        Word("roundness", 1...100, { $0.tip.roundness * 100 }) { $0.tip.roundness = $1 / 100 },
        Word("spacing", 1...1000, { $0.tip.spacing.map { $0 * 100 } }) { $0.tip.spacing = $1 / 100 },
        Word("size-jitter", 0...100, { $0.shape.map { $0.size.jitter * 100 } }) { s, v in shape(&s) { $0.size.jitter = v / 100 } },
        Word("min-size", 0...100, { $0.shape.map { $0.size.minimum * 100 } }) { s, v in shape(&s) { $0.size.minimum = v / 100 } },
        Word("tilt-scale", 0...200, { $0.shape?.size.control == .penTilt ? $0.shape.map { $0.tiltScale * 100 } : nil }) { s, v in shape(&s) { $0.tiltScale = v / 100 } },
        Word("angle-jitter", 0...100, { $0.shape.map { $0.angle.jitter * 100 } }) { s, v in shape(&s) { $0.angle.jitter = v / 100 } },
        Word("roundness-jitter", 0...100, { $0.shape.map { $0.roundness.jitter * 100 } }) { s, v in shape(&s) { $0.roundness.jitter = v / 100 } },
        Word("min-roundness", 0...100, { $0.shape.map { $0.roundness.minimum * 100 } }) { s, v in shape(&s) { $0.roundness.minimum = v / 100 } },
        Word("scatter", 0...1000, { $0.scatter.map { $0.scatter.jitter * 100 } }) { s, v in scatter(&s) { $0.scatter.jitter = v / 100 } },
        Word("count", 1...16, { $0.scatter.map { Double($0.count) } }) { s, v in scatter(&s) { $0.count = Int(v) } },
        Word("count-jitter", 0...100, { $0.scatter.map { $0.countJitter.jitter * 100 } }) { s, v in scatter(&s) { $0.countJitter.jitter = v / 100 } },
        Word("texture-scale", 1...1000, { $0.texture.map { $0.pattern.scale } }) { s, v in texture(&s) { $0.pattern.scale = v } },
        Word("texture-brightness", -150...150, { $0.texture.map { $0.brightness } }) { s, v in texture(&s) { $0.brightness = v } },
        Word("texture-contrast", -50...100, { $0.texture.map { $0.contrast } }) { s, v in texture(&s) { $0.contrast = v } },
        Word("texture-depth", 0...100, { $0.texture.map { $0.depth * 100 } }) { s, v in texture(&s) { $0.depth = v / 100 } },
        Word("depth-jitter", 0...100, { $0.texture.map { $0.depthJitter.jitter * 100 } }) { s, v in texture(&s) { $0.depthJitter.jitter = v / 100 } },
        Word("min-depth", 0...100, { $0.texture.map { $0.depthJitter.minimum * 100 } }) { s, v in texture(&s) { $0.depthJitter.minimum = v / 100 } },
        Word("dual-size", 1...5000, { $0.dual.map { $0.tip.diameter } }) { s, v in dual(&s) { $0.tip.diameter = v } },
        Word("dual-spacing", 1...1000, { $0.dual.flatMap { $0.tip.spacing.map { $0 * 100 } } }) { s, v in dual(&s) { $0.tip.spacing = v / 100 } },
        Word("dual-scatter", 0...1000, { $0.dual.map { $0.scatter * 100 } }) { s, v in dual(&s) { $0.scatter = v / 100 } },
        Word("dual-count", 1...16, { $0.dual.map { Double($0.count) } }) { s, v in dual(&s) { $0.count = Int(v) } },
        Word("foreground-background", 0...100, { $0.color.map { $0.foregroundBackground.jitter * 100 } }) { s, v in color(&s) { $0.foregroundBackground.jitter = v / 100 } },
        Word("hue", 0...100, { $0.color.map { $0.hue * 100 } }) { s, v in color(&s) { $0.hue = v / 100 } },
        Word("saturation", 0...100, { $0.color.map { $0.saturation * 100 } }) { s, v in color(&s) { $0.saturation = v / 100 } },
        Word("brightness", 0...100, { $0.color.map { $0.brightness * 100 } }) { s, v in color(&s) { $0.brightness = v / 100 } },
        Word("purity", -100...100, { $0.color.map { $0.purity * 100 } }) { s, v in color(&s) { $0.purity = v / 100 } },
        Word("opacity-jitter", 0...100, { $0.transfer.map { $0.opacity.jitter * 100 } }) { s, v in transfer(&s) { $0.opacity.jitter = v / 100 } },
        Word("min-opacity", 0...100, { $0.transfer.map { $0.opacity.minimum * 100 } }) { s, v in transfer(&s) { $0.opacity.minimum = v / 100 } },
        Word("flow-jitter", 0...100, { $0.transfer.map { $0.flow.jitter * 100 } }) { s, v in transfer(&s) { $0.flow.jitter = v / 100 } },
        Word("min-flow", 0...100, { $0.transfer.map { $0.flow.minimum * 100 } }) { s, v in transfer(&s) { $0.flow.minimum = v / 100 } },
        Word("tilt-x", -100...100, { $0.pose.flatMap { $0.overrideTiltX ? $0.tiltX * 100 : nil } }) { s, v in pose(&s) { $0.tiltX = v / 100; $0.overrideTiltX = true } },
        Word("tilt-y", -100...100, { $0.pose.flatMap { $0.overrideTiltY ? $0.tiltY * 100 : nil } }) { s, v in pose(&s) { $0.tiltY = v / 100; $0.overrideTiltY = true } },
        Word("rotation", -360...360, { $0.pose.flatMap { $0.overrideRotation ? $0.rotation : nil } }) { s, v in pose(&s) { $0.rotation = v; $0.overrideRotation = true } },
        Word("pressure", 0...100, { $0.pose.flatMap { $0.overridePressure ? $0.pressure * 100 : nil } }) { s, v in pose(&s) { $0.pressure = v / 100; $0.overridePressure = true } },
    ]

    /// The Control menus: "size-control=pressure", "angle-control=direction", "size-control=fade:40".
    nonisolated(unsafe) private static let controls: [(key: String, get: (BrushSettings) -> BrushDynamic?, set: (inout BrushSettings, (inout BrushDynamic) -> Void) -> Void)] = [
        ("size-control", { $0.shape?.size }, { s, f in shape(&s) { f(&$0.size) } }), ("angle-control", { $0.shape?.angle }, { s, f in shape(&s) { f(&$0.angle) } }),
        ("roundness-control", { $0.shape?.roundness }, { s, f in shape(&s) { f(&$0.roundness) } }),
        ("scatter-control", { $0.scatter?.scatter }, { s, f in scatter(&s) { f(&$0.scatter) } }), ("count-control", { $0.scatter?.countJitter }, { s, f in scatter(&s) { f(&$0.countJitter) } }),
        ("depth-control", { $0.texture?.depthJitter }, { s, f in texture(&s) { f(&$0.depthJitter) } }),
        ("foreground-background-control", { $0.color?.foregroundBackground }, { s, f in color(&s) { f(&$0.foregroundBackground) } }),
        ("opacity-control", { $0.transfer?.opacity }, { s, f in transfer(&s) { f(&$0.opacity) } }), ("flow-control", { $0.transfer?.flow }, { s, f in transfer(&s) { f(&$0.flow) } }),
    ]

    nonisolated(unsafe) private static let switches: [(key: String, get: (BrushSettings) -> Bool, set: (inout BrushSettings, Bool) -> Void)] = [
        ("flip-x", { $0.tip.flipX }, { $0.tip.flipX = $1 }), ("flip-y", { $0.tip.flipY }, { $0.tip.flipY = $1 }),
        ("flip-x-jitter", { $0.shape?.flipXJitter == true }, { s, v in shape(&s) { $0.flipXJitter = v } }), ("flip-y-jitter", { $0.shape?.flipYJitter == true }, { s, v in shape(&s) { $0.flipYJitter = v } }),
        ("projection", { $0.shape?.projection == true }, { s, v in shape(&s) { $0.projection = v } }),
        ("both-axes", { $0.scatter?.bothAxes == true }, { s, v in scatter(&s) { $0.bothAxes = v } }),
        ("texture-invert", { $0.texture?.invert == true }, { s, v in texture(&s) { $0.invert = v } }), ("texture-each-tip", { $0.texture?.eachTip == true }, { s, v in texture(&s) { $0.eachTip = v } }),
        ("dual-flip", { $0.dual?.flip == true }, { s, v in dual(&s) { $0.flip = v } }), ("dual-both-axes", { $0.dual?.bothAxes == true }, { s, v in dual(&s) { $0.bothAxes = v } }),
        ("per-tip", { $0.color?.perTip == true }, { s, v in color(&s) { $0.perTip = v } }),
        ("noise", { $0.noise }, { $0.noise = $1 }), ("wet-edges", { $0.wetEdges }, { $0.wetEdges = $1 }), ("build-up", { $0.buildUp }, { $0.buildUp = $1 }),
        ("smoothing", { $0.smoothing }, { $0.smoothing = $1 }), ("protect-texture", { $0.protectTexture }, { $0.protectTexture = $1 }),
    ]

    static let help = "key=value, commas between, e.g. “angle=30, roundness=40, size-jitter=50, scatter=120, hue=20, wet-edges”. "
        + "Numbers (%, degrees, px): " + numbers.map(\.key).joined(separator: ", ") + ". Controls (off, fade:<steps>, pressure, tilt, wheel, initial-rotation, rotation; an angle also initial-direction, direction): "
        + controls.map(\.key).joined(separator: ", ") + ". On or off: " + switches.map(\.key).joined(separator: ", ")
        + ". texture=<pattern name>, texture-mode, dual=<a sampled brush>, dual-mode (multiply, darken, overlay…). A section off: no-shape, no-scatter, no-texture, no-dual, no-color, no-transfer, no-pose."

    static func apply(_ words: String, to s: inout BrushSettings) throws {
        for w in words.split(whereSeparator: { ",;\n".contains($0) }) {
            let parts = w.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let raw = parts.first, !raw.isEmpty else { continue }
            let key = raw.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-"), value = parts.count > 1 ? parts[1] : nil
            func text() throws -> String {
                guard let value, !value.isEmpty else { throw AgentError.badArgument("“\(raw)” needs a value: \(key)=…") }
                return value
            }
            if let n = numbers.first(where: { $0.key == key }) {
                guard let v = Double(try text().trimmingCharacters(in: CharacterSet(charactersIn: "%° px"))) else { throw AgentError.badArgument("“\(raw)” takes a number, not “\(value ?? "")”.") }
                try Operations.checkRange(key, v, n.range)
                n.set(&s, v)
            } else if let c = controls.first(where: { $0.key == key }) {
                let p = try text().split(separator: ":").map(String.init)
                guard let first = p.first, let k = BrushControl(parsing: first), key == "angle-control" || BrushControl.amounts.contains(k) else {
                    throw AgentError.badArgument("“\(raw)” is \((key == "angle-control" ? BrushControl.allCases : BrushControl.amounts).map(\.label).joined(separator: ", ")).")
                }
                c.set(&s) { d in d.control = k; if p.count > 1, let n = Int(p[1]) { d.fade = min(max(n, 1), 9999) } }
            } else if let b = switches.first(where: { $0.key == key }) {
                let on = value.map { ["yes", "true", "on", "1"].contains($0.lowercased()) } ?? true
                b.set(&s, on)
            } else {
                switch key {
                case "texture":
                    let n = try text(), old = s.texture?.pattern.scale
                    var p: PatternFill
                    if let b = BuiltInPattern.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(n) == .orderedSame }) { p = PatternFill(b) }
                    else if let e = PatternLibrary.shared.entries.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) { p = PatternFill(patternID: e.id, name: e.name) }
                    else { throw AgentError.notFound("No pattern “\(n)”. There are: \((BuiltInPattern.allCases.map(\.rawValue) + PatternLibrary.shared.entries.map(\.name)).joined(separator: ", ")).") }
                    if let old { p.scale = old }
                    texture(&s) { $0.pattern = p }
                case "texture-mode", "dual-mode":
                    let n = try text(), k = n.lowercased().filter(\.isLetter), all = key == "dual-mode" ? BrushMix.dual : BrushMix.allCases
                    guard let m = all.first(where: { $0.rawValue.lowercased() == k }) else { throw AgentError.badArgument("“\(key)” is \(all.map(\.label).joined(separator: ", ")).") }
                    if key == "dual-mode" { dual(&s) { $0.mode = m } } else { texture(&s) { $0.mode = m } }
                case "dual":
                    let p = try BrushTools.find(brush: try text(), in: nil, BrushLibrary.shared.sheet), d = s.tip.diameter
                    dual(&s) { $0.tip = p.brush.tip; $0.tip.diameter = d }
                case "no-shape": s.shape = nil
                case "no-scatter": s.scatter = nil
                case "no-texture": s.texture = nil
                case "no-dual": s.dual = nil
                case "no-color": s.color = nil
                case "no-transfer": s.transfer = nil
                case "no-pose": s.pose = nil
                default: throw AgentError.badArgument("“\(raw)” isn't a brush setting. \(help)")
                }
            }
        }
    }

    /// Which sections of Brush Settings are ticked.
    static func sections(_ s: BrushSettings) -> [String] {
        [(s.shape != nil, "Shape Dynamics"), (s.scatter != nil, "Scattering"), (s.texture != nil, "Texture"), (s.dual != nil, "Dual Brush"), (s.color != nil, "Color Dynamics"),
         (s.transfer != nil, "Transfer"), (s.pose != nil, "Brush Pose"), (s.noise, "Noise"), (s.wetEdges, "Wet Edges"), (s.buildUp, "Build-up")].filter(\.0).map(\.1)
    }

    /// The same words back, leaving out what is at zero or off.
    static func describe(_ s: BrushSettings) -> String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String((v * 10).rounded() / 10) }
        let always: Set<String> = ["size", "hardness", "spacing"], plain: [String: Double] = ["roundness": 100, "count": 1, "dual-count": 1, "texture-depth": 100, "texture-scale": 100, "min-roundness": 25]
        var out = numbers.compactMap { w in w.get(s).flatMap { always.contains(w.key) || $0 != plain[w.key] ?? 0 ? "\(w.key)=\(n($0))" : nil } }
        out += controls.compactMap { c in c.get(s).flatMap { $0.control == .off ? nil : "\(c.key)=\($0.control.rawValue)" + ($0.control == .fade ? ":\($0.fade)" : "") } }
        if let t = s.texture { out += ["texture=\(t.pattern.name)", "texture-mode=\(t.mode.rawValue)"] }
        if let d = s.dual { out.append("dual-mode=\(d.mode.rawValue)") }
        out += switches.filter { $0.key != "smoothing" && $0.key != "per-tip" && $0.get(s) }.map(\.key)
        return out.joined(separator: ", ")
    }
}
