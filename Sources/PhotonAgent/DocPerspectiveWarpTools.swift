import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc perspective-warp <doc> <layer> <planes> [--pins …] [--straighten …] [--auto …] [--filter n]`
/// and the `photon_doc_perspective_warp` MCP tool: Edit ▸ Perspective Warp (PerspectiveWarp.swift).
enum DocPerspectiveWarpTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_perspective_warp", command: "doc perspective-warp",
             summary: """
             Edit ▸ Perspective Warp: planes are put on the picture (Layout) and their corners, the pins, moved to change its perspective (Warp). planes: a JSON list of {"at": [[x, y], [x, y], [x, y], [x, y]], "to": [the same four corners' new places]} (document px, top-left origin, corners in order round the plane; "to" may be left out), or the short form "x,y x,y x,y x,y > x,y x,y x,y x,y; …". Planes whose sides or corners come within join px of each other (default 6) are joined there and share those pins. pins: "x,y>x2,y2; …" moves the pin nearest x,y (its place on the picture) to x2,y2. straighten: "x,y; …" makes the side nearest each place (on the picture) upright or level, whichever is nearer, and keeps it so; free lets it go. auto: vertical (Auto-straighten vertical lines), horizontal (Auto-level horizontal lines) or both (Auto-warp to both). remove_warp puts every pin back (Remove Warp). They are done in that order: planes, remove_warp, pins, free, straighten, auto. Every plane is seen through its own homography, and the picture round the planes follows smoothly. On a smart object (and text and shape layers) it is a smart filter (filter=n edits the layer's n-th filter instead of adding one: planes then replace its planes); on a pixel layer the pixels change, as in Photoshop. The result gives each plane's corners, the joined sides, the sides kept straight and the pins moved. With nothing but doc and layer: lists the layer's Perspective Warp filters.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "planes": prop(["array", "string"], "Planes: JSON objects {at, to}, or \"x,y x,y x,y x,y > x,y x,y x,y x,y; …\".", ["items": ["type": "object"]]),
                "pins": prop("string", "Pins to move: \"x,y>x2,y2; …\" (document px)."),
                "straighten": prop("string", "Sides to straighten and keep so: a place on or near each, \"x,y; …\"."),
                "free": prop("string", "Sides to let go again: a place on or near each, \"x,y; …\"."),
                "auto": prop("string", "vertical, horizontal or both.", ["enum": ["vertical", "horizontal", "both"]]),
                "remove_warp": prop("boolean", "Remove Warp: every pin back where its plane was laid."),
                "join": prop("number", "How near planes are joined, px (default 6; 0 joins only corners at the same place)."),
                "filter": prop("integer", "Edit this smart filter (its number in the layer's stack, 1 = first applied) instead of adding one."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "planes"], aliases: [:], run: run),
    ]

    struct Spec { var at: [CGPoint]; var to: [CGPoint]? }

    private static func corners(_ j: JSON?, _ what: String) throws -> [CGPoint]? {
        guard let j, !j.isNull else { return nil }
        let p = (j.array ?? []).compactMap { c -> CGPoint? in
            guard let a = c.array, a.count == 2, let x = a[0].number, let y = a[1].number, x.isFinite, y.isFinite else { return nil }
            return CGPoint(x: x, y: y)
        }
        guard p.count == 4, j.array?.count == 4 else { throw AgentError.badArgument("A plane's \"\(what)\" is four corners, [[x, y], [x, y], [x, y], [x, y]] (document px).") }
        return p
    }

    /// Planes from the JSON list or the short form.
    static func planes(_ a: Arguments) throws -> [Spec] {
        guard let v = a.raw["planes"], !v.isNull else { return [] }
        var items: [JSON] = []
        for j in v.array ?? [v] {
            guard let s = j.string?.trimmingCharacters(in: .whitespacesAndNewlines) else { items.append(j); continue }
            guard s.hasPrefix("[") || s.hasPrefix("{") else { return try short((v.array ?? [v]).compactMap(\.string).joined(separator: ";")) }
            do { let p = try JSON.parse(s); items += p.array ?? [p] } catch { throw AgentError.badArgument("planes: \(error.localizedDescription)") }
        }
        return try items.map { j in
            guard let at = try corners(j["at"], "at") else { throw AgentError.badArgument("Each plane needs \"at\": its four corners.") }
            return Spec(at: at, to: try corners(j["to"], "to"))
        }
    }

    private static func places(_ s: Substring) -> [CGPoint]? {
        let p = s.split(whereSeparator: \.isWhitespace).map { $0.split(separator: ",").map { Double($0) ?? .nan } }
        return p.allSatisfy { $0.count == 2 && $0[0].isFinite && $0[1].isFinite } ? p.map { CGPoint(x: $0[0], y: $0[1]) } : nil
    }

    static func short(_ s: String) throws -> [Spec] {
        try s.split(separator: ";").filter { !$0.allSatisfy(\.isWhitespace) }.map { part in
            let ends = part.split(separator: ">").map(places)
            guard (1...2).contains(ends.count), ends.allSatisfy({ $0?.count == 4 }) else {
                throw AgentError.badArgument("“\(part)”: a plane is x,y x,y x,y x,y, or that > its corners' new places (document px).")
            }
            return Spec(at: ends[0]!, to: ends.count == 2 ? ends[1] : nil)
        }
    }

    /// "x,y; x,y", or "x,y>x2,y2; …" with `to`.
    private static func list(_ a: Arguments, _ key: String, to: Bool) throws -> [[CGPoint]] {
        guard let s = try a.optString(key) else { return [] }
        return try s.split(separator: ";").filter { !$0.allSatisfy(\.isWhitespace) }.map { part in
            let p = part.split(separator: ">").compactMap(places).flatMap { $0 }
            guard p.count == (to ? 2 : 1), part.split(separator: ">").count == p.count else {
                throw AgentError.badArgument("\(key): “\(part)” isn't \(to ? "x,y>x2,y2" : "x,y") (document px).")
            }
            return p
        }
    }

    static func describe(_ w: PerspectiveWarp, rect: CGRect) -> JSON {
        func xy(_ p: CGPoint) -> JSON { let q = PerspectiveWarpRender.toDocument(p, w, rect: rect); return .array([q.x, q.y].map { .number((Double($0) * 100).rounded() / 100) }) }
        func side(_ e: PerspectiveWarp.Edge) -> [JSON] { let (p, q) = w.ends(e, .layout); return [xy(p), xy(q)] }
        let s = w.isIdentity ? nil : PerspectiveWarpSolution.of(w)
        return ["summary": .string(w.summary),
                "planes": .array(w.planes.enumerated().map { i, p in
                    ["at": .array(w.corners(p, .layout).map(xy)), "to": .array(w.corners(p, .warp).map(xy)),
                     "offHomography": .number(((s?.offHomography(i) ?? 0) * 100).rounded() / 100)]
                }),
                "joined": .array(w.joints.map { .array(side($0)) }),
                "straight": .array(w.straight.map { ["side": .array(side($0.edge)), "direction": .string($0.vertical ? "vertical" : "horizontal")] }),
                "pinsMoved": .number(Double(w.movedPins))]
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        switch l.content {
        case .image, .paint, .text, .shape: break
        default: throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): Perspective Warp works on image, pixel, text and shape layers.")
        }
        if l.locks.all { throw AgentError.badArgument("“\(l.name)” is locked.") }
        let rect = LiquifyRender.meshRect(of: l, in: d.doc)
        var index: Int?
        if let n = try a.optInt("filter") {
            guard l.filters.indices.contains(n - 1), l.filters[n - 1].kind == .perspectiveWarp else {
                throw AgentError.badArgument("Filter \(n) of “\(l.name)” isn't a Perspective Warp (it has \(l.filters.count) smart filters).")
            }
            index = n - 1
        }
        let specs = try planes(a), pins = try list(a, "pins", to: true), straighten = try list(a, "straighten", to: false), free = try list(a, "free", to: false)
        let auto = try a.optString("auto")?.lowercased(), back = a.has("remove_warp") ? try a.bool("remove_warp") : false
        if let auto, !["vertical", "horizontal", "both"].contains(auto) { throw AgentError.badArgument("auto is vertical, horizontal or both.") }
        let join = try a.optDouble("join") ?? 6
        guard (0...1000).contains(join) else { throw AgentError.badArgument("join is 0…1000 px.") }
        guard !specs.isEmpty || !pins.isEmpty || !straighten.isEmpty || !free.isEmpty || auto != nil || back else {
            let list = l.filters.enumerated().filter { $0.element.kind == .perspectiveWarp }.map { i, f in
                var o: [String: JSON] = ["filter": .number(Double(i + 1))]
                if let w = f.perspectiveWarp, case .object(let x) = describe(w, rect: rect) { o.merge(x) { $1 } }
                return JSON.object(o)
            }
            return try DocOperations.result(d, ["perspectiveWarps": .array(list)], layer: l.id)
        }
        var w = index.flatMap { l.filters[$0].perspectiveWarp } ?? PerspectiveWarpRender.new(for: l, in: d.doc)
        func own(_ p: CGPoint) -> CGPoint { PerspectiveWarpRender.toWarp(p, w, rect: rect) }
        if !specs.isEmpty {
            w = PerspectiveWarp(width: w.width, height: w.height)
            var to: [UUID: CGPoint] = [:]
            let r = max(join * w.width / Double(max(rect.width, 1)), 0.01)
            for (n, s) in specs.enumerated() {
                let at = s.at.map(own)
                guard let q = PerspectiveWarp.ordered(at) else { throw AgentError.badArgument("Plane \(n + 1): its four corners don't make a plane (they go round it, every corner bulging out, at least 4 px apart).") }
                let near = w.joins(q, sides: (0..<4).map { ($0, ($0 + 1) % 4) }, except: [], within: r)
                guard let id = w.addPlane(q, joins: near) ?? w.addPlane(q), let p = w.planes.first(where: { $0.id == id }) else {
                    throw AgentError.badArgument(w.planes.count >= PerspectiveWarp.most ? "There can be \(PerspectiveWarp.most) planes at most."
                                                 : "Plane \(n + 1) lies over another plane, or closer than 2 px to one without joining it.")
                }
                guard let there = s.to?.map(own) else { continue }
                for (i, c) in q.enumerated() {
                    let e = there[at.firstIndex(of: c)!]
                    if let was = to[p.pins[i]], hypot(was.x - e.x, was.y - e.y) > 0.5 {
                        throw AgentError.badArgument("Plane \(n + 1) shares a corner with another plane, but sends it to another place.")
                    }
                    to[p.pins[i]] = e
                }
            }
            if !to.isEmpty, !w.send(to) { throw AgentError.badArgument("The planes can't be warped so: one would fold over, or lie over another.") }
        }
        guard !w.planes.isEmpty else { throw AgentError.badArgument("It has no planes yet: give planes.") }
        if back { w.removeWarp() }
        for p in pins {
            let q = own(p[0]), e = own(p[1])
            let pin = w.pins.min { hypot($0.at.x - q.x, $0.at.y - q.y) < hypot($1.at.x - q.x, $1.at.y - q.y) }!
            guard w.put(pin.id, at: e) else { throw AgentError.badArgument("The pin at \(Int(p[0].x)),\(Int(p[0].y)) can't go to \(Int(p[1].x)),\(Int(p[1].y)): a plane would fold over, or a side is kept straight.") }
        }
        func side(_ p: CGPoint) -> PerspectiveWarp.Edge {
            let q = own(p)
            func off(_ e: PerspectiveWarp.Edge) -> CGFloat {
                let (a, b) = w.ends(e, .layout), dx = b.x - a.x, dy = b.y - a.y, t = min(max(((q.x - a.x) * dx + (q.y - a.y) * dy) / max(dx * dx + dy * dy, 1e-9), 0), 1)
                return hypot(q.x - a.x - dx * t, q.y - a.y - dy * t)
            }
            return w.edges.min { off($0) < off($1) }!
        }
        for p in free { let e = side(p[0]); if w.isStraight(e) { w.toggleStraight(e) } }
        for p in straighten {
            let e = side(p[0])
            guard w.isStraight(e) || w.toggleStraight(e) else { throw AgentError.badArgument("The side at \(Int(p[0].x)),\(Int(p[0].y)) can't be straightened: a plane would fold over.") }
        }
        if let auto { w.auto(vertical: auto != "horizontal", horizontal: auto != "vertical") }

        var notes: [String] = []
        if case .paint = l.content, index == nil {
            do { try PerspectiveWarpRender.applyDestructively(w, to: l.id, in: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch {
                throw AgentError.badArgument("Perspective Warp failed: \(error.localizedDescription)")
            }
            notes.append(w.isIdentity ? "No pin moved: the pixels stay as they were." : "A pixel layer: its pixels changed, as in Photoshop (use a smart object to keep the planes editable).")
        } else {
            d.doc.update(l.id) { l in
                if let i = index { l.filters[i].perspectiveWarp = w } else {
                    var f = SmartFilter(.perspectiveWarp)
                    f.perspectiveWarp = w
                    l.filters.append(f)
                    if l.filterMask == nil { l.filterMask = LayerMask(Mask(base: 1)) }
                }
            }
        }
        if !w.isIdentity, PerspectiveWarpSolution.of(w).folded > 0 { notes.append("The picture folds over itself somewhere round the planes: move the pins less.") }
        try DocOperations.save(d)
        var o: [String: JSON] = ["perspectiveWarp": describe(w, rect: rect)]
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return try DocOperations.result(d, o, layer: l.id)
    }
}
