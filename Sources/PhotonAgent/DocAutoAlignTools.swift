import Foundation
import PhotonCore

/// `doc auto-align` / photon_doc_auto_align: Edit ▸ Auto-Align Layers.
enum DocAutoAlignTools {
    static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_auto_align", command: "doc auto-align",
             summary: "Photoshop's Edit ▸ Auto-Align Layers: finds what two or more layers have in common and moves, turns or bends them so that it lies on top of itself, to a fraction of a pixel. Pixel layers and smart objects; no pixel is changed, only where the layers are. The canvas grows to hold them. The layer whose position is locked stays, else the one with most in common with the rest; name one with “reference”.",
             properties: [
                "doc": DocTools.doc,
                "layers": prop(["array", "string"], "Two or more layers: names, ids or #rows (default: every pixel layer and smart object).", ["items": ["type": "string"]]),
                "projection": prop("string", "auto (default: perspective, or cylindrical for a very wide view), perspective (stretched and skewed), cylindrical, spherical, collage (moved, turned, resized) or reposition (only moved).",
                                   ["enum": .array(AutoAlign.Projection.allCases.map { .string($0.rawValue) })]),
                "reference": prop("string", "The layer that stays where it is."),
             ], required: ["doc"], positionals: ["doc", "layers"], aliases: ["layer": "layers"], run: run),
    ]

    /// The layers named, or every one with a picture in it.
    static func layers(_ a: Arguments, _ doc: PhotonDocument) throws -> [UUID] {
        guard a.has("layers") else {
            return doc.allLayers.filter { l in switch l.content { case .paint, .image: !l.isArtboard; default: false } }.map(\.id)
        }
        return try a.strings("layers").map { try DocOperations.resolve(doc, $0).id }
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let way: AutoAlign.Projection
        if let p = try a.optString("projection") {
            guard let v = AutoAlign.Projection(rawValue: p.lowercased()) else { throw AgentError.badArgument("“projection” is auto, perspective, cylindrical, spherical, collage or reposition.") }
            way = v
        } else { way = .auto }
        var ids = try layers(a, d.doc)
        let ref = try a.optString("reference").map { try DocOperations.resolve(d.doc, $0).id }
        if let ref, !ids.contains(ref) { ids.append(ref) }
        let r: AutoAlign.Result
        do { r = try AutoAlign.align(ids, projection: way, in: &d.doc, renderer: DocumentRenderer(package: d.package), reference: ref, cancelled: { Task.isCancelled }) }
        catch let e as AutoAlign.Failure { throw AgentError.badArgument(e.localizedDescription) }
        try DocOperations.save(d)
        func name(_ id: UUID) -> JSON { .string(d.doc.layer(id)?.name ?? id.uuidString) }
        var o: [String: JSON] = ["doc": .string(d.url.path), "projection": .string(r.projection.rawValue), "reference": name(r.reference),
                                 "aligned": .array(r.aligned.map(name)), "apart": DocOperations.r2(r.apart), "canvas": DocOperations.canvasJSON(d.doc.canvas)]
        if !r.unaligned.isEmpty { o["notAligned"] = .array(r.unaligned.map(name)) }
        return ToolOutput(.object(o))
    }
}
