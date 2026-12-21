import Foundation
import PhotonCore

/// `photon-cli doc mode <doc> [--bits 8|16] [--no-dither]` and its MCP tool: Photoshop's Image ▸
/// Mode ▸ 8 Bits/Channel / 16 Bits/Channel on a Compose document. No bits: shows the mode.
enum DocModeTools {
    static let all: [Tool] = [
        Tool(name: "photon_doc_mode", command: "doc mode",
             summary: "Shows or changes a document's bits per channel, as Photoshop's Image ▸ Mode ▸ 8 Bits/Channel / 16 Bits/Channel. Going to 16 keeps the pixels and works everything new at 16 bits; going to 8 rewrites every 16-bit pixel layer bitmap at 8 bits with dither (Photoshop's default; no_dither rounds instead). Image layers (smart objects) keep their own files. The mode is RGB (Photon has no other).",
             properties: [
                "doc": DocTools.doc,
                "bits": .object(["type": "integer", "description": "8 or 16.", "enum": [8, 16]]),
                "no_dither": .object(["type": "boolean", "description": "Round to the nearest 8-bit value instead of dithering (16 → 8)."]),
             ], required: ["doc"], positionals: ["doc", "bits"], aliases: [:], run: mode),
    ]

    static func mode(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let before = d.doc.canvas.modeLabel
        var o: [String: JSON] = ["before": .string(before)]
        if let bits = try a.optInt("bits") {
            guard bits == 8 || bits == 16 else { throw AgentError.badArgument("bits is 8 or 16 (Photon has no 32-bit documents).") }
            let dither = !(try a.bool("no_dither"))
            do { try DocumentMode.setBitDepth(&d.doc, to: bits, dither: dither, package: d.package) } catch {
                throw AgentError.badArgument(error.localizedDescription)
            }
            try DocOperations.save(d)
            o["dither"] = .bool(dither && bits == 8)
        }
        o["after"] = .string(d.doc.canvas.modeLabel)
        o["bitDepth"] = .number(Double(d.doc.canvas.bitDepth))
        o["profile"] = .string(d.doc.canvas.colorSpace.profileName)
        return try DocOperations.result(d, o)
    }
}
