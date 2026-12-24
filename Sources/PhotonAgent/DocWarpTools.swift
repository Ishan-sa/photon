import Foundation
import PhotonCore

/// `photon-cli doc warp <doc> <layer> <style> [bend=50 h=0 v=0 vertical] | custom <16 points> | none`
/// and the `photon_doc_warp` MCP tool: Photoshop's Free Transform ▸ Warp (and Warp Text on text
/// layers, which stay editable). Also `doc set <layer> text.warp=arc,50` (see `parse`).
enum DocWarpTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let styles = WarpStyle.presets.map(\.cliName).joined(separator: ", ")

    static let all: [Tool] = [
        Tool(name: "photon_doc_warp", command: "doc warp",
             summary: """
             Warps a layer as Photoshop's Free Transform ▸ Warp: a Bézier patch over the layer's content box (a painted layer's pixels), applied before its placement, so moving, scaling or distorting the layer carries it along and a linked mask warps with it. On a text layer it is Warp Text: the text stays editable. style: a preset (\(styles)) with bend, h (horizontal distortion) and v (vertical distortion), each −100…100 % (bend defaults to 50), and vertical for the vertical orientation; custom with 16 control points (32 numbers x y …, fractions 0–1 of the content box, top-left origin, row by row from the top: corner, handle, handle, corner; then the inner rows) — custom alone is the flat grid; none removes the warp. Split Warp: grid 3x3 (default, 3x3, 4x4, 5x5 or any NxM) splits the warp into equal patches keeping its shape; split u=0.4 v=0.6 adds a vertical and/or horizontal split line (fractions of the content box; both is Split Crosswise); remove-split u=0.4 (or v=…) removes the nearest split line. No style: shows the current warp.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "style": prop("string", "none, custom, a preset (\(styles)), or for Split Warp grid, split or remove-split."),
                "set": prop(["array", "object", "string"], "Preset: bend=50 h=0 v=0 vertical. Custom: 32 numbers (or 16 x,y pairs).", ["items": ["type": "string"]]),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "style", "set"], aliases: [:], run: run),
    ]

    struct BadWarp: Error, CustomStringConvertible { let description: String }

    /// A warp from words: `arc,50`, `arc bend=50 h=-20 vertical`, `custom x0 y0 … x15 y15`, `none` (nil).
    static func parse(_ style: String, _ rest: [String]) throws -> LayerWarp? {
        let head = style.trimmingCharacters(in: .whitespaces).lowercased()
        // "arc,50,10" in one word
        var tokens = rest.flatMap { $0.split(whereSeparator: { $0 == " " || $0 == ";" }).map(String.init) }
        var name = head
        if head.contains(",") && !head.contains("=") {
            let parts = head.split(separator: ",").map(String.init)
            name = parts[0]
            tokens = Array(parts.dropFirst()) + tokens
        }
        if name == "none" || name == "off" { return nil }
        if name == "custom" {
            let n = tokens.flatMap { $0.split(separator: ",") }.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if n.isEmpty { return LayerWarp(style: .custom) }
            guard n.count == 32 else { throw BadWarp(description: "custom takes 16 points: 32 numbers x y (fractions of the content box), got \(n.count).") }
            return LayerWarp(style: .custom, points: n)
        }
        guard let st = WarpStyle.named(name), st != .custom else {
            throw BadWarp(description: "“\(style)”: a warp style is none, custom or one of \(styles).")
        }
        var w = LayerWarp(style: st)
        var bare: [Double] = []
        for t in tokens {
            let kv = t.split(separator: "=", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces).lowercased() }
            if kv.count == 1 {
                switch kv[0] {
                case "vertical": w.vertical = true
                case "horizontal": w.vertical = false
                case "": break
                default:
                    for part in kv[0].split(separator: ",") {
                        guard let n = Double(part.replacingOccurrences(of: "%", with: "")) else { throw BadWarp(description: "“\(t)”: say bend=50, h=10, v=-20 or vertical.") }
                        bare.append(n)
                    }
                }
                continue
            }
            if kv[0] == "orientation" { w.vertical = kv[1].hasPrefix("v"); continue }
            guard let n = Double(kv[1].replacingOccurrences(of: "%", with: "")), n.isFinite else { throw BadWarp(description: "\(kv[0]) must be a number (−100…100).") }
            switch kv[0] {
            case "bend", "b": w.bend = n
            case "h", "horizontal", "horizontal_distortion", "hdistortion": w.horizontalDistortion = n
            case "v", "vertical_distortion", "vdistortion": w.verticalDistortion = n
            default: throw BadWarp(description: "Unknown warp key “\(kv[0])”: bend, h, v or vertical.")
            }
        }
        // bare numbers: bend, h, v
        if bare.count > 0 { w.bend = bare[0] }
        if bare.count > 1 { w.horizontalDistortion = bare[1] }
        if bare.count > 2 { w.verticalDistortion = bare[2] }
        for v in [w.bend, w.horizontalDistortion, w.verticalDistortion] where abs(v) > 100 {
            throw BadWarp(description: "Bend and distortions are −100…100 %.")
        }
        return LayerWarp(style: st, bend: w.bend, horizontalDistortion: w.horizontalDistortion, verticalDistortion: w.verticalDistortion, vertical: w.vertical)
    }

    /// `doc set text.warp=…`: one string (`arc,50`, `arc bend=50 vertical`, `none`).
    static func parse(_ s: String) throws -> LayerWarp? {
        let words = s.split(separator: " ").map(String.init)
        guard let first = words.first else { return nil }
        return try parse(first, Array(words.dropFirst()))
    }

    static func describe(_ w: LayerWarp?, size: CGSize) -> JSON {
        guard let w, !w.isIdentity else { return "none" }
        var o: [String: JSON] = ["style": .string(w.style.cliName), "summary": .string(w.summary)]
        if w.style == .custom {
            o["points"] = .array(w.customMesh?.p.map { [.number(r4(Double($0.x))), .number(r4(Double($0.y)))] } ?? [])
            if w.isSplit {
                o["columns"] = .array((w.columns ?? []).map { .number(r4($0)) }); o["rows"] = .array((w.rows ?? []).map { .number(r4($0)) })
            }
        } else {
            o["bend"] = .number(w.bend); o["horizontalDistortion"] = .number(w.horizontalDistortion)
            o["verticalDistortion"] = .number(w.verticalDistortion); o["orientation"] = .string(w.vertical ? "vertical" : "horizontal")
        }
        return .object(o)
    }

    static func r4(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }

    /// Split Warp: `grid NxM` (or default), `split u=0.4 v=0.6` (a vertical / horizontal line at
    /// those fractions of the content box; both: crosswise), `remove-split u=0.4` (the line nearest).
    static func splitWarp(_ action: String, _ words: [String], current: LayerWarp?, size: CGSize) throws -> LayerWarp {
        var m = (current ?? LayerWarp(style: .custom)).mesh(content: size)
        let tokens = words.flatMap { $0.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) }
        func value(_ k: String) throws -> Double? {
            guard let t = tokens.first(where: { $0.lowercased().hasPrefix(k + "=") }) else { return nil }
            guard let v = Double(t.dropFirst(k.count + 1)), v > 0, v < 1 else { throw AgentError.badArgument("\(k) is a fraction of the content box, between 0 and 1.") }
            return v
        }
        switch action {
        case "grid":
            let spec = tokens.first?.lowercased() ?? "default"
            if spec == "default" { m = m.regridded(columns: 1, rows: 1) } else {
                let n = spec.split(separator: "x").compactMap { Int($0) }
                guard n.count == 2, (1...50).contains(n[0]), (1...50).contains(n[1]) else { throw AgentError.badArgument("grid is default or NxM (3x3, 4x4, 5x5, up to 50x50).") }
                m = m.regridded(columns: n[0], rows: n[1])
            }
        case "split":
            let u = try value("u"), v = try value("v")
            guard u != nil || v != nil else { throw AgentError.badArgument("split takes u=… (a vertical line) and/or v=… (a horizontal line), fractions of the content box.") }
            if let u { m = m.splitting(u: u) }
            if let v { m = m.splitting(v: v) }
        default:
            let u = try value("u"), v = try value("v")
            if let u, let k = m.us.indices.dropFirst().dropLast().min(by: { abs(m.us[$0] - u) < abs(m.us[$1] - u) }) { m = m.removingColumnSplit(k) }
            else if let v, let k = m.vs.indices.dropFirst().dropLast().min(by: { abs(m.vs[$0] - v) < abs(m.vs[$1] - v) }) { m = m.removingRowSplit(k) }
            else { throw AgentError.badArgument("remove-split takes u=… or v=… near a split line, and the warp needs one there.") }
        }
        return LayerWarp(custom: m)
    }

    static func words(_ a: Arguments) throws -> [String] {
        guard let v = a.raw["set"], !v.isNull else { return [] }
        if case .object(let o) = v {
            return o.sorted { $0.key < $1.key }.map { k, j in
                j.bool.map { $0 ? k : "" } ?? "\(k)=\(j.string ?? j.number.map { String($0) } ?? "")"
            }
        }
        if case .array(let xs) = v { return xs.map { $0.string ?? $0.number.map { String($0) } ?? "" } }
        return try a.strings("set")
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard l.content.transform != nil else {
            throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()): warp works on image, pixel, text and shape layers.")
        }
        var size = DocumentRenderer.contentSize(of: l, in: d.doc)
        var notes: [String] = []
        if let style = try a.optString("style") {
            let w: LayerWarp?
            let lower = style.lowercased()
            // a painted layer warps over its pixels, not over the sheet they're on
            if lower != "none", lower != "off", let cut = try DocumentRenderer(package: d.package).trimmed(l, in: d.doc) {
                d.doc.update(l.id) { $0 = cut }
                size = DocumentRenderer.contentSize(of: cut, in: d.doc)
            }
            if lower == "grid" || lower == "split" || lower == "remove-split" {
                // Split Warp (track 3): on the layer's current warp, its shape kept
                w = try splitWarp(lower, try words(a), current: l.content.effectiveWarp, size: size)
            } else {
                do { w = try parse(style, try words(a)) } catch let e as BadWarp { throw AgentError.badArgument(e.description) }
            }
            if !l.locks.canMove { notes.append("“\(l.name)” has its position locked; the warp was applied anyway.") }
            d.doc.update(l.id) { $0.content.setWarp(w) }
            try DocOperations.save(d)
            if case .text = l.content { notes.append("Warp Text: the text stays editable (doc set \(l.name) text.content=…).") }
        }
        let now = d.doc.layer(l.id) ?? l
        var o: [String: JSON] = ["warp": describe(now.content.effectiveWarp, size: size)]
        if let b = d.doc.bounds(of: now) {
            o["bounds"] = [.number(r4(Double(b.minX))), .number(r4(Double(b.minY))), .number(r4(Double(b.width))), .number(r4(Double(b.height)))]
        }
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return try DocOperations.result(d, o, layer: l.id)
    }
}
