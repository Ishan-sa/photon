import CoreGraphics
import Foundation
import PhotonCore

/// Custom shapes for agents: `doc define-shape` (Edit ▸ Define Custom Shape…), `doc custom-shape`
/// (the Custom Shape tool) and `doc shapes` (the shape picker's list). See CustomShapes.swift.
enum DocShapeTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_define_shape", command: "doc define-shape",
             summary: """
             Edit ▸ Define Custom Shape…: keeps a shape layer's outline (as it sits on the canvas), a saved path (path:<name>) or the Work Path (work-path) as a custom shape in Photon's presets folder, under name (default "Shape n"). The Custom Shape tool and doc custom-shape can then draw it.
             """,
             properties: [
                "doc": DocTools.doc,
                "source": prop("string", "A shape layer (id, name or #n), path:<saved path name>, or work-path."),
                "name": prop("string", "The shape's name."),
             ], required: ["doc", "source"], positionals: ["doc", "source", "name"], aliases: ["layer": "source"], run: define),
        Tool(name: "photon_doc_custom_shape", command: "doc custom-shape",
             summary: """
             The Custom Shape tool: a new shape layer drawing a custom shape (doc shapes lists them: Photon's built-ins such as heart, star, arrow, speech bubble…, then the defined ones) into the box x,y,w,h (canvas px). keep_proportions fits it inside the box keeping its proportions (Photoshop's ⇧-drag). fill #rrggbb or none (default black), stroke #rrggbb,width[,inside|center|outside], name for the layer.
             """,
             properties: [
                "doc": DocTools.doc,
                "shape": prop("string", "The shape's name or id (doc shapes lists them)."),
                "box": prop("string", "x,y,w,h in canvas px."),
                "fill": prop("string", "#rrggbb or none."), "stroke": prop("string", "#rrggbb,width[,inside|center|outside]"),
                "keep_proportions": prop("boolean", "Fit inside the box at the shape's own proportions."),
                "name": prop("string", "The new layer's name."),
             ], required: ["doc", "shape", "box"], positionals: ["doc", "shape", "box"], aliases: [:], run: add),
        Tool(name: "photon_doc_shapes", command: "doc shapes",
             summary: "Lists the custom shapes the Custom Shape tool offers: Photon's built-ins, then the ones defined with Edit ▸ Define Custom Shape… (or doc define-shape), with their ids and sizes.",
             properties: [:], required: [], positionals: [], aliases: [:], run: list),
    ]

    static func describe(_ s: CustomShape) -> JSON {
        ["id": .string(s.id), "name": .string(s.name), "builtIn": .bool(s.isBuiltIn),
         "size": [.number((Double(s.size.width) * 10).rounded() / 10), .number((Double(s.size.height) * 10).rounded() / 10)]]
    }

    static func list(_ a: Arguments) throws -> ToolOutput {
        ToolOutput(["shapes": .array(CustomShapeLibrary.shared.all.map(describe))])
    }

    static func define(_ a: Arguments) throws -> ToolOutput {
        let d = try DocOperations.open(a)
        let src = try a.string("source")
        let path: VectorPath
        if src.lowercased() == "work-path" || src.lowercased() == "workpath" {
            guard let p = d.doc.workPath, !p.isEmpty else { throw AgentError.badArgument("The document has no Work Path.") }
            path = p
        } else if src.lowercased().hasPrefix("path:") {
            let n = String(src.dropFirst(5))
            guard let p = d.doc.paths.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }), !p.path.isEmpty else {
                throw AgentError.notFound("No saved path “\(n)” (\(d.doc.paths.map(\.name).joined(separator: ", "))).")
            }
            path = p.path
        } else {
            let l = try DocOperations.resolve(d.doc, src)
            guard let p = CustomShapes.definable(l) else {
                throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): Define Custom Shape takes a shape layer, path:<name> or work-path.")
            }
            path = p
        }
        let name = try a.optString("name") ?? CustomShapeLibrary.shared.nextName
        let s: CustomShape
        do { s = try CustomShapeLibrary.shared.add(name: name, path: path) } catch {
            throw AgentError.badArgument("Couldn't save the shape: \(error.localizedDescription)")
        }
        return ToolOutput(["defined": describe(s), "doc": .string(d.url.path)])
    }

    static func add(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let key = try a.string("shape")
        guard let shape = CustomShapeLibrary.shared.find(key) else {
            throw AgentError.notFound("No custom shape “\(key)”; doc shapes lists them.")
        }
        let n = try DocOperations.numberList(try a.string("box"), "box", count: 4)
        guard n[2] > 0, n[3] > 0 else { throw AgentError.badArgument("The box needs a width and height above 0.") }
        var box = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        if try a.bool("keep_proportions") {
            let k = min(box.width / max(shape.size.width, 1e-9), box.height / max(shape.size.height, 1e-9))
            let w = shape.size.width * k, h = shape.size.height * k
            box = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
        }
        var fill: FillContent? = FillContent(.solid(.black))
        if let f = try a.optString("fill") { fill = try DocOperations.shapeFill(f) }
        let stroke = try a.optString("stroke").map { try DocOperations.stroke($0) } ?? nil
        if fill == nil && stroke == nil { throw AgentError.badArgument("A shape with no fill and no stroke can't be seen; give fill or stroke.") }
        var l = DocLayer(.shape(CustomShapes.content(shape, in: box, fill: fill, stroke: stroke)))
        l.name = try a.optString("name") ?? d.doc.uniqueName(shape.isBuiltIn ? shape.name : "Shape")
        d.doc.layers.append(l)
        try DocOperations.save(d)
        return try DocOperations.result(d, ["shape": describe(shape)], layer: l.id)
    }
}
