import CoreGraphics
import Foundation
import PhotonCore

/// `doc type` (and its MCP tool): the Type menu's conversions and character styles on part of a
/// text; and the Character panel's, gradient and pattern settings `doc set` takes.
enum DocTypeTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let characterHelp = "size (pt), font, color, tracking, leading (pt or auto), kerning (metrics, optical, none), horizontalScale / verticalScale (%), baselineShift (pt), fauxBold, fauxItalic, allCaps, smallCaps, underline, strikethrough (on/off)"

    static let all: [Tool] = [
        Tool(name: "photon_doc_type", command: "doc type",
             summary: "Type commands on a text layer. style: character settings on part of the text only (`text` = the words to style, or range start,end in characters; doc set text.* styles the whole layer), e.g. set [\"color=#ff0000\", \"fauxBold=on\"]. to-paragraph / to-point: Convert to Paragraph Text / Point Text. work-path: Create Work Path from the letters' outlines. to-shape: Convert to Shape (the text can't be typed in afterwards).",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "style, to-paragraph, to-point, work-path or to-shape.", ["enum": ["style", "to-paragraph", "to-point", "work-path", "to-shape"]]),
                "text": prop("string", "style: the part to style; every place it appears."),
                "range": prop(["array", "string"], "style: or start,end character positions (0 = before the first).", ["items": ["type": "integer"]]),
                "set": prop(["array", "object", "string"], "style: \(characterHelp), as key=value or an object.", ["items": ["type": "string"]]),
             ], required: ["doc", "layer", "action"], positionals: ["doc", "layer", "action", "set"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer")), ppi = d.doc.canvas.ppi
        guard case .text(let t) = l.content else { throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()), not a text layer.") }
        if l.locks.all { throw AgentError.badArgument("“\(l.name)” is locked (doc set <doc> \"\(l.name)\" locks.all=false).") }
        var o: [String: JSON] = [:]
        let action = try a.string("action").lowercased()
        switch action {
        case "style":
            let ranges = try ranges(a, in: t)
            let sets = try Operations.assignments(a)
            guard !sets.isEmpty else { throw AgentError.badArgument("Say what to set: \(characterHelp).") }
            let u = try styled(t, ranges) { r in
                for (k, v) in sets {
                    let key = k.hasPrefix("text.") ? String(k.dropFirst(5)) : k
                    guard try setCharacter(&r, key: key, value: v, rawKey: k) else { throw AgentError.badArgument("Unknown character setting “\(k)”. Use \(characterHelp).") }
                }
            }
            var x = l
            x.content = .text(reanchored(u, from: t, ppi: ppi))
            d.doc.update(l.id) { $0 = x }
            o["styled"] = .number(Double(ranges.count))
        case "to-paragraph", "to-point":
            let paragraph = action == "to-paragraph"
            guard t.isParagraph != paragraph else { throw AgentError.badArgument("“\(l.name)” is \(paragraph ? "paragraph" : "point") text already.") }
            let u = paragraph ? t.toParagraph(ppi: ppi) : t.toPoint(ppi: ppi)
            d.doc.update(l.id) { $0.content = .text(u) }
        case "work-path":
            let p = TypeConvert.outline(t, ppi: ppi)
            guard !p.isEmpty else { throw AgentError.badArgument("“\(l.name)” draws nothing to outline.") }
            d.doc.workPath = p
            o["workPath"] = ["bounds": DocOperations.rect(p.bounds)]
        case "to-shape":
            guard let s = TypeConvert.shape(t, ppi: ppi) else { throw AgentError.badArgument("“\(l.name)” draws nothing to convert.") }
            ShapeGeometry.replaceContent(of: l.id, with: .shape(s), in: &d.doc, package: d.package)
        default: throw AgentError.badArgument("“action” is style, to-paragraph, to-point, work-path or to-shape.")
        }
        o["done"] = .string(action)
        try DocOperations.save(d)
        return try DocOperations.result(d, o, layer: l.id)
    }

    /// Where the parts to style are, in characters.
    private static func ranges(_ a: Arguments, in t: TextContent) throws -> [Range<Int>] {
        let plain = Array(t.plainText)
        if let v = a.raw["range"], !v.isNull {
            if a.has("text") { throw AgentError.badArgument("Give text or range, not both.") }
            let n = try a.numbers(v, "range")
            guard n.count == 2, n[0] >= 0, n[1] > n[0], n[1] <= Double(plain.count) else { throw AgentError.badArgument("“range” is start,end within 0…\(plain.count), the text's characters.") }
            return [Int(n[0])..<Int(n[1])]
        }
        guard let find = try a.optString("text").map(Array.init), !find.isEmpty else { throw AgentError.badArgument("Say which part: text (the words) or range start,end. doc set text.* styles the whole layer.") }
        var out: [Range<Int>] = [], i = 0
        while i + find.count <= plain.count {
            if Array(plain[i..<(i + find.count)]) == find { out.append(i..<(i + find.count)); i += find.count } else { i += 1 }
        }
        guard !out.isEmpty else { throw AgentError.notFound("“\(String(find))” isn't in the text: “\(t.plainText.prefix(200))”.") }
        return out
    }

    /// The text with `change` made to the characters in `ranges`, split into runs as needed.
    static func styled(_ t: TextContent, _ ranges: [Range<Int>], _ change: (inout TextRun) throws -> Void) rethrows -> TextContent {
        var u = t, runs: [TextRun] = [], at = 0
        for r in t.runs {
            let chars = Array(r.text), end = at + chars.count
            var cuts = Set([at, end])
            for x in ranges { for c in [x.lowerBound, x.upperBound] where c > at && c < end { cuts.insert(c) } }
            let s = cuts.sorted()
            for (a, b) in zip(s, s.dropFirst()) where b > a {
                var piece = r
                piece.text = String(chars[(a - at)..<(b - at)])
                if ranges.contains(where: { $0.contains(a) }) { try change(&piece) }
                runs.append(piece)
            }
            at = end
        }
        u.runs = runs
        return u
    }

    /// Point text keeps its anchor as its size changes, as the Type tool does.
    static func reanchored(_ u: TextContent, from t: TextContent, ppi: Double) -> TextContent {
        guard !u.isParagraph, !t.isParagraph else { return u }
        var u = u
        u.transform = TextContent.reanchored(t.transform, old: TypeLayout.cached(t, ppi: ppi), new: TypeLayout.cached(u, ppi: ppi))
        return u
    }

    private static func on(_ v: JSON, _ key: String) throws -> Bool {
        if let b = v.bool { return b }
        switch v.string?.lowercased() {
        case "on", "true", "yes": return true
        case "off", "false", "no": return false
        default: throw AgentError.badArgument("\(key) is on or off.")
        }
    }

    private static func number(_ v: JSON, _ key: String, _ r: ClosedRange<Double>) throws -> Double {
        guard let n = v.number ?? v.string.map({ $0.replacingOccurrences(of: "%", with: "") }).flatMap(Double.init) else { throw AgentError.badArgument("\(key) must be a number.") }
        try Operations.checkRange(key, n, r)
        return n
    }

    /// One Character panel setting on a run; false if `key` isn't one.
    static func setCharacter(_ r: inout TextRun, key: String, value v: JSON, rawKey: String) throws -> Bool {
        switch key {
        case "size": r.size = try number(v, rawKey, 0.1...5000)
        case "font": r.font = try DocOperations.fontName(v.string ?? "")
        case "color", "colour":
            guard let s = v.string else { throw AgentError.badArgument("\(rawKey) is #rrggbb.") }
            r.color = try DocOperations.color(s)
        case "tracking": r.tracking = try number(v, rawKey, -1000...10000)
        case "leading": r.leading = v.string?.lowercased() == "auto" ? nil : try number(v, rawKey, 0.1...5000)
        case "kerning":
            guard let k = v.string.flatMap({ $0 == "auto" ? .metrics : TextKerning(rawValue: $0.lowercased()) }) else { throw AgentError.badArgument("\(rawKey) is metrics, optical or none.") }
            r.kerning = k
        case "horizontalScale": r.horizontalScale = try number(v, rawKey, 1...1000)
        case "verticalScale": r.verticalScale = try number(v, rawKey, 1...1000)
        case "baselineShift": r.baselineShift = try number(v, rawKey, -5000...5000)
        case "fauxBold": r.fauxBold = try on(v, rawKey)
        case "fauxItalic": r.fauxItalic = try on(v, rawKey)
        case "allCaps": r.allCaps = try on(v, rawKey); if r.allCaps { r.smallCaps = false }
        case "smallCaps": r.smallCaps = try on(v, rawKey); if r.smallCaps { r.allCaps = false }
        case "underline": r.underline = try on(v, rawKey)
        case "strikethrough": r.strikethrough = try on(v, rawKey)
        default: return false
        }
        return true
    }

    /// `doc set text.<key>` for the whole layer, beyond what `setText` has; false if `key` isn't one.
    static func set(_ t: inout TextContent, key: String, value v: JSON, rawKey: String) throws -> Bool {
        switch key {
        case "orientation":
            guard let o = v.string.flatMap({ TextOrientation(rawValue: $0.lowercased()) }) else { throw AgentError.badArgument("\(rawKey) is horizontal or vertical.") }
            t.orientation = o
        case "antiAlias":
            guard let o = v.string.flatMap({ TextAntiAlias(rawValue: $0.lowercased()) }) else { throw AgentError.badArgument("\(rawKey) is \(TextAntiAlias.allCases.map(\.rawValue).joined(separator: ", ")).") }
            t.antiAlias = o
        default:
            var known = false
            for i in t.runs.indices { known = try setCharacter(&t.runs[i], key: key, value: v, rawKey: rawKey) }
            return known
        }
        return true
    }

    // MARK: Gradient and pattern fill layers

    static let gradientHelp = "gradient=#rrggbb,#rrggbb[,…] (colours at even steps, or #rrggbb@25% with places), gradient.style (\(GradientStyle.allCases.map(\.rawValue).joined(separator: ", "))), gradient.angle (degrees, 90 = bottom to top), gradient.scale (%), gradient.reverse"

    /// “#ff0000,#00ff00@40%,#0000ff”.
    static func gradientStops(_ s: String) throws -> [GradientStop] {
        let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2 else { throw AgentError.badArgument("A gradient has two colours or more: #rrggbb,#rrggbb (add @25% to place one).") }
        return try parts.enumerated().map { i, p in
            let x = p.split(separator: "@").map(String.init)
            var at = Double(i) / Double(parts.count - 1)
            if x.count == 2 {
                guard let n = Double(x[1].replacingOccurrences(of: "%", with: "")), (0...100).contains(n) else { throw AgentError.badArgument("“\(p)”: the place is 0–100%.") }
                at = n / 100
            }
            return GradientStop(at, try DocOperations.color(x[0]))
        }.sorted { $0.location < $1.location }
    }

    /// `doc set gradient…` / `pattern…` on a fill layer.
    static func setFill(_ l: inout DocLayer, _ parts: [String], _ v: JSON, rawKey: String, package: DocumentPackage) throws {
        guard case .fill(let f) = l.content else { throw AgentError.badArgument("\(parts[0]) is for fill layers; “\(l.name)” is a \(l.kindLabel.lowercased()).") }
        let key = parts.count > 1 ? parts[1] : ""
        if parts[0] == "gradient" {
            var g = GradientFill()
            if case .gradient(let now) = f.kind { g = now } else if !key.isEmpty { throw AgentError.badArgument("“\(l.name)” isn't a gradient fill. Write gradient=#rrggbb,#rrggbb first.") }
            switch key {
            case "", "colors": g.stops = try gradientStops(v.string ?? ""); g.opacities = []; g.midpoints = []; g.opacityStops = []
            case "style":
                guard let s = v.string.flatMap({ GradientStyle(rawValue: $0.lowercased()) }) else { throw AgentError.badArgument("\(rawKey) is \(GradientStyle.allCases.map(\.rawValue).joined(separator: ", ")).") }
                g.style = s
            case "angle": g.angle = try number(v, rawKey, -360...360)
            case "scale": g.scale = try number(v, rawKey, 10...1000)
            case "reverse": g.reverse = try on(v, rawKey)
            default: throw AgentError.badArgument("Unknown “\(rawKey)”. Use \(gradientHelp).")
            }
            l.content = .fill(FillContent(.gradient(g)))
            return
        }
        var p: PatternFill
        if key.isEmpty { p = try DocPatternTools.pattern(v.string ?? "", into: package) } else {
            guard case .pattern(let now) = f.kind else { throw AgentError.badArgument("“\(l.name)” isn't a pattern fill. Write pattern=<name> first (doc patterns lists them).") }
            p = now
            switch key {
            case "scale": p.scale = try number(v, rawKey, 1...1000)
            case "angle": p.angle = try number(v, rawKey, -360...360)
            default: throw AgentError.badArgument("Unknown “\(rawKey)”. Use pattern=<name>, pattern.scale (%) and pattern.angle (degrees).")
            }
        }
        l.content = .fill(FillContent(.pattern(p)))
    }
}
