import Foundation
import PhotonCore

/// Blend modes for agents: `doc blend-modes` lists Photoshop's 27 layer modes in its menu groups,
/// with what each does, its ⇧⌥ key and its PSD key. Set one with `doc set <doc> <layer> blend=<mode>`
/// (or `blend` on doc add-layer, layer styles and smart filters); names are the raw value or the
/// label in any case ("linearDodge", "Linear Dodge (Add)", "add").
enum DocBlendTools {
    static let all: [Tool] = [
        Tool(name: "photon_doc_blend_modes", command: "doc blend-modes",
             summary: "Lists the blend modes a document layer (and a layer style or smart filter) can use, in Photoshop's menu groups: name (what blend= takes), label, what it does, its ⇧⌥ key in the app and its PSD key. Groups also have passThrough (doc set … passThrough=on).",
             properties: [:], required: [], positionals: [], aliases: [:], run: list),
    ]

    /// What each mode does, b = the colour below, s = the layer's (0–1 per channel, sRGB numbers).
    static func formula(_ m: BlendMode) -> String {
        switch m {
        case .normal: "s"
        case .dissolve: "s on a random share of pixels equal to the layer's opacity × alpha, nothing elsewhere"
        case .darken: "min(b, s)"
        case .multiply: "b × s"
        case .colorBurn: "1 − (1 − b) / s"
        case .linearBurn: "b + s − 1"
        case .darkerColor: "whichever colour has the lower channel total"
        case .lighten: "max(b, s)"
        case .screen: "1 − (1 − b)(1 − s)"
        case .colorDodge: "b / (1 − s)"
        case .linearDodge: "b + s"
        case .lighterColor: "whichever colour has the higher channel total"
        case .overlay: "Hard Light with b and s swapped"
        case .softLight: "darkens or lightens b by s, gently"
        case .hardLight: "s ≤ ½ ? Multiply(b, 2s) : Screen(b, 2s − 1)"
        case .vividLight: "s ≤ ½ ? Color Burn(b, 2s) : Color Dodge(b, 2s − 1)"
        case .linearLight: "b + 2s − 1"
        case .pinLight: "s ≤ ½ ? min(b, 2s) : max(b, 2s − 1)"
        case .hardMix: "b + s ≥ 1 ? 1 : 0 per channel"
        case .difference: "|b − s|"
        case .exclusion: "b + s − 2bs"
        case .subtract: "b − s"
        case .divide: "b / s"
        case .hue: "s's hue with b's saturation and luminosity"
        case .saturation: "s's saturation with b's hue and luminosity"
        case .color: "s's hue and saturation with b's luminosity"
        case .luminosity: "s's luminosity with b's hue and saturation"
        }
    }

    static func list(_ a: Arguments) throws -> ToolOutput {
        let keys = Dictionary(uniqueKeysWithValues: PSShortcutTable.blendLetters.map { ($0.mode, $0.letter) })
        let groups: [JSON] = BlendMode.menuGroups.map { g in
            .array(g.map { m in
                var o: [String: JSON] = ["name": .string(m.rawValue), "label": .string(m.label), "does": .string(formula(m)),
                                         "psd": .string(PSDBlend.key(m))]
                if let k = keys[m.rawValue] { o["key"] = .string("⇧⌥" + k.uppercased()) }
                return .object(o)
            })
        }
        return ToolOutput(["groups": .array(groups), "count": .number(Double(BlendMode.allCases.count)),
                           "note": .string("Results are clamped to 0–1; modes work on the sRGB numbers as Photoshop does.")])
    }
}
