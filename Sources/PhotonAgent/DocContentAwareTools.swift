import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc content-aware-fill` (and its MCP tool): Edit ▸ Content-Aware Fill on a Compose
/// document, with the Content-Aware Fill workspace's settings.
enum DocContentAwareTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_content_aware_fill", command: "doc content-aware-fill",
             summary: "Edit ▸ Content-Aware Fill: the selection (a rectangle, ellipse or polygon in canvas px) is filled from the rest of the picture as Photoshop's Content-Aware Fill workspace does, with its Sampling Area (auto: similar surroundings; rectangular: a box around the selection; custom: only the sample rectangles), Color Adaptation, Rotation Adaptation, Scale and Mirror. The fill reads the layers up to the given one (all when omitted) and goes to a new layer masked by the selection (default), the current layer or a duplicate of it.",
             properties: [
                "doc": DocTools.doc, "channels": DocChannelTools.channelsProp,
                "layer": prop("string", "The active layer: the fill sees it and the layers below (default the top layer). Or channel:<name> or mask:<layer>: that channel or layer mask is filled from itself, and no layer is added."),
                "selection": SelectionSpec.prop("The area to fill (or give rect, ellipse or polygon)."),
                "rect": prop(["array", "string"], "The selection: x,y,w,h in canvas px.", ["items": ["type": "number"]]),
                "ellipse": prop(["array", "string"], "An elliptical selection in the box x,y,w,h (canvas px).", ["items": ["type": "number"]]),
                "polygon": prop(["array", "string"], "A polygon selection: x1,y1,x2,y2,… (canvas px).", ["items": ["type": "number"]]),
                "sampling": prop("string", "auto (default), rectangular or custom.", ["enum": ["auto", "rectangular", "custom"]]),
                "sample": prop(["array", "string"], "Rectangles painted with the Sampling Brush: x,y,w,h (canvas px), several in a row.", ["items": ["type": "number"]]),
                "color": prop("string", "Color Adaptation: none, default (default), high or veryHigh.", ["enum": ["none", "default", "high", "veryHigh"]]),
                "rotation": prop("string", "Rotation Adaptation: none (default), low, medium, high or full.", ["enum": ["none", "low", "medium", "high", "full"]]),
                "scale": prop("boolean", "Scale: patches may grow or shrink."),
                "mirror": prop("boolean", "Mirror: patches may flip horizontally."),
                "output": prop("string", "newLayer (default), currentLayer or duplicateLayer.", ["enum": ["newLayer", "currentLayer", "duplicateLayer"]]),
                "mode": prop("string", "Edit ▸ Fill's Mode: a blend mode (doc blend-modes lists them), for a new layer, a channel or a mask. Default normal."),
                "opacity": prop("number", "Edit ▸ Fill's Opacity, 0-1, for the same (default 1)."),
             ], required: ["doc"], positionals: ["doc"], aliases: [:], run: fill),
    ]

    static func fill(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let grey = try DocContentAwareMoveTools.grey(a, &d)
        let active = try grey != nil ? nil : a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id } ?? d.doc.layers.last?.id
        let canvas = d.doc.size
        let sel: Mask
        let ways = ["selection", "rect", "ellipse", "polygon"].filter { a.has($0) }
        guard ways.count <= 1 else { throw AgentError.badArgument("Give one of \(ways.joined(separator: ", ")).") }
        if let s = try await SelectionSpec.from(a, in: d) { sel = s.mask }
        else if let r = try DocArtboardTools.numbers(a, "rect", count: 4) {
            sel = DocumentSelection.rect(CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), canvas: canvas)
        } else if let r = try DocArtboardTools.numbers(a, "ellipse", count: 4) {
            sel = DocumentSelection.ellipse(CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), canvas: canvas)
        } else if let v = a.raw["polygon"] {
            let n = try a.numbers(v, "polygon")
            guard n.count >= 6, n.count % 2 == 0 else { throw AgentError.badArgument("“polygon” takes x,y pairs: at least three points.") }
            sel = DocumentSelection.polygon(stride(from: 0, to: n.count, by: 2).map { CGPoint(x: n[$0], y: n[$0 + 1]) }, canvas: canvas)
        } else {
            throw AgentError.badArgument("Give the area to fill: selection, rect, ellipse or polygon (canvas px).")
        }
        var s = ContentAwareFillSettings()
        func pick<T: RawRepresentable>(_ k: String, _ v: inout T) throws where T.RawValue == String {
            guard let raw = try a.optString(k) else { return }
            guard let x = T(rawValue: raw) else { throw AgentError.badArgument("“\(raw)” isn't a valid \(k).") }
            v = x
        }
        try pick("sampling", &s.sampling)
        try pick("color", &s.colorAdaptation)
        try pick("rotation", &s.rotation)
        try pick("output", &s.output)
        s.scale = try a.bool("scale")
        s.mirror = try a.bool("mirror")
        var strokes: [ContentAwareSamplingStroke] = []
        if let v = a.raw["sample"] {
            let n = try a.numbers(v, "sample")
            guard !n.isEmpty, n.count % 4 == 0 else { throw AgentError.badArgument("“sample” takes rectangles: x,y,w,h, several in a row.") }
            for k in stride(from: 0, to: n.count, by: 4) {
                // one round stroke along the rectangle's long side, wide enough to cover it
                let r = CGRect(x: n[k], y: n[k + 1], width: n[k + 2], height: n[k + 3])
                let short = min(r.width, r.height)
                let a = r.width >= r.height ? CGPoint(x: r.minX + short / 2, y: r.midY) : CGPoint(x: r.midX, y: r.minY + short / 2)
                let b = r.width >= r.height ? CGPoint(x: r.maxX - short / 2, y: r.midY) : CGPoint(x: r.midX, y: r.maxY - short / 2)
                let st = BrushStroke(points: [CurvePoint(a.x / canvas.width, a.y / canvas.height), CurvePoint(b.x / canvas.width, b.y / canvas.height)],
                                     size: short * 2.squareRoot() / canvas.width, hardness: 1)
                strokes.append(ContentAwareSamplingStroke(add: true, stroke: st))
            }
        }
        var mode = BlendMode.normal
        if let m = try a.optString("mode") {
            guard case .blend(let named)? = FillMode.parse(m) else { throw AgentError.badArgument("“\(m)” isn't a mode for Content-Aware Fill: use a blend mode (doc blend-modes lists them).") }
            mode = try DocOperations.has(named, in: d.doc)
        }
        let opacity = try a.optDouble("opacity") ?? 1
        try Operations.checkRange("opacity", opacity, 0...1)
        let channels = try DocChannelTools.colors(a, grey: grey != nil, in: d)
        if s.output != .newLayer, channels != nil { throw AgentError.badArgument("channels goes with output newLayer.") }
        if s.output != .newLayer, a.has("mode") || a.has("opacity") { throw AgentError.badArgument("mode and opacity go with output newLayer, a channel or a mask.") }
        let renderer = DocumentRenderer(package: d.package)
        if let grey {
            if a.has("output") { throw AgentError.badArgument("“output” is for layers: a channel or a mask is changed itself.") }
            try await DocContentAwareMoveTools.working {
                try DocumentChannels.contentAwareFill(sel, settings: s, strokes: strokes, mode: mode, opacity: opacity, on: grey.id, in: &d.doc, renderer: renderer)
            }
            return try DocContentAwareMoveTools.finish(d, grey, ["filled": .bool(true)], [])
        }
        let fmt = d.doc.canvas.pixelFormat
        let t0 = Date()
        let id: UUID
        do {
            let comp = ContentAwareDocument.composite(d.doc, upTo: active, renderer: renderer)
            let grey = ContentAwareDocument.selectionImage(sel, doc: d.doc, package: d.package)
            let plan = try ContentAwareFillOp.plan(selection: grey, canvas: canvas, settings: s, strokes: strokes,
                                                   maxEdge: ContentAwareFillOp.fullQualityEdge, composite: comp, format: fmt)
            let res = try await ContentAwareFillOp.fill(plan, composite: comp, settings: s, format: fmt)
            id = try ContentAwareDocument.applyFill(res.patch, selection: sel, output: s.output, active: active, in: &d.doc, renderer: renderer)
            if s.output == .newLayer { let c = d.doc; d.doc.update(id) { $0 = c.holding($0, to: channels); $0.blend = mode; $0.opacity = opacity } }
        } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
        let secs = Date().timeIntervalSince(t0)
        try DocOperations.save(d)
        return try DocOperations.result(d, ["filled": .bool(true), "output": .string(s.output.rawValue),
                                            "seconds": .number((secs * 1000).rounded() / 1000)], layer: id)
    }
}
