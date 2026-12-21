import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc puppet-warp <doc> <layer> <pins> [--mode …] [--density …] [--expansion px] [--filter n]`
/// and the `photon_doc_puppet_warp` MCP tool: Edit ▸ Puppet Warp (PuppetWarp.swift).
enum DocPuppetWarpTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_puppet_warp", command: "doc puppet-warp",
             summary: """
             Edit ▸ Puppet Warp: a triangle mesh built from the layer's opaque outline as Photoshop's is (grown by expansion px, default 2, negative pulls it in; holes stay open, separate pieces stay separate) is deformed as-rigid-as-possible so the pins land where they're dragged. pins: a JSON list of {"at": [x, y], "to": [x, y], "depth": n, "angle": degrees} (document px, top-left origin; "to" defaults to "at": a pin that holds its spot; depth: Pin Depth, higher draws on top where parts overlap; angle: Rotate Fixed, the mesh around the pin turns to it, omit for Auto), or the short form "x,y>x2,y2; x,y" (> moves a pin). mode rigid, normal (default) or distort (how stretchy the mesh is); density fewer, normal (default) or more points (Photoshop's Fewer Points / Normal / More Points: the mesh's point spacing). The result's "mesh" gives its triangles, vertices, outlines, holes and pieces. On a smart object (and text and shape layers) it is a smart filter (filter=n edits the layer's n-th filter instead of adding one); on a pixel layer the pixels change, as in Photoshop. No pins: lists the layer's Puppet Warp filters.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "pins": prop(["array", "string"], "Pins: JSON objects {at, to, depth, angle}, or \"x,y>x2,y2; x,y\".", ["items": ["type": "object"]]),
                "mode": prop("string", "rigid, normal or distort.", ["enum": ["rigid", "normal", "distort"]]),
                "density": prop("string", "Density: fewer (Fewer Points), normal or more (More Points).", ["enum": ["fewer", "normal", "more"]]),
                "expansion": prop("number", "Expansion: how far the mesh's outline reaches past the content's edge, px (default 2; -100…500, negative pulls it in)."),
                "filter": prop("integer", "Edit this smart filter (its number in the layer's stack, 1 = first applied) instead of adding one."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "pins"], aliases: [:], run: run),
    ]

    struct Spec { var at: CGPoint; var to: CGPoint; var depth = 0; var angle: Double? }

    static func point(_ j: JSON?, _ what: String) throws -> CGPoint? {
        guard let j, !j.isNull else { return nil }
        guard let a = j.array, a.count == 2, let x = a[0].number, let y = a[1].number, x.isFinite, y.isFinite else {
            throw AgentError.badArgument("A pin's \(what) is [x, y] (document px).")
        }
        return CGPoint(x: x, y: y)
    }

    /// Pins from the JSON list or the short form.
    static func pins(_ a: Arguments) throws -> [Spec] {
        guard let v = a.raw["pins"], !v.isNull else { return [] }
        var items: [JSON] = []
        if let arr = v.array {
            for j in arr {
                if let s = j.string {
                    if s.trimmingCharacters(in: .whitespaces).hasPrefix("[") || s.trimmingCharacters(in: .whitespaces).hasPrefix("{"),
                       let parsed = try? JSON.parse(s) {
                        if let inner = parsed.array { items += inner } else { items.append(parsed) }
                    } else { return try short(arr.compactMap(\.string).joined(separator: ";")) }
                } else { items.append(j) }
            }
        } else if let s = v.string {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") || t.hasPrefix("{") {
                let parsed: JSON
                do { parsed = try JSON.parse(t) } catch { throw AgentError.badArgument("pins: \(error.localizedDescription)") }
                items = parsed.array ?? [parsed]
            } else { return try short(t) }
        } else if case .object = v { items = [v] }
        return try items.map { j in
            guard let at = try point(j["at"], "at") else { throw AgentError.badArgument("Each pin needs \"at\": [x, y].") }
            let to = try point(j["to"], "to") ?? at
            var s = Spec(at: at, to: to)
            if let d = j["depth"]?.number { s.depth = Int(d) }
            if let an = j["angle"]?.number { s.angle = an }
            return s
        }
    }

    /// "x,y>x2,y2; x,y".
    static func short(_ s: String) throws -> [Spec] {
        try s.split(separator: ";").map { part in
            let ends = part.split(separator: ">").map { $0.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
            guard let a = ends.first, a.count == 2, ends.count <= 2, ends.count == 1 || ends[1].count == 2 else {
                throw AgentError.badArgument("“\(part)”: a pin is x,y or x,y>x2,y2 (document px).")
            }
            let at = CGPoint(x: a[0], y: a[1])
            return Spec(at: at, to: ends.count == 2 ? CGPoint(x: ends[1][0], y: ends[1][1]) : at)
        }
    }

    static func describe(_ w: PuppetWarp, rect: CGRect) -> JSON {
        func r(_ v: CGFloat) -> JSON { .number((Double(v) * 100).rounded() / 100) }
        let m = w.mesh
        return ["mode": .string(w.mode.rawValue), "density": .string(w.density.rawValue), "expansion": .number(w.expansion),
                "summary": .string(w.summary),
                "mesh": ["triangles": .number(Double(m.triangles.count)), "vertices": .number(Double(m.vertices.count)),
                         "outlines": .number(Double(m.outlines.count)), "holes": .number(Double(m.holes)), "pieces": .number(Double(m.pieces)),
                         "spacing": .number((m.spacing * 100).rounded() / 100)],
                "triangles": .number(Double(m.triangles.count)),
                "pins": .array(w.pins.map { p in
                    let a = PuppetRender.toDocument(p.rest, w, rect: rect), t = PuppetRender.toDocument(p.at, w, rect: rect)
                    var o: [String: JSON] = ["at": [r(a.x), r(a.y)], "to": [r(t.x), r(t.y)], "depth": .number(Double(p.depth))]
                    if let an = p.angle { o["angle"] = .number(an) }
                    return .object(o)
                })]
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        switch l.content {
        case .image, .paint, .text, .shape: break
        default: throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): Puppet Warp works on image, pixel, text and shape layers.")
        }
        if l.locks.all { throw AgentError.badArgument("“\(l.name)” is locked.") }
        let rect = LiquifyRender.meshRect(of: l, in: d.doc)
        let specs = try pins(a)
        let renderer = DocumentRenderer(package: d.package)
        var index: Int?
        if let n = try a.optInt("filter") {
            guard l.filters.indices.contains(n - 1), l.filters[n - 1].kind == .puppetWarp else {
                throw AgentError.badArgument("Filter \(n) of “\(l.name)” isn't a Puppet Warp (it has \(l.filters.count) smart filters).")
            }
            index = n - 1
        }
        if specs.isEmpty && index == nil {
            let list = l.filters.enumerated().filter { $0.element.kind == .puppetWarp }.map { i, f in
                var o: [String: JSON] = ["filter": .number(Double(i + 1))]
                if let w = f.puppet, case .object(let x) = describe(w, rect: rect) { o.merge(x) { $1 } }
                return JSON.object(o)
            }
            return try DocOperations.result(d, ["puppetWarps": .array(list)], layer: l.id)
        }
        var w: PuppetWarp
        if let i = index, let old = l.filters[i].puppet { w = old } else {
            guard let n = PuppetRender.newPuppet(for: l.id, in: d.doc, renderer: renderer,
                                                 filters: Array(l.filters.prefix(index ?? l.filters.count)).filter { $0.kind != .puppetWarp }) else {
                throw AgentError.badArgument("Couldn't read “\(l.name)”'s pixels.")
            }
            w = n
        }
        if let m = try a.optString("mode") {
            guard let x = PuppetMode(rawValue: m.lowercased()) else { throw AgentError.badArgument("mode is rigid, normal or distort.") }
            w.mode = x
        }
        if let m = try a.optString("density") {
            let k = m.lowercased().replacingOccurrences(of: " points", with: "")
            guard let x = PuppetDensity(rawValue: k) else { throw AgentError.badArgument("density is fewer, normal or more.") }
            w.density = x
        }
        if let e = try a.optDouble("expansion") {
            guard (-100...500).contains(e) else { throw AgentError.badArgument("expansion is -100…500 px.") }
            w.expansion = e
        }
        if !specs.isEmpty {
            let mesh = w.mesh
            w.pins = try specs.map { s in
                var p = PuppetPin(at: PuppetRender.toMesh(s.at, w, rect: rect), to: PuppetRender.toMesh(s.to, w, rect: rect), depth: s.depth, angle: s.angle)
                guard mesh.locate(p.rest) != nil else {
                    throw AgentError.badArgument("The pin at \(Int(s.at.x)),\(Int(s.at.y)) isn't on “\(l.name)”'s content (the mesh covers its pixels and \(Int(w.expansion)) px around).")
                }
                p.id = UUID()
                return p
            }
        }
        var notes: [String] = []
        if case .paint = l.content, index == nil {
            do { try PuppetRender.applyDestructively(w, to: l.id, in: &d.doc, renderer: renderer) } catch {
                throw AgentError.badArgument("Puppet Warp failed: \(error.localizedDescription)")
            }
            notes.append("A pixel layer: its pixels changed, as in Photoshop (use a smart object to keep the pins editable).")
        } else {
            d.doc.update(l.id) { l in
                if let i = index { l.filters[i].puppet = w } else {
                    var f = SmartFilter(.puppetWarp)
                    f.puppet = w
                    l.filters.append(f)
                    if l.filterMask == nil { l.filterMask = LayerMask(Mask(base: 1)) }
                }
            }
        }
        try DocOperations.save(d)
        var o: [String: JSON] = ["puppetWarp": describe(w, rect: rect)]
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return try DocOperations.result(d, o, layer: l.id)
    }
}
