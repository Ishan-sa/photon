import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc pixel-brush <doc> <layer> <tool> x1,y1,x2,y2,… [--size … --hardness … --strength … --mode …
/// --sample-all --no-protect-detail --finger --color … --wet … --load … --mix … --flow …]` and the
/// `photon_doc_pixel_brush` MCP tool: Photoshop's Blur, Sharpen, Smudge and Mixer Brush on a pixel
/// layer. The stroke is worked out on the pixels it touches and kept as one stroke in the layer.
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
             Blur, Sharpen, Smudge or Mixer Brush strokes on a pixel layer that covers the canvas (doc add-layer --paint makes one), like Photoshop's tools of those names. tool: blur, sharpen, smudge or mixer. points: x1,y1,x2,y2,… in canvas px. size (brush diameter px, default 40), hardness 0–100 (50). Blur / Sharpen / Smudge: strength 1–100 (50), mode (normal, darken, lighten, hue, saturation, color, luminosity), sample_all (read the composite of all visible layers instead of the layer's own pixels: paint an empty layer above the picture), protect_detail (Sharpen, default on), finger (Smudge's Finger Painting: starts with color). Mixer: color (the reservoir, default black), wet, load, mix, flow 0–100 (50, 50, 50, 100), sample_all. The stroke is kept as one item in the layer (undoable in the app).
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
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
             ], required: ["doc", "layer", "tool", "points"], positionals: ["doc", "layer", "tool", "points"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard case .paint = l.content, PixelBrush.coversCanvas(l, d.doc) else {
            throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): these tools paint a pixel layer that covers the canvas. "
                                         + "Make one with doc add-layer <doc> --paint and use sample_all to work on the picture below it.")
        }
        if let why = PaintOps.refusal(l, tool: "pixel brush") { throw AgentError.badArgument(why) }
        let name = try a.string("tool").lowercased()
        guard let kind = PixelBrush.Kind(rawValue: name == "mixer-brush" || name == "mixerbrush" ? "mixer" : name) else {
            throw AgentError.badArgument("tool: blur, sharpen, smudge or mixer.")
        }
        let n = try DocOperations.numberList(try a.strings("points").joined(separator: ","), "points")
        guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("points: x1,y1,x2,y2,… in canvas px.") }
        let pts = stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }
        func num(_ k: String, _ def: Double, _ r: ClosedRange<Double>) throws -> Double {
            let v = try a.optDouble(k) ?? def
            try Operations.checkRange(k, v, r)
            return v
        }
        let size = try num("size", 40, 1...5000)
        var job = PixelBrush.Job(kind: kind, points: pts, radius: size / 2)
        job.hardness = try num("hardness", 50, 0...100)
        job.strength = try num("strength", 50, 1...100)
        job.protectDetail = !(try a.bool("no_protect_detail"))
        let color = try a.optString("color").map(DocOperations.color) ?? .black
        if let m = try a.optString("mode") {
            guard let bm = BlendMode.parse(m), PixelBrush.modes.contains(bm) else {
                throw AgentError.badArgument("mode: " + PixelBrush.modes.map { $0.label.lowercased() }.joined(separator: ", ") + ".")
            }
            job.mode = bm
        }
        if try a.bool("finger") { job.finger = color }
        job.mixer = PixelBrush.Mixer(wet: try num("wet", 50, 0...100) / 100, load: try num("load", 50, 1...100) / 100,
                                     mix: try num("mix", 50, 0...100) / 100, flow: try num("flow", 100, 1...100) / 100)
        let sampleAll = try a.bool("sample_all")
        let r = DocumentRenderer(package: d.package)
        guard let src = PixelBrush.source(d.doc, layer: l.id, sampleAll: sampleAll, renderer: r) else {
            throw AgentError.badArgument("Couldn't read the picture under the stroke.")
        }
        var load = PixelBrush.MixerBrushLoad.color(color)
        guard let (img, rect) = PixelBrush.work(job, source: src, brush: &load) else {
            throw AgentError.badArgument("The stroke is off the canvas.")
        }
        let asset = try d.package.addAsset(image: img, format: d.doc.canvas.pixelFormat)
        PaintOps.append(.stroke(PixelBrush.stroke(job, asset: asset, rect: rect, layer: l, in: d.doc, clip: nil)), to: l.id, in: &d.doc)
        try DocOperations.save(d)
        return try DocOperations.result(d, ["tool": .string(kind.rawValue), "label": .string(kind.label),
                                            "rect": .array([rect.minX, rect.minY, rect.width, rect.height].map { .number(Double($0)) }),
                                            "sampleAll": .bool(sampleAll)], layer: l.id)
    }
}
