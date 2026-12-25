import CoreGraphics
import Foundation
import PhotonCore

/// `doc patch`, `doc content-aware-move` and `doc content-aware-scale` (and their MCP tools): the
/// Patch and Content-Aware Move tools and Edit ▸ Content-Aware Scale, with the app's settings.
enum DocContentAwareMoveTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    private static let greyOrLayer = prop("string", "The active layer: the tool sees it and the layers below, and the result goes just above it (default the top layer). Or channel:<name> or mask:<layer>: that alpha channel or layer mask itself is changed, for good.")
    private static let by = prop(["array", "string"], "How far the selection is dragged: dx,dy in canvas px.", ["items": ["type": "number"]])

    static let all: [Tool] = [
        Tool(name: "photon_doc_patch", command: "doc patch",
             summary: "The Patch tool: repairs the selected area with another part of the picture. mode source (default): the selection is the damage, dragged by `by` to the clean area to copy from. mode destination: the selection is the clean area, dragged onto the damage. Normal blends the copy in (diffusion 1–7); content_aware rebuilds it instead (structure 1–7, color 0–10). The result goes on the active Retouch layer, or a new Retouch layer.",
             properties: [
                "doc": DocTools.doc, "selection": SelectionSpec.prop("The area to patch (mode source) or to copy (destination)."), "by": by, "layer": greyOrLayer, "channels": DocChannelTools.channelsProp,
                "mode": prop("string", "source (default) or destination (Normal only).", ["enum": ["source", "destination"]]),
                "content_aware": prop("boolean", "Patch: Content-Aware instead of Normal."),
                "diffusion": prop("integer", "Normal: how softly the edge blends in, 1–7 (default 5)."),
                "structure": prop("integer", "Content-Aware: how closely it keeps the source's structure, 1–7 (default 4)."),
                "color": prop("integer", "Content-Aware: how much colour blends in, 0–10 (default 0)."),
             ], required: ["doc", "selection", "by"], positionals: ["doc"], aliases: [:], run: patch),
        Tool(name: "photon_doc_content_aware_move", command: "doc content-aware-move",
             summary: "The Content-Aware Move tool: moves the selected thing by `by` canvas px and fills the hole it leaves (mode move, default), or leaves the original and blends the copy in, to make something longer or taller (extend). Reads the active layer and those below; the result is a new pixel layer.",
             properties: [
                "doc": DocTools.doc, "selection": SelectionSpec.prop("What to move."), "by": by, "layer": greyOrLayer, "channels": DocChannelTools.channelsProp,
                "mode": prop("string", "move (default) or extend.", ["enum": ["move", "extend"]]),
                "structure": prop("integer", "How closely the moved area keeps its own edge, 1–7 (default 4)."),
                "color": prop("integer", "How much its colour adapts to where it lands, 0–10 (default 3)."),
             ], required: ["doc", "selection", "by"], positionals: ["doc"], aliases: [:], run: move),
        Tool(name: "photon_doc_content_aware_scale", command: "doc content-aware-scale",
             summary: "Edit ▸ Content-Aware Scale: changes a layer's proportions by taking out or adding seams through its plain parts, so people and objects keep their shape. Give the new width and/or height in px, or width_percent / height_percent (10–300); the one not given stays. protect keeps a selection or skin tones whole. Makes a new pixel layer above and hides the original.",
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "width": prop("integer", "New width, canvas px."), "height": prop("integer", "New height, canvas px."),
                "width_percent": prop("number", "Or a percent of the layer's width, 10–300."), "height_percent": prop("number", "Or a percent of its height, 10–300."),
                "at": prop(["array", "string"], "x,y of the result's top-left corner, canvas px (default: where the layer's pixels are).", ["items": ["type": "number"]]),
                "protect": prop(["array", "string"], "none (default), skin (skin tones), or a selection to keep whole (specs as in doc selection, e.g. saved:Person or subject).", ["items": ["type": "string"]]),
             ], required: ["doc", "layer"], positionals: ["doc", "layer"], aliases: [:], run: scale),
    ]

    /// A whole number in a range, or the default.
    static func int(_ a: Arguments, _ k: String, _ def: Int, _ r: ClosedRange<Int>) throws -> Int {
        guard let v = try a.optInt(k) else { return def }
        guard r.contains(v) else { throw AgentError.badArgument("“\(k)” is \(r.lowerBound)–\(r.upperBound), got \(v).") }
        return v
    }

    static func active(_ a: Arguments, _ d: DocOperations.Doc) throws -> UUID? {
        try a.optString("layer").map { try DocOperations.resolve(d.doc, $0).id } ?? d.doc.layers.last?.id
    }

    /// The channel or layer mask named by `layer` (channel:<name>, mask:<layer>).
    static func grey(_ a: Arguments, _ d: inout DocOperations.Doc) throws -> NamedSelection? {
        guard let ref = try a.optString("layer") else { return nil }
        return try DocChannelTools.target(ref, in: &d)
    }

    /// Saves a change to a channel or a layer mask.
    static func finish(_ d: DocOperations.Doc, _ grey: NamedSelection, _ more: [String: JSON], _ n: [String]) throws -> ToolOutput {
        let described = d.doc.alpha(grey.id).map { DocChannelTools.describe($0, in: d) } ?? .null
        try DocOperations.save(d)
        return try DocOperations.result(d, more.merging(["channel": described]) { x, _ in x }.merging(notes(n)) { x, _ in x })
    }

    static func offset(_ a: Arguments) throws -> CGPoint {
        let n = try DocPixelsTools.numbers(a, "by", count: 2)
        guard hypot(n[0], n[1]) >= 1 else { throw AgentError.badArgument("“by” is how far to drag, at least 1 px: dx,dy.") }
        return CGPoint(x: n[0], y: n[1])
    }

    /// Runs PhotonCore's work, its errors as an agent's.
    static func working<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
    }

    static func patch(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let by = try offset(a), grey = try grey(a, &d), layer = try grey == nil ? active(a, d) : nil
        let channels = try DocChannelTools.colors(a, grey: grey != nil, in: d)
        var o = ContentAwarePatchOp.Options()
        if let m = try a.optString("mode") {
            guard let v = ContentAwarePatchOp.Mode(rawValue: m.lowercased()) else { throw AgentError.badArgument("“mode” is source or destination.") }
            o.mode = v
        }
        o.contentAware = try a.bool("content_aware")
        if o.contentAware {
            guard o.mode == .source else { throw AgentError.badArgument("Content-Aware patches from the source only: leave mode out, and drag the damaged area to the clean one.") }
            o.structure = try int(a, "structure", o.structure, 1...7)
            o.color = try int(a, "color", o.color, 0...10)
        } else {
            if a.has("structure") || a.has("color") { throw AgentError.badArgument("structure and color go with content_aware; Normal takes diffusion.") }
            o.diffusion = try int(a, "diffusion", o.diffusion, 1...7)
        }
        guard let sel = try await SelectionSpec.from(a, in: d) else { throw AgentError.badArgument("Give the selection to patch.") }
        let r = DocumentRenderer(package: d.package)
        if let grey {
            try await working { try DocumentChannels.patch(sel.mask, offset: by, options: o, on: grey.id, in: &d.doc, renderer: r) }
            return try finish(d, grey, ["patched": .object(SelectionSpec.describe(sel.mask, in: d)), "by": [.number(by.x), .number(by.y)]], sel.notes)
        }
        let id = try await working {
            let p = try ContentAwareTools.patch(sel.mask, offset: by, options: o, in: d.doc, active: layer, renderer: r)
            return try ContentAwareTools.addPatch(p, options: o, active: layer, channels: channels, in: &d.doc, package: d.package)
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["patched": .object(SelectionSpec.describe(sel.mask, in: d)), "by": [.number(by.x), .number(by.y)]]
            .merging(notes(sel.notes)) { x, _ in x }, layer: id)
    }

    static func notes(_ n: [String]) -> [String: JSON] { n.isEmpty ? [:] : ["notes": .array(n.map { .string($0) })] }

    static func move(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let by = try offset(a), grey = try grey(a, &d), layer = try grey == nil ? active(a, d) : nil
        let channels = try DocChannelTools.colors(a, grey: grey != nil, in: d)
        var o = ContentAwareMoveOp.Options()
        if let m = try a.optString("mode") {
            guard let v = ContentAwareMoveOp.Mode(rawValue: m.lowercased()) else { throw AgentError.badArgument("“mode” is move or extend.") }
            o.mode = v
        }
        o.structure = try int(a, "structure", o.structure, 1...7)
        o.color = try int(a, "color", o.color, 0...10)
        guard let sel = try await SelectionSpec.from(a, in: d) else { throw AgentError.badArgument("Give the selection to move.") }
        let r = DocumentRenderer(package: d.package)
        if let grey {
            try await working { try DocumentChannels.contentAwareMove(sel.mask, offset: by, options: o, on: grey.id, in: &d.doc, renderer: r) }
            return try finish(d, grey, ["mode": .string(o.mode.rawValue), "from": .object(SelectionSpec.describe(sel.mask, in: d)), "by": [.number(by.x), .number(by.y)]], sel.notes)
        }
        let id = try await working {
            let p = try ContentAwareTools.move(sel.mask, offset: by, options: o, in: d.doc, active: layer, renderer: r)
            return try ContentAwareTools.addMove(p, options: o, active: layer, channels: channels, in: &d.doc, renderer: r)
        }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["mode": .string(o.mode.rawValue), "from": .object(SelectionSpec.describe(sel.mask, in: d)), "by": [.number(by.x), .number(by.y)]]
            .merging(notes(sel.notes)) { x, _ in x }, layer: id)
    }

    static func scale(_ a: Arguments) async throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        if l.isGroup { throw AgentError.badArgument("“\(l.name)” is a group: Content-Aware Scale works on one layer's pixels. Merge it first (doc merge).") }
        if case .adjustment = l.content { throw AgentError.badArgument("“\(l.name)” has no pixels of its own, it changes the layers below it: Content-Aware Scale needs an image or pixel layer.") }
        guard l.visible else { throw AgentError.badArgument("“\(l.name)” is hidden: show it first (doc set <doc> \"\(l.name)\" visible=true).") }
        let r = DocumentRenderer(package: d.package)
        guard let (_, src) = ContentAwareDocument.layerPixels(l.id, in: d.doc, renderer: r), src.width >= 2, src.height >= 2 else {
            throw AgentError.badArgument("“\(l.name)” has no pixels to scale.")
        }
        func length(_ k: String, _ now: CGFloat) throws -> CGFloat? {
            if let v = try a.optInt(k) {
                if a.has(k + "_percent") { throw AgentError.badArgument("Give \(k) or \(k)_percent, not both.") }
                try Operations.checkRange(k + " as a percent of the layer's \(Int(now)) px", Double(v) / Double(now) * 100, 10...300)
                return CGFloat(v)
            }
            guard let p = try a.optDouble(k + "_percent") else { return nil }
            try Operations.checkRange(k + "_percent", p, 10...300)
            return max(1, (now * p / 100).rounded())
        }
        let w = try length("width", src.width), h = try length("height", src.height)
        guard w != nil || h != nil else { throw AgentError.badArgument("Give the new size: width and/or height (px), or width_percent / height_percent. The layer's pixels are \(Int(src.width)) × \(Int(src.height)) px.") }
        let at = a.has("at") ? try DocPixelsTools.numbers(a, "at", count: 2) : [src.minX, src.minY]
        let target = CGRect(x: at[0].rounded(), y: at[1].rounded(), width: w ?? src.width, height: h ?? src.height)
        guard target != src else { throw AgentError.badArgument("That's the size it has: \(Int(src.width)) × \(Int(src.height)) px.") }
        var protect = ContentAwareDocument.Protect.none
        let words = try a.strings("protect")
        if let one = words.first, words.count == 1, ["none", "skin", "skin-tones", "skintones"].contains(one.lowercased()) {
            if one.lowercased() != "none" { protect = .skinTones }
        } else if !words.isEmpty { protect = .selection(try await SelectionSpec.make(words, in: d).mask) }
        let id = try await working { try ContentAwareDocument.scaleLayer(l.id, to: target, protect: protect, in: &d.doc, renderer: r) }
        try DocOperations.save(d)
        return try DocOperations.result(d, ["from": DocOperations.rect(src), "to": DocOperations.rect(target), "hidden": .string(l.name)], layer: id)
    }
}
