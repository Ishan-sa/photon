import CoreGraphics
import Foundation
import PhotonCore

/// `doc retouch` and `doc dodge-burn` (and their MCP tools): Compose's Spot Healing Brush, Healing
/// Brush, Clone Stamp, Remove and Red Eye tools, and Dodge, Burn and Sponge.
enum DocRetouchTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let points = prop(["array", "string"], "x1,y1,x2,y2,… canvas px (one point = a dab); strokes separated by ';'.", ["items": ["type": "string"]])

    static let all: [Tool] = [
        Tool(name: "photon_doc_retouch", command: "doc retouch",
             summary: "Retouches without changing the picture's own layers: the work goes on the active Retouch layer, or a new one above the active layer. tool spot-healing: paints over a blemish, matched to its surroundings. healing: copies texture from `source`, matched in tone. clone: copies `source` exactly. remove: takes out what the strokes or `selection` cover, with an engine from list_engines (content-aware by default). red-eye: a point in each red pupil.",
             properties: [
                "doc": DocTools.doc, "tool": prop("string", "spot-healing, healing, clone, remove or red-eye.", ["enum": ["spot-healing", "healing", "clone", "remove", "red-eye"]]), "channels": DocChannelTools.channelsProp,
                "points": points,
                "layer": prop("string", "The active layer: what's up to it is read, and the Retouch layer goes above it (default the top layer). channel:<name> or mask:<layer>: that channel or mask itself is changed, from its own greys (not red-eye)."),
                "size": prop("number", "Brush diameter, px (default 60)."), "hardness": prop("number", "0–100 (default 50; remove is fixed)."),
                "opacity": prop("number", "healing, clone, spot-healing: 0–100 (default 100)."),
                "source": prop(["array", "string"], "healing, clone: x,y to copy from, matched to the first point of the first stroke (⌥-click; Aligned).", ["items": ["type": "number"]]),
                "source_doc": prop("string", "healing, clone: copy from this document instead (its picture is kept with the strokes)."),
                "scale": prop(["array", "string", "number"], "healing, clone: how big the copy is, percent, or width,height (default 100).", ["items": ["type": "number"]]),
                "angle": prop("number", "healing, clone: turns the copy about the source, degrees clockwise."),
                "flip": prop("string", "healing, clone: mirrors the copy.", ["enum": ["horizontal", "vertical", "both"]]),
                "aligned": prop("boolean", "healing, clone: strokes go on from the first (default). false: each starts at the source again."),
                "selection": SelectionSpec.prop("remove: the area, instead of points. red-eye: only the pixels in it change."),
                "engine": prop("string", "remove: engine id from list_engines (default content-aware)."), "prompt": prop("string", "remove: what to put there instead (cloud engines only)."),
                "pupil_size": prop("number", "red-eye: 1–100 (default 50)."), "darken": prop("number", "red-eye: Darken Amount, 1–100 (default 50)."),
                "brush": BrushTools.brushProp, "brush_settings": BrushTools.settingsProp, "seed": BrushTools.strokeProps["seed"]!,
             ], required: ["doc", "tool"], positionals: ["doc", "tool", "points"], aliases: [:], run: retouch),
        Tool(name: "photon_doc_dodge_burn", command: "doc dodge-burn",
             summary: "Dodge (lighten), Burn (darken) or Sponge (desaturate) along strokes, without changing the picture's pixels, as the app does: Dodge and Burn paint a “Dodge & Burn” layer (50% grey, Overlay), Sponge the mask of a “Sponge” Hue/Saturation layer; made above the active layer unless it is one already. restore paints the effect back (⌥). On an alpha channel (layer channel:<name> or mask:<layer>) Dodge and Burn change its own greys, most in `range`: for a mask, dodge highlights and burn shadows clean its whites and blacks.",
             properties: [
                "doc": DocTools.doc, "tool": prop("string", "dodge, burn or sponge.", ["enum": ["dodge", "burn", "sponge"]]), "points": points, "channels": DocChannelTools.channelsProp,
                "layer": prop("string", "The active layer (default: the document's Dodge & Burn or Sponge layer, else the top layer), or channel:<name>, or mask:<layer> for that layer's mask."),
                "range": prop("string", "On a channel: shadows, midtones (default) or highlights.", ["enum": .array(DodgeBurn.Range.allCases.map { .string($0.rawValue) })]),
                "size": prop("number", "Brush diameter, px (default 60)."), "hardness": prop("number", "0–100 (default 50)."),
                "exposure": prop("number", "Exposure (sponge: Flow), 1–100 % (default 100; 10–30 looks natural)."),
                "restore": prop("boolean", "Sponge: bring the colour back. Dodge / Burn: the opposite tool."),
             ].merging(BrushTools.strokeProps) { x, _ in x }, required: ["doc", "tool", "points"], positionals: ["doc", "tool", "points"], aliases: [:], run: dodgeBurn),
    ]

    /// Strokes from “x1,y1,x2,y2;x1,y1”.
    static func strokes(_ a: Arguments, _ key: String = "points") throws -> [[CGPoint]] {
        guard let v = a.raw[key], !v.isNull else { return [] }
        let text: String
        if let s = v.string { text = s } else {
            text = (v.array ?? []).map { $0.string ?? $0.number.map { String($0) } ?? $0.array?.map { $0.number.map { String($0) } ?? "" }.joined(separator: ",") ?? "?" }.joined(separator: ",")
        }
        return try text.split(separator: ";").map { part in
            let n = try DocOperations.numberList(String(part), key)
            guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("“\(key)” takes x,y pairs in canvas px: x1,y1,x2,y2,… (strokes separated by ';').") }
            return stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        }
    }

    static func number(_ a: Arguments, _ k: String, _ def: Double, _ r: ClosedRange<Double>) throws -> Double {
        let v = try a.optDouble(k) ?? def
        try Operations.checkRange(k, v, r)
        return v
    }

    private static func refuse(_ a: Arguments, _ keys: [String], tool: String) throws {
        if let k = keys.first(where: { a.has($0) }) { throw AgentError.badArgument("“\(k)” doesn't go with \(tool).") }
    }

    static func retouch(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let tool = try a.string("tool").lowercased().replacingOccurrences(of: "_", with: "-")
        guard ["spot-healing", "healing", "clone", "remove", "red-eye"].contains(tool) else { throw AgentError.badArgument("“tool” is spot-healing, healing, clone, remove or red-eye.") }
        let alpha = try a.optString("layer").flatMap { try DocChannelTools.target($0, in: &d) }
        if alpha != nil, tool == "red-eye" { throw AgentError.badArgument("red-eye needs the picture: an alpha channel has no red. spot-healing, healing, clone and remove work on one.") }
        let active = alpha == nil ? try DocContentAwareMoveTools.active(a, d) : nil
        let channels = try DocChannelTools.colors(a, grey: alpha != nil, in: d)
        if channels != nil, tool == "red-eye" { throw AgentError.badArgument("red-eye needs all the colour channels: leave channels out.") }
        let strokes = try strokes(a), canvas = d.doc.canvasRect
        let r = DocumentRenderer(package: d.package), space = DocumentMaskSpace(canvas: d.doc.canvas)
        var o: [String: JSON] = ["tool": .string(tool)]
        var target: UUID?
        if tool != "remove" {
            guard !strokes.isEmpty else { throw AgentError.badArgument("\(tool) needs points: x,y pairs in canvas px.") }
            try refuse(a, (tool == "red-eye" ? [] : ["selection"]) + ["engine", "prompt"], tool: tool)
        }
        if tool != "healing", tool != "clone" { try refuse(a, ["source", "source_doc", "scale", "angle", "flip", "aligned"], tool: tool) }
        if tool != "clone" { try refuse(a, ["brush", "brush_settings", "seed"], tool: tool) }
        if tool != "red-eye" {
            try refuse(a, ["pupil_size", "darken"], tool: tool)
            guard strokes.allSatisfy({ $0.contains { canvas.contains($0) } }) else {
                throw AgentError.badArgument("A stroke is off the canvas (\(d.doc.canvas.width) × \(d.doc.canvas.height) px).")
            }
        }
        switch tool {
        case "red-eye":
            try refuse(a, ["size", "hardness", "opacity"], tool: tool)
            let pupil = try number(a, "pupil_size", 50, 1...100), dark = try number(a, "darken", 50, 1...100)
            let sel = try await SelectionSpec.from(a, in: d)
            var at = active
            for p in strokes.flatMap({ $0 }) {
                do {
                    let patch = try ContentAwareTools.redEye(at: p, pupilSize: pupil, darken: dark, in: d.doc, active: at, selection: sel?.mask, renderer: r)
                    at = try ContentAwareDocument.addRetouchPatch(patch, engine: "red-eye", active: at, in: &d.doc, package: d.package)
                } catch { throw AgentError.badArgument("\(Int(p.x)),\(Int(p.y)): \(error.localizedDescription)") }
            }
            target = at
            o["eyes"] = .number(Double(strokes.flatMap { $0 }.count))
        case "remove":
            try refuse(a, ["opacity", "hardness"], tool: tool)
            var painted: [BrushStroke] = []
            if let sel = try await SelectionSpec.from(a, in: d) {
                try refuse(a, ["points", "size"], tool: "a selection")
                // Remove takes strokes: rows of dabs over the selected area
                painted = try covering(sel.mask, in: d)
                o["area"] = .object(SelectionSpec.describe(sel.mask, in: d))
            } else {
                guard !strokes.isEmpty else { throw AgentError.badArgument("remove needs points (strokes over what to remove) or a selection.") }
                let size = try number(a, "size", 60, 1...5000)
                painted = strokes.map { space.stroke($0, diameter: size, hardness: 0.85) }
            }
            let engine = try Operations.engine(try a.optString("engine") ?? "content-aware")
            let prompt = try a.optString("prompt").flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            if prompt != nil, !engine.acceptsPrompt { o["warning"] = .string("\(engine.name) ignores prompts; it only removes.") }
            if let alpha {
                let start = d.doc, strokes = painted
                let patch = try await DocContentAwareMoveTools.working { try await DocumentChannels.removal(strokes, engine: engine, prompt: prompt, on: alpha.id, in: start, renderer: r) }
                do { try DocumentChannels.remove(patch, on: alpha.id, in: &d.doc, renderer: r) } catch { throw AgentError.badArgument(error.localizedDescription) }
                o["engine"] = .string(engine.id)
                o["channel"] = d.doc.alpha(alpha.id).map { DocChannelTools.describe($0, in: d) } ?? .null
                break
            }
            let reads = RetouchTools.removeReads(active: active, in: d.doc), pkg = d.package, fmt = d.doc.canvas.pixelFormat
            let composite = r.render(d.doc, layers: reads, scale: 1)
            let patch = try await DocContentAwareMoveTools.working { try await pkg.removeFill(engine: engine, composite: composite, strokes: painted, prompt: prompt, format: fmt) }
            let id = RetouchTools.target(active: active, channels: channels, in: &d.doc)
            RetouchTools.update(id, in: &d.doc) { $0.fills.append(patch) }
            target = id
            o["engine"] = .string(engine.id)
        default:
            let held = try BrushTools.held(a, size: 60), mark = try BrushTools.mark(held, .tone, a, in: d)
            let size = try held?.tip.diameter ?? number(a, "size", 60, 1...5000), hard = try held?.tip.hardness ?? number(a, "hardness", 50, 0...100) / 100
            let opacity = try number(a, "opacity", 100, 1...100) / 100
            func painted(_ p: [CGPoint]) -> BrushStroke {
                var s = space.stroke(p, diameter: size, hardness: hard, flow: 1, opacity: opacity)
                BrushTools.dress(&s, mark, nil)
                return s
            }
            var copies: (CGPoint) -> (dx: Double, dy: Double, from: CloneMap?) = { _ in (0, 0, nil) }
            if tool != "spot-healing" {
                guard a.has("source") else { throw AgentError.badArgument("\(tool) needs “source”: x,y to copy from (canvas px).") }
                let s = try DocPixelsTools.numbers(a, "source", count: 2), from = CGPoint(x: s[0], y: s[1]), first = strokes[0][0]
                let turn = try turn(a), aligned = try !a.has("aligned") || a.bool("aligned"), c = d.doc.size
                var image: (asset: String, size: CGSize)?
                if a.has("source_doc") {
                    let o = try DocOperations.open(a, "source_doc")
                    if o.package.directory.standardizedFileURL != d.package.directory.standardizedFileURL {
                        guard o.doc.canvasRect.contains(from) else { throw AgentError.badArgument("“source” is off the canvas of \(o.package.directory.lastPathComponent) (\(o.doc.canvas.width) × \(o.doc.canvas.height) px).") }
                        guard let cg = DocumentPixels.cgImage(DocumentRenderer(package: o.package).render(o.doc, scale: 1), d.doc.canvas.pixelFormat) else { throw AgentError.badArgument("“source_doc” couldn't be drawn.") }
                        image = (try d.package.addAsset(image: cg, format: d.doc.canvas.pixelFormat), o.doc.size)
                    }
                }
                copies = { p in
                    let to = aligned ? first : p, q = p.applying(turn.map(source: from, target: to))
                    return (image == nil ? (q.x - p.x) / c.width : 0, image == nil ? (q.y - p.y) / c.height : 0, turn.stored(source: from, target: to, canvas: c, from: image))
                }
                guard image != nil || !turn.isPlain || hypot(from.x - first.x, from.y - first.y) >= 1 else { throw AgentError.badArgument("“source” is where the stroke starts, so nothing would change: pick another place to copy from.") }
            }
            func copied(_ s: [CGPoint]) -> RetouchStroke {
                let c = copies(s[0])
                var rs = RetouchStroke(heal: tool != "clone", stroke: painted(s), dx: c.dx, dy: c.dy)
                rs.from = c.from
                return rs
            }
            if let alpha {
                let all = strokes.map(copied)
                do { try DocumentChannels.retouch(all, spot: tool == "spot-healing", on: alpha.id, in: &d.doc, renderer: r) } catch { throw AgentError.badArgument(error.localizedDescription) }
                o["strokesAdded"] = .number(Double(strokes.count))
                o["channel"] = d.doc.alpha(alpha.id).map { DocChannelTools.describe($0, in: d) } ?? .null
                break
            }
            let id = RetouchTools.target(active: active, channels: channels, in: &d.doc)
            for s in strokes {
                let rs = copied(s)
                RetouchTools.update(id, in: &d.doc) { $0.strokes.append(rs) }
                if tool == "spot-healing", let off = RetouchTools.spotHealOffset(layer: id, in: d.doc, renderer: r) {
                    RetouchTools.update(id, in: &d.doc) { $0.strokes[$0.strokes.count - 1].dx = off.x; $0.strokes[$0.strokes.count - 1].dy = off.y }
                }
            }
            target = id
            o["strokesAdded"] = .number(Double(strokes.count))
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, o, layer: target)
    }

    /// The Clone Source panel's scale, angle and flips.
    private static func turn(_ a: Arguments) throws -> CloneTurn {
        var t = CloneTurn()
        if a.has("scale") {
            let v = try a.numbers(a.raw["scale"]!, "scale")
            guard (1...2).contains(v.count), v.allSatisfy({ CloneTurn.scales.contains($0 / 100) }) else { throw AgentError.badArgument("“scale” is a percentage from 1 to 1000, or two: width,height.") }
            t.scaleX = v[0] / 100; t.scaleY = v[v.count - 1] / 100
        }
        t.angle = try number(a, "angle", 0, -360...360)
        switch try a.optString("flip") {
        case nil: break
        case "horizontal": t.scaleX.negate()
        case "vertical": t.scaleY.negate()
        case "both": t.scaleX.negate(); t.scaleY.negate()
        default: throw AgentError.badArgument("“flip” is horizontal, vertical or both.")
        }
        return t
    }

    /// Brush strokes that cover a selection: a row every half brush, over each selected run.
    static func covering(_ sel: Mask, in d: DocOperations.Doc) throws -> [BrushStroke] {
        let k = min(1, 512 / max(d.doc.size.width, d.doc.size.height))
        let w = max(1, Int((d.doc.size.width * k).rounded())), h = max(1, Int((d.doc.size.height * k).rounded()))
        let bmp = DocumentSelection.bitmap(sel, width: w, height: h, rasters: DocumentSelection.rasters(d.package))
        guard let b = bmp.bounds(threshold: 128) else { throw AgentError.badArgument("The selection is too small to remove.") }
        let brush = max(3, min(b.width, b.height) / 12), space = DocumentMaskSpace(canvas: d.doc.canvas)
        var out: [BrushStroke] = []
        for y in Swift.stride(from: b.minY + brush / 4, through: max(b.maxY - 1, b.minY + brush / 4), by: brush / 2) {
            let row = min(h - 1, Int(y)) * w
            var x = Int(b.minX)
            while x < w {
                guard bmp.pixels[row + x] >= 128 else { x += 1; continue }
                let start = x
                while x < w, bmp.pixels[row + x] >= 128 { x += 1 }
                out.append(space.stroke([CGPoint(x: (CGFloat(start) + 0.5) / k, y: (y + 0.5) / k), CGPoint(x: (CGFloat(x) - 0.5) / k, y: (y + 0.5) / k)],
                                        diameter: brush / k, hardness: 0.85))
            }
        }
        guard !out.isEmpty else { throw AgentError.badArgument("The selection is too small to remove.") }
        return out
    }

    static func dodgeBurn(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let tool = try a.string("tool").lowercased()
        guard ["dodge", "burn", "sponge"].contains(tool) else { throw AgentError.badArgument("“tool” is dodge, burn or sponge.") }
        let sponge = tool == "sponge", restore = try a.bool("restore")
        let strokes = try strokes(a)
        guard !strokes.isEmpty else { throw AgentError.badArgument("Give points: x1,y1,x2,y2,… in canvas px.") }
        let held = try BrushTools.held(a, size: 60), mark = try BrushTools.mark(held, .tone, a, in: d)
        let size = try held?.tip.diameter ?? number(a, "size", 60, 1...5000), hard = try held?.tip.hardness ?? number(a, "hardness", 50, 0...100) / 100
        let exposure = try number(a, "exposure", 100, 1...100) / 100
        func dressed(_ s: PaintStroke, _ n: Int) throws -> PaintStroke {
            var s = s
            if mark != nil { s.spacing = held?.tip.spacing }
            BrushTools.dress(&s.stroke, mark, try BrushTools.pen(a, points: n))
            return s
        }
        if let ref = try a.optString("layer"), let alpha = try DocChannelTools.target(ref, in: &d) {
            guard !sponge else { throw AgentError.badArgument("Sponge needs colours; an alpha channel has none.") }
            _ = try DocChannelTools.colors(a, grey: true, in: d)
            let r = try a.optString("range") ?? "midtones"
            guard let range = DodgeBurn.Range(rawValue: r.lowercased()) else { throw AgentError.badArgument("“range” is shadows, midtones or highlights.") }
            let t = DodgeBurn.stroke(dodge: (tool == "dodge") != restore, range: range, exposure: exposure), l = DocChannelTools.standIn(in: d.doc)
            let items = try strokes.map { PaintItem.stroke(try dressed(PaintOps.stroke($0, layer: l, in: d.doc, color: t.color, diameter: size, hardness: hard, opacity: t.opacity, flow: 1,
                                                                       spacing: nil, aliased: false, erase: false, clip: nil, mode: t.mode), $0.count)) }
            for i in items { try DocumentChannels.paint([i], on: alpha.id, in: &d.doc, package: d.package) }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["tool": .string(tool), "range": .string(range.rawValue), "strokesAdded": .number(Double(strokes.count)),
                                                "channel": d.doc.alpha(alpha.id).map { DocChannelTools.describe($0, in: d) } ?? .null])
        }
        if a.has("range") { throw AgentError.badArgument("“range” goes with an alpha channel (layer channel:<name> or mask:<layer>).") }
        let named = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0) }
        let channels = try DocChannelTools.colors(a, in: d), space = d.doc.canvas.colorSpace
        if sponge, channels != nil { throw AgentError.badArgument("Sponge needs all the colour channels: leave channels out.") }
        let active = named ?? d.doc.allLayers.last { DodgeBurn.isOwnLayer($0, sponge: sponge, channels: channels, in: space) } ?? d.doc.layers.last
        var id = active?.id
        if active.map({ !DodgeBurn.isOwnLayer($0, sponge: sponge, channels: channels, in: space) }) ?? true {
            id = DocumentLayerOps.insertNew(d.doc.holding(DodgeBurn.makeLayer(sponge: sponge, in: d.doc), to: channels), active: active?.id, in: &d.doc)
        }
        guard let id, let l = d.doc.layer(id) else { throw AgentError.badArgument("Couldn't make the \(tool) layer.") }
        if let why = PaintOps.refusal(l, tool: tool) { throw AgentError.badArgument(why) }
        for pts in strokes {
            let pen = try BrushTools.pen(a, points: pts.count)
            if sponge {
                let sp = DocumentMaskSpace(layer: l, in: d.doc)
                d.doc.update(id) { x in
                    guard var m = x.mask else { return }
                    var s = sp.stroke(pts, diameter: size, hardness: hard, flow: 1, opacity: exposure)
                    BrushTools.dress(&s, mark, pen)
                    m.mask.paint(restore ? .subtract : .add, .stroke(s))
                    x.mask = m
                }
            } else {
                PaintOps.append(.stroke(try dressed(PaintOps.stroke(pts, layer: l, in: d.doc, color: (tool == "dodge") != restore ? .white : .black, diameter: size, hardness: hard,
                                                        opacity: exposure, flow: 1, spacing: nil, aliased: false, erase: false, clip: nil), pts.count)), to: id, in: &d.doc)
            }
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["tool": .string(tool), "strokesAdded": .number(Double(strokes.count)), "newLayer": .bool(id != active?.id)], layer: id)
    }
}
