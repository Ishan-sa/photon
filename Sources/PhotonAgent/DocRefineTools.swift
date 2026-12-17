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
             Photoshop's Select and Mask on a layer's existing layer mask: the mask's edge is recomputed from the picture's colours in a band radius px wide either side of it (hair and fur included; smart narrows the band along crisp edges), then smooth rounds off a jagged outline, feather softens it, contrast hardens it and shift moves it out (+) or in (−). The layer's own pixels (masks off) are read; layers without pixels read the composite. The result replaces the mask as a frozen raster in the mask's own space (its old feather and density are baked in). Keys: \(keysHelp). Sizes are canvas px at 100%.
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
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "set"], aliases: ["shift-edge": "shift", "smart-radius": "smart"], run: run),
    ]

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

    static func settings(_ a: Arguments) throws -> RefineEdgeSettings {
        var s = RefineEdgeSettings()
        do { try apply(try pairs(a), to: &s) } catch let e as BadValue { throw AgentError.badArgument(e.description) }
        if let r = try a.optDouble("radius") { s.radius = r }
        if let v = try a.optDouble("smooth") { s.smooth = v }
        if let v = try a.optDouble("feather") { s.feather = v }
        if let v = try a.optDouble("contrast") { s.contrast = v }
        if let v = try a.optDouble("shift") { s.shiftEdge = v }
        if a.has("smart") { s.smartRadius = try a.bool("smart") }
        return s.clamped
    }

    static func describe(_ s: RefineEdgeSettings) -> JSON {
        ["radius": .number(s.radius), "smartRadius": .bool(s.smartRadius), "smooth": .number(s.smooth), "feather": .number(s.feather),
         "contrast": .number(s.contrast), "shiftEdge": .number(s.shiftEdge)]
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let s = try settings(a)
        guard l.mask != nil else { throw AgentError.badArgument(RefineEdgeError.noMask(l.name).errorDescription ?? "No layer mask.") }
        let r = DocumentRenderer(package: d.package)
        let m = try RefineEdgeDocument.refineMask(layer: l.id, in: &d.doc, renderer: r, settings: s)
        try DocOperations.save(d)
        var edge = 0
        for v in m.values where v > 0.02 && v < 0.98 { edge += 1 }
        return try DocOperations.result(d, ["refined": true, "settings": describe(s),
                                            "matte": ["width": .number(Double(m.width)), "height": .number(Double(m.height)),
                                                      "selectedPixels": .number(Double(m.selectedCount)), "softEdgePixels": .number(Double(edge))]],
                                        layer: l.id)
    }
}
