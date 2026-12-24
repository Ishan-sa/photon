import Foundation
import PhotonCore

/// `photon-cli doc style <doc> <layer> add <kind> [k=v…] | set <kind|n> k=v… | remove <kind|n> | clear | list
///  | copy-to <layer> [effect=<kind|n>] | move-to <layer> [effect=<kind|n>]`
/// and the `photon_doc_style` MCP tool: Photoshop's layer styles (fx) on a document layer.
enum DocStyleTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let kinds = LayerStyleKind.allCases.map(\.cliName).joined(separator: ", ")

    static let all: [Tool] = [
        Tool(name: "photon_doc_style", command: "doc style",
             summary: """
             A layer's layer styles (Photoshop's fx), composited in Photoshop's order (drop shadow and outer glow under the layer; overlays, inner glow and inner shadow over it; then stroke and bevel), from the layer's pixels and masks; Fill fades the content but not the styles, Opacity fades both. action add <kind> [key=value…]: a new style with Photoshop's defaults (kinds: \(kinds)). set <kind or n> key=value…: change one (n = its number in list, from 1). remove <kind or n>. clear: every style, Blend If and the Advanced Blending options. copy-to <other layer> / move-to <other layer>: the layer's effects onto another, as dragging the fx icon in the Layers panel does (move; ⌥-drag copies): they replace the other layer's effects; with effect=<kind or n> just that one effect goes, added to the other layer's (replacing one of the same kind where only one is allowed). create-layers: Create Layers, each effect as a pixel layer of its own. Saved styles: doc library. list (default): the styles and their settings. Blending options (channels, knockout, blend-interior, blend-clipped, transparency-shapes, mask-hides-effects, vector-mask-hides-effects) are set with doc set. Keys: \(LayerStyleParams.keysHelp). Colours #rrggbb, opacities 0–1 or 75%, sizes px at 100%, angles degrees (120 = light from the top left). angle on a shadow or bevel turns off its Use Global Light; global_angle / global_altitude set the document's Global Light. Add, set and remove also take enabled=off to hide a style without deleting it.
             """,
             properties: [
                "doc": DocTools.doc, "layer": DocTools.layer,
                "action": prop("string", "list (default), add, set, remove, clear, copy-to, move-to or create-layers.",
                               ["enum": ["list", "add", "set", "remove", "clear", "copy-to", "move-to", "create-layers"]]),
                "kind": prop("string", "add: the style (\(kinds)); set/remove: a kind or its number in list; copy-to/move-to: the other layer."),
                "to": prop("string", "copy-to/move-to: the layer that gets the effects (name, #index or id; or give it as kind)."),
                "effect": prop("string", "copy-to/move-to: only this effect (a kind or its number in list)."),
                "set": prop(["array", "object", "string"], "key=value strings, or an object {key: value}.", ["items": ["type": "string"]]),
                "global_angle": prop("number", "The document's Global Light angle, degrees."),
                "global_altitude": prop("number", "The document's Global Light altitude, 0–90 degrees."),
             ], required: ["doc", "layer"], positionals: ["doc", "layer", "action", "kind", "set"], aliases: [:], run: run),
    ]

    static func pairs(_ a: Arguments) throws -> [(String, String)] {
        guard let v = a.raw["set"], !v.isNull else { return [] }
        if case .object(let o) = v {
            return o.sorted { $0.key < $1.key }.map { k, j in
                (k.lowercased(), j.string ?? j.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? j.bool.map { $0 ? "on" : "off" } ?? "")
            }
        }
        do { return try LayerStyleParams.pairs(try a.strings("set")) } catch { throw AgentError.badArgument("\(error)") }
    }

    /// A style by kind (its first one) or by number in list (from 1).
    static func index(_ ref: String, in styles: [LayerStyle]) throws -> Int {
        if let n = Int(ref.trimmingCharacters(in: CharacterSet(charactersIn: "#"))) {
            guard styles.indices.contains(n - 1) else { throw AgentError.badArgument("The layer has \(styles.count) styles; there's no #\(n).") }
            return n - 1
        }
        guard let k = LayerStyleKind.named(ref) else { throw AgentError.badArgument("“\(ref)”: a style is one of \(kinds), or its number.") }
        guard let i = styles.firstIndex(where: { $0.kind == k }) else { throw AgentError.badArgument("The layer has no \(k.label).") }
        return i
    }

    static func describe(_ l: DocLayer) -> JSON {
        .array(l.styles.enumerated().map { i, st in
            var o: [String: JSON] = ["n": .number(Double(i + 1)), "kind": .string(st.kind.cliName), "label": .string(st.kind.label)]
            for (k, v) in LayerStyleParams.describe(st) { o[k] = .string(v) }
            return .object(o)
        })
    }

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let l = try DocOperations.resolve(d.doc, try a.string("layer"))
        let action = (try a.optString("action") ?? "list").lowercased()
        var styles = l.styles
        var blendIf = l.blendIf
        var changed = false
        if ["add", "set"].contains(action) { try DocOperations.has(modesIn: pairs(a), d.doc) }
        switch action {
        case "list":
            break
        case "add":
            if case .adjustment = l.content { throw AgentError.badArgument("Adjustment layers take no layer styles (as in Photoshop).") }
            guard let name = try a.optString("kind"), let k = LayerStyleKind.named(name) else {
                throw AgentError.badArgument("add needs a kind: \(kinds).")
            }
            do { styles.append(try LayerStyleParams.make(k, try pairs(a))) } catch let e as LayerStyleParams.BadValue { throw AgentError.badArgument(e.description) }
            changed = true
        case "set":
            let i = try index(try a.string("kind"), in: styles)
            let p = try pairs(a)
            guard !p.isEmpty else { throw AgentError.badArgument("set needs key=value pairs.") }
            do { styles[i] = try LayerStyleParams.apply(p, to: styles[i]) } catch let e as LayerStyleParams.BadValue { throw AgentError.badArgument(e.description) }
            changed = true
        case "remove", "delete":
            styles.remove(at: try index(try a.string("kind"), in: styles))
            changed = true
        case "clear":
            styles = []; blendIf = nil
            d.doc.update(l.id) { $0.advancedBlending = nil }
            changed = true
        case "create-layers":
            // Layer ▸ Layer Style ▸ Create Layers
            let made: [UUID]
            do { made = try LayerStyleLayers.createLayers(l.id, in: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["created": .array(made.compactMap { d.doc.layer($0).map { .string($0.name) } })], layer: l.id)
        case "copy-to", "move-to", "copyto", "moveto":
            guard let ref = try a.optString("to") ?? a.optString("kind") else { throw AgentError.badArgument("\(action) needs the other layer: \(action) <layer>.") }
            let target = try DocOperations.resolve(d.doc, ref)
            // --effect <kind|n>, or effect=<kind|n> after the target
            let pick = try a.optString("effect") ?? (try pairs(a)).first(where: { $0.0 == "effect" })?.1
            let one = try pick.map { try index($0, in: l.styles) }
            let copy = action.hasPrefix("copy")
            do { try StyleTransfer.transfer(from: l.id, to: target.id, index: one, copy: copy, in: &d.doc) } catch let e as StyleTransfer.Failure {
                throw AgentError.badArgument(e.description)
            }
            try DocOperations.save(d)
            return try DocOperations.result(d, ["styles": describe(d.doc.layer(l.id) ?? l), "target": .string(target.id.uuidString),
                                                "targetStyles": describe(d.doc.layer(target.id) ?? target),
                                                "did": .string(StyleTransfer.label(copy: copy, one: one != nil))], layer: l.id)
        default:
            throw AgentError.badArgument("“\(action)”: say list, add, set, remove, clear, copy-to, move-to or create-layers.")
        }
        if let ang = try a.optDouble("global_angle") { try Operations.checkRange("global_angle", ang, -360...360); d.doc.globalLightAngle = ang; changed = true }
        if let alt = try a.optDouble("global_altitude") { try Operations.checkRange("global_altitude", alt, 0...90); d.doc.globalLightAltitude = alt; changed = true }
        if changed {
            d.doc.update(l.id) { $0.styles = styles; $0.blendIf = blendIf }
            try DocOperations.save(d)
        }
        let now = d.doc.layer(l.id) ?? l
        return try DocOperations.result(d, ["styles": describe(now),
                                            "globalLight": ["angle": .number(d.doc.globalLightAngle), "altitude": .number(d.doc.globalLightAltitude)]],
                                        layer: l.id)
    }
}
