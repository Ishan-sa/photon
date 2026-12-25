import Foundation
import PhotonCore

/// `photon-cli doc mode <doc> [--mode grayscale|rgb|cmyk|lab] [--flatten] [--bits 8|16|32] [--no-dither]` and its
/// MCP tool: Photoshop's Image ▸ Mode ▸ Grayscale / RGB Color / CMYK Color / Lab Color and 8 / 16 / 32 Bits/Channel on a Compose
/// document. Neither: shows the mode.
enum DocModeTools {
    static let all: [Tool] = [
        Tool(name: "photon_doc_mode", command: "doc mode",
             summary: "Shows or changes a document's mode, as Photoshop's Image ▸ Mode. mode grayscale discards the colour: every pixel layer becomes grey, colours, styles and patterns too, and whatever is drawn after is grey; adjustment layers that need colour (Hue/Saturation, Color Balance, Vibrance, Black & White, Photo Filter, Channel Mixer, Color Lookup, Selective Color) are deleted, so flatten first when they matter. The profile becomes Gray Gamma 2.2. mode rgb goes back (sRGB); the picture stays grey. mode cmyk separates every colour into C, M, Y and K through the working CMYK profile (Generic CMYK; relative colorimetric with black point compensation; doc convert-profile picks another profile or intent): from then on the inks are what the document holds, so a colour given as cmyk(0/0/0/100) stays 0/0/0/100 through painting, saving, PSD, TIFF, JPEG and PDF. Vibrance, Black & White, Exposure, Color Lookup and Light & Color layers are deleted (flatten first when they matter). Image layers (smart objects) keep their own files. bits: going to 16 keeps the pixels and works everything new at 16 bits; going to 8 rewrites every 16-bit pixel layer bitmap at 8 bits with dither (Photoshop's default; no_dither rounds instead). Going to 32 (RGB and Grayscale only) makes the document linear light: layers blend that way, brighter than white is kept, and there are fewer adjustments (Levels, Exposure, Hue/Saturation, Channel Mixer, Photo Filter; the others are deleted), blend modes and filters. mode lab keeps Lightness, a and b themselves, so channels: lightness changes no colour and colours no RGB profile holds survive (lab(L/a/b) gives one); Vibrance, Black & White, Channel Mixer, Selective Color, Color Lookup and Light & Color layers are deleted. mode indexed makes one layer whose pixels are the colours of a table of at most 256 (palette, colors, forced, transparency, matte, dither, amount; doc color-table shows and changes them); it starts from RGB or Grayscale with 8 bits. mode bitmap makes one layer of black and white pixels (method, output, frequency, angle, shape, pattern) and mode duotone prints the greys with one to four inks (inks); both start from Grayscale, duotone with 8 bits. mode multichannel turns each colour channel into a spot channel over white paper, 8 bits (Lab's become alpha channels). Duotone keeps its layers. The others have one layer: whatever a later command adds is flattened into it, in the colours the mode has, when the document is saved. mode rgb, grayscale, cmyk or lab goes back: a multichannel document's first channels become the mode's own, and a duotone keeps its look (flattened) everywhere but in grayscale, which gives back its greys.",
             properties: [
                "doc": DocTools.doc,
                "bits": .object(["type": "integer", "description": "8, 16 or 32. 32 (RGB and Grayscale) is linear light, brighter than white too; back to 8 or 16 this way, that ends at white (doc hdr-toning keeps it).", "enum": [8, 16, 32]]),
                "mode": .object(["type": "string", "description": "grayscale, rgb, cmyk, lab, indexed, bitmap, duotone or multichannel.",
                                 "enum": ["grayscale", "rgb", "cmyk", "lab", "indexed", "bitmap", "duotone", "multichannel"]]),
                "flatten": .object(["type": "boolean", "description": "Flatten the image before the mode change (Photoshop's Flatten button), which keeps what the adjustment layers did."]),
                "no_dither": .object(["type": "boolean", "description": "Round to the nearest 8-bit value instead of dithering."]),
             ].merging(DocSpecialModeTools.properties) { x, _ in x }, required: ["doc"], positionals: ["doc", "bits"], aliases: [:], run: mode),
    ]

    /// `key` as a colour mode, by its working space; nil when it isn't given.
    static func colorMode(_ a: Arguments, _ key: String) throws -> DocColorSpace? {
        guard let s = try a.optString(key) else { return nil }
        switch s.lowercased() {
        case "grayscale", "greyscale", "gray", "grey": return .workingGray
        case "rgb", "rgb color", "rgb colour": return .workingRGB
        case "cmyk", "cmyk color", "cmyk colour": return .workingCMYK
        case "lab", "lab color", "lab colour": return .lab
        default: throw AgentError.badArgument("“\(key)” is grayscale, rgb, cmyk or lab.")
        }
    }

    static func mode(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let before = d.doc.canvas
        var o: [String: JSON] = ["before": .string(before.modeLabel)]
        let special = try a.optString("mode").flatMap(DocSpecialModeTools.kind)
        try DocSpecialModeTools.check(a, mode: special)
        let mode = special == nil ? try colorMode(a, "mode") : nil, bits = try a.optInt("bits")
        let dither = !(try a.bool("no_dither")), flatten = try a.bool("flatten")
        if let bits, ![8, 16, 32].contains(bits) { throw AgentError.badArgument("bits is 8, 16 or 32.") }
        if a.has("size_ratio"), !before.isBitmap || mode?.isGray != true { throw AgentError.badArgument("size_ratio goes with mode grayscale, from a bitmap.") }
        if before.isBitmap, let mode, !mode.isGray { throw AgentError.badArgument("A bitmap goes to grayscale first: --mode grayscale.") }
        if special != nil, bits != nil { throw AgentError.badArgument("bits doesn't go with mode \(special!.rawValue).") }
        if flatten, mode == nil { throw AgentError.badArgument("flatten goes with mode.") }
        do {
            // up to 16 bits before the colours are worked out, down to 8 after
            if let bits, bits == 16 || bits == 32 && mode == nil {
                let gone = bits == 32 ? DocumentMode.adjustmentsNotInFloat(d.doc).map(\.name) : []
                if !gone.isEmpty { o["discarded"] = .array(gone.map { .string($0) }) }
                try DocumentMode.setBitDepth(&d.doc, to: bits, dither: dither, package: d.package)
            }
            if let special { try DocSpecialModeTools.convert(&d, to: special, a) }
            if let mode, before.isBitmap, mode.isGray { try BitmapMode.toGray(&d.doc, ratio: try a.optInt("size_ratio") ?? 1, renderer: DocumentRenderer(package: d.package)) }
            if let mode, mode.modeName != before.colorSpace.modeName || d.doc.canvas.special != nil {
                if !flatten {
                    let gone = DocumentMode.adjustments(in: d.doc, notIn: mode).map(\.name)
                    if !gone.isEmpty { o["discarded"] = .array(gone.map { .string($0) }) }
                }
                try DocumentMode.setMode(&d.doc, to: mode, flatten: flatten, dither: dither, renderer: DocumentRenderer(package: d.package))
            }
            if let bits, bits == 8 || bits == 32 { try DocumentMode.setBitDepth(&d.doc, to: bits, dither: dither, package: d.package) }
        } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
        if mode != nil || special != nil || bits != nil { try DocOperations.save(d) }
        if let bits { o["dither"] = .bool(dither && bits == 8) }
        o["after"] = .string(d.doc.canvas.modeLabel)
        o.merge(DocSpecialModeTools.describe(d.doc.canvas)) { x, _ in x }
        o["mode"] = .string(d.doc.canvas.special.map(\.kind.rawValue) ?? (d.doc.canvas.isGray ? "grayscale" : d.doc.canvas.colorSpace.modeName.lowercased()))
        o["bitDepth"] = .number(Double(d.doc.canvas.bitDepth))
        o["profile"] = .string(d.doc.canvas.colorSpace.profileName)
        return try DocOperations.result(d, o)
    }
}
