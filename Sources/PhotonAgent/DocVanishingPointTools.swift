import CoreGraphics
import Foundation
import ImageIO
import PhotonCore

/// `doc vanishing-point`: Filter ▸ Vanishing Point, one step per call. The planes stay in the document, as
/// they do in the app, so a plane is put down once and used by the calls that follow.
enum DocVanishingPointTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["list", "add", "tear-off", "angle", "delete", "clear", "stamp", "brush", "copy", "fill", "paste", "measure"]
    static let edges = ["top", "right", "bottom", "left"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_vanishing_point", command: "doc vanishing-point",
             summary: "Filter ▸ Vanishing Point: works on walls, floors and other flat things in their perspective. First a plane: add, with the four corners of something rectangular; tear-off pulls another plane, square to it, out of one of its edges (angle changes that). Planes are kept in the document and numbered from 1 (list). Then stamp (clone from source along a path), brush (paint a colour along a path), copy (an area to another place, also round the corner onto a joined plane), fill (an area with what is around from), paste (an image file onto a plane), measure (two points). The result goes into the active layer if that is a plain pixel layer, else on a new layer above it.",
             properties: [
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "doc": DocTools.doc,
                "at": prop(["array", "string"], "Points as \"x,y/x,y\" or [[x, y], …], canvas px. add: the four corners, clockwise from the top left. tear-off: how far the new plane reaches. stamp, brush: the path. paste: where the picture's middle goes. measure: from, to."),
                "plane": prop("integer", "tear-off, angle, delete: the plane's number. paste: the plane to cover, instead of at."),
                "edge": prop("string", "tear-off: which edge, by the order its corners were given in (top is between the first two).", ["enum": .array(edges.map { .string($0) })]),
                "angle": prop("number", "angle: the plane's angle to the one it hangs on, 0–360 (90 or 270 is square to it)."),
                "source": prop(["array", "string"], "stamp: x,y to copy from; it lines up with the path's first point.", ["items": ["type": "number"]]),
                "area": prop(["array", "string"], "copy, fill: two opposite corners of a rectangle on a plane, as \"x,y/x,y\"."),
                "to": prop(["array", "string"], "copy: x,y where the area's middle goes.", ["items": ["type": "number"]]),
                "from": prop(["array", "string"], "fill: x,y of the middle of what fills it.", ["items": ["type": "number"]]),
                "image": prop("string", "paste: the image file."),
                "scale": prop("number", "copy, paste: percent of its size, 1–1000 (default 100)."),
                "rotate": prop("number", "copy, paste: degrees clockwise on the plane."),
                "flip": prop("boolean", "copy, paste: left to right."), "flop": prop("boolean", "copy, paste: top to bottom."),
                "diameter": prop("number", "stamp, brush: 1–2500 (default 100), as it is on the plane."),
                "hardness": prop("number", "stamp, brush: 0–100 (default 50)."),
                "opacity": prop("number", "stamp, brush, copy, fill, paste: 1–100 (default 100)."),
                "feather": prop("number", "copy, fill: the edge's softness, 1–500 (default 1)."),
                "heal": prop("string", "off (default), luminance (takes the light around it) or on (its light, colour and shading; only the texture stays).", ["enum": ["off", "luminance", "on"]]),
                "color": prop("string", "brush: #rrggbb, white or black."),
                "length": prop("number", "measure: the true length of the plane's top edge, so the answer is in those units (needs plane)."),
                "clip": prop("boolean", "Clip Operations to Surface Edges (default true)."),
                "multi": prop("boolean", "Allow Multi-Surface Operations (default true)."),
                "layer": prop("string", "The active layer: the filter sees it and the layers below (default the top layer)."),
                "selection": SelectionSpec.prop("Only change this area (default everywhere)."),
             ], required: ["action", "doc"], positionals: ["action", "doc", "at"], aliases: [:], run: run),
    ]

    private static func planes(_ p: [PerspectivePlane], _ size: CGSize) -> JSON {
        let sets = PerspectiveSet.all(p, canvas: size)
        return .array(p.enumerated().map { i, x in
            var o: [String: JSON] = ["n": .number(Double(i + 1))]
            var corners = x.corners
            o["grid"] = "invalid"
            for s in sets { if let f = s.faces.first(where: { $0.id == x.id }) {
                corners = f.quad
                o["grid"] = .string(s.quality.rawValue)
                o["width"] = .number(f.width.rounded()); o["height"] = .number(f.height.rounded())
            } }
            o["corners"] = .array(corners.map { [.number(($0.x * 10).rounded() / 10), .number(($0.y * 10).rounded() / 10)] })
            if let f = x.fold {
                o["angle"] = .number(f.angle)
                if let on = p.firstIndex(where: { $0.id == f.parent }) { o["on"] = .number(Double(on + 1)) }
                if edges.indices.contains(f.edge) { o["edge"] = .string(edges[f.edge]) }
            }
            return .object(o)
        })
    }

    private static func number(_ a: Arguments, _ k: String, _ def: Double, _ r: ClosedRange<Double>) throws -> Double {
        guard let v = try a.optDouble(k) else { return def }
        try Operations.checkRange(k, v, r)
        return v
    }
    private static func on(_ a: Arguments, _ k: String) throws -> Bool { a.has(k) ? try a.bool(k) : true }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        guard actions.contains(action) else { throw AgentError.badArgument("“action” is \(actions.joined(separator: ", ")).") }
        var d = try DocOperations.open(a)
        let size = d.doc.size
        func done(_ o: [String: JSON] = [:], layer: UUID? = nil, save: Bool = true) throws -> ToolOutput {
            if save { try DocOperations.save(d) }
            return try DocOperations.result(d, o.merging(["planes": planes(d.doc.planes, size)]) { x, _ in x }, layer: layer)
        }
        func plane() throws -> PerspectivePlane {
            guard let n = try a.optInt("plane") else { throw AgentError.badArgument("Say which plane, by its number (list shows them).") }
            guard d.doc.planes.indices.contains(n - 1) else { throw AgentError.notFound("There's no plane \(n); the document has \(d.doc.planes.count).") }
            return d.doc.planes[n - 1]
        }
        func points(_ k: String, _ n: ClosedRange<Int>) throws -> [CGPoint] {
            let p = try DocNoteTools.points(a, k)
            guard n.contains(p.count) else { throw AgentError.badArgument("“\(k)” takes \(n.lowerBound == n.upperBound ? "\(n.lowerBound)" : "\(n.lowerBound) or more") point\(n.upperBound == 1 ? "" : "s") (x,y/x,y…), got \(p.count).") }
            return p
        }
        func canvas(_ p: [CGPoint]) throws -> [CGPoint] {
            for q in p where q.x < 0 || q.y < 0 || q.x > size.width || q.y > size.height { throw AgentError.badArgument("\(q.x),\(q.y) is outside the canvas (\(d.doc.canvas.width) × \(d.doc.canvas.height)).") }
            return p
        }

        // what needs no pixels
        switch action {
        case "list": return try done(save: false)
        case "clear": d.doc.planes = []; return try done()
        case "delete": d.doc.planes = d.doc.planes.removing(try plane().id); return try done()
        default: break
        }

        let layer = try DocContentAwareMoveTools.active(a, d), r = DocumentRenderer(package: d.package)
        let sel = try await SelectionSpec.from(a, in: d)
        let e = VanishingPoint(d.doc, active: layer, renderer: r, selection: sel?.mask)
        e.clip = try on(a, "clip"); e.multi = try on(a, "multi")
        var heal = PlaneHeal.off
        if let h = try a.optString("heal") {
            guard let v = PlaneHeal(rawValue: h.lowercased()) else { throw AgentError.badArgument("“heal” is off, luminance or on.") }
            heal = v
        }
        let opacity = try number(a, "opacity", 100, 1...100)
        e.heal = heal; e.opacity = opacity; e.feather = try number(a, "feather", 1, 1...500)

        func stroke(_ ink: VanishingPoint.Ink, _ p: [CGPoint]) throws {
            let b = VanishingPoint.Brush(diameter: try number(a, "diameter", 100, VanishingPoint.Brush.diameters), hardness: try number(a, "hardness", 50, 0...100), opacity: opacity, heal: heal)
            _ = e.beginStroke(ink, brush: b, at: p[0])
            for q in p.dropFirst() { _ = e.moveStroke(to: q) }
            _ = e.endStroke()
        }
        /// Scale, rotate, flip and flop of what floats, about its middle.
        func shape(_ by: Double? = nil) throws {
            guard let p = e.piece else { return }
            let k = try by ?? number(a, "scale", 100, 1...1000) / 100, turn = try number(a, "rotate", 0, -360...360) * .pi / 180
            let c = CGPoint(x: p.rect.midX, y: p.rect.midY).applying(p.place)
            _ = e.setPiece(p.place.concatenating(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: turn).scaledBy(x: k, y: k).translatedBy(x: -c.x, y: -c.y)))
            if try a.bool("flip") { _ = e.flip(horizontal: true) }
            if try a.bool("flop") { _ = e.flip(horizontal: false) }
        }
        func area() throws -> CGPoint {
            let p = try canvas(points("area", 2...2))
            e.select(from: p[0], to: p[1])
            guard let m = e.marquee, m.rect.width >= 1, m.rect.height >= 1, let c = e.set(m.root).canvas(CGPoint(x: m.rect.midX, y: m.rect.midY)) else { throw AgentError.badArgument("That area is empty on its plane: give two opposite corners.") }
            return c
        }

        var out: [String: JSON] = [:]
        switch action {
        case "add":
            let p = try points("at", 4...4)
            guard e.addPlane(p) != nil else { throw AgentError.badArgument("These corners aren't a plane: give the four corners of something rectangular, in order round it.") }
            d.doc.planes = e.planes
            return try done()
        case "tear-off":
            let on = try plane(), to = try points("at", 1...1)[0]
            guard let w = try a.optString("edge")?.lowercased(), let k = edges.firstIndex(of: w) else { throw AgentError.badArgument("“edge” is top, right, bottom or left.") }
            guard e.tearOff(on.id, edge: k, to: to) != nil else { throw AgentError.badArgument("No plane can be pulled out of the \(w) edge of that plane to there.") }
            if let v = try a.optDouble("angle"), let id = e.planes.last?.id, !e.setAngle(id, v) { throw AgentError.badArgument("At \(v)° that plane can't be seen.") }
            d.doc.planes = e.planes
            return try done()
        case "angle":
            let p = try plane()
            guard p.fold != nil else { throw AgentError.badArgument("Only a plane pulled out of another has an angle.") }
            guard a.has("angle") else { throw AgentError.badArgument("Give the angle, 0–360.") }
            let v = try number(a, "angle", 0, 0...360)
            guard e.setAngle(p.id, v) else { throw AgentError.badArgument("At \(v)° that plane can't be seen.") }
            d.doc.planes = e.planes
            return try done()
        case "measure":
            let p = try points("at", 2...2)
            guard let m = e.measure(p[0], p[1]) else { throw AgentError.badArgument("Both points have to be on the same plane, or on planes that are joined.") }
            var k = 1.0
            if a.has("length") {
                let l = try number(a, "length", 1, 0.000_001...1e9)
                guard let (s, i) = e.place(of: try plane().id), s.faces[i].width > 0 else { throw AgentError.badArgument("That plane's corners aren't a plane.") }
                k = l / s.faces[i].width
            }
            out["length"] = .number(m.length * k); out["angle"] = .number((m.angle * 10).rounded() / 10)
            return try done(out, save: false)
        case "stamp":
            guard a.has("source") else { throw AgentError.badArgument("Give source: x,y to copy from.") }
            e.setSource(try canvas(points("source", 1...1))[0])
            try stroke(.stamp, points("at", 1...100_000))
        case "brush":
            try stroke(.color(DocOperations.color(try a.string("color"))), points("at", 1...100_000))
        case "copy":
            let to = try points("to", 1...1)[0], c = try area()
            guard e.float(), let p = e.piece else { throw AgentError.badArgument("Nothing to copy there.") }
            _ = e.movePiece(from: p, grabbed: c, to: to)
            try shape()
        case "fill":
            let from = try canvas(points("from", 1...1))[0], c = try area()
            _ = e.fill(from: from, grabbed: c)
        case "paste":
            let url = Operations.path(try a.string("image"))
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  var img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 20_000] as CFDictionary) else {
                throw AgentError.badArgument("“\(url.lastPathComponent)” isn't an image that can be read.")
            }
            guard a.has("at") != a.has("plane") else { throw AgentError.badArgument("Say where: at x,y for its middle, or plane to cover a whole plane.") }
            // a CMYK file's own inks, for a CMYK document
            if d.doc.canvas.isCMYK, let own = InkFiles.pasted(url) { img = own }
            let place = a.has("plane") ? try plane() : nil, at = place == nil ? try points("at", 1...1)[0] : .zero
            _ = e.paste(img)
            guard let p = e.piece else { throw AgentError.badArgument("“\(url.lastPathComponent)” can't be pasted.") }
            if let place {
                guard let (s, i) = e.place(of: place.id) else { throw AgentError.badArgument("That plane's corners aren't a plane.") }
                let q = s.faces[i].quad.compactMap { s.flat($0, past: i) }
                let x = q.map(\.x), y = q.map(\.y)
                guard q.count == 4, let x0 = x.min(), let x1 = x.max(), let y0 = y.min(), let y1 = y.max() else { throw AgentError.badArgument("That plane can't be covered.") }
                // over all of it, in proportion; what sticks out is clipped
                let k = max((x1 - x0) / p.rect.width, (y1 - y0) / p.rect.height)
                _ = e.setPiece(CGAffineTransform(translationX: (x0 + x1) / 2, y: (y0 + y1) / 2).scaledBy(x: k, y: k).translatedBy(x: -p.rect.midX, y: -p.rect.midY), root: s.root, plane: i)
            } else {
                _ = e.movePiece(from: p, grabbed: CGPoint(x: p.rect.midX, y: p.rect.midY).applying(p.place), to: at)
            }
            try shape()
        default: break
        }
        _ = e.drop()
        guard e.changed else { throw AgentError.badArgument("Nothing changed: that's off the planes, or outside the selection.") }
        let id = try await DocContentAwareMoveTools.working { try e.commit(to: &d.doc, active: layer, renderer: r) }
        return try done(out, layer: id)
    }
}
