import Foundation
import PhotonCore

/// `photon-cli doc refine-mask <doc> <layer> radius=10 smooth=2 feather=1 contrast=0 shift=0 [--smart]`
/// and the `photon_doc_refine_mask` MCP tool: Select and Mask's refinement on a layer's mask, with
/// the same engine as the app's workspace.
enum DocRefineTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let keysHelp = "radius (px, 0–250), smooth (0–100), feather (px, 0–1000), contrast (%, 0–100), shift (%, −100–100), smart (on/off)"

    static let all: [Tool] = [
        Tool(name: "photon_doc_refine_mask", command: "doc refine-mask",
             summary: """
             Photoshop's Select and Mask: refines a layer's mask, or a selection, and puts the result where `output` says. The edge is recomputed from the picture's colours in a band radius px wide either side of it (hair and fur included; smart narrows the band along crisp edges), then smooth rounds off a jagged outline, feather softens it, contrast hardens it and shift moves it out (+) or in (−). output: layer-mask (default with no selection: replaces the layer's mask, with its old feather and density baked in), selection (default with a selection: saves it as `name`), new-layer (the cut-out pixels on a new layer, the original hidden), new-layer-with-mask, or new-document (`out`). decontaminate replaces the colour fringe along the edge, on the new-… outputs. Without a selection the layer needs a mask (doc mask). All zeros leaves the edge as it is.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "set": prop(["array", "object", "string"], "key=value strings (radius=10 smooth=2…), or an object {radius: 10, …}.", ["items": ["type": "string"]]),
                "radius": prop("number", "Edge Detection radius, px."),
                "smooth": prop("number", "Smooth, 0–100."),
                "feather": prop("number", "Feather, px."),
                "contrast": prop("number", "Contrast, %."),
                "shift": prop("number", "Shift Edge, % (−100…100)."),
                "smart": prop("boolean", "Smart Radius."),
                "selection": SelectionSpec.prop("Start from this selection instead of the layer's mask."),
                "output": prop("string", "selection, layer-mask, new-layer, new-layer-with-mask or new-document.", ["enum": .array(outputs.map { .string($0.0) })]),
                "decontaminate": prop("number", "Decontaminate Colors: amount, 1–100 % (Photoshop's default is 50 when it's on)."),
                "name": prop("string", "output selection: the saved selection's name (default Alpha 1…; an existing one is replaced)."),
                "out": prop("string", "output new-document: where to save it (.photon)."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "set"], aliases: ["shift-edge": "shift", "smart-radius": "smart"], run: run),
    ]

    static let outputs: [(String, RefineOutput)] = [("selection", .selection), ("layer-mask", .layerMask), ("new-layer", .newLayer), ("new-layer-with-mask", .newLayerWithMask),
                                                    ("new-document", .newDocument)]

    struct BadValue: Error, CustomStringConvertible { let description: String }

    /// key=value pairs onto settings.
    static func apply(_ pairs: [(String, String)], to s: inout RefineEdgeSettings) throws {
        for (k, raw) in pairs {
            func number() throws -> Double {
                let t = raw.lowercased().replacingOccurrences(of: "px", with: "").replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
                guard let n = Double(t) else { throw BadValue(description: "“\(k)=\(raw)”: \(k) takes a number.") }
                return n
            }
            switch k.lowercased().replacingOccurrences(of: "-", with: "_") {
            case "radius": s.radius = try number()
            case "smooth": s.smooth = try number()
            case "feather": s.feather = try number()
            case "contrast": s.contrast = try number()
            case "shift", "shift_edge", "shiftedge": s.shiftEdge = try number()
            case "smart", "smart_radius", "smartradius":
                switch raw.lowercased() {
                case "on", "true", "yes", "1": s.smartRadius = true
                case "off", "false", "no", "0": s.smartRadius = false
                default: throw BadValue(description: "“\(k)=\(raw)”: smart is on or off.")
                }
            default:
                throw BadValue(description: "“\(k)”: the keys are \(keysHelp).")
            }
        }
    }

    static func pairs(_ a: Arguments) throws -> [(String, String)] {
        guard let v = a.raw["set"], !v.isNull else { return [] }
        if case .object(let o) = v {
            return o.sorted { $0.key < $1.key }.map { k, j in
                (k.lowercased(), j.string ?? j.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? j.bool.map { $0 ? "on" : "off" } ?? "")
            }
        }
        let words = try a.strings("set").flatMap { $0.split(separator: ",").map(String.init) }
        return try words.map { w in
            guard let eq = w.firstIndex(of: "=") else { throw AgentError.badArgument("“\(w)”: expected key=value (\(keysHelp)).") }
            return (String(w[..<eq]).trimmingCharacters(in: .whitespaces).lowercased(), String(w[w.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
        }
    }

    /// The settings asked for that `settings` had to bring into range.
    static func beyondRange(_ a: Arguments) throws -> [String] {
        let raw = try asked(a), s = raw.clamped
        return [("radius", raw.radius, s.radius), ("smooth", raw.smooth, s.smooth), ("feather", raw.feather, s.feather), ("contrast", raw.contrast, s.contrast),
                ("shift", raw.shiftEdge, s.shiftEdge)].filter { $0.1 != $0.2 }.map { "\($0.0) \($0.2)" }
    }

    static func settings(_ a: Arguments) throws -> RefineEdgeSettings { try asked(a).clamped }

    private static func asked(_ a: Arguments) throws -> RefineEdgeSettings {
        var s = RefineEdgeSettings()
        do { try apply(try pairs(a), to: &s) } catch let e as BadValue { throw AgentError.badArgument(e.description) }
        if let r = try a.optDouble("radius") { s.radius = r }
        if let v = try a.optDouble("smooth") { s.smooth = v }
        if let v = try a.optDouble("feather") { s.feather = v }
        if let v = try a.optDouble("contrast") { s.contrast = v }
        if let v = try a.optDouble("shift") { s.shiftEdge = v }
        if a.has("smart") { s.smartRadius = try a.bool("smart") }
        return s
    }

    static func describe(_ s: RefineEdgeSettings) -> JSON {
        ["radius": .number(s.radius), "smartRadius": .bool(s.smartRadius), "smooth": .number(s.smooth), "feather": .number(s.feather),
         "contrast": .number(s.contrast), "shiftEdge": .number(s.shiftEdge)]
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        var s = try settings(a)
        let start = try await SelectionSpec.from(a, in: d)
        s.output = start == nil ? .layerMask : .selection
        if let o = try a.optString("output") {
            guard let v = outputs.first(where: { $0.0 == o.lowercased().replacingOccurrences(of: "_", with: "-") }) else { throw AgentError.badArgument("“output” is \(outputs.map(\.0).joined(separator: ", ")).") }
            s.output = v.1
        }
        if let v = try a.optDouble("decontaminate") {
            try Operations.checkRange("decontaminate", v, 1...100)
            guard s.output.allowsDecontaminate else { throw AgentError.badArgument("Decontaminate Colors changes pixels: use output new-layer, new-layer-with-mask or new-document.") }
            s.decontaminate = true
            s.decontaminateAmount = v
        }
        if a.has("name"), s.output != .selection { throw AgentError.badArgument("“name” goes with output selection.") }
        if a.has("out") != (s.output == .newDocument) { throw AgentError.badArgument(s.output == .newDocument ? "output new-document needs “out”: where to save it." : "“out” goes with output new-document.") }
        guard start != nil || l.mask != nil else { throw AgentError.badArgument(RefineEdgeError.noMask(l.name).errorDescription ?? "No layer mask.") }

        let r = DocumentRenderer(package: d.package), edge = DocumentSelection.rasterMaxEdge
        let size = RefineEdgeDocument.size(d.doc.canvas, maxEdge: edge)
        let input = start.map { RefineEdgeDocument.matte(selection: $0.mask, package: d.package, width: size.width, height: size.height) }
            ?? RefineEdgeDocument.matte(maskOf: l.id, in: d.doc, renderer: r, width: size.width, height: size.height)
        guard let input else { throw AgentError.badArgument(RefineEdgeError.noMask(l.name).errorDescription ?? "No layer mask.") }
        // a selection is refined on the composite, a mask on its layer's own pixels, as in the workspace
        let reads: UUID? = start == nil ? l.id : nil
        let src = RefineEdgeDocument.source(layer: reads, in: d.doc, renderer: r, maxEdge: edge)
        let m = RefineEdge.refine(image: src, matte: input, settings: s, scale: Double(size.scale))
        let pixels = RefineEdgeDocument.needsPixels(s)
            ? RefineEdgeDocument.outputPixels(source: src, matte: m, settings: s, scale: Double(size.scale), layer: reads, in: d.doc, renderer: r, maxEdge: edge) : nil
        var o: [String: JSON] = ["refined": true, "settings": describe(s), "output": .string(outputs.first { $0.1 == s.output }?.0 ?? "")]
        var notes = start?.notes ?? []
        let beyond = try beyondRange(a)
        if !beyond.isEmpty { notes.append("Out of Photoshop's range, so the nearest value was used: \(beyond.joined(separator: ", ")) (\(keysHelp)).") }
        var soft = 0
        for v in m.values where v > 0.02 && v < 0.98 { soft += 1 }
        o["matte"] = ["width": .number(Double(m.width)), "height": .number(Double(m.height)), "selectedPixels": .number(Double(m.selectedCount)), "softEdgePixels": .number(Double(soft))]
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        switch s.output {
        case .selection:
            let mask = try RefineEdgeDocument.selection(m, into: d.package)
            let name = try a.optString("name") ?? "Alpha \(d.doc.savedSelections.count + 1)"
            if let old = SelectionSpec.named(name, in: d.doc), let i = d.doc.savedSelections.firstIndex(where: { $0.id == old.id }) { d.doc.savedSelections[i].mask = mask }
            else { d.doc.savedSelections.append(NamedSelection(name: name, mask: mask)) }
            o["saved"] = .string(name)
            try DocOperations.save(d)
            return try DocOperations.result(d, o)
        case .newDocument:
            guard let pixels else { throw AgentError.badArgument("Couldn't make the new document's pixels.") }
            var out = Operations.path(try a.string("out"))
            if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out = out.appendingPathExtension(DocumentPackage.pathExtension) }
            guard !FileManager.default.fileExists(atPath: out.path) else { throw AgentError.badArgument("\(out.path) already exists; choose another name.") }
            let package = DocumentPackage(directory: out)
            let made = DocOperations.Doc(package: package, doc: try RefineEdgeDocument.newDocument(m, pixels: pixels, asMask: s.decontaminate, canvas: d.doc.canvas, package: package))
            try DocOperations.save(made)
            o["from"] = .string(d.url.path)
            return try DocOperations.result(made, o, layer: made.doc.layers.last?.id)
        default:
            let id = try RefineEdgeDocument.apply(m, pixels: pixels, output: s.output, layer: l.id, in: &d.doc, package: d.package)
            try DocOperations.save(d)
            return try DocOperations.result(d, o, layer: id)
        }
    }
}
