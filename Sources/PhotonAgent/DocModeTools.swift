import Foundation
import PhotonCore

/// `photon-cli doc mode <doc> [--mode grayscale|rgb] [--flatten] [--bits 8|16] [--no-dither]` and its
/// MCP tool: Photoshop's Image ▸ Mode ▸ Grayscale / RGB Color and 8 / 16 Bits/Channel on a Compose
/// document. Neither: shows the mode.
enum DocModeTools {
    static let all: [Tool] = [
        Tool(name: "photon_doc_mode", command: "doc mode",
             summary: "Shows or changes a document's mode, as Photoshop's Image ▸ Mode. mode grayscale discards the colour: every pixel layer becomes grey, colours, styles and patterns too, and whatever is drawn after is grey; adjustment layers that need colour (Hue/Saturation, Color Balance, Vibrance, Black & White, Photo Filter, Channel Mixer, Color Lookup, Selective Color) are deleted, so flatten first when they matter. The profile becomes Gray Gamma 2.2. mode rgb goes back (sRGB); the picture stays grey. Image layers (smart objects) keep their own files. bits: going to 16 keeps the pixels and works everything new at 16 bits; going to 8 rewrites every 16-bit pixel layer bitmap at 8 bits with dither (Photoshop's default; no_dither rounds instead). For CMYK, Lab, Indexed… Photon has no mode.",
             properties: [
                "doc": DocTools.doc,
                "bits": .object(["type": "integer", "description": "8 or 16.", "enum": [8, 16]]),
                "mode": .object(["type": "string", "description": "grayscale or rgb.", "enum": ["grayscale", "rgb"]]),
                "flatten": .object(["type": "boolean", "description": "Flatten the image before the mode change (Photoshop's Flatten button), which keeps what the adjustment layers did."]),
                "no_dither": .object(["type": "boolean", "description": "Round to the nearest 8-bit value instead of dithering."]),
             ], required: ["doc"], positionals: ["doc", "bits"], aliases: [:], run: mode),
    ]

    /// `key` as a colour mode: true for Grayscale, nil when it isn't given.
    static func colorMode(_ a: Arguments, _ key: String) throws -> Bool? {
        guard let s = try a.optString(key) else { return nil }
        switch s.lowercased() {
        case "grayscale", "greyscale", "gray", "grey": return true
        case "rgb", "rgb color", "rgb colour": return false
        default: throw AgentError.badArgument("“\(key)” is grayscale or rgb.")
        }
    }

    static func mode(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let before = d.doc.canvas
        var o: [String: JSON] = ["before": .string(before.modeLabel)]
        let gray = try colorMode(a, "mode"), bits = try a.optInt("bits")
        let dither = !(try a.bool("no_dither")), flatten = try a.bool("flatten")
        if let bits, bits != 8, bits != 16 { throw AgentError.badArgument("bits is 8 or 16 (Photon has no 32-bit documents).") }
        if flatten, gray == nil { throw AgentError.badArgument("flatten goes with mode.") }
        do {
            // up to 16 bits before the colours are worked out, down to 8 after
            if let bits, bits == 16 { try DocumentMode.setBitDepth(&d.doc, to: 16, dither: dither, package: d.package) }
            if let gray, gray != before.isGray {
                if gray, !flatten {
                    let gone = DocumentMode.colorAdjustments(in: d.doc).map(\.name)
                    if !gone.isEmpty { o["discarded"] = .array(gone.map { .string($0) }) }
                }
                try DocumentMode.setColorMode(&d.doc, gray: gray, flatten: flatten, dither: dither, renderer: DocumentRenderer(package: d.package))
            }
            if let bits, bits == 8 { try DocumentMode.setBitDepth(&d.doc, to: 8, dither: dither, package: d.package) }
        } catch { throw AgentError.badArgument(error.localizedDescription) }
        if gray != nil || bits != nil { try DocOperations.save(d) }
        if let bits { o["dither"] = .bool(dither && bits == 8) }
        o["after"] = .string(d.doc.canvas.modeLabel)
        o["mode"] = .string(d.doc.canvas.isGray ? "grayscale" : "rgb")
        o["bitDepth"] = .number(Double(d.doc.canvas.bitDepth))
        o["profile"] = .string(d.doc.canvas.colorSpace.profileName)
        return try DocOperations.result(d, o)
    }
}
