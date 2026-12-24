import Foundation
import PhotonCore

/// `doc mode`'s Bitmap, Duotone, Indexed Color and Multichannel, and `doc color-table`.
enum DocSpecialModeTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        .object(["type": type, "description": .string(description)].merging(extra) { a, _ in a })
    }
    private static func list(_ s: [String]) -> JSON { .array(s.map { .string($0) }) }

    static let palettes: [(String, IndexedOptions.Palette)] = [("exact", .exact), ("mac-os", .macOS), ("windows", .windows), ("web", .web), ("uniform", .uniform),
                                                               ("perceptual", .perceptual), ("selective", .selective), ("adaptive", .adaptive)]
    static let forced: [(String, IndexedOptions.Forced)] = [("none", .none), ("black-white", .blackWhite), ("primaries", .primaries), ("web", .web)]
    static let methods = ["threshold", "pattern", "diffusion", "halftone", "custom"]
    static let presets: [(String, ColorTable.Preset)] = [("black-body", .blackBody), ("grayscale", .grayscale), ("mac-os", .macOS), ("spectrum", .spectrum), ("windows", .windows)]

    /// What each mode takes, for `doc mode`.
    static let options: [SpecialMode.Kind: [String]] = [
        .indexed: ["palette", "colors", "forced", "transparency", "matte", "dither", "amount", "preserve_exact"],
        .bitmap: ["method", "output", "frequency", "angle", "shape", "pattern"],
        .duotone: ["inks"],
        .multichannel: [],
    ]

    static let properties: [String: JSON] = [
        "palette": prop("string", "indexed: exact (at most 256 colours), mac-os, windows, web, uniform, perceptual, selective (default), adaptive; or an .act color table file, or custom colours as #rrggbb,#rrggbb,…"),
        "colors": prop("integer", "indexed: how many colours, 2-256 (default 256), for uniform, perceptual, selective and adaptive."),
        "forced": prop("string", "indexed: colours the table must have (default black-white).", ["enum": list(forced.map(\.0))]),
        "transparency": prop("boolean", "indexed: keep transparent pixels (default true); false puts them on matte."),
        "matte": prop("string", "indexed: the colour behind transparent and partly transparent pixels (default white)."),
        "dither": prop("string", "indexed (default diffusion).", ["enum": list(WebDither.allCases.map(\.rawValue))]),
        "amount": prop("integer", "indexed: diffusion dither's amount, 1-100 (default 75)."),
        "preserve_exact": prop("boolean", "indexed: colours the table has aren't dithered (default true)."),
        "method": prop("string", "bitmap (default diffusion).", ["enum": list(methods)]),
        "output": prop("number", "bitmap: the new resolution in pixels per inch (default the document's own). The picture keeps its printed size, so it gets more or fewer pixels."),
        "frequency": prop("number", "bitmap, halftone: lines per inch, 1-999.999 (default 53)."),
        "angle": prop("number", "bitmap, halftone: degrees, -180 to 180 (default 45)."),
        "shape": prop("string", "bitmap, halftone: the dot (default round).", ["enum": list(BitmapOptions.Shape.allCases.map(\.rawValue))]),
        "pattern": prop("string", "bitmap, custom: the pattern that screens it (doc patterns lists them)."),
        "size_ratio": prop("integer", "grayscale, from a bitmap: how many pixels a side become one, 1-16 (default 1)."),
        "inks": prop(["array", "string"], "duotone: one to four inks as \"name=colour\" or \"name=colour@grey:ink,grey:ink…\" (percent; the greys a curve can set are 0, 5, 10, 20 … 90, 95 and 100). For example \"Black=cmyk(0/0/0/100)\" and \"Blue=#0a3cb4@0:0,50:30,100:80\".", ["items": ["type": "string"]]),
    ]

    static func kind(_ s: String) -> SpecialMode.Kind? {
        switch s.lowercased() {
        case "bitmap": .bitmap
        case "duotone", "monotone", "tritone", "quadtone": .duotone
        case "indexed", "indexed color", "indexed colour", "index": .indexed
        case "multichannel": .multichannel
        default: nil
        }
    }

    private static func pick<T>(_ a: Arguments, _ key: String, _ from: [(String, T)]) throws -> T? {
        guard let s = try a.optString(key) else { return nil }
        guard let v = from.first(where: { $0.0 == s.lowercased() }) else { throw AgentError.badArgument("“\(key)” is \(from.map(\.0).joined(separator: ", ")).") }
        return v.1
    }

    /// An option that goes with another mode.
    static func check(_ a: Arguments, mode: SpecialMode.Kind?) throws {
        for (k, names) in options where k != mode { if let n = names.first(where: a.has) { throw AgentError.badArgument("“\(n)” goes with mode \(k.rawValue).") } }
    }

    static func convert(_ d: inout DocOperations.Doc, to k: SpecialMode.Kind, _ a: Arguments) throws {
        let r = DocumentRenderer(package: d.package)
        switch k {
        case .multichannel: try Multichannel.convert(&d.doc, renderer: r)
        case .duotone:
            let given = try a.strings("inks")
            try SpecialModes.toDuotone(&d.doc, given.isEmpty ? d.doc.canvas.duotone ?? Duotone([DuotoneInk("Black", .black)]) : Duotone(try inks(given)))
        case .indexed:
            var o = IndexedOptions()
            if let p = try a.optString("palette") { o.palette = try palettes.first { $0.0 == p.lowercased() }?.1 ?? .custom(try table(p)) }
            if let n = try a.optInt("colors") { try Operations.checkRange("colors", Double(n), 2...256); o.colors = n }
            if let f = try pick(a, "forced", forced) { o.forced = f }
            if a.has("transparency") { o.transparency = try a.bool("transparency") }
            if let c = try a.optString("matte") { o.matte = try DocOperations.color(c) }
            if let v = try pick(a, "dither", WebDither.allCases.map { ($0.rawValue, $0) }) { o.dither = v }
            if let n = try a.optInt("amount") { try Operations.checkRange("amount", Double(n), 1...100); o.amount = n }
            if a.has("preserve_exact") { o.preserveExact = try a.bool("preserve_exact") }
            try IndexedColor.convert(&d.doc, o, renderer: r)
        case .bitmap:
            var o = BitmapOptions()
            if let v = try a.optDouble("output") { try Operations.checkRange("output", v, 1...9999.999); o.output = v }
            let method = try pick(a, "method", methods.map { ($0, $0) }) ?? "diffusion"
            if method != "halftone", let n = ["frequency", "angle", "shape"].first(where: a.has) { throw AgentError.badArgument("“\(n)” goes with method halftone.") }
            if (method == "custom") != a.has("pattern") { throw AgentError.badArgument("method custom and “pattern” go together.") }
            switch method {
            case "threshold": o.method = .threshold
            case "pattern": o.method = .pattern
            case "halftone":
                o.method = .halftone(frequency: try a.optDouble("frequency") ?? 53, angle: try a.optDouble("angle") ?? 45,
                                     shape: try pick(a, "shape", BitmapOptions.Shape.allCases.map { ($0.rawValue, $0) }) ?? .round)
            case "custom": o.method = .custom(try DocPatternTools.pattern(try a.string("pattern"), into: d.package))
            default: o.method = .diffusion
            }
            try BitmapMode.convert(&d.doc, o, renderer: r)
        }
    }

    /// "Blue=#0a3cb4@0:0,50:30,100:80".
    static func inks(_ given: [String]) throws -> [DuotoneInk] {
        guard (1...4).contains(given.count) else { throw AgentError.badArgument("A Duotone has one to four inks.") }
        return try given.map { s in
            guard let eq = s.firstIndex(of: "=") else { throw AgentError.badArgument("“\(s)” isn't an ink: name=colour, with @grey:ink,… for a curve.") }
            let name = s[..<eq].trimmingCharacters(in: .whitespaces), rest = s[s.index(after: eq)...].split(separator: "@", maxSplits: 1)
            guard let c = rest.first else { throw AgentError.badArgument("“\(s)” has no colour.") }
            var points: [(Double, Double)] = []
            if rest.count == 2 {
                for p in rest[1].split(separator: ",") {
                    let v = p.split(separator: ":").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                    guard v.count == 2, DuotoneInk.stops.contains(v[0]), (0...100).contains(v[1]) else {
                        throw AgentError.badArgument("“\(p)” isn't a curve point: grey:ink in percent, the grey one of \(DuotoneInk.stops.map { String(Int($0)) }.joined(separator: ", ")).")
                    }
                    points.append((v[0], v[1]))
                }
            }
            return DuotoneInk(name, try DocOperations.color(String(c).trimmingCharacters(in: .whitespaces)), curve: DuotoneInk.curve(points))
        }
    }

    /// An .act file, or #rrggbb,#rrggbb,…
    static func table(_ s: String) throws -> [PaletteColor] {
        if s.lowercased().hasSuffix(".act") {
            guard let d = try? Data(contentsOf: Operations.path(s)), let t = ColorTable(act: d) else { throw AgentError.badArgument("Couldn't read the color table \(s).") }
            return t.colors
        }
        let c = try s.split(separator: ",").map { PaletteColor(try DocOperations.color($0.trimmingCharacters(in: .whitespaces)).plain) }
        guard (1...256).contains(c.count) else { throw AgentError.badArgument("A color table has 1 to 256 colors.") }
        return c
    }

    /// What `doc mode` tells about the mode.
    static func describe(_ c: DocCanvas) -> [String: JSON] {
        if let t = c.colorTable { return ["colors": .number(Double(t.colors.count)), "transparent": .bool(t.transparent)] }
        guard let d = c.duotone else { return [:] }
        return ["type": .string(d.type), "inks": .array(d.inks.map { i in
            .object(["name": .string(i.name), "color": .string(PaletteColor(i.color.plain).hexLabel),
                     "curve": .string(zip(DuotoneInk.stops, i.curve).compactMap { s, v in v.map { "\(Int(s)):" + String(format: "%g", ($0 * 10).rounded() / 10) } }.joined(separator: ","))])
        })]
    }

    // MARK: Color Table

    static let all: [Tool] = [
        Tool(name: "photon_doc_color_table", command: "doc color-table",
             summary: "The colours of an Indexed Color document, as Photoshop's Image ▸ Mode ▸ Color Table: lists them, changes some (every pixel of that colour changes with it), puts a preset or an .act file in their place, or saves them as an .act file. Make a document Indexed with doc mode --mode indexed.",
             properties: [
                "doc": DocTools.doc,
                "set": prop(["array", "string"], "index=colour, e.g. 0=#112233; several.", ["items": ["type": "string"]]),
                "preset": prop("string", "One of Photoshop's tables.", ["enum": list(presets.map(\.0))]),
                "load": prop("string", "An .act file, or colours as #rrggbb,#rrggbb,…"),
                "save": prop("string", "Write the table to this .act file."),
             ], required: ["doc"], positionals: ["doc"], aliases: [:], run: run),
    ]

    static func run(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        guard let t = d.doc.canvas.colorTable else { throw AgentError.badArgument("\(d.url.lastPathComponent) isn't in Indexed Color mode, so it has no color table.") }
        let sets = try a.strings("set"), preset = try pick(a, "preset", presets), load = try a.optString("load")
        guard [!sets.isEmpty, preset != nil, load != nil].filter({ $0 }).count <= 1 else { throw AgentError.badArgument("Give one of set, preset and load.") }
        var colors = t.colors
        if let preset { colors = preset.colors }
        if let load { colors = try table(load) }
        for s in sets {
            let p = s.split(separator: "=", maxSplits: 1)
            guard p.count == 2, let i = Int(p[0]), colors.indices.contains(i) else { throw AgentError.badArgument("“\(s)” isn't index=colour, with an index from 0 to \(colors.count - 1).") }
            colors[i] = PaletteColor(try DocOperations.color(String(p[1])).plain)
        }
        if colors != t.colors {
            do { try IndexedColor.setTable(colors, in: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
            try DocOperations.save(d)
        }
        var o: [String: JSON] = ["colors": .array(colors.map { .string($0.hexLabel) }), "transparent": .bool(t.transparent)]
        if let save = try a.optString("save") {
            var url = Operations.path(save)
            if url.pathExtension.lowercased() != "act" { url.appendPathExtension("act") }
            try ColorTable(colors).act.write(to: url, options: .atomic)
            o["saved"] = .string(url.path)
        }
        return try DocOperations.result(d, o)
    }
}

private extension PaletteColor {
    var hexLabel: String { "#" + hex }
}
