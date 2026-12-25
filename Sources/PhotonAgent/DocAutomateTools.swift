import Foundation
import PhotonCore

/// File ▸ Automate: `doc pdf-presentation`, `doc conditional-mode`, `doc fit-image` and `doc lens-correction`.
enum DocAutomateTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocScriptTools.prop(type, description, extra) }
    private static func list(_ s: [String]) -> JSON { .array(s.map { .string($0) }) }

    static let all: [Tool] = [
        Tool(name: "photon_doc_pdf_presentation", command: "doc pdf-presentation",
             summary: "Photoshop's File ▸ Automate ▸ PDF Presentation: photos and documents as the pages of one PDF, each page as large as its picture is printed. include puts lines under each picture. presentation opens full screen and turns its own pages, with a transition between them (in a reader that plays them, like Acrobat).",
             properties: [
                "pdf": prop("string", "Where to save the PDF (.pdf is added if missing). It mustn't exist."),
                "files": DocScriptTools.files, "subfolders": DocScriptTools.subfolders,
                "background": prop("string", "Behind the text and transparent parts (default white).", ["enum": list(PDFPresentation.Background.allCases.map(\.rawValue))]),
                "include": prop(["array", "string"], "Lines under each picture: filename, extension, title, description, author, copyright, exif.", ["items": ["type": "string", "enum": list(PDFPresentation.Include.allCases.map(\.rawValue))]]),
                "font_size": prop("number", "Points, 4–200 (default 12)."),
                "presentation": prop("boolean", "Save As: Presentation (default: Multi-Page Document)."),
                "advance": prop("number", "Presentation: Advance Every … Seconds, 1–3600 (default 5); 0 waits for a click."),
                "transition": prop("string", "Presentation: between pages (default none).", ["enum": list(PDFPresentation.Transition.allCases.map(\.cliName))]),
                "quality": prop("integer", "The pictures' JPEG quality, 0–12 (default 10)."),
             ], required: ["pdf", "files"], positionals: ["pdf", "files"], aliases: ["out": "pdf", "photos": "files", "folder": "files"], run: pdf),
        Tool(name: "photon_doc_conditional_mode", command: "doc conditional-mode",
             summary: "Photoshop's File ▸ Automate ▸ Conditional Mode Change: the document goes to the target mode when its mode is one of the source modes, and is left as it is otherwise. The new mode's options are its defaults (doc mode sets them).",
             properties: [
                "doc": DocTools.doc,
                "source": prop(["array", "string"], "Source Mode: bitmap, grayscale, duotone, indexed, rgb, cmyk, lab, multichannel, or all.", ["items": ["type": "string", "enum": list(ConditionalMode.Mode.allCases.map(\.rawValue) + ["all"])]]),
                "target": prop("string", "Target Mode.", ["enum": list(ConditionalMode.Mode.targets.map(\.rawValue))]),
             ], required: ["doc", "source", "target"], positionals: ["doc"], aliases: ["sources": "source"], run: conditionalMode),
        Tool(name: "photon_doc_fit_image", command: "doc fit-image",
             summary: "Photoshop's File ▸ Automate ▸ Fit Image: resizes the document to fit in a width and a height, its proportions kept.",
             properties: [
                "doc": DocTools.doc,
                "width": prop("integer", "Constrain Within: pixels, 1–30000."), "height": prop("integer", "Constrain Within: pixels, 1–30000."),
                "dont_enlarge": prop("boolean", "Don't Enlarge: a smaller document stays as it is."),
             ], required: ["doc", "width", "height"], positionals: ["doc", "width", "height"], aliases: ["no_enlarge": "dont_enlarge"], run: fitImage),
        Tool(name: "photon_doc_lens_correction", command: "doc lens-correction",
             summary: "Photoshop's File ▸ Automate ▸ Lens Correction: files corrected with the profile of the camera and lens they were taken with (doc lens-profiles lists the ones installed), saved to a folder. A photo no profile matches is listed as failed, with why. For one layer of a document: the lensCorrection filter (doc filter).",
             properties: [
                "files": DocScriptTools.files, "subfolders": DocScriptTools.subfolders,
                "out": prop("string", "Destination: the folder for the corrected files."),
                "type": prop("string", "psd (default; the correction stays a smart filter in Photon, pixels in the PSD), tiff or jpeg.", ["enum": ["psd", "tiff", "jpeg"]]),
                "quality": prop("integer", "JPEG: 0–12 (default 10)."),
                "profile": prop("string", "auto (default: the best match), a profile's name, or an .lcp file."),
                "profile_dir": prop("string", "Look for profiles in this folder instead of the installed ones."),
                "no_geometric": prop("boolean", "Geometric Distortion off."), "no_chromatic": prop("boolean", "Chromatic Aberration off."),
                "no_vignette": prop("boolean", "Vignette off."), "no_auto_scale": prop("boolean", "Auto Scale Images off."),
                "edge": prop("string", "What fills the edges a correction leaves empty (default transparent).", ["enum": list(LensCorrectionBatch.Edge.allCases.map(\.rawValue))]),
             ], required: ["files", "out"], positionals: ["files"], aliases: ["photos": "files", "folder": "files", "destination": "out"], run: lensCorrection),
    ]

    private static func pick<T: RawRepresentable>(_ a: Arguments, _ key: String, _ all: [T]) throws -> T? where T.RawValue == String {
        guard let s = try a.optString(key) else { return nil }
        guard let v = all.first(where: { $0.rawValue.lowercased() == s.lowercased() }) else { throw AgentError.badArgument("“\(key)” is \(all.map(\.rawValue).joined(separator: ", ")).") }
        return v
    }

    static func pdf(_ a: Arguments) throws -> ToolOutput {
        var p = PDFPresentation()
        if let b = try pick(a, "background", PDFPresentation.Background.allCases) { p.background = b }
        for w in a.has("include") ? try DocScriptTools.words(a, "include") : [] {
            guard let i = PDFPresentation.Include(rawValue: w) else { throw AgentError.badArgument("“include” is \(PDFPresentation.Include.allCases.map(\.rawValue).joined(separator: ", ")).") }
            p.include.insert(i)
        }
        if let z = try a.optDouble("font_size") { p.fontSize = z }
        if let q = try a.optInt("quality") { p.quality = q }
        p.presentation = try a.bool("presentation")
        if !p.presentation, a.has("advance") || a.has("transition") { throw AgentError.badArgument("advance and transition go with presentation.") }
        if let s = try a.optDouble("advance") { p.advance = s == 0 ? nil : s }
        if let t = try a.optString("transition") {
            guard let v = PDFPresentation.Transition.allCases.first(where: { $0.cliName == t.lowercased() || $0.rawValue.lowercased() == t.lowercased() }) else {
                throw AgentError.badArgument("“transition” is \(PDFPresentation.Transition.allCases.map(\.cliName).joined(separator: ", ")).")
            }
            p.transition = v
        }
        if let e = p.problem { throw AgentError.badArgument(e) }
        var to = Operations.path(try a.string("pdf"))
        if to.pathExtension.lowercased() != "pdf" { to.appendPathExtension("pdf") }
        guard !FileManager.default.fileExists(atPath: to.path) else { throw AgentError.badArgument("\(to.path) already exists; choose another name.") }
        let from = try DocScriptTools.sources(a)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        let made: PDFPresentation.Made
        do { made = try p.run(from, to: to) { _ in !Task.isCancelled } } catch let e as DocExporter.Failure { throw AgentError.badArgument(e.localizedDescription) }
        var o: [String: JSON] = ["pdf": .string(to.path), "pages": .number(Double(made.pages))]
        if !made.failed.isEmpty { o["leftOut"] = DocScriptTools.failures(made.failed) }
        return ToolOutput(.object(o))
    }

    static func conditionalMode(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let named = try DocScriptTools.words(a, "source"), modes = named.compactMap(ConditionalMode.Mode.init(rawValue:))
        guard !named.isEmpty, named == ["all"] || modes.count == named.count else { throw AgentError.badArgument("“source” is \(ConditionalMode.Mode.allCases.map(\.rawValue).joined(separator: ", ")), or all.") }
        guard let target = try pick(a, "target", ConditionalMode.Mode.targets) else { throw AgentError.badArgument("Conditional Mode Change needs a target.") }
        let c = ConditionalMode(sources: named == ["all"] ? Set(ConditionalMode.Mode.allCases) : Set(modes), target: target), before = d.doc.canvas.modeLabel
        let changed: Bool
        do { changed = try c.run(on: &d.doc, renderer: DocumentRenderer(package: d.package)) } catch { throw AgentError.badArgument(error.localizedDescription) }
        if changed { try DocOperations.save(d) }
        return try DocOperations.result(d, ["changed": .bool(changed), "before": .string(before), "after": .string(d.doc.canvas.modeLabel)])
    }

    static func fitImage(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let f = FitImage(width: try a.optInt("width") ?? 0, height: try a.optInt("height") ?? 0, dontEnlarge: try a.bool("dont_enlarge"))
        if let p = f.problem { throw AgentError.badArgument(p) }
        let was = d.doc.canvas
        d.doc = f.run(on: d.doc)
        let changed = d.doc.canvas != was
        if changed { try DocOperations.save(d) }
        return try DocOperations.result(d, ["changed": .bool(changed)])
    }

    static func lensCorrection(_ a: Arguments) throws -> ToolOutput {
        var b = LensCorrectionBatch()
        if let t = try pick(a, "type", ImageProcessor.Kind.allCases) { b.type = t }
        if let q = try a.optInt("quality") { b.quality = q }
        if let p = try a.optString("profile") { b.profile = p.lowercased().hasSuffix(".lcp") ? Operations.path(p).path : p }
        b.geometric = try !a.bool("no_geometric"); b.chromatic = try !a.bool("no_chromatic"); b.vignette = try !a.bool("no_vignette"); b.autoScale = try !a.bool("no_auto_scale")
        if let e = try pick(a, "edge", LensCorrectionBatch.Edge.allCases) { b.edge = e }
        if let e = b.problem { throw AgentError.badArgument(e) }
        let library = try a.optString("profile_dir").map { LensProfileLibrary.at([Operations.path($0)]) } ?? .shared
        let made = try b.run(try DocScriptTools.sources(a), to: try DocScriptTools.folder(Operations.path(try a.string("out"))), library: library) { _ in !Task.isCancelled }
        let bad = made.filter { $0.error != nil }
        if bad.count == made.count, let f = bad.first { throw AgentError.badArgument("None of the \(made.count) could be corrected. \(f.source.lastPathComponent): \(f.error ?? "")") }
        var o: [String: JSON] = ["files": .array(made.compactMap { m in m.file.map { ["file": .string($0.path), "source": .string(m.source.path), "profile": .string(m.profile ?? "")] } })]
        if !bad.isEmpty { o["failed"] = DocScriptTools.failures(bad.map { SourceFailure(file: $0.source, why: $0.error ?? "") }) }
        return ToolOutput(.object(o))
    }
}
