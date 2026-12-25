import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc pixel-brush <doc> <layer> <tool> x1,y1,x2,y2,…[;x1,y1,…] [--size … --hardness … --strength … --mode …
/// --sample-all --no-protect-detail --finger --color … --preset … --wet … --load … --mix … --flow … --load-from x,y
/// --solid --clean --no-load-after --no-clean-after]` and the `photon_doc_pixel_brush` MCP tool: Photoshop's Blur,
/// Sharpen, Smudge and Mixer Brush on a pixel layer. Each stroke is worked out on the pixels it touches and kept as
/// one stroke in the layer; strokes separated by ';' run in order, the Mixer Brush carrying its paint between them
/// as Photoshop's load / clean after each stroke toggles say.
enum DocPixelBrushTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_pixel_brush", command: "doc pixel-brush",
             summary: """
             Blur, Sharpen, Smudge or Mixer Brush strokes on a pixel layer that covers the canvas (doc add-layer --paint makes one), like Photoshop's tools of those names. With layer channel:<name> or mask:<layer>, Blur, Sharpen and Smudge work on that alpha channel. tool: blur, sharpen, smudge or mixer. points: x1,y1,x2,y2,… in canvas px. size (brush diameter px, default 40), hardness 0–100 (50). Blur / Sharpen / Smudge: strength 1–100 (50), mode (normal, darken, lighten, hue, saturation, color, luminosity), sample_all (read the composite of all visible layers instead of the layer's own pixels: paint an empty layer above the picture), protect_detail (Sharpen, default on), finger (Smudge's Finger Painting: starts with color). Mixer: color (the reservoir, default black), preset (Photoshop's useful mixer brush combinations: \(PixelBrush.MixerPreset.allCases.map(\.label).joined(separator: "; "))) sets wet, load and mix; wet, load, mix, flow 0–100 (50, 50, 50, 100) override it; load_from x,y loads the reservoir from the picture under the brush (⌥-click), solid with it loads their average (Load Solid Colors Only); clean starts with a clean, empty brush (Clean Brush); sample_all. Several strokes: separate them with ';' — after each the brush is cleaned and reloaded unless no_clean_after / no_load_after (Photoshop's two toggles). Each stroke is kept as one item in the layer (undoable in the app).
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer, "channels": DocChannelTools.channelsProp,
                "tool": prop("string", "blur, sharpen, smudge or mixer.", ["enum": ["blur", "sharpen", "smudge", "mixer"]]),
                "points": prop(["array", "string"], "x1,y1,x2,y2,… canvas px.", ["items": ["type": "string"]]),
                "size": prop("number", "Brush diameter px (default 40)."),
                "hardness": prop("number", "0–100 (default 50)."),
                "strength": prop("number", "Blur / Sharpen / Smudge: 1–100 (default 50)."),
                "mode": prop("string", "Blur / Sharpen / Smudge: normal, darken, lighten, hue, saturation, color or luminosity."),
                "sample_all": prop("boolean", "Read all visible layers (Sample All Layers)."),
                "no_protect_detail": prop("boolean", "Sharpen without Protect Detail (stronger, every channel)."),
                "finger": prop("boolean", "Smudge: Finger Painting with color."),
                "color": prop("string", "#rrggbb: Finger Painting's colour, the Mixer Brush's load (default black)."),
                "wet": prop("number", "Mixer: 0–100 (default 50)."), "load": prop("number", "Mixer: 1–100 (default 50)."),
                "mix": prop("number", "Mixer: 0–100 (default 50)."), "flow": prop("number", "Mixer: 1–100 (default 100)."),
                "preset": prop("string", "Mixer: a useful mixer brush combination (Dry, Moist, Wet, Very Wet, … Heavy Mix).",
                               ["enum": .array(PixelBrush.MixerPreset.allCases.map { .string($0.label) })]),
                "load_from": prop("string", "Mixer: x,y canvas px — load the brush from the picture there (⌥-click)."),
                "solid": prop("boolean", "Mixer: with load_from, load the average colour (Load Solid Colors Only)."),
                "clean": prop("boolean", "Mixer: start with a clean, empty brush (Clean Brush)."),
                "no_load_after": prop("boolean", "Mixer: don't reload the brush after each stroke."),
                "no_clean_after": prop("boolean", "Mixer: don't clean the brush after each stroke."),
             ].merging(BrushTools.strokeProps) { x, _ in x }, required: ["doc", "layer", "tool", "points"], positionals: ["doc", "layer", "tool", "points"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let ref = try a.string("layer"), alpha = try DocChannelTools.target(ref, in: &d)
        var l = try alpha.map { _ in DocChannelTools.standIn(in: d.doc) } ?? DocOperations.resolve(d.doc, ref)
        if l.isPlainBackground {                                     // a new document's Background is pixels, as in Photoshop
            DocumentLayerOps.paintableBackground(l.id, in: &d.doc)
            l = d.doc.layer(l.id) ?? l
        }
        let channels = try DocChannelTools.colors(a, grey: alpha != nil, in: d)
        if channels != nil, try a.string("tool").lowercased().hasPrefix("mixer") { throw AgentError.badArgument("The Mixer Brush needs all the colour channels: leave channels out.") }
        guard case .paint = l.content, PixelBrush.coversCanvas(l, d.doc) else {
            throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): these tools paint a pixel layer that covers the canvas. "
                                         + "Make one with doc add-layer <doc> --paint and use sample_all to work on the picture below it.")
        }
        if let why = PaintOps.refusal(l, tool: "pixel brush") { throw AgentError.badArgument(why) }
        let name = try a.string("tool").lowercased()
        guard let kind = PixelBrush.Kind(rawValue: name == "mixer-brush" || name == "mixerbrush" ? "mixer" : name) else {
            throw AgentError.badArgument("tool: blur, sharpen, smudge or mixer.")
        }
        let strokes: [[CGPoint]] = try a.strings("points").joined(separator: ",").split(separator: ";").map { part in
            let n = try DocOperations.numberList(String(part).trimmingCharacters(in: CharacterSet(charactersIn: ", ")), "points")
            guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("points: x1,y1,x2,y2,… in canvas px (strokes separated by ';').") }
            return stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        }
        guard let pts = strokes.first else { throw AgentError.badArgument("points: x1,y1,x2,y2,… in canvas px.") }
        func num(_ k: String, _ def: Double, _ r: ClosedRange<Double>) throws -> Double {
            let v = try a.optDouble(k) ?? def
            try Operations.checkRange(k, v, r)
            return v
        }
        let held = try BrushTools.held(a, size: 40)
        let size = try held?.tip.diameter ?? num("size", 40, 1...5000)
        var job = PixelBrush.Job(kind: kind, points: pts, radius: size / 2)
        job.hardness = try held.map { $0.tip.hardness * 100 } ?? num("hardness", 50, 0...100)
        job.brush = try BrushTools.mark(held, kind == .smudge || kind == .mixer ? .wet : .tone, a, in: d)
        func pen(_ n: Int) throws -> PenTrack? { job.brush == nil ? nil : try BrushTools.pen(a, points: n, pressure: true) }
        job.strength = try num("strength", 50, 1...100)
        job.protectDetail = !(try a.bool("no_protect_detail"))
        let color = try a.optString("color").map(DocOperations.color) ?? .black
        if let m = try a.optString("mode") {
            guard let bm = BlendMode.parse(m), PixelBrush.modes.contains(bm) else {
                throw AgentError.badArgument("mode: " + PixelBrush.modes.map { $0.label.lowercased() }.joined(separator: ", ") + ".")
            }
            job.mode = try DocOperations.has(bm, in: d.doc)
        }
        if try a.bool("finger") { job.finger = color }
        var preset = PixelBrush.Mixer(wet: 0.5, load: 0.5, mix: 0.5, flow: 1)
        if let name = try a.optString("preset") {
            guard let p = PixelBrush.MixerPreset.parse(name) else {
                throw AgentError.badArgument("preset: " + PixelBrush.MixerPreset.allCases.map(\.label).joined(separator: "; ") + ".")
            }
            preset = p.applied(to: preset)
        }
        job.mixer = PixelBrush.Mixer(wet: try num("wet", preset.wet * 100, 0...100) / 100, load: try num("load", preset.load * 100, 1...100) / 100,
                                     mix: try num("mix", preset.mix * 100, 0...100) / 100, flow: try num("flow", 100, 1...100) / 100)
        let sampleAll = try a.bool("sample_all")
        let r = DocumentRenderer(package: d.package)
        // the brush: loaded with the colour, from the picture (⌥-click), or clean
        let colorLoad = PixelPatch(width: 1, height: 1, color: color)
        var loadSource: PixelPatch? = colorLoad
        var load = PixelBrush.MixerBrushLoad(reservoir: colorLoad)
        if let at = try a.optString("load_from") {
            let n = try DocOperations.numberList(at, "load_from")
            guard n.count == 2 else { throw AgentError.badArgument("load_from: x,y in canvas px.") }
            guard let all = PixelBrush.source(d.doc, layer: nil, sampleAll: true, renderer: r), let whole = PixelPatch(cgImage: all) else {
                throw AgentError.badArgument("Couldn't read the picture to load the brush from.")
            }
            let sampled = PixelBrush.sample(whole, at: CGPoint(x: n[0], y: n[1]), radius: size / 2, solid: try a.bool("solid"))
            loadSource = sampled
            load = PixelBrush.MixerBrushLoad(reservoir: sampled)
        }
        if try a.bool("clean") { load = PixelBrush.MixerBrushLoad() }
        let loadAfter = !(try a.bool("no_load_after")), cleanAfter = !(try a.bool("no_clean_after"))
        var rects: [JSON] = []
        if let alpha {
            guard kind != .mixer else { throw AgentError.badArgument("The Mixer Brush needs colours; an alpha channel has none.") }
            if sampleAll { throw AgentError.badArgument("“sample_all” goes with a layer: on a channel the stroke reads that channel.") }
            for (i, points) in strokes.enumerated() {
                job.points = points
                job.pen = try pen(points.count)
                guard try DocumentChannels.brush(job, on: alpha.id, in: &d.doc, package: d.package) else { throw AgentError.badArgument("Stroke \(i + 1) is off the canvas.") }
            }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["tool": .string(kind.rawValue), "label": .string(kind.label), "strokes": .number(Double(strokes.count)),
                                                "channel": d.doc.alpha(alpha.id).map { DocChannelTools.describe($0, in: d) } ?? .null])
        }
        for (i, points) in strokes.enumerated() {
            job.points = points
            job.pen = try pen(points.count)
            guard let src = PixelBrush.source(d.doc, layer: l.id, sampleAll: sampleAll, renderer: r) else {
                throw AgentError.badArgument("Couldn't read the picture under the stroke.")
            }
            guard let (img, rect) = PixelBrush.work(job, source: src, brush: &load) else {
                throw AgentError.badArgument("Stroke \(i + 1) is off the canvas.")
            }
            let asset = try d.package.addAsset(image: img, format: d.doc.canvas.pixelFormat)
            var made = PixelBrush.stroke(job, asset: asset, rect: rect, layer: l, in: d.doc, clip: nil)
            made.channels = channels
            PaintOps.append(.stroke(made), to: l.id, in: &d.doc)
            if kind == .mixer { load.afterStroke(load: loadAfter, clean: cleanAfter, source: loadSource) }
            rects.append(.array([rect.minX, rect.minY, rect.width, rect.height].map { .number(Double($0)) }))
        }
        try DocOperations.save(d)
        var out: [String: JSON] = ["tool": .string(kind.rawValue), "label": .string(kind.label), "rect": rects[0],
                                   "strokes": .number(Double(rects.count)), "sampleAll": .bool(sampleAll)]
        if rects.count > 1 { out["rects"] = .array(rects) }
        if kind == .mixer {
            out["preset"] = .string(PixelBrush.MixerPreset.matching(job.mixer)?.label ?? "Custom")
            out["mixer"] = .object(["wet": .number((job.mixer.wet * 100).rounded()), "load": .number((job.mixer.load * 100).rounded()),
                                    "mix": .number((job.mixer.mix * 100).rounded()), "flow": .number((job.mixer.flow * 100).rounded())])
            out["brush"] = .object(["loaded": .bool(load.reservoir != nil), "amount": .number((load.amount * 1000).rounded() / 1000),
                                    "dirty": .bool(load.pickup != nil)])
        }
        return try DocOperations.result(d, out, layer: l.id)
    }
}
