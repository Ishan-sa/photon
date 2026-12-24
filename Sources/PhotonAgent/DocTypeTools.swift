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

    static let characterHelp = "size (pt), font, color, tracking, leading (pt or auto), kerning (metrics, optical, none), horizontalScale / verticalScale (%), baselineShift (pt), fauxBold, fauxItalic, allCaps, smallCaps, underline, strikethrough (on/off), the OpenType features \(TypeFeature.menu.map(\.rawValue).joined(separator: ", ")) (on/off), stylisticSets (1+3 or none), axis.<tag> (a variable font's axis, e.g. axis.wght=300, or default)"

    private static let actions = ["style", "to-paragraph", "to-point", "work-path", "to-shape", "on-path", "in-shape", "off-path", "select", "glyph"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_type", command: "doc type",
             summary: "Type commands on a text layer. style: character settings on part of the text only (`text` = the words to style, or range start,end in characters; doc set text.* styles the whole layer), e.g. set [\"color=#ff0000\", \"fauxBold=on\"]. to-paragraph / to-point: Convert to Paragraph Text / Point Text. work-path: Create Work Path from the letters' outlines. to-shape: Convert to Shape (the text can't be typed in afterwards). on-path: Type on a Path: along path (a shape in canvas px, a saved path or work), between start and end (percent of its length), flip for its other side, move to slide it; without path it changes text that is on one already. in-shape: area type inside a closed path. off-path: ordinary type again. The path is kept with the layer. select: the Type Mask tools: the letters become the saved selection `name` (the layer stays; delete it for what the tools do). glyph: the characters given by text or range show another glyph of their font (glyph = its number from doc glyphs, or none).",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "text": prop("string", "style, glyph: the part to change; every place it appears."),
                "range": prop(["array", "string"], "style, glyph: or start,end character positions (0 = before the first).", ["items": ["type": "integer"]]),
                "set": prop(["array", "object", "string"], "style: \(characterHelp), as key=value or an object.", ["items": ["type": "string"]]),
                             "path": prop("string", "on-path, in-shape: \(PathSpec.help) | work (canvas px)."),
                "start": prop(["number", "string"], "on-path: where the text starts, percent of the path's length."),
                "end": prop(["number", "string"], "on-path: where it ends; on a closed path up to 200, past the first point."),
                "flip": prop("boolean", "on-path: the text on the path's other side."),
                "move": prop("number", "on-path: slide the text along the path by so many px."),
                "name": prop("string", "select: the saved selection's name (default Alpha 1…; one there already is replaced)."),
                "glyph": prop(["integer", "string"], "glyph: the glyph's number in the font, or none for the characters' own."),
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
        case "on-path", "in-shape":
            let u = try DocTypeStyleTools.onPath(t, a, inside: action == "in-shape", in: d.doc)
            d.doc.update(l.id) { $0.content = .text(u) }
            o["path"] = DocTypeStyleTools.pathJSON(u, ppi: ppi)
        case "off-path":
            guard t.path != nil else { throw AgentError.badArgument("“\(l.name)” isn't on a path or in a shape.") }
            d.doc.update(l.id) { $0.content = .text(t.withoutPath(ppi: ppi)) }
        case "select":
            guard let m = try TypeMask.selection(t, canvas: d.doc.size, ppi: ppi, into: d.package) else { throw AgentError.badArgument("No letter of “\(l.name)” is on the canvas.") }
            let name = (try a.optString("name") ?? "").trimmingCharacters(in: .whitespaces)
            if let old = name.isEmpty ? nil : SelectionSpec.named(name, in: d.doc), let i = d.doc.savedSelections.firstIndex(where: { $0.id == old.id }) {
                d.doc.savedSelections[i].mask = m
                o["selection"] = .string(old.name)
            } else {
                let s = NamedSelection(name: name.isEmpty ? Calculations.channelName(in: d.doc) : name, mask: m)
                d.doc.savedSelections.append(s)
                o["selection"] = .string(s.name)
            }
        case "glyph":
            let ranges = try ranges(a, in: t)
            guard let v = a.raw["glyph"] else { throw AgentError.badArgument("glyph is a number from doc glyphs, or none.") }
            let off = v.string.map { ["none", "default"].contains($0.lowercased()) } ?? false
            let id = v.number ?? v.string.flatMap(Double.init)
            let plain = Array(t.plainText)
            let u = try styled(t, ranges) { r in
                guard !off else { r.alternate = nil; return }
                let info = TypeFontInfo.of(r.font)
                guard let id, id == id.rounded(), id >= 0, id < Double(info.glyphCount) else { throw AgentError.badArgument("glyph is a number under \(info.glyphCount) (\(r.font)), or none.") }
                r.alternate = AlternateGlyph(font: r.font, glyph: Int(id), text: ranges.first.map { String(plain[$0]) })
            }
            var x = l
            x.content = .text(reanchored(u, from: t, ppi: ppi))
            d.doc.update(l.id) { $0 = x }
            o["styled"] = .number(Double(ranges.count))
        default: throw AgentError.badArgument("“action” is \(actions.joined(separator: ", ")).")
        }
        o["done"] = .string(action)
        try DocOperations.save(d)
        return try DocOperations.result(d, o, layer: l.id)
    }

    /// Where the parts to style are, in characters.
    static func ranges(_ a: Arguments, in t: TextContent) throws -> [Range<Int>] {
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
        case "smallCaps": r.setSmallCaps(try on(v, rawKey)); if r.smallCaps { r.allCaps = false }
        case "underline": r.underline = try on(v, rawKey)
        case "strikethrough": r.strikethrough = try on(v, rawKey)
        case "stylisticSets":
            let s = v.string ?? v.number.map { String(Int($0)) } ?? v.array?.compactMap { $0.number.map { String(Int($0)) } }.joined(separator: "+") ?? ""
            if s.isEmpty || s.lowercased() == "none" { r.stylisticSets = []; break }
            let n = s.split(whereSeparator: { "+, ".contains($0) }).map { Int($0) }
            guard n.allSatisfy({ $0.map((1...20).contains) ?? false }) else { throw AgentError.badArgument("\(rawKey) is numbers from 1 to 20, as 1+3, or none.") }
            r.stylisticSets = Set(n.compactMap { $0 })
        case let k where k.hasPrefix("axis."):
            let tag = String(k.dropFirst(5)), axes = TypeFontInfo.of(r.font).axes
            guard let x = axes.first(where: { $0.tag == tag }) else {
                throw AgentError.badArgument("\(r.font) has no axis “\(tag)”" + (axes.isEmpty ? " (it isn't a variable font)." : ": it has \(axes.map(\.tag).joined(separator: ", "))."))
            }
            var now = r.axes ?? [:]
            now[tag] = v.string?.lowercased() == "default" ? nil : try number(v, rawKey, x.min...x.max)
            r.axes = now.isEmpty ? nil : now
        default:
            guard let f = TypeFeature(rawValue: key), f != .smallCaps else { return false }
            r.set(f, try on(v, rawKey))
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
