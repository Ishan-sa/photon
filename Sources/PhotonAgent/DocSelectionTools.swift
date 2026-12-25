import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc selection` and the `photon_doc_selection` MCP tool: Compose's Select menu and
/// selection tools. A selection is only on screen in the app; here it's saved in the document
/// (Select ▸ Save Selection) and any tool with a `selection` argument takes it as saved:<name>.
enum DocSelectionTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let modifyHelp = "expand=px, contract=px, feather=px, smooth=px, border=px, grow=tolerance, similar=tolerance (Select ▸ Grow and Similar: 0–255 per channel; sampled from `layer`, else all layers), inverse, move=dx,dy, scale=percent, rotate=degrees"

    static let all: [Tool] = [
        Tool(name: "photon_doc_selection", command: "doc selection",
             summary: """
             Compose's selections, saved in the document by name (Select ▸ Save Selection) so other tools can use them: every `selection` argument takes saved:<name>, and doc mask takes selection:saved:<name>. save <name> <specs…>: makes one from shapes, a colour, Magic Wand, Select Subject / Sky… (see `selection`), then changes it with modify; on a name that exists, op says how they combine. list: the saved selections with their bounds. delete <name>. work-path <name>: makes the Work Path from one. Returns the bounds and how much of the canvas is selected.
             """,
             properties: [
                "doc": DocTools.doc, "action": prop("string", "list (default), save, delete or work-path.", ["enum": ["list", "save", "delete", "work-path"]]),
                "name": prop("string", "The saved selection's name (save: default Alpha 1, Alpha 2…)."),
                "selection": SelectionSpec.prop("save: what to select. Default: the saved selection `name` itself, to modify it.", full: true),
                "modify": prop(["array", "string"], "save: changes made in this order: \(modifyHelp).", ["items": ["type": "string"]]),
                "op": prop("string", "save, when `name` exists: replace (default), add, subtract or intersect.", ["enum": .array(SelectionOp.allCases.map { .string($0.rawValue) })]),
                "layer": prop("string", "wand, quick, color…: sample this layer alone (default: all layers)."),
                "not_contiguous": prop("boolean", "wand: similar pixels anywhere, not only connected ones."),
                "tolerance": prop("number", "work-path: how closely the path follows, px (0.5–10, default 2)."),
                "units": prop("string", "Coordinates in px (default) or fraction of the canvas.", ["enum": ["px", "fraction"]]),
                "subject_engine": SubjectTools.engineProp,
             ], required: ["doc"], positionals: ["doc", "action", "name", "selection"], aliases: [:], run: run),
    ]

    static func modified(_ start: Mask, _ words: [String], in d: DocOperations.Doc, layer: UUID? = nil) throws -> Mask {
        var m = start
        let r = DocumentRenderer(package: d.package), size = d.doc.size
        func check() throws {
            if DocumentSelection.isEmpty(m, canvas: size, rasters: DocumentSelection.rasters(d.package)) { throw AgentError.badArgument("Nothing is left of the selection after \(words.joined(separator: " ")).") }
        }
        for w in words {
            let p = w.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let key = (p.first ?? "").lowercased()
            if ["inverse", "invert"].contains(key), p.count == 1 { m = DocumentSelection.inverse(m); try check(); continue }
            guard p.count == 2 else { throw AgentError.badArgument("“\(w)”: modify takes \(modifyHelp).") }
            let n = try DocOperations.numberList(p[1].replacingOccurrences(of: "px", with: "").replacingOccurrences(of: "%", with: ""), key)
            func one() throws -> Double {
                guard n.count == 1 else { throw AgentError.badArgument("“\(w)”: \(key) takes one number.") }
                return n[0]
            }
            /// Transform Selection: about the middle of its bounds.
            func transform(_ t: CGAffineTransform) throws {
                guard let b = DocumentSelection.bounds(m, canvas: size, rasters: DocumentSelection.rasters(d.package)) else { return }
                let a = CGAffineTransform(translationX: -b.midX, y: -b.midY).concatenating(t).concatenating(CGAffineTransform(translationX: b.midX, y: b.midY))
                let h = Matrix3([Double(a.a), Double(a.c), Double(a.tx), Double(a.b), Double(a.d), Double(a.ty), 0, 0, 1])
                m = try DocumentPixelMove.transformedSelection(m, by: h, canvas: size, package: d.package)
            }
            switch key {
            case "move":
                guard n.count == 2 else { throw AgentError.badArgument("“\(w)”: move takes dx,dy (canvas px).") }
                m = try DocumentSelection.moved(m, dx: n[0], dy: n[1], canvas: size, package: d.package)
            case "scale":
                guard (1...2).contains(n.count), n.allSatisfy({ $0 > 0 && $0 <= 10000 }) else { throw AgentError.badArgument("“\(w)”: scale takes a percent, or width%,height%.") }
                try transform(CGAffineTransform(scaleX: n[0] / 100, y: (n.count == 2 ? n[1] : n[0]) / 100))
            case "grow", "similar":
                let v = try one()
                guard (0...255).contains(v) else { throw AgentError.badArgument("“\(w)”: \(key) takes the Magic Wand's tolerance, 0–255.") }
                if d.doc.canvas.isBitmap { throw AgentError.badArgument("Grow and Similar aren't available in Bitmap mode, as in Photoshop.") }
                if d.doc.canvas.isFloat { throw FloatDocumentError.command(key.capitalized) }
                let src = SmartSelectionEngine.source(doc: d.doc, renderer: r, layer: layer, maxEdge: SmartSelectionEngine.wandEdge)
                m = SmartSelectionEngine.mask(try SmartSelectionEngine.freeze(SmartSelectionEngine.grown(m, contiguous: key == "grow", on: src, tolerance: v, antiAlias: true, doc: d.doc, renderer: r), into: d.package))
            case "rotate": try transform(CGAffineTransform(rotationAngle: try one() * .pi / 180))
            default:
                let v = try one()
                guard let op = SelectionModify(kind: key, amount: v) else { throw AgentError.badArgument("“\(w)”: modify takes \(modifyHelp).") }
                guard v > 0, v <= (key == "feather" ? 1000 : 500) else { throw AgentError.badArgument("“\(w)”: \(key) is above 0, up to \(key == "feather" ? 1000 : 500) px.") }
                m = SmartSelectionEngine.mask(try SmartSelectionEngine.freeze(SmartSelectionEngine.modified(m, op, doc: d.doc, renderer: r), into: d.package))
            }
            try check()
        }
        return m
    }

    static func list(_ d: DocOperations.Doc) -> JSON {
        .array(d.doc.savedSelections.map { s in
            .object(SelectionSpec.describe(s.mask, in: d).merging(["name": .string(s.name)]) { a, _ in a })
        })
    }

    static func run(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let action = (try a.optString("action") ?? "list").lowercased().replacingOccurrences(of: "_", with: "-")
        // each one's bounds in the list; after a change their names are enough
        func answer(_ o: [String: JSON]) -> ToolOutput {
            ToolOutput(.object(o.merging(["doc": .string(d.url.path), "canvas": DocOperations.canvasJSON(d.doc.canvas),
                                          "savedSelections": o.isEmpty ? list(d) : .array(d.doc.savedSelections.map { .string($0.name) })]) { x, _ in x }))
        }
        func existing(_ name: String) throws -> NamedSelection {
            guard let s = SelectionSpec.named(name, in: d.doc) else {
                throw AgentError.notFound("No saved selection “\(name)”. " + (d.doc.savedSelections.isEmpty ? "The document has none." : "There are: \(d.doc.savedSelections.map(\.name).joined(separator: ", "))."))
            }
            return s
        }
        switch action {
        case "list": return answer([:])
        case "delete":
            let s = try existing(try a.string("name"))
            d.doc.savedSelections.removeAll { $0.id == s.id }
            try DocOperations.save(d)
            return answer(["deleted": .string(s.name)])
        case "work-path", "to-path":
            let s = try existing(try a.string("name"))
            let t = try a.optDouble("tolerance") ?? 2
            try Operations.checkRange("tolerance", t, 0.5...10)
            let path = PathEditing.path(fromSelection: s.mask, canvas: d.doc.size, tolerance: CGFloat(t), rasters: { d.package.maskImage($0) })
            guard !path.isEmpty else { throw AgentError.badArgument("“\(s.name)” makes no path.") }
            d.doc.workPath = path
            try DocOperations.save(d)
            return answer(["workPath": ["bounds": DocOperations.rect(path.bounds), "points": .number(Double(path.subpaths.map(\.nodes.count).reduce(0, +)))]])
        case "save", "make", "add", "load":
            let name = (try a.optString("name") ?? "").trimmingCharacters(in: .whitespaces)
            let old = name.isEmpty ? nil : SelectionSpec.named(name, in: d.doc)
            var o = SelectionSpec.Options()
            o.layer = try a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id }
            o.contiguous = !(try a.bool("not_contiguous"))
            o.subject = try SubjectTools.choice(a, "subject_engine") ?? .auto
            o.fractions = try SelectionSpec.fractions(a)
            var opName = "replace"
            if let s = try a.optString("op") { opName = s.lowercased() }
            guard let op = SelectionOp(rawValue: opName) else { throw AgentError.badArgument("“op” is \(SelectionOp.allCases.map(\.rawValue).joined(separator: ", ")).") }
            let words = try a.strings("modify").flatMap { $0.split(separator: " ").map(String.init) }
            var made: SelectionSpec.Made
            if let m = try await SelectionSpec.from(a, in: d, options: o) { made = m } else {
                guard let old else { throw AgentError.badArgument("Say what to select: \(SelectionSpec.help).") }
                guard !words.isEmpty else { throw AgentError.badArgument("“\(old.name)” is saved already. Give a selection to combine with it, or modify (\(modifyHelp)).") }
                made = .init(mask: old.mask)
            }
            var m = try modified(made.mask, words, in: d, layer: o.layer)
            if op != .replace {
                guard let old else { throw AgentError.notFound("op \(op.rawValue) changes a saved selection, and there is none called “\(name)”.") }
                guard let c = try DocumentSelection.combined(old.mask, m, op: op, canvas: d.doc.size, package: d.package),
                      !DocumentSelection.isEmpty(c, canvas: d.doc.size, rasters: DocumentSelection.rasters(d.package)) else {
                    throw AgentError.badArgument("Nothing is left of “\(old.name)” after \(op.rawValue).")
                }
                m = c
            }
            let final = old?.name ?? (name.isEmpty ? Calculations.channelName(in: d.doc) : name)
            if let old, let i = d.doc.savedSelections.firstIndex(where: { $0.id == old.id }) { d.doc.savedSelections[i].mask = m }
            else { d.doc.savedSelections.append(NamedSelection(name: final, mask: m)) }
            try DocOperations.save(d)
            var out = SelectionSpec.describe(m, in: d)
            out["saved"] = .string(final)
            out["replaced"] = .bool(old != nil)
            if !made.notes.isEmpty { out["notes"] = .array(made.notes.map { .string($0) }) }
            return answer(out)
        default: throw AgentError.badArgument("“action” is list, save, delete or work-path.")
        }
    }
}
