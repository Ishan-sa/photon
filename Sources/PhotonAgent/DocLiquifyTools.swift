import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc liquify <doc> <layer> <tool> x1,y1[,x2,y2] [size=… density=… pressure=… rate=… ticks=… alt=on pin=on filter=n]`
/// and the `photon_doc_liquify` MCP tool: Photoshop's Filter ▸ Liquify as a smart filter. Each call
/// adds brush work to the layer's Liquify filter (a new one on top of the stack when it has none).
enum DocLiquifyTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let actions = ["forward-warp", "push-left", "twirl", "pucker", "bloat", "reconstruct", "smooth", "freeze", "thaw",
                          "restore", "mask", "new", "info"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_liquify", command: "doc liquify",
             summary: """
             Filter ▸ Liquify on a layer, as a smart filter (non-destructive, editable in the app by double-clicking its row). The layer keeps a displacement mesh over its bounds; brush tools change it. action: forward-warp x1,y1,x2,y2 (drags pixels from the first point to the second), push-left x1,y1,x2,y2 (pushes pixels left of the stroke; alt=on pushes right), twirl x,y (clockwise; alt=on counter-clockwise), pucker x,y, bloat x,y, smooth x,y, reconstruct x,y (brush back toward the original) or reconstruct amount=50 (the whole mesh, %), freeze / thaw x,y[,x2,y2] (the freeze mask protects areas), restore (Restore All), mask all|none|invert, new (another Liquify filter on top), info (default). Points are document px, top-left origin. Options: size (brush diameter px, default 100), density 0–100 (50), pressure 1–100 (100), rate 0–100 (80), ticks (how long twirl/pucker/bloat/smooth/reconstruct are held: dabs, default 10), alt=on, pin=on (Pin Edges), filter=n (which smart filter, by number in the stack, when the layer has several Liquify filters).
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "info (default), " + actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "at": prop("string", "Points: x,y or x1,y1,x2,y2 (document px); mask: all, none or invert."),
                "set": prop(["array", "object", "string"], "key=value options: size, density, pressure, rate, ticks, alt, pin, filter, amount.", ["items": ["type": "string"]]),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "action", "at", "set"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard l.canHaveSmartFilters else {
            throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): Liquify goes on image, pixel, text and shape layers (as in Photoshop).")
        }
        let action = (try a.optString("action") ?? "info").lowercased()
        var opts: [String: String] = [:]
        for (k, v) in try DocFilterTools.pairs(a) { opts[k] = v }
        // `restore amount=50` on the command line: an option where the points would go
        var at = try a.optString("at")
        if let s = at, s.contains("=") {
            for (k, v) in (try? SmartFilterParams.pairs([s])) ?? [] { opts[k] = v }
            at = nil
        }
        func num(_ k: String, _ def: Double) throws -> Double {
            guard let s = opts[k] else { return def }
            do { return try SmartFilterParams.number(s) } catch { throw AgentError.badArgument("\(k): “\(s)” isn't a number.") }
        }
        func flag(_ k: String) throws -> Bool {
            guard let s = opts[k] else { return false }
            do { return try SmartFilterParams.bool(s) } catch { throw AgentError.badArgument("\(k): say on or off.") }
        }
        let brush = LiquifyBrush(size: max(try num("size", 100), 1), density: try num("density", 50), pressure: try num("pressure", 100),
                                 rate: try num("rate", 80), pinEdges: try flag("pin"))
        let alt = try flag("alt")

        // the Liquify filter to work on
        var filters = l.filters
        var index: Int?
        if let n = opts["filter"] {
            guard let i = Int(n), filters.indices.contains(i - 1), filters[i - 1].kind == .liquify else {
                throw AgentError.badArgument("filter=\(n): no Liquify filter with that number (see doc filter list).")
            }
            index = i - 1
        } else if action != "new" {
            index = filters.lastIndex { $0.kind == .liquify }
        }
        if action == "info" {
            return try DocOperations.result(d, ["liquify": index.map { describe(filters[$0], at: $0) } ?? .null], layer: l.id)
        }
        let rect = LiquifyRender.meshRect(of: l, in: d.doc)
        var mesh = index.flatMap { filters[$0].liquify } ?? LiquifyMesh(width: rect.width, height: rect.height)
        var b = brush
        b.size = brush.size * LiquifyRender.meshScale(mesh, rect: rect)

        func points(_ need: Int) throws -> [CGPoint] {
            guard let s = at else { throw AgentError.badArgument("\(action) needs points: x,y\(need > 1 ? ",x2,y2" : "").") }
            let n = try a.numbers(.string(s), "at")
            guard n.count >= 2, n.count % 2 == 0 else { throw AgentError.badArgument("“\(s)”: give x,y pairs.") }
            let ps = stride(from: 0, to: n.count, by: 2).map { LiquifyRender.toMesh(CGPoint(x: n[$0], y: n[$0 + 1]), mesh, rect: rect) }
            guard ps.count >= need else { throw AgentError.badArgument("\(action) needs a start and an end: x1,y1,x2,y2.") }
            return ps
        }
        let ticks = max(1, Int(try num("ticks", 10)))
        switch action {
        case "new":
            break
        case "forward-warp", "forward", "warp", "push-left", "push":
            let tool: LiquifyTool = action.hasPrefix("push") ? .pushLeft : .forwardWarp
            let ps = try points(2)
            for (p, q) in zip(ps, ps.dropFirst()) { mesh.stroke(tool, from: p, to: q, brush: b, alt: alt) }
        case "reconstruct" where opts["amount"] != nil:
            mesh.reconstruct(amount: try num("amount", 100))
        case "twirl", "pucker", "bloat", "smooth", "reconstruct":
            let tool = LiquifyTool.named(action)!
            let ps = try points(1)
            for p in ps { for _ in 0..<ticks { mesh.dab(tool, at: p, brush: b, alt: alt) } }
            for (p, q) in zip(ps, ps.dropFirst()) { mesh.stroke(tool, from: p, to: q, brush: b, alt: alt) }
        case "freeze", "thaw":
            let tool: LiquifyTool = action == "freeze" ? .freezeMask : .thawMask
            let ps = try points(1)
            mesh.dab(tool, at: ps[0], brush: b)
            for (p, q) in zip(ps, ps.dropFirst()) { mesh.stroke(tool, from: p, to: q, brush: b) }
        case "restore", "restore-all":
            mesh.restoreAll()
        case "mask":
            switch (at ?? "").lowercased() {
            case "all": mesh.freezeAll()
            case "none": mesh.thawAll()
            case "invert": mesh.invertFreeze()
            default: throw AgentError.badArgument("mask takes all, none or invert.")
            }
        default:
            throw AgentError.badArgument("“\(action)”: say " + actions.joined(separator: ", ") + ".")
        }
        if let i = index {
            filters[i].liquify = mesh
        } else {
            var f = SmartFilter(.liquify)
            f.liquify = mesh
            filters.append(f)
            index = filters.count - 1
        }
        let firstFilter = l.filters.isEmpty
        d.doc.update(l.id) { layer in
            layer.filters = filters
            if firstFilter, layer.filterMask == nil { layer.filterMask = LayerMask(Mask(base: 1)) }   // Photoshop's white filter mask
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["liquify": describe(filters[index!], at: index!)], layer: l.id)
    }

    static func describe(_ f: SmartFilter, at i: Int) -> JSON {
        let m = f.liquify
        return ["n": .number(Double(i + 1)), "enabled": .bool(f.enabled), "summary": .string(f.summary),
                "mesh": m.map { ["cols": .number(Double($0.cols)), "rows": .number(Double($0.rows)),
                                 "maxOffset": .number(($0.maxOffset * 10).rounded() / 10), "frozen": .bool($0.hasFreeze)] } ?? .null]
    }
}
