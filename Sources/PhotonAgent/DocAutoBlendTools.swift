import Foundation
import PhotonCore

/// `doc auto-blend` / photon_doc_auto_blend: Edit ▸ Auto-Blend Layers.
enum DocAutoBlendTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocAutoAlignTools.prop(type, description, extra) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_auto_blend", command: "doc auto-blend",
             summary: "Photoshop's Edit ▸ Auto-Blend Layers: gives two or more layers masks that show each where it is the best of them. panorama hides the edges between overlapping pictures; stack shows the sharpest layer at each place (focus stacking). Line the layers up first with doc auto-align. Seamless Tones and Colors, on unless no_tones, evens out brightness and colour: the layers it changes become pixel layers (listed in “toned”); layers that already match keep their pixels. The masks can be edited or deleted.",
             properties: [
                "doc": DocTools.doc,
                "layers": prop(["array", "string"], "Two or more layers: names, ids or #rows (default: every pixel layer and smart object).", ["items": ["type": "string"]]),
                "method": prop("string", "panorama or stack (default: stack when the layers lie on top of each other, else panorama).", ["enum": ["panorama", "stack"]]),
                "no_tones": prop("boolean", "Without Seamless Tones and Colors: masks only, no pixel changed."),
                "fill": prop("boolean", "Content Aware Fill Transparent Areas: a merged layer on top with the canvas's empty edges filled."),
             ], required: ["doc"], positionals: ["doc", "layers"], aliases: ["layer": "layers"], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let ids = try DocAutoAlignTools.layers(a, d.doc)
        var o = AutoBlend.Options(method: AutoBlend.suggested(ids, in: d.doc))
        if let m = try a.optString("method") {
            guard let v = AutoBlend.Method(rawValue: m.lowercased()) else { throw AgentError.badArgument("“method” is panorama or stack.") }
            o.method = v
        }
        o.seamlessTones = try !a.bool("no_tones"); o.fill = try a.bool("fill")
        let r: AutoBlend.Result
        do { r = try AutoBlend.blend(ids, options: o, in: &d.doc, renderer: DocumentRenderer(package: d.package), cancelled: { Task.isCancelled }) }
        catch let e as AutoAlign.Failure { throw AgentError.badArgument(e.localizedDescription) }
        try DocOperations.save(d)
        func name(_ id: UUID) -> JSON { .string(d.doc.layer(id)?.name ?? id.uuidString) }
        var out: [String: JSON] = ["doc": .string(d.url.path), "method": .string(o.method.rawValue), "masked": .array(r.masked.map(name)), "toned": .array(r.toned.map(name))]
        if let f = r.filled { out["filled"] = name(f) }
        return ToolOutput(.object(out))
    }
}
