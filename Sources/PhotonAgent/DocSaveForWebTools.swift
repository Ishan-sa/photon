import CoreGraphics
import Foundation
import PhotonCore

/// `photon-cli doc save-for-web` (MCP photon_doc_save_for_web): File ▸ Export ▸ Save for Web
/// (Legacy)… — the document (or its slices) optimized as GIF, JPEG, PNG-8 or PNG-24 with
/// Photoshop's options, with each file's size and download time. `store` keeps the settings on a
/// user slice (its per-slice settings, used when the slices are saved).
enum DocSaveForWebTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }

    static let all: [Tool] = [
        Tool(name: "photon_doc_save_for_web", command: "doc save-for-web",
             summary: "Save for Web (Legacy): the document optimized for the web as GIF, JPEG, PNG-8 or PNG-24 with Photoshop's options (preset, or format and its settings), converted to sRGB. With user slices, each slice is its own file in an images folder inside out (each user slice uses its stored settings, else these); otherwise one file at out. Reports each file's size and download time. dry_run optimizes without writing. A document with a frame animation (doc timeline) is saved with all its frames as a GIF, or as a PNG-24 with animated; other formats have the current frame. store with slice keeps these settings on that user slice. Presets: \(WebSettings.presets.map(\.name).joined(separator: ", ")).",
             properties: [
                "doc": DocTools.doc,
                "out": prop("string", "A file (no slices), or the folder the images folder goes in (slices). Not needed with dry_run or store."),
                "existing": ExportArguments.existingProp,
                "preset": prop("string", "A Save for Web preset by name (the other options change it)."),
                "format": prop("string", "gif, jpg, png8 or png24.", ["enum": ["gif", "jpg", "jpeg", "png8", "png24"]]),
                "quality": prop("number", "JPEG quality 0–100 (Low 10, Medium 30, High 60, Very High 80, Maximum 100)."),
                "progressive": prop("boolean", "JPEG: progressive."),
                "optimized": prop("boolean", "JPEG: optimized (default true)."),
                "embed_profile": prop("boolean", "JPEG: embed the colour profile."),
                "blur": prop("number", "JPEG: blur 0–2 px."),
                "colors": prop("number", "GIF / PNG-8: colours 2–256."),
                "reduction": prop("string", "GIF / PNG-8: perceptual, selective (default), adaptive, restrictive, black-white, grayscale, macOS or windows."),
                "dither": prop("string", "GIF / PNG-8: none, diffusion, pattern or noise."),
                "dither_amount": prop("number", "Dither %, 0–100 (default 88)."),
                "transparency": prop("boolean", "GIF / PNG-8 / PNG-24: keep transparency (default true)."),
                "transparency_dither": prop("string", "none, diffusion, pattern or noise."),
                "transparency_dither_amount": prop("number", "Transparency dither %, 0–100."),
                "matte": prop("string", "none, white, black or #rrggbb: what partly transparent pixels blend into."),
                "interlaced": prop("boolean", "GIF / PNG: interlaced."),
                "animated": prop("boolean", "PNG-24 of a document with frames: all of them, as an animated PNG."),
                "web_snap": prop("number", "GIF / PNG-8: Web Snap %, 0–100."),
                "lossy": prop("number", "GIF: Lossy 0–100."),
                "percent": prop("number", "Image Size: scale %, (default 100)."),
                "resample": prop("string", "Image Size quality: nearestNeighbor, bilinear, bicubic (default), bicubicSmoother or bicubicSharper."),
                "slices": prop("string", "none (one image), user (the user slices) or all (every slice). Default: user when there are user slices.",
                               ["enum": ["none", "user", "all"]]),
                "speed": prop("string", "Download time speed: \(WebSpeed.all.map(\.short).joined(separator: ", ")) (default 56.6 Kbps)."),
                "convert_srgb": prop("boolean", "Convert to sRGB (default true)."),
                "dry_run": prop("boolean", "Optimize and report sizes without writing files."),
                "slice": prop("string", "With store: the user slice (its number or name)."),
                "store": prop("boolean", "Keep these settings on the user slice named by slice (saved in the document)."),
             ], required: ["doc"], positionals: ["doc", "out"], aliases: [:], run: saveForWeb),
    ]

    /// The settings the arguments describe (over the preset, if one is named).
    static func settings(_ a: Arguments) throws -> WebSettings {
        var s = WebSettings.preset("JPEG High")!
        if let p = try a.optString("preset") {
            guard let v = WebSettings.preset(p) else {
                throw AgentError.badArgument("No preset “\(p)”. Use \(WebSettings.presets.map(\.name).joined(separator: ", ")).")
            }
            s = v
        }
        if let f = try a.optString("format") {
            guard let v = WebFormat.parse(f) else { throw AgentError.badArgument("format is gif, jpg, png8 or png24, not “\(f)”.") }
            if v != s.format {
                let keep = s
                s = v == .jpeg ? WebSettings.preset("JPEG High")! : v == .png24 ? WebSettings.preset("PNG-24")!
                    : WebSettings.preset(v == .gif ? "GIF 128 Dithered" : "PNG-8 128 Dithered")!
                s.matte = keep.matte
            }
        }
        func int(_ k: String, _ r: ClosedRange<Double>) throws -> Int? {
            guard let v = try a.optDouble(k) else { return nil }
            try Operations.checkRange(k, v, r)
            return Int(v.rounded())
        }
        if let v = try int("quality", 0...100) { s.quality = v }
        if a.has("progressive") { s.progressive = try a.bool("progressive") }
        if a.has("optimized") { s.optimized = try a.bool("optimized") }
        if a.has("embed_profile") { s.embedProfile = try a.bool("embed_profile") }
        if let v = try a.optDouble("blur") { try Operations.checkRange("blur", v, 0...2); s.blur = v }
        if let v = try int("colors", 2...256) { s.colors = v }
        if let r = try a.optString("reduction") {
            guard let v = WebReduction.parse(r) else {
                throw AgentError.badArgument("reduction is \(WebReduction.allCases.map(\.rawValue).joined(separator: ", ")), not “\(r)”.")
            }
            s.reduction = v
        }
        if let d = try a.optString("dither") {
            guard let v = WebDither.parse(d) else { throw AgentError.badArgument("dither is none, diffusion, pattern or noise, not “\(d)”.") }
            s.dither = v
        }
        if let v = try int("dither_amount", 0...100) { s.ditherAmount = v }
        if a.has("transparency") { s.transparency = try a.bool("transparency") }
        if let d = try a.optString("transparency_dither") {
            guard let v = WebDither.parse(d) else { throw AgentError.badArgument("transparency_dither is none, diffusion, pattern or noise, not “\(d)”.") }
            s.transparencyDither = v
        }
        if let v = try int("transparency_dither_amount", 0...100) { s.transparencyDitherAmount = v }
        if let m = try a.optString("matte") { s.matte = m.lowercased() == "none" ? nil : try DocOperations.color(m) }
        if a.has("interlaced") { s.interlaced = try a.bool("interlaced") }
        if a.has("animated") {
            s.animated = try a.bool("animated")
            guard !s.animated || s.format == .png24 else { throw AgentError.badArgument("animated goes with png24 (a GIF of a document with frames always has them all).") }
        }
        if let v = try int("web_snap", 0...100) { s.webSnap = v }
        if let v = try int("lossy", 0...100) { s.lossy = v }
        return s.normalized
    }

    static func describe(_ s: WebSettings) -> JSON {
        var o: [String: JSON] = ["format": .string(s.format.label), "preset": .string(s.presetName)]
        switch s.format {
        case .jpeg: o["quality"] = .number(Double(s.quality)); o["progressive"] = .bool(s.progressive); o["embedProfile"] = .bool(s.embedProfile)
        case .png24: o["transparency"] = .bool(s.transparency); if s.animated { o["animated"] = true }
        case .gif, .png8:
            o["reduction"] = .string(s.reduction.label); o["colors"] = .number(Double(s.colors)); o["dither"] = .string(s.dither.label)
            o["ditherAmount"] = .number(Double(s.ditherAmount)); o["transparency"] = .bool(s.transparency)
        }
        if let m = s.matte { o["matte"] = .string(String(format: "#%02X%02X%02X", Int(m.r * 255), Int(m.g * 255), Int(m.b * 255))) }
        return .object(o)
    }

    static func saveForWeb(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let docName = d.url.deletingPathExtension().lastPathComponent
        let base = try settings(a)
        let speed = try a.optString("speed").map { s in
            guard let v = WebSpeed.named(s) else { throw AgentError.badArgument("speed is one of \(WebSpeed.all.map(\.short).joined(separator: ", ")).") }
            return v
        } ?? WebSpeed.standard

        if try a.bool("store") {
            guard let ref = try a.optString("slice") else { throw AgentError.badArgument("store needs slice (a user slice's number or name).") }
            let numbered = SliceOps.numbered(d.doc)
            let hit = numbered.first { "\($0.number)" == ref && !$0.isAuto }
                ?? numbered.first { s in s.userID.flatMap { id in d.doc.slices.first { $0.id == id }?.name } == ref }
            guard let id = hit?.userID, let i = d.doc.slices.firstIndex(where: { $0.id == id }) else {
                throw AgentError.badArgument("No user slice “\(ref)” (doc slice list shows them).")
            }
            d.doc.slices[i].web = base
            try DocOperations.save(d)
            return ToolOutput(["doc": .string(d.url.path), "slice": .number(Double(hit!.number)), "settings": describe(base)])
        }

        let percent = try a.optDouble("percent") ?? 100
        try Operations.checkRange("percent", percent, 1...1000)
        let resample = try a.optString("resample").map { r in
            guard let v = WebResample.allCases.first(where: { $0.rawValue.lowercased() == r.lowercased() || $0.label.lowercased() == r.lowercased() }) else {
                throw AgentError.badArgument("resample is \(WebResample.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            return v
        } ?? .bicubic
        let convert = a.has("convert_srgb") ? try a.bool("convert_srgb") : true
        let which = try a.optString("slices") ?? (d.doc.slices.isEmpty ? "none" : "user")
        guard ["none", "user", "all"].contains(which) else { throw AgentError.badArgument("slices is none, user or all.") }

        let r = DocumentRenderer(package: d.package)
        let space = convert ? CGColorSpace(name: CGColorSpace.sRGB)! : d.doc.canvas.colorSpace.cgSpace
        guard let cg = r.cgImage(r.render(d.doc, scale: 1), colorSpace: convert ? .sRGB : d.doc.canvas.colorSpace) else {
            throw AgentError.badArgument("The document couldn't be rendered.")
        }
        let dry = try a.bool("dry_run")
        func entry(_ o: WebOutput, path: String?, name: String) -> JSON {
            var e: [String: JSON] = ["name": .string(name), "bytes": .number(Double(o.bytes)), "size": .string(WebSize.label(o.bytes)),
                                     "download": .string(speed.annotation(o.bytes)), "width": .number(Double(o.width)),
                                     "height": .number(Double(o.height)), "settings": describe(o.settings)]
            if o.frames > 1 { e["frames"] = .number(Double(o.frames)) }
            if let c = o.colorsUsed { e["colors"] = .number(Double(c)) }
            if let path { e["path"] = .string(path) }
            return .object(e)
        }
        do {
            func frames() throws -> WebAnimation? { try WebAnimation.of(d.doc, renderer: r, colorSpace: convert ? .sRGB : d.doc.canvas.colorSpace, percent: percent, resample: resample) }
            if which == "none" {
                let moving = WebOptimize.animates(base) ? try frames() : nil
                let out = try moving.map { try WebOptimize.encode($0, base, space: space, gray: d.doc.canvas.isGray) }
                    ?? WebOptimize.encode(WebOptimize.scaled(cg, percent: percent, resample: resample), base, space: space, gray: d.doc.canvas.isGray)
                var path: String?
                if !dry {
                    var url = Operations.path(try a.string("out"))
                    if url.pathExtension.isEmpty { url = url.appendingPathComponent(docName).appendingPathExtension(base.format.fileExtension) }
                    try SafeFiles.checkOutput(url, madeFrom: d.doc.sourceFiles)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard let to = ExportArguments.place(url, try ExportArguments.existing(a)) else {
                        return ToolOutput(["doc": .string(d.url.path), "skipped": true, "path": .string(url.path), "note": "A file with this name is already there, so nothing was saved."])
                    }
                    try out.data.write(to: to, options: .atomic)
                    path = to.path
                }
                return ToolOutput(["doc": .string(d.url.path), "files": [entry(out, path: path, name: docName)],
                                   "bytes": .number(Double(out.bytes)), "download": .string(speed.annotation(out.bytes))])
            }
            let all = SliceOps.numbered(d.doc)
            let picked = which == "all" ? all : all.filter { !$0.isAuto }
            guard !picked.isEmpty else { throw AgentError.badArgument("The document has no user slices (slices: all or none).") }
            let moves = picked.contains { WebOptimize.animates(WebExport.settings(for: $0, in: d.doc, base: base)) }
            let files = try WebExport.optimize(picked, of: cg, doc: d.doc, documentName: docName, base: base, percent: percent,
                                               resample: resample, space: space, animation: moves ? try frames() : nil)
            var urls: [URL?] = files.map { _ in nil }
            var folder: URL?
            if !dry {
                let f = Operations.path(try a.string("out")).appendingPathComponent("images", isDirectory: true)
                urls = try ExportArguments.deliver(try ExportArguments.existing(a), to: f, madeFrom: d.doc.sourceFiles) { try WebExport.write(files, to: $0) }.files
                folder = f
            }
            let total = files.reduce(0) { $0 + $1.output.bytes }
            var o: [String: JSON] = ["doc": .string(d.url.path),
                                     "files": .array(zip(files, urls).map { entry($0.output, path: $1?.path, name: $0.name) }),
                                     "bytes": .number(Double(total)), "download": .string(speed.annotation(total))]
            if let folder { o["folder"] = .string(folder.path) }
            return ToolOutput(.object(o))
        } catch let e as AgentError { throw e } catch { throw AgentError.badArgument(error.localizedDescription) }
    }
}
