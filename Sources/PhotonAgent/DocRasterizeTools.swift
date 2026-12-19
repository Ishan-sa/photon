import Foundation
import PhotonCore

/// `photon-cli doc rasterize <doc> <layer> [kind] [--style]` and the `photon_doc_rasterize` MCP tool:
/// Photoshop's Layer ▸ Rasterize submenu (LayerRasterize.swift).
enum DocRasterizeTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let kinds = LayerRasterize.Kind.allCases.map(\.cliName)

    static let all: [Tool] = [
        Tool(name: "photon_doc_rasterize", command: "doc rasterize",
             summary: """
             Layer ▸ Rasterize, as Photoshop: kind type, shape, fill-content or smart-object turns that kind of layer into pixels (a canvas-sized pixel layer that keeps its name, opacity, Fill, blending, masks and layer styles; smart filters are baked in with their filter mask); vector-mask turns the vector mask into a layer mask; layer-style (or --style) bakes the layer's effects, Fill opacity and masks into its pixels (a type, shape, fill or smart object layer becomes pixels too); layer (default) rasterizes the layer whatever kind it is; all-layers every type, shape, fill and smart object layer (no layer needed). Adjustment layers and groups have nothing to rasterize.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "kind": prop("string", "What to rasterize: " + kinds.joined(separator: ", ") + " (default layer).", ["enum": .array(kinds.map { .string($0) })]),
                "style": prop("boolean", "Rasterize ▸ Layer Style (same as kind layer-style)."),
             ], required: ["doc"], positionals: ["doc", "layer", "kind"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        var kind = LayerRasterize.Kind.layer
        if let k = try a.optString("kind") {
            guard let p = LayerRasterize.Kind.named(k) else { throw AgentError.badArgument("“\(k)”: kind is one of \(kinds.joined(separator: ", ")).") }
            kind = p
        }
        if try a.bool("style") { kind = .layerStyle }
        var l: DocLayer?
        if let ref = try a.optString("layer") {
            // "all-layers" as the second word: no layer
            if LayerRasterize.Kind.named(ref) == .allLayers, try a.optString("kind") == nil { kind = .allLayers } else { l = try DocOperations.resolve(d.doc, ref) }
        }
        if kind != .allLayers {
            guard let l else { throw AgentError.badArgument("Name the layer to rasterize (or kind all-layers).") }
            guard LayerRasterize.applies(kind, to: l) else {
                let why = l.locks.all ? "it is locked" : kind == .layerStyle ? "it has no layer style" : "it is a \(l.kindLabel.lowercased())"
                throw AgentError.badArgument("Rasterize ▸ \(kind.label) doesn't apply to “\(l.name)”: \(why).")
            }
        }
        let renderer = DocumentRenderer(package: d.package)
        let done: [UUID]
        do { done = try LayerRasterize.run(kind, l?.id, in: &d.doc, renderer: renderer) } catch {
            throw AgentError.badArgument("Couldn't rasterize: \(error.localizedDescription)")
        }
        try DocOperations.save(d)
        let o: [String: JSON] = ["rasterized": .array(done.compactMap { d.doc.layer($0).map { .string($0.name) } }), "kind": .string(kind.cliName)]
        return try DocOperations.result(d, o, layer: l?.id)
    }
}
