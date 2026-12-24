import CoreGraphics
import Foundation
import PhotonCore

/// `doc frame`: Photoshop's Frame tool and its Layer menu commands.
enum DocFrameTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "add", "place", "set", "fill", "fit", "clear", "from-layers", "convert", "remove"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_frame", command: "doc frame",
             summary: "Frames (Photoshop's Frame tool): a layer whose photo shows only inside an outline. action add: a frame at rect (canvas px), rectangle or ellipse: empty, or with file in it, or around an image layer (layer) which then shows through it. place: file into the frame `layer`, filling it, for what was there (linked: stays where it is on disk). set: rect, the frame's new box (the photo stays), or linked false/true: whether moving the layer moves the photo inside the frame or both. fill / fit: size the photo to fill the frame or show whole in it. clear: take the photo out. from-layers: layers as one smart object in a frame. convert: a shape or text layer's outline as an empty frame. remove: the photo without its frame (an empty frame goes). list: every frame. Move a frame with doc transform.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "doc": DocTools.doc,
                "layer": prop(["string", "array"], "The frame, or the layer to frame: id, name or #n (from-layers takes several).", ["items": ["type": "string"]]),
                "rect": prop(["array", "string"], "add, set: x,y,w,h in canvas px.", ["items": ["type": "number"]]),
                "shape": prop("string", "add: rectangle (default) or ellipse.", ["enum": ["rectangle", "ellipse"]]),
                "file": prop("string", "add, place: the photo."),
                "embed": prop("boolean", "add, place: keep the photo in the document (default true); false links it."),
                "linked": prop("boolean", "set: true, the frame and photo move together; false, the photo moves inside."),
                "name": prop("string", "add, from-layers: the layer's name."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "layer"], aliases: ["layers": "layer"], run: run),
    ]

    private static func photo(_ a: Arguments, _ d: DocOperations.Doc) throws -> DocLayer {
        let p = try a.string("file")
        var file = Operations.path(p), settings: EditSettings?
        if let ref = try? PhotoRef.resolve(p) {
            file = ref.master
            let e = try ref.settings()
            if !e.isDefault { settings = e }                     // it comes with its Photon edits
        } else if !FileManager.default.fileExists(atPath: file.path) { throw AgentError.notFound("No file at \(file.path).") }
        do {
            if a.has("embed"), try !a.bool("embed") { return try LinkedAssets.linkedLayer(for: file, canvas: d.doc.canvas) }
            return try DocumentFactory.imageLayer(for: file, canvas: d.doc.canvas, into: d.package, settings: settings)
        } catch { throw AgentError.badArgument("Couldn't place \(file.lastPathComponent): \(error.localizedDescription)") }
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        var d = try DocOperations.open(a)
        func layer() throws -> DocLayer {
            let r = try a.strings("layer")
            guard r.count == 1 else { throw AgentError.badArgument("\(action) takes one layer.") }
            return try DocOperations.resolve(d.doc, r[0])
        }
        func frame() throws -> DocLayer {
            let l = try layer()
            guard l.isFrame else { throw AgentError.badArgument("“\(l.name)” isn't a frame (doc frame list shows them).") }
            return l
        }
        func box() throws -> CGRect {
            guard let v = a.raw["rect"], !v.isNull else { throw AgentError.badArgument("\(action) needs rect: x,y,w,h in canvas px.") }
            let n = try a.numbers(v, "rect")
            guard n.count == 4 else { throw AgentError.badArgument("rect is x,y,w,h in canvas px.") }
            guard n[2] >= 1, n[3] >= 1 else { throw AgentError.badArgument("rect is x,y,w,h with a width and height of 1 or more.") }
            return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }
        var id: UUID?
        do {
            switch action {
            case "list":
                let index = DocOperations.indexMap(d.doc)
                return try DocOperations.result(d, ["frames": .array(try d.doc.allLayers.reversed().filter(\.isFrame).map { try DocOperations.describe($0, d.doc, index: index, renderer: DocumentRenderer(package: d.package)) })])
            case "add":
                let r = try box(), s = try a.optString("shape") ?? "rectangle"
                guard let shape = LayerFrame.Shape(rawValue: s.lowercased()), shape != .custom else { throw AgentError.badArgument("shape is rectangle or ellipse, not “\(s)”.") }
                let path = FrameOps.outline(shape, r)
                if a.has("layer") {
                    if a.has("file") { throw AgentError.badArgument("Give layer (frame that layer) or file (a new photo in the frame), not both.") }
                    let l = try layer()
                    if l.isFrame { throw AgentError.badArgument("“\(l.name)” is a frame already; doc frame set changes its box.") }
                    try FrameOps.mask(l.id, with: path, shape: shape, in: &d.doc)
                    id = l.id
                } else {
                    let f = try FrameOps.empty(path, shape: shape, in: d.doc)
                    d.doc.insert(f)
                    if a.has("file") { try FrameOps.place(try photo(a, d), in: f.id, doc: &d.doc) }
                    id = f.id
                }
                if let n = try a.optString("name"), let id { d.doc.update(id) { $0.name = n } }
            case "place":
                let f = try frame()
                try FrameOps.place(try photo(a, d), in: f.id, doc: &d.doc)
                id = f.id
            case "set":
                let f = try frame()
                guard a.has("rect") || a.has("linked") else { throw AgentError.badArgument("set needs rect or linked.") }
                if a.has("rect") { try FrameOps.setRect(f.id, try box(), in: &d.doc) }
                if a.has("linked"), var l = d.doc.layer(f.id) {
                    try DocumentMaskOps.setVectorMaskLinked(try a.bool("linked"), layer: &l, in: d.doc)
                    d.doc.update(f.id) { $0 = l }
                }
                id = f.id
            case "fill", "fit": let f = try frame(); try FrameOps.fit(action == "fill" ? .fill : .fit, f.id, in: &d.doc); id = f.id
            case "clear": let f = try frame(); try FrameOps.clear(f.id, in: &d.doc); id = f.id
            case "remove": let f = try frame(); try FrameOps.remove(f.id, in: &d.doc); id = d.doc.layer(f.id)?.id
            case "convert": let l = try layer(); try FrameOps.convert(l.id, in: &d.doc); id = l.id
            case "from-layers":
                let ls = try a.strings("layer").map { try DocOperations.resolve(d.doc, $0) }
                if let f = ls.first(where: \.isFrame) { throw AgentError.badArgument("“\(f.name)” is a frame already.") }
                guard !ls.isEmpty else { throw AgentError.badArgument("from-layers needs the layers.") }
                id = try FrameOps.fromLayers(ls.map(\.id), name: try a.optString("name"), in: &d.doc, package: d.package)
            default: throw AgentError.badArgument("action is \(actions.joined(separator: ", ")), not “\(action)”.")
            }
        } catch let e as FrameOps.FrameError { throw AgentError.badArgument(e.localizedDescription) }
        try DocOperations.save(d)
        return try DocOperations.result(d, [:], layer: id)
    }
}
