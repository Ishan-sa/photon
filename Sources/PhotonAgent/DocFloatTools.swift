import Foundation
import PhotonCore

/// 32 Bits/Channel documents for photon-cli and MCP: `doc hdr-toning` (Image ▸ Adjustments ▸ HDR Toning, and the way down to
/// 8 or 16 bits) and `doc preview-32` (View ▸ 32-bit Preview Options). `doc mode --bits 32` makes one.
enum DocFloatTools {
    private static func num(_ d: String) -> JSON { .object(["type": "number", "description": .string(d)]) }

    /// HDR Toning's own settings, for `doc hdr-toning`, `doc merge-hdr` and `doc hdr-presets`.
    static let settings: [String: JSON] = [
        "preset": .object(["type": "string", "description": "Start from an HDR Toning preset (see doc hdr-presets); the settings given with it change it."]),
        "method": .object(["type": "string", "description": "local-adaptation (default), equalize-histogram, exposure-and-gamma or highlight-compression.",
                           "enum": ["local-adaptation", "equalize-histogram", "exposure-and-gamma", "highlight-compression"]]),
        "exposure": num("exposure-and-gamma, local-adaptation: stops, -20 to 20 (default 0)."), "gamma": num("exposure-and-gamma, local-adaptation: 0.1 to 10 (default 1)."),
        "radius": num("local-adaptation, Edge Glow: 1 to 500 px (default 35)."), "strength": num("local-adaptation, Edge Glow: 0.1 to 4 (default 0.52)."),
        "smooth_edges": .object(["type": "boolean", "description": "local-adaptation: Smooth Edges."]),
        "detail": num("local-adaptation: -30 to 300 % (default 30)."), "shadow": num("local-adaptation: -100 to 100 %."), "highlight": num("local-adaptation: -100 to 100 %."),
        "vibrance": num("local-adaptation: -100 to 100 % (default 20)."), "saturation": num("local-adaptation: -100 to 100 % (default 20)."),
        "curve": .object(["type": ["array", "string"], "description": "local-adaptation: the Toning Curve, x,y pairs 0-255, e.g. 0,0,64,50,255,255.", "items": ["type": "number"]]),
    ]

    static let all: [Tool] = [
        Tool(name: "photon_doc_hdr_toning", command: "doc hdr-toning",
             summary: "Image ▸ Adjustments ▸ HDR Toning: brings light of any range into black to white. It flattens the document onto white, as in Photoshop. With bits it is also how a 32 Bits/Channel document becomes an 8- or 16-bit one with what is brighter than white kept (doc mode --bits just ends it at white, layers kept). Methods: exposure-and-gamma, highlight-compression and equalize-histogram (no options), local-adaptation (default). The names and ranges are Photoshop's; the maths is Photon's own.",
             properties: [
                "doc": DocTools.doc,
                "bits": .object(["type": "integer", "description": "The document's bits per channel afterwards: 8, 16 or 32 (default: as it is).", "enum": [8, 16, 32]]),
             ].merging(settings) { a, _ in a }, required: ["doc"], positionals: ["doc", "method"], aliases: [:], run: toning),
        Tool(name: "photon_doc_float_preview", command: "doc preview-32",
             summary: "View ▸ 32-bit Preview Options: how a 32 Bits/Channel document is shown on the screen, in doc render and in 8- and 16-bit exports. It doesn't change the picture. Without options: the current ones.",
             properties: [
                "doc": DocTools.doc,
                "method": .object(["type": "string", "description": "exposure-and-gamma (default) or highlight-compression.", "enum": ["exposure-and-gamma", "highlight-compression"]]),
                "exposure": num("Stops, -20 to 20."), "gamma": num("0.1 to 10."),
             ], required: ["doc"], positionals: ["doc"], aliases: [:], run: preview),
    ]

    private static func value(_ a: Arguments, _ k: String, _ r: ClosedRange<Double>) throws -> Double? {
        guard let v = try a.optDouble(k) else { return nil }
        try Operations.checkRange(k, v, r)
        return v
    }

    /// The toning the settings ask for.
    static func tone(_ a: Arguments) throws -> HDRToning {
        var t = HDRToning()
        if let n = try a.optString("preset") {
            do { t = try HDRToningPresetStore().find(n).toning } catch { throw AgentError.badArgument("\(error.localizedDescription) There are: \(HDRToningPresetStore().all().map(\.name).joined(separator: ", ")).") }
        }
        if let m = try a.optString("method") {
            guard let v = HDRToning.Method.parse(m) else { throw AgentError.badArgument("“method” is local-adaptation, equalize-histogram, exposure-and-gamma or highlight-compression.") }
            t.method = v
        }
        let tone = ["exposure", "gamma"], local = ["radius", "strength", "smooth_edges", "detail", "shadow", "highlight", "vibrance", "saturation", "curve"]
        for k in tone + local where a.has(k) && !(t.method == .localAdaptation || t.method == .exposureAndGamma && tone.contains(k)) {
            throw AgentError.badArgument("“\(k)” doesn't go with \(t.method.label).")
        }
        t.exposure = try value(a, "exposure", -20...20) ?? t.exposure; t.gamma = try value(a, "gamma", 0.1...10) ?? t.gamma
        t.radius = try value(a, "radius", 1...500) ?? t.radius; t.strength = try value(a, "strength", 0.1...4) ?? t.strength
        t.detail = try value(a, "detail", -30...300) ?? t.detail; t.shadow = try value(a, "shadow", -100...100) ?? t.shadow
        t.highlight = try value(a, "highlight", -100...100) ?? t.highlight; t.vibrance = try value(a, "vibrance", -100...100) ?? t.vibrance
        t.saturation = try value(a, "saturation", -100...100) ?? t.saturation
        if a.has("smooth_edges") { t.smoothEdges = try a.bool("smooth_edges") }
        if a.has("curve") {
            let n = try a.numbers(a.raw["curve"] ?? .null, "curve")
            guard n.count >= 4, n.count % 2 == 0, n.count <= 32, n.allSatisfy({ (0...255).contains($0) }) else { throw AgentError.badArgument("“curve” is 2 to 16 points: x1,y1,x2,y2,… each 0-255.") }
            t.curve = stride(from: 0, to: n.count, by: 2).map { CurvePoint(n[$0], n[$0 + 1]) }.sorted { $0.x < $1.x }
        }
        return t
    }

    static func toning(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let t = try tone(a)
        let before = d.doc.canvas, bits = try a.optInt("bits") ?? before.bitDepth
        guard [8, 16, 32].contains(bits) else { throw AgentError.badArgument("bits is 8, 16 or 32.") }
        do { try DocumentMode.tone(&d.doc, t, to: bits, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["before": .string(before.modeLabel), "after": .string(d.doc.canvas.modeLabel), "method": .string(t.method.label)])
    }

    static func preview(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        guard d.doc.canvas.isFloat else { throw AgentError.badArgument("32-bit Preview Options are for 32 Bits/Channel documents; this one is \(d.doc.canvas.modeLabel).") }
        var p = d.doc.canvas.floatPreview ?? FloatPreview()
        let was = p
        if let m = try a.optString("method") {
            switch HDRToning.Method.parse(m) {
            case .exposureAndGamma: p.method = .exposureAndGamma
            case .highlightCompression: p.method = .highlightCompression
            default: throw AgentError.badArgument("“method” is exposure-and-gamma or highlight-compression.")
            }
        }
        if p.method == .highlightCompression, a.has("exposure") || a.has("gamma") { throw AgentError.badArgument("exposure and gamma go with exposure-and-gamma.") }
        p.exposure = try value(a, "exposure", -20...20) ?? p.exposure
        p.gamma = try value(a, "gamma", 0.1...10) ?? p.gamma
        if p != was { d.doc.canvas.floatPreview = p == FloatPreview() ? nil : p; try DocOperations.save(d) }
        return try DocOperations.result(d, ["method": .string(p.method.label), "exposure": .number(p.exposure), "gamma": .number(p.gamma)])
    }

    // MARK: What these documents don't have

    /// Commands for 8 and 16 bits only, by their names in Photoshop.
    static let without: [String: String] = [
        "doc liquify": "Liquify", "doc generative-fill": "Generative Fill", "doc generate-image": "Generate Image", "doc content-aware-fill": "Content-Aware Fill",
        "doc content-aware-scale": "Content-Aware Scale", "doc content-aware-move": "Content-Aware Move", "doc puppet-warp": "Puppet Warp", "doc perspective-warp": "Perspective Warp", "doc sky-replace": "Sky Replacement",
        "doc neural": "Neural Filters", "doc vanishing-point": "Vanishing Point", "doc shadows-highlights": "Shadows/Highlights", "doc replace-color": "Replace Color",
        "doc match-color": "Match Color", "doc equalize": "Equalize", "doc apply-image": "Apply Image", "doc calculations": "Calculations", "doc color-lookup": "Color Lookup",
        "doc auto": "Auto Tone, Auto Contrast and Auto Color",
    ]

    /// Refuses such a command on a 32 Bits/Channel document, before it does anything.
    static func check(_ command: String, _ a: Arguments) throws {
        guard let label = without[command], let p = a.raw["doc"]?.string else { return }
        let url = Operations.path(p)
        guard DocumentPackage.isDocument(url), let d = try? DocumentPackage(directory: url).read(), d.canvas.isFloat else { return }
        throw AgentError.badArgument(FloatDocumentError.command(label).localizedDescription)
    }

    /// Refuses an edit that put something in a 32 Bits/Channel document that it doesn't have. What was there before may stay.
    static func check(_ doc: PhotonDocument, from old: PhotonDocument?) throws {
        guard doc.canvas.isFloat, let old, old.canvas.isFloat else { return }
        func limits(_ d: PhotonDocument) -> [(String, Error)] {
            d.allLayers.flatMap { l -> [(String, Error)] in
                var o: [(String, Error)] = []
                if case .adjustment(let a) = l.content, !a.kind.inFloat { o.append(("\(l.id) \(a.kind)", ModeLimit.adjustment(a.kind, d.canvas))) }
                if !BlendMode.inFloat.contains(l.blend) { o.append(("\(l.id) \(l.blend)", ModeLimit.blend(l.blend, d.canvas))) }
                for f in l.filters where !f.kind.inFloat { o.append(("\(l.id) \(f.id)", ModeLimit.filter(f.kind, d.canvas))) }
                return o
            }
        }
        let had = Set(limits(old).map(\.0))
        if let new = limits(doc).first(where: { !had.contains($0.0) }) { throw AgentError.badArgument(new.1.localizedDescription) }
    }
}
