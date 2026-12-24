import CoreGraphics
import Foundation
import PhotonCore

/// `doc type-styles` (the Character Styles and Paragraph Styles panels) and `doc glyphs` (the Glyphs
/// panel's list); with DocTypeTools' `doc type`: type on a path and in a shape, the Type Mask tools'
/// selection, a glyph picked by hand.
enum DocTypeStyleTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let actions = ["list", "new", "edit", "apply", "clear", "redefine", "rename", "duplicate", "delete", "load", "save-defaults", "load-defaults"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_type_styles", command: "doc type-styles",
             summary: "The Character Styles and Paragraph Styles panels. list (default); new: a style from a text layer (from), from settings (set) or both; edit: change what a style sets (set, unset); every text with the style follows, except where it was changed by hand (an override); apply: to a layer, or to part of it (text or range: characters; paragraphs: which ones), style none takes it off; clear: Clear Override; redefine: the style takes over the layer's overrides; rename, duplicate, delete (the type keeps its look); load: styles from another Photon document (names already there are left alone); save-defaults / load-defaults: the styles new documents start with.",
             properties: [
                "doc": DocTools.doc,
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "name": prop("string", "The style, by name (new: its name; the default is Character Style 1…). apply: none for no style."),
                "kind": prop("string", "character (default) or paragraph; needed when both have the name.", ["enum": ["character", "paragraph"]]),
                "layer": prop("string", "apply, clear, redefine: the text layer (id, name or #n)."),
                "text": prop("string", "apply, clear with a character style: only these words."),
                "range": prop(["array", "string"], "apply, clear with a character style: or start,end characters.", ["items": ["type": "integer"]]),
                "paragraphs": prop("string", "apply, clear with a paragraph style: which paragraphs, 2 or 1-3 (default all)."),
                "from": prop("string", "new: the text layer it is made from. load: the document to take styles from."),
                "set": prop(["array", "object", "string"], "new, edit: \(DocTypeTools.characterHelp); a paragraph style also takes align, indentLeft, indentRight, indentFirst, spaceBefore, spaceAfter, hyphenate.", ["items": ["type": "string"]]),
                "unset": prop(["array", "string"], "edit: settings the style no longer says anything about: \(CharacterField.allCases.map(\.rawValue).joined(separator: ", ")).", ["items": ["type": "string"]]),
                "to": prop("string", "rename: the new name."),
             ], required: ["doc"], positionals: ["doc", "action", "name", "set"], aliases: [:], run: run),
        Tool(name: "photon_doc_glyphs", command: "doc glyphs",
             summary: "The Glyphs panel: a font's glyphs, with the OpenType features, stylistic sets and variable font axes it has. character lists what else the font has for it (Alternates for Selection). Put one in a text with doc type <doc> <layer> glyph.",
             properties: [
                "font": prop("string", "Font, PostScript or full name."),
                "category": prop("string", "What to list (default all).", ["enum": .array(GlyphCategory.allCases.filter { $0 != .alternates }.map { .string($0.rawValue) })]),
                "character": prop("string", "Only this character's alternates."),
                "limit": prop("integer", "At most so many (default 200)."),
             ], required: ["font"], positionals: ["font", "character"], aliases: [:], run: glyphs),
    ]

    // MARK: Glyphs

    static func json(_ g: TypeFontInfo.Glyph) -> JSON {
        var o: [String: JSON] = ["glyph": .number(Double(g.id)), "text": .string(g.text), "unicode": .string(g.unicode)]
        if g.isAlternate { o["alternate"] = true }
        if let t = g.tag { o["feature"] = .string(t) }
        return .object(o)
    }

    static func glyphs(_ a: Arguments) throws -> ToolOutput {
        let font = try DocOperations.fontName(try a.string("font")), info = TypeFontInfo.of(font)
        let limit = try a.optInt("limit") ?? 200
        guard limit > 0 else { throw AgentError.badArgument("limit is 1 or more.") }
        var list: [TypeFontInfo.Glyph]
        if let c = try a.optString("character") {
            if a.has("category") { throw AgentError.badArgument("Give character or category, not both.") }
            list = info.alternates(for: c)
        } else {
            let name = try a.optString("category") ?? GlyphCategory.all.rawValue
            guard let c = GlyphCategory(rawValue: name) else { throw AgentError.badArgument("category is \(GlyphCategory.allCases.dropFirst().map(\.rawValue).joined(separator: ", ")).") }
            list = info.glyphs.filter(c.contains)
        }
        let n = list.count
        list = Array(list.prefix(limit))
        return ToolOutput(.object([
            "font": .string(font), "count": .number(Double(n)), "glyphs": .array(list.map(json)),
            "features": .array(TypeFeature.allCases.filter(info.has).map { .string($0.rawValue) }),
            "stylisticSets": .array(info.sets.map { n in .object(["set": .number(Double(n)), "name": .string(info.setNames[n] ?? "Set \(n)")]) }),
            "axes": .array(info.axes.map { .object(["tag": .string($0.tag), "name": .string($0.name), "min": .number($0.min), "max": .number($0.max), "value": .number($0.value)]) }),
        ]))
    }

    // MARK: Styles

    private enum Style { case character(CharacterTypeStyle), paragraph(ParagraphTypeStyle)
        var id: UUID { switch self { case .character(let s): s.id; case .paragraph(let s): s.id } }
        var name: String { switch self { case .character(let s): s.name; case .paragraph(let s): s.name } }
    }

    private static func kind(_ a: Arguments) throws -> String? {
        guard let k = try a.optString("kind")?.lowercased() else { return nil }
        guard ["character", "paragraph"].contains(k) else { throw AgentError.badArgument("kind is character or paragraph.") }
        return k
    }

    private static func style(_ a: Arguments, _ st: TypeStyles) throws -> Style {
        let name = try a.string("name"), k = try kind(a)
        func same(_ s: String) -> Bool { s.caseInsensitiveCompare(name) == .orderedSame }
        let c = k == "paragraph" ? nil : st.character.first { $0.name == name } ?? st.character.first { same($0.name) }
        let p = k == "character" ? nil : st.paragraph.first { $0.name == name } ?? st.paragraph.first { same($0.name) }
        if c != nil, p != nil { throw AgentError.badArgument("Both a character and a paragraph style are called “\(name)”: give kind.") }
        if let c { return .character(c) }
        if let p { return .paragraph(p) }
        let names = st.character.map(\.name) + st.paragraph.map(\.name)
        throw AgentError.notFound("No \(k.map { $0 + " " } ?? "")style “\(name)”. " + (names.isEmpty ? "The document has none." : "There are: \(names.joined(separator: ", "))."))
    }

    private static func textLayer(_ d: DocOperations.Doc, _ ref: String) throws -> (DocLayer, TextContent) {
        let l = try DocOperations.resolve(d.doc, ref)
        guard case .text(let t) = l.content else { throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()), not a text layer.") }
        return (l, t)
    }

    static func characterJSON(_ r: TextRun, _ fields: Set<CharacterField>) -> JSON {
        var o: [String: JSON] = [:]
        for f in fields {
            switch f {
            case .font: o["font"] = .string(r.font)
            case .size: o["size"] = .number(r.size)
            case .leading: o["leading"] = r.leading.map { .number($0) } ?? "auto"
            case .tracking: o["tracking"] = .number(r.tracking)
            case .kerning: o["kerning"] = .string(r.kerning.rawValue)
            case .color: o["color"] = .string(DocOperations.hex(r.color))
            case .baselineShift: o["baselineShift"] = .number(r.baselineShift)
            case .horizontalScale: o["horizontalScale"] = .number(r.horizontalScale)
            case .verticalScale: o["verticalScale"] = .number(r.verticalScale)
            case .fauxBold: o["fauxBold"] = .bool(r.fauxBold)
            case .fauxItalic: o["fauxItalic"] = .bool(r.fauxItalic)
            case .allCaps: o["allCaps"] = .bool(r.allCaps)
            case .smallCaps: o["smallCaps"] = .bool(r.smallCaps)
            case .underline: o["underline"] = .bool(r.underline)
            case .strikethrough: o["strikethrough"] = .bool(r.strikethrough)
            case .openType:
                o["features"] = .array(TypeFeature.menu.filter(r.has).map { .string($0.rawValue) })
                if !r.stylisticSets.isEmpty { o["stylisticSets"] = .array(r.stylisticSets.sorted().map { .number(Double($0)) }) }
            case .axes: if let x = r.axes { o["axes"] = .object(x.mapValues { .number($0) }) }
            }
        }
        return .object(o)
    }

    private static func json(_ s: Style, in doc: PhotonDocument) -> JSON {
        var used: [String] = [], over: [String] = []
        let st = doc.styles
        for l in doc.allLayers {
            guard case .text(let t) = l.content else { continue }
            switch s {
            case .character(let c):
                let runs = t.runs.filter { $0.characterStyle == c.id }
                guard !runs.isEmpty else { continue }
                used.append(l.name)
                if runs.contains(where: { !TextContent.overrides($0, character: c).isEmpty }) { over.append(l.name) }
            case .paragraph(let p):
                let ps = (0..<t.paragraphCount).filter { t.paragraphStyle($0).style == p.id }
                guard !ps.isEmpty else { continue }
                used.append(l.name)
                if ps.contains(where: { let o = t.overrides(paragraph: $0, styles: st); return !o.characters.isEmpty || !o.paragraph.isEmpty }) { over.append(l.name) }
            }
        }
        var o: [String: JSON] = ["name": .string(s.name), "id": .string(s.id.uuidString), "layers": .array(used.map { .string($0) })]
        if !over.isEmpty { o["overridden"] = .array(over.map { .string($0) }) }
        switch s {
        case .character(let c): o["kind"] = "character"; o["sets"] = characterJSON(c.character, c.fields)
        case .paragraph(let p):
            o["kind"] = "paragraph"; o["sets"] = characterJSON(p.character, p.fields)
            o["paragraph"] = .object(["align": .string(p.paragraph.alignment.rawValue), "indentLeft": .number(p.paragraph.indentLeft), "indentRight": .number(p.paragraph.indentRight),
                                      "indentFirst": .number(p.paragraph.indentFirst), "spaceBefore": .number(p.paragraph.spaceBefore), "spaceAfter": .number(p.paragraph.spaceAfter),
                                      "hyphenate": .bool(p.paragraph.hyphenate)])
        }
        return .object(o)
    }

    static func field(_ key: String) -> CharacterField? {
        if let f = CharacterField(rawValue: key == "colour" ? "color" : key) { return f }
        if TypeFeature(rawValue: key) != nil || key == "stylisticSets" { return .openType }
        return key.hasPrefix("axis.") ? .axes : nil
    }

    private static func set(_ s: inout Style, _ sets: [(String, JSON)]) throws {
        for (k, v) in sets {
            switch s {
            case .character(var c):
                guard let f = field(k), try DocTypeTools.setCharacter(&c.character, key: k, value: v, rawKey: k) else { throw AgentError.badArgument("Unknown character setting “\(k)”. Use \(DocTypeTools.characterHelp).") }
                c.fields.insert(f); s = .character(c)
            case .paragraph(var p):
                if let f = field(k), try DocTypeTools.setCharacter(&p.character, key: k, value: v, rawKey: k) { p.fields.insert(f) }
                else if try DocOperations.setParagraph(&p.paragraph, key: k, value: v, rawKey: k) { p.paragraphFields = Set(ParagraphField.allCases) }
                else { throw AgentError.badArgument("Unknown setting “\(k)”. Use \(DocTypeTools.characterHelp), align, indentLeft, indentRight, indentFirst, spaceBefore, spaceAfter or hyphenate.") }
                s = .paragraph(p)
            }
        }
    }

    private static func put(_ s: Style, in d: inout PhotonDocument) {
        switch s { case .character(let c): d.setCharacterStyle(c); case .paragraph(let p): d.setParagraphStyle(p) }
    }

    private static func paragraphs(_ a: Arguments, in t: TextContent) throws -> ClosedRange<Int>? {
        guard let s = try a.optString("paragraphs") else { return nil }
        let n = s.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let lo = n.first, n.count <= 2, let hi = n.last, lo >= 1, hi >= lo, hi <= t.paragraphCount else { throw AgentError.badArgument("paragraphs is 2 or 1-3, within 1…\(t.paragraphCount).") }
        return (lo - 1)...(hi - 1)
    }

    /// A character range as UTF-16, what the document's own type functions take.
    static func utf16(_ r: Range<Int>, in t: TextContent) -> NSRange {
        let s = t.plainText, a = s.index(s.startIndex, offsetBy: r.lowerBound), b = s.index(s.startIndex, offsetBy: r.upperBound)
        return NSRange(a..<b, in: s)
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let action = (try a.optString("action") ?? "list").lowercased().replacingOccurrences(of: "_", with: "-")
        let st = d.doc.styles
        func answer(_ o: [String: JSON] = [:]) -> ToolOutput {
            let doc = d.doc
            return ToolOutput(.object(o.merging(["doc": .string(d.url.path),
                                                 "characterStyles": .array(doc.styles.character.map { json(.character($0), in: doc) }),
                                                 "paragraphStyles": .array(doc.styles.paragraph.map { json(.paragraph($0), in: doc) })]) { x, _ in x }))
        }
        func done(_ o: [String: JSON] = [:]) throws -> ToolOutput {
            try DocOperations.save(d)
            return answer(o.merging(["done": .string(action)]) { x, _ in x })
        }
        func layer() throws -> (DocLayer, TextContent) {
            let r = try textLayer(d, try a.string("layer"))
            if r.0.locks.all { throw AgentError.badArgument("“\(r.0.name)” is locked (doc set <doc> \"\(r.0.name)\" locks.all=false).") }
            return r
        }
        /// The part of a layer's text a character style goes on (nil: all of it).
        func parts(_ t: TextContent) throws -> [NSRange?] {
            guard a.has("text") || a.has("range") else { return [nil] }
            return try DocTypeTools.ranges(a, in: t).map { utf16($0, in: t) }
        }
        switch action {
        case "list": return answer()
        case "new":
            let paragraph = try kind(a) == "paragraph"
            let name = try a.optString("name")?.trimmingCharacters(in: .whitespaces) ?? ""
            let final = name.isEmpty ? st.freeName(paragraph ? "Paragraph Style" : "Character Style", character: !paragraph) : name
            if (paragraph ? st.paragraph.map(\.name) : st.character.map(\.name)).contains(where: { $0.caseInsensitiveCompare(final) == .orderedSame }) {
                throw AgentError.badArgument("There is a \(paragraph ? "paragraph" : "character") style “\(final)” already.")
            }
            var s: Style
            if let from = try a.optString("from") {
                let (_, t) = try textLayer(d, from)
                let r = t.runs.first ?? TextRun("")
                s = paragraph ? .paragraph(.from(r, t.paragraphStyle(0), name: final)) : .character(.from(r, name: final))
            } else { s = paragraph ? .paragraph(.from(TextRun(""), ParagraphStyle(), name: final)) : .character(CharacterTypeStyle(name: final)) }
            try set(&s, try Operations.assignments(a))
            put(s, in: &d.doc)
            return try done(["style": .string(final)])
        case "edit":
            var s = try style(a, st)
            let sets = try Operations.assignments(a), unset = try a.strings("unset")
            guard !sets.isEmpty || !unset.isEmpty else { throw AgentError.badArgument("Say what to change: set key=value, or unset.") }
            try set(&s, sets)
            for u in unset {
                guard let f = field(u) else { throw AgentError.badArgument("unset is \(CharacterField.allCases.map(\.rawValue).joined(separator: ", ")).") }
                switch s {
                case .character(var c): c.fields.remove(f); s = .character(c)
                case .paragraph(var p): p.fields.remove(f); s = .paragraph(p)
                }
            }
            put(s, in: &d.doc)
            return try done(["style": .string(s.name)])
        case "apply":
            let (l, t) = try layer(), name = try a.string("name")
            let none = ["none", "[none]"].contains(name.lowercased())
            let s: Style? = none ? nil : try style(a, st)
            var paragraph = try kind(a) == "paragraph"
            if case .paragraph? = s { paragraph = true }
            if paragraph {
                if a.has("text") || a.has("range") { throw AgentError.badArgument("A paragraph style is for whole paragraphs: use paragraphs.") }
                let p = try paragraphs(a, in: t)
                d.doc.editTexts([l.id]) { $0.applying(paragraph: s?.id, to: p, styles: st) }
            } else {
                if a.has("paragraphs") { throw AgentError.badArgument("A character style is for characters: use text or range.") }
                for r in try parts(t) { d.doc.editTexts([l.id]) { $0.applying(character: s?.id, to: r, styles: st) } }
            }
            return try done(["layer": .string(l.name)])
        case "clear":
            let (l, t) = try layer()
            if try kind(a) == "paragraph" || a.has("paragraphs") {
                let p = try paragraphs(a, in: t)
                d.doc.editTexts([l.id]) { $0.clearingOverrides(paragraphs: p, styles: st) }
            } else {
                for r in try parts(t) { d.doc.editTexts([l.id]) { $0.clearingOverrides(characters: r, styles: st) } }
            }
            return try done(["layer": .string(l.name)])
        case "redefine":
            let (l, t) = try layer(), s = try style(a, st)
            switch s {
            case .character(let c):
                guard let r = t.runs.first(where: { $0.characterStyle == c.id }) else { throw AgentError.badArgument("“\(l.name)” doesn't have the style “\(c.name)”.") }
                put(.character(c.redefined(by: r)), in: &d.doc)
            case .paragraph(let p):
                guard let i = (0..<t.paragraphCount).first(where: { t.paragraphStyle($0).style == p.id }) else { throw AgentError.badArgument("“\(l.name)” doesn't have the style “\(p.name)”.") }
                let run = t.runs(ofParagraph: i).first ?? t.runs.first ?? TextRun("")
                put(.paragraph(p.redefined(by: run, t.paragraphStyle(i))), in: &d.doc)
            }
            return try done(["style": .string(s.name)])
        case "rename":
            let to = try a.string("to").trimmingCharacters(in: .whitespaces)
            guard !to.isEmpty else { throw AgentError.badArgument("to is the new name.") }
            switch try style(a, st) {
            case .character(var c): c.name = to; put(.character(c), in: &d.doc)
            case .paragraph(var p): p.name = to; put(.paragraph(p), in: &d.doc)
            }
            return try done(["style": .string(to)])
        case "duplicate":
            switch try style(a, st) {
            case .character(var c): c.id = UUID(); c.name += " copy"; put(.character(c), in: &d.doc)
            case .paragraph(var p): p.id = UUID(); p.name += " copy"; put(.paragraph(p), in: &d.doc)
            }
            return try done()
        case "delete":
            let s = try style(a, st)
            d.doc.deleteStyles([s.id])
            return try done(["style": .string(s.name)])
        case "load":
            let from = try DocOperations.open(a, "from")
            let k = try kind(a)
            var n = 0
            d.doc.changeStyles { n = $0.load(from.doc.styles, paragraphs: k != "character", characters: k != "paragraph") }
            return try done(["loaded": .number(Double(n))])
        case "save-defaults":
            try TypeStyles.saveDefaults(st)
            return answer(["done": .string(action)])
        case "load-defaults":
            var n = 0
            d.doc.changeStyles { n = $0.load(TypeStyles.defaults) }
            return try done(["loaded": .number(Double(n))])
        default: throw AgentError.badArgument("“action” is \(actions.joined(separator: ", ")).")
        }
    }

    // MARK: Type on a path and in a shape (doc type on-path, in-shape, off-path)

    /// A place along the path: 25% (of its length) or a bare number of percent.
    private static func place(_ a: Arguments, _ key: String) throws -> CGFloat? {
        guard let v = a.raw[key], !v.isNull else { return nil }
        guard let n = v.number ?? v.string.flatMap({ Double($0.replacingOccurrences(of: "%", with: "")) }), (0...200).contains(n) else {
            throw AgentError.badArgument("\(key) is a place along the path in percent of its length: 0–100 (a closed path's end may go on to 200, past its first point).")
        }
        return CGFloat(n / 100)
    }

    static func onPath(_ t: TextContent, _ a: Arguments, inside: Bool, in doc: PhotonDocument) throws -> TextContent {
        var t = t
        if let spec = try a.optString("path") {
            let p: VectorPath
            if ["work", "work path"].contains(spec.lowercased()) {
                guard let w = doc.workPath else { throw AgentError.notFound("The document has no work path.") }
                p = w
            } else { p = try PathSpec.parse(spec, canvas: doc.canvas, fractions: false, doc: doc) }
            guard TextPath.usable(p) else { throw AgentError.badArgument("The path needs two points or more.") }
            if inside, !p.subpaths.contains(where: \.closed) { throw AgentError.badArgument("Type inside a shape needs a closed path.") }
            if t.path?.kind != (inside ? .inside : .onPath) {
                // it takes the path's place on the canvas, unturned and unscaled
                t.path = nil; t.warp = nil
                t.transform = LayerTransform(x: 0, y: 0)
                if !inside { t.boxWidth = nil; t.boxHeight = nil; t = t.paragraphsStyled { $0.alignment = $0.pointAlignment } }
            }
            t.setCanvasPath(p, kind: inside ? .inside : .onPath)
        } else if t.path?.kind != (inside ? .inside : .onPath) {
            throw AgentError.badArgument("Say which path: path=\(PathSpec.help), or work.")
        }
        guard !inside else { return t }
        guard let line = t.path?.line else { throw AgentError.badArgument("The path needs two points or more.") }
        let ruler = PathRuler(line), n = Double(ruler.segments)
        let start = try place(a, "start"), end = try place(a, "end")
        if let start { t.startPath(at: ruler.param(at: start * ruler.length)) }
        if let end {
            var e = ruler.param(at: (line.closed ? end : min(end, 1)) * ruler.length)
            if !line.closed { e = min(e, n) }
            let from = t.path?.start ?? 0
            while line.closed, e <= from { e += n }
            guard e > from, e <= from + n + 1e-6 else { throw AgentError.badArgument("end comes after start.") }
            t.path?.end = e
        }
        if a.has("flip") { t.path?.flipped = try a.bool("flip") }
        if let by = try a.optDouble("move") {
            t.slidePath(by: CGFloat(by / max(1e-6, abs(t.transform.scaleX))))
        }
        return t
    }

    /// What `doc type` and `doc info` say of a text's path.
    static func pathJSON(_ t: TextContent, ppi: Double) -> JSON? {
        guard let tp = t.path, let c = t.canvasPath else { return nil }
        var o: [String: JSON] = ["kind": tp.kind == .onPath ? "on-path" : "in-shape", "bounds": DocOperations.rect(c.bounds)]
        if tp.kind == .onPath, let line = tp.line {
            let r = PathRuler(line)
            func percent(_ p: Double) -> JSON { .number((Double(r.distance(at: p) / max(r.length, 1e-6)) * 1000).rounded() / 10) }
            o["start"] = percent(tp.start); o["end"] = percent(tp.end); o["flipped"] = .bool(tp.flipped); o["closed"] = .bool(line.closed)
        }
        if TypeLayout.cached(t, ppi: ppi).overflows { o["overflows"] = true }
        return .object(o)
    }
}
