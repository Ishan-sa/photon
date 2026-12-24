import CoreGraphics
import Foundation
import PhotonCore

/// `doc hue-range` / photon_doc_hue_range: Hue/Saturation's three eyedroppers.
enum DocHueRange {
    static let tool = Tool(
        name: "photon_doc_hue_range", command: "doc hue-range",
        summary: "Hue/Saturation's eyedroppers: colours of the picture set which hues a colour range covers. pick moves the range to the colour, add grows it to take the colour in, subtract shrinks it to leave the colour out. The colours are read below the adjustment layer, as they are before it. The range's own sliders are the adjustment's rangeStops (doc set).",
        properties: [
            "doc": DocTools.doc, "layer": .object(["type": "string", "description": "The Hue/Saturation layer: name, id or #row."]),
            "action": .object(["type": "string", "description": "pick, add or subtract.", "enum": ["pick", "add", "subtract"]]),
            "at": .object(["type": ["array", "string"], "description": "x,y or x1,y1,x2,y2,… canvas px, clicked in order.", "items": ["type": "number"]]),
            "range": .object(["type": "string", "description": "reds, yellows, greens, cyans, blues or magentas.", "enum": .array(ColorRange.allCases.map { .string($0.label.lowercased()) })]),
            "size": .object(["type": "integer", "description": "Sample Size: 1 (default, one pixel), 3, 5, 11, 31, 51 or 101 px square, averaged.", "enum": [1, 3, 5, 11, 31, 51, 101]]),
        ], required: ["doc", "layer", "action", "at", "range"], positionals: ["doc", "layer", "action", "at"], aliases: [:], run: run)

    static func run(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        guard case .adjustment(.hueSaturation(var h)) = l.content else { throw AgentError.badArgument("“\(l.name)” isn't a Hue/Saturation layer.") }
        if l.locks.all { throw AgentError.badArgument("“\(l.name)” is locked (doc set <doc> \"\(l.name)\" locks.all=false).") }
        if h.colorize { throw AgentError.badArgument("“\(l.name)” is set to Colorize, which has no colour ranges.") }
        guard let mode = HueRangePick(rawValue: try a.string("action").lowercased()) else { throw AgentError.badArgument("“action” is pick, add or subtract.") }
        let name = try a.string("range").lowercased()
        guard let range = ColorRange.allCases.first(where: { $0.label.lowercased() == name }) else { throw AgentError.badArgument("“range” is reds, yellows, greens, cyans, blues or magentas (Master covers every hue).") }
        let size = try a.optInt("size") ?? 1
        guard [1, 3, 5, 11, 31, 51, 101].contains(size) else { throw AgentError.badArgument("“size” is 1, 3, 5, 11, 31, 51 or 101.") }
        let n = try a.numbers(a.raw["at"] ?? .null, "at")
        guard n.count >= 2, n.count % 2 == 0, n.count <= 200 else { throw AgentError.badArgument("“at” is x,y pairs in canvas px (up to 100 points).") }
        let r = DocumentRenderer(package: d.package)
        for i in stride(from: 0, to: n.count, by: 2) {
            let p = CGPoint(x: n[i], y: n[i + 1])
            guard let c = HueRangeSample.color(at: p, below: l.id, in: d.doc, renderer: r, size: size) else { throw AgentError.badArgument("There's no colour at \(Int(p.x)),\(Int(p.y)) below “\(l.name)”.") }
            guard h.pick(c, range: range.rawValue, mode) else { throw AgentError.badArgument("The colour at \(Int(p.x)),\(Int(p.y)) is grey: it has no hue.") }
        }
        d.doc.update(l.id) { $0.content = .adjustment(.hueSaturation(h)) }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["range": .string(name), "stops": .array(h.stops(range.rawValue).map { .number($0) }), "covers": .string(h.stopsText(range.rawValue))], layer: l.id)
    }
}
