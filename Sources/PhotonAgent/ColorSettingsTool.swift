import Foundation
import PhotonCore

/// `photon-cli doc color-settings [--blend-rgb-gamma off|1.00–2.20] [--blend-text-gamma off|1.00–2.20]` and its MCP tool:
/// Edit ▸ Color Settings ▸ Advanced Controls.
enum ColorSettingsTool {
    static let tool = Tool(
        name: "photon_doc_color_settings", command: "doc color-settings",
        summary: "Edit ▸ Color Settings ▸ Advanced Controls: how layers mix, in every document (Photon's own setting, shared with the app; no document is changed, but all are shown and exported with it). blend_rgb_gamma: Blend RGB Colors Using Gamma, off by default; 1.00 mixes light itself, so soft edges and Opacity look brighter. blend_text_gamma: Blend Text Colors Using Gamma, on at 1.45 by default. Without either: shows them.",
        properties: [
            "blend_rgb_gamma": .object(["type": ["string", "number"], "description": "off, on (at the gamma it had), or a gamma from 1.00 to 2.20."]),
            "blend_text_gamma": .object(["type": ["string", "number"], "description": "off, on (at the gamma it had), or a gamma from 1.00 to 2.20."]),
        ], required: [], positionals: [], aliases: [:], run: { try run($0, file: ColorBlending.file) })

    static func run(_ a: Arguments, file: URL) throws -> ToolOutput {
        let old = ColorBlending.load(file)
        var new = old
        func read(_ key: String, _ on: inout Bool, _ gamma: inout Double) throws {
            guard a.has(key) else { return }
            let raw = a.raw[key]
            let word = raw?.string?.trimmingCharacters(in: .whitespaces).lowercased()
            if word == "off" || word == "false" { on = false; return }
            if word == "on" || word == "true" { on = true; return }
            guard let v = raw?.number ?? word.flatMap(Double.init), ColorBlending.range.contains(v) else {
                throw AgentError.badArgument("“\(key)” is off, on or a gamma from 1.00 to 2.20.")
            }
            on = true; gamma = v
        }
        try read("blend_rgb_gamma", &new.blendsRGB, &new.rgbGamma)
        try read("blend_text_gamma", &new.blendsText, &new.textGamma)
        if new != old { try new.save(file) }
        func shown(_ on: Bool, _ gamma: Double) -> JSON { ["on": .bool(on), "gamma": .number(gamma)] }
        return ToolOutput(["blendRGBColorsUsingGamma": shown(new.blendsRGB, new.rgbGamma), "blendTextColorsUsingGamma": shown(new.blendsText, new.textGamma), "changed": .bool(new != old)])
    }
}
