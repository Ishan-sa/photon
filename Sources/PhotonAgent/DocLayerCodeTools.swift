import Foundation
import PhotonCore

/// `doc code` (Layer ▸ Copy CSS and Copy SVG) and `doc mask-objects` (Layer ▸ Mask All Objects).
enum DocLayerCodeTools {
    private static func prop(_ type: JSON, _ d: String, _ extra: [String: JSON] = [:]) -> JSON { DocColorTools.prop(type, d, extra) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_code", command: "doc code",
             summary: "Layer ▸ Copy CSS and Copy SVG: layers as web code, in the result's “code” (or in the file `out`). css: a rule per layer, topmost first, with its place, size, fill or gradient, corners, border, type settings, opacity, blend mode and shadows; a pixel layer's rule names a picture you export yourself. svg: one drawing cropped to the layers; shapes and plain type stay vectors and text, and anything SVG can't say (photos, brush strokes, masks, most effects) goes in as a PNG at full size. Colours are sRGB. Changes nothing in the document.",
             properties: [
                "doc": DocTools.doc,
                "layers": prop(["array", "string"], "The layers (names, ids or #n); a group stands for what's in it.", ["items": ["type": "string"]]),
                "kind": prop("string", "css or svg.", ["enum": ["css", "svg"]]),
                "out": prop("string", "Write it to this file instead."), "existing": ExportArguments.existingProp,
             ], required: ["doc", "kind", "layers"], positionals: ["doc", "kind", "layers"], aliases: [:], run: code),
        Tool(name: "photon_doc_mask_objects", command: "doc mask-objects",
             summary: "Layer ▸ Mask All Objects: finds every object in a layer and puts an empty group for each above it, masked to the object (“Object 1” is the biggest). What goes into a group shows only on its object. Runs on this Mac.",
             properties: ["doc": DocTools.doc, "layer": DocTools.layer],
             required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: maskObjects),
    ]

    static func code(_ a: Arguments) throws -> ToolOutput {
        let d = try DocOperations.open(a)
        let ids = try a.strings("layers").map { try DocOperations.resolve(d.doc, $0).id }
        guard !ids.isEmpty else { throw AgentError.badArgument("Name the layers.") }
        guard let kind = LayerWebCode.Kind(rawValue: (try a.string("kind")).lowercased()) else { throw AgentError.badArgument("kind is css or svg.") }
        guard !d.doc.canvas.isFlat else { throw AgentError.badArgument("A \(d.doc.canvas.modeLabel) document has no layers to copy.") }
        let r = DocumentRenderer(package: d.package)
        guard let text = kind == .css ? LayerWebCode.css(ids, in: d.doc, renderer: r) : LayerWebCode.svg(ids, in: d.doc, renderer: r), !text.isEmpty else {
            throw AgentError.badArgument("These layers show nothing to copy.")
        }
        var o: [String: JSON] = ["kind": .string(kind.rawValue), "bytes": .number(Double(text.utf8.count))]
        if let out = try a.optString("out") {
            let url = Operations.path(out)
            try SafeFiles.checkOutput(url, madeFrom: d.doc.sourceFiles)
            guard let to = ExportArguments.place(url, try ExportArguments.existing(a)) else {
                return ToolOutput(["skipped": true, "path": .string(url.path), "note": "A file with this name is already there, so nothing was saved."])
            }
            try DocOperations.write(Data(text.utf8), to: to, madeFrom: d.doc.sourceFiles)
            o["path"] = .string(to.path)
        } else { o["code"] = .string(text) }
        return ToolOutput(.object(o))
    }

    static func maskObjects(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard !d.doc.canvas.isFlat else { throw AgentError.badArgument("Mask All Objects needs a document with layers; this one is \(d.doc.canvas.modeLabel).") }
        let made: [UUID]
        do { made = try ObjectMasks.maskAll(l.id, in: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch let e as ObjectMasks.Problem {
            throw AgentError.badArgument(e.localizedDescription)
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["done": "Mask All Objects", "groups": .array(made.compactMap { id in d.doc.layer(id).map { .string($0.name) } })])
    }
}
