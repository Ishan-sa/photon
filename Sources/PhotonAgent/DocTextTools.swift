import CoreGraphics
import Foundation
import PhotonCore

/// `doc text`: Edit ▸ Find and Replace Text, Check Spelling; Type ▸ Manage Missing Fonts, Update All
/// Text Layers and Match Font, over a document's text layers.
enum DocTextTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    /// What each action takes.
    private static let options: [String: Set<String>] = [
        "find": ["find", "layer", "case_sensitive", "whole_word", "ignore_accents"],
        "replace": ["find", "to", "layer", "case_sensitive", "whole_word", "ignore_accents"],
        "spelling": ["layer", "language", "ignore"],
        "fonts": [], "replace-font": ["font", "to"], "update": [],
        "match-font": ["rect", "text", "limit"],
    ]
    private static let actions = ["find", "replace", "spelling", "fonts", "replace-font", "update", "match-font"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_text", command: "doc text",
             summary: "Works on the words of a document's text layers. find: where some text stands. replace: changes it everywhere to `to`, each place in the style it starts with (Find and Replace Text). spelling: the words this Mac's spelling checker doesn't know, with its suggestions. fonts: the fonts used, and which aren't on this Mac. replace-font: sets what is in one font in another (Manage Missing Fonts). update: type from a PSD that shows as Photoshop drew it is drawn here (Update All Text Layers). match-font: this Mac's fonts that look most like a line of type in the picture (Match Font). As in Photoshop, find, replace and spelling leave out hidden and locked layers.",
             properties: [
                "doc": DocTools.doc,
                "action": prop("string", actions.joined(separator: ", ") + ".", ["enum": .array(actions.map { .string($0) })]),
                "find": prop("string", "find, replace: the text to look for."),
                "to": prop("string", "replace: the new text (empty takes it out). replace-font: the new font, PostScript or full name."),
                "layer": prop("string", "find, replace, spelling: only this text layer (default all)."),
                "case_sensitive": prop("boolean", "find, replace: Case Sensitive."),
                "whole_word": prop("boolean", "find, replace: Whole Word Only."),
                "ignore_accents": prop("boolean", "find, replace: Ignore Accents."),
                "language": prop("string", "spelling: en, en_GB, fr… (default: the text's own)."),
                "ignore": prop(["array", "string"], "spelling: words to let go.", ["items": ["type": "string"]]),
                "font": prop("string", "replace-font: the font to change, as fonts lists it."),
                "rect": prop(["array", "string"], "match-font: x,y,width,height round one line of type, canvas px (default the whole canvas).", ["items": ["type": "number"]]),
                "text": prop("string", "match-font: what the line says, when it is misread."),
                "limit": prop("integer", "match-font: at most so many (default 12)."),
             ], required: ["doc", "action"], positionals: ["doc", "action", "find", "to"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) async throws -> ToolOutput {
        let action = try a.string("action").lowercased()
        guard let takes = options[action] else { throw AgentError.badArgument("action is \(actions.joined(separator: ", ")).") }
        for k in a.raw.keys.sorted() where !["doc", "action"].contains(k) && !takes.contains(k) { throw AgentError.badArgument("\(action) takes no \(k).") }
        var d = try DocOperations.open(a)
        let only = try a.optString("layer").map { s -> Set<UUID> in
            let l = try DocOperations.resolve(d.doc, s)
            guard case .text = l.content else { throw AgentError.badArgument("“\(l.name)” is a \(l.kindLabel.lowercased()), not a text layer.") }
            guard TextSearch.layers(in: d.doc).contains(where: { $0.id == l.id }) else { throw AgentError.badArgument("“\(l.name)” is hidden or locked.") }
            return [l.id]
        }
        func layer(_ id: UUID) -> JSON { .string(d.doc.layer(id)?.name ?? "") }
        func range(_ r: NSRange, in id: UUID) -> JSON {
            guard case .text(let t)? = d.doc.layer(id)?.content, let s = Range(r, in: t.plainText) else { return [] }
            let p = t.plainText, x = p.distance(from: p.startIndex, to: s.lowerBound)
            return .array([.number(Double(x)), .number(Double(x + p.distance(from: s.lowerBound, to: s.upperBound)))])
        }
        switch action {
        case "find", "replace":
            let s = TextSearch(try a.string("find"), caseSensitive: try a.bool("case_sensitive"), wholeWord: try a.bool("whole_word"), ignoreAccents: try a.bool("ignore_accents"))
            guard !s.find.isEmpty else { throw AgentError.badArgument("find is empty: say what to look for.") }
            let ps = s.places(in: d.doc, only: only)
            let list = JSON.array(ps.map { .object(["layer": layer($0.layer), "range": range($0.range, in: $0.layer)]) })
            if action == "find" { return ToolOutput(.object(["count": .number(Double(ps.count)), "places": list])) }
            guard a.has("to") else { throw AgentError.badArgument("Say what to change it to: to (empty takes it out).") }
            guard !ps.isEmpty else { throw AgentError.notFound("“\(s.find)” isn't in the document's visible, unlocked text layers.") }
            TextSearch.replace(ps, with: try a.string("to"), in: &d.doc)
            try DocOperations.save(d)
            return try DocOperations.result(d, ["changed": .number(Double(ps.count)), "layers": .array(Self.unique(ps.map(\.layer)).map(layer))])
        case "spelling":
            let doc = d.doc, language = try a.optString("language"), ignore = Set(try a.has("ignore") ? a.strings("ignore") : [])
            let known = await MainActor.run { SpellingCheck.languages }
            if let language, !known.contains(language) { throw AgentError.badArgument("No “\(language)” dictionary here. There are: \(known.joined(separator: ", ")).") }
            let ms = await MainActor.run { SpellingCheck.mistakes(in: doc, only: only, language: language, ignoring: ignore) }
            return ToolOutput(.object(["count": .number(Double(ms.count)), "mistakes": .array(ms.map { m in
                .object(["word": .string(m.word), "layer": layer(m.place.layer), "range": range(m.place.range, in: m.place.layer), "suggestions": .array(m.suggestions.map { .string($0) })])
            })]))
        case "fonts":
            return ToolOutput(.object(["fonts": .array(DocumentFonts.used(in: d.doc).map { u in
                .object(["font": .string(u.font), "missing": .bool(!u.isHere), "layers": .array(u.layers.map(layer))])
            })]))
        case "replace-font":
            let from = try a.string("font"), used = DocumentFonts.used(in: d.doc)
            guard let f = used.first(where: { $0.font == from }) ?? used.first(where: { $0.font.caseInsensitiveCompare(from) == .orderedSame }) else {
                throw AgentError.notFound("Nothing is set in “\(from)”. " + (used.isEmpty ? "The document has no type." : "The fonts are: \(used.map(\.font).joined(separator: ", "))."))
            }
            let to = try DocOperations.fontName(try a.string("to"))
            let n = DocumentFonts.replace([f.font: to], in: &d.doc)
            guard n > 0 else { throw AgentError.badArgument("That is the font it has.") }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["changed": .number(Double(n)), "font": .string(to)])
        case "update":
            let n = DocumentFonts.updateAll(in: &d.doc)
            if n > 0 { try DocOperations.save(d) }
            return try DocOperations.result(d, ["changed": .number(Double(n))])
        default:
            let renderer = DocumentRenderer(package: d.package), all = d.doc.canvasRect
            var r = all
            if let v = a.raw["rect"], !v.isNull {
                let n = try a.numbers(v, "rect")
                guard n.count == 4, n[2] > 0, n[3] > 0 else { throw AgentError.badArgument("rect is x,y,width,height.") }
                r = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]).integral.intersection(all)
                guard r.width >= 8, r.height >= 8 else { throw AgentError.badArgument("rect is outside the canvas, or too small.") }
            }
            let limit = try a.optInt("limit") ?? 12
            guard limit > 0 else { throw AgentError.badArgument("limit is 1 or more.") }
            guard let cg = renderer.cgImage(renderer.picture(d.doc, scale: 1), colorSpace: .sRGB)?.cropping(to: r) else { throw AgentError.badArgument("Couldn't draw the document.") }
            let m = try await FontMatcher.match(cg, text: try a.optString("text"), limit: limit)
            return ToolOutput(.object(["text": .string(m.text), "matches": .array(m.matches.map { .object(["font": .string($0.font), "score": .number(($0.score * 1000).rounded() / 1000)]) })]))
        }
    }

    private static func unique(_ ids: [UUID]) -> [UUID] { var seen: Set<UUID> = []; return ids.filter { seen.insert($0).inserted } }
}
