import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc move-pixels` and `doc fade` (and their MCP tools): the Move tool moving
/// selected pixels, and Edit ▸ Fade, on a Compose document.
enum DocPixelsTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_move_pixels", command: "doc move-pixels",
             summary: "Moves the pixels inside a selection (or a rectangle) of a pixel layer, as Photoshop's Move tool does with a selection: they are cut out (transparency behind them; on a Background pixel layer the background colour) and moved by dx,dy canvas px; duplicate leaves the originals (⌥-drag). Photon's Background photo or colour fill isn't pixels: there a new pixel layer above it takes the moved pixels and the hole. Smart objects, type and shape layers refuse, as in Photoshop. Pixels moved past the canvas edge are kept.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "rect": prop(["array", "string"], "The selection: x,y,w,h in canvas px.", ["items": ["type": "number"]]),
                "selection": SelectionSpec.prop("Or any other selection."),
                "by": prop(["array", "string"], "dx,dy in canvas px (whole pixels).", ["items": ["type": "number"]]),
                "duplicate": prop("boolean", "Copy the pixels instead of cutting them (⌥)."),
                "background": prop("string", "The background colour the hole takes on a Background, or in the channels that moved (#rrggbb, default white)."),
                "channels": DocChannelTools.channelsProp,
             ], required: ["doc", "layer", "by"], positionals: ["doc", "layer"], aliases: [:], run: movePixels),
        Tool(name: "photon_doc_fade", command: "doc fade",
             summary: "Edit ▸ Fade on a layer's last edit: its last stroke, fill or gradient (a pixel layer) or its last smart filter (what=filter), blended over what was there before at opacity (0–100 %) in mode (a blend mode, as doc blend-modes lists). Fading a filter sets its Blending Options. opacity 100 in Normal removes the fade.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "opacity": prop("number", "0–100 % (default 100)."),
                "mode": prop("string", "A blend mode (default normal)."),
                "what": prop("string", "paint (the last stroke/fill/gradient, the default on a pixel layer with any) or filter (the last smart filter)."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: fade),
    ]

    static func numbers(_ a: Arguments, _ k: String, count: Int) throws -> [Double] {
        guard let v = a.raw[k] else { throw AgentError.badArgument("Missing “\(k)”.") }
        let n = try a.numbers(v, k)
        guard n.count == count else { throw AgentError.badArgument("“\(k)” takes \(count) numbers, got \(n.count).") }
        return n
    }

    static func movePixels(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let by = try numbers(a, "by", count: 2)
        let duplicate = try a.bool("duplicate")
        let bg = try a.optString("background").map { try DocOperations.color($0) } ?? .white
        let channels = try DocChannelTools.colors(a, in: d)
        guard a.has("rect") != a.has("selection") || (channels != nil && !a.has("rect")) else { throw AgentError.badArgument("Give the pixels to move: rect x,y,w,h or a selection\(a.has("rect") ? ", not both" : "").") }
        let sel: Mask?, rect: CGRect                 // nil: all of the layer's channels move
        if let s = try await SelectionSpec.from(a, in: d) {
            sel = s.mask
            rect = DocumentSelection.bounds(s.mask, canvas: d.doc.size, rasters: DocumentSelection.rasters(d.package)) ?? .zero
        } else if !a.has("rect") {
            sel = nil
            rect = d.doc.canvasRect
        } else {
            let r = try numbers(a, "rect", count: 4)
            rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
            sel = DocumentSelection.rect(rect, canvas: d.doc.size)
        }
        let renderer = DocumentRenderer(package: d.package)
        var target = l.id
        let rest: DocumentPixelMove.Rest, hole = channels?.paintColor(bg, in: d.doc.canvas.colorSpace) ?? bg
        switch DocumentPixelMove.target(l) {
        case .refused(let why): throw AgentError.badArgument(why)
        case .wholeLayer: throw AgentError.badArgument("“\(l.name)” has no pixels to move: move the layer with doc set transform.x / transform.y.")
        case .pixels: rest = duplicate ? .keep : l.isBackground || channels != nil ? .cutTo(hole) : .cut
        case .newLayerAbove: rest = duplicate ? .empty : .holeOnly(hole)
        }
        let dx = by[0].rounded(), dy = by[1].rounded()
        do {
            let above = DocumentPixelMove.target(l) == .newLayerAbove             // that layer keeps to the channels by itself
            let lift = try DocumentPixelMove.lift(l.id, selection: sel, rest: rest, channels: above ? nil : channels, in: d.doc, renderer: renderer, package: d.package)
            if above {
                let n = d.doc.holding(DocumentLayerOps.makePixelLayer(in: d.doc), to: channels)
                d.doc.insert(n, above: l.id)
                target = n.id
            }
            guard let fid = DocumentPixelMove.place(lift, target: target, offset: CGPoint(x: dx, y: dy), in: &d.doc, package: d.package) else {
                throw AgentError.badArgument("Couldn't move the pixels.")
            }
            try DocumentPixelMove.drop(fid, onto: target, channels: lift.channels, in: &d.doc, renderer: renderer, package: d.package)
        } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["moved": [.number(dx), .number(dy)], "duplicated": .bool(duplicate),
                                            "selection": [.number(Double(rect.minX + dx)), .number(Double(rect.minY + dy)),
                                                          .number(Double(rect.width)), .number(Double(rect.height))]], layer: target)
    }

    static func fade(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let opacity = try a.optDouble("opacity") ?? 100
        guard (0...100).contains(opacity) else { throw AgentError.badArgument("opacity is 0–100.") }
        let mode = try a.optString("mode").map { s -> BlendMode in
            guard let m = BlendMode.parse(s) else { throw AgentError.badArgument("“\(s)” isn't a blend mode (doc blend-modes lists them).") }
            return try DocOperations.has(m, in: d.doc)
        } ?? .normal
        let what = (try a.optString("what") ?? "").lowercased()
        guard ["", "paint", "filter"].contains(what) else { throw AgentError.badArgument("“what” is paint or filter.") }
        let target: DocumentFade.Target
        if case .paint(let p) = l.content, !p.items.isEmpty, what != "filter" {
            target = .paint(layer: l.id, item: p.items.count - 1)
        } else if !l.filters.isEmpty, what != "paint" {
            target = .filter(layer: l.id, index: l.filters.count - 1)
        } else {
            throw AgentError.badArgument("“\(l.name)” has no stroke, fill or gradient (pixel layers) or smart filter to fade.")
        }
        DocumentFade.apply(target, opacity: opacity / 100, mode: mode, to: &d.doc)
        try DocOperations.save(d)
        let kind: String = { if case .filter = target { return "filter" }; return "paint" }()
        return try DocOperations.result(d, ["faded": .string(kind), "opacity": .number(opacity), "mode": .string(mode.rawValue)], layer: l.id)
    }
}
