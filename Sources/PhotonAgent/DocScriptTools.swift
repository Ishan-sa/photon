import Foundation
import PhotonCore

/// File ▸ Scripts: `doc image-processor`, `doc statistics` and `doc script` (Delete All Empty Layers,
/// Flatten All Layer Effects, Flatten All Masks).
enum DocScriptTools {
    static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON {
        var o = extra
        o["type"] = type
        o["description"] = .string(description)
        return .object(o)
    }
    static let files = prop(["array", "string"], "Photos (with their Photon edits), PSD or PSB files, .photon documents, or folders of them, in name order. None of them is changed.", ["items": ["type": "string"]])
    static let subfolders = prop("boolean", "Folders: their subfolders too.")

    static let scripts: [(String, LayerScript)] = [("delete-empty-layers", .deleteEmptyLayers), ("flatten-effects", .flattenEffects), ("flatten-masks", .flattenMasks)]

    static let all: [Tool] = [
        Tool(name: "photon_doc_image_processor", command: "doc image-processor",
             summary: "Photoshop's File ▸ Scripts ▸ Image Processor: every photo or document saved as a JPEG, a PSD and a TIFF, any or all of them, each kind in its own folder (JPEG, PSD, TIFF) beside the source or in out. Can fit each into a size, run an action first and write a copyright notice. A name that's taken gets a number.",
             properties: [
                "files": files, "subfolders": subfolders,
                "out": prop("string", "The folder the JPEG, PSD and TIFF folders go in (default: each source's own)."),
                "keep_folders": prop("boolean", "With out and subfolders: the same folders in out as the sources were in."),
                "types": prop(["array", "string"], "jpeg (default), psd and tiff.", ["items": ["type": "string", "enum": ["jpeg", "psd", "tiff"]]]),
                "quality": prop("integer", "JPEG: 0–12 (default 5, as Photoshop's)."),
                "srgb": prop("boolean", "JPEG: Convert Profile to sRGB (default: the document's own profile)."),
                "no_compatibility": prop("boolean", "PSD: Maximize Compatibility off. Smaller, but blank or wrong in programs that don't read layers (Finder and Preview too)."),
                "lzw": prop("boolean", "TIFF: LZW Compression."),
                "fit": prop("string", "Resize to Fit, every type: the picture inside WIDTHxHEIGHT pixels, its proportions kept (a smaller one is enlarged)."),
                "fit_jpeg": prop("string", "Resize to Fit for the JPEGs only."), "fit_psd": prop("string", "Resize to Fit for the PSDs only."), "fit_tiff": prop("string", "Resize to Fit for the TIFFs only."),
                "action": prop("string", "Run Action: its name or id (doc action lists them), before saving."),
                "copyright": prop("string", "Copyright Info written in each file (default: the photo's own)."),
                "no_icc": prop("boolean", "Include ICC Profile off."),
             ], required: ["files"], positionals: ["files"], aliases: ["photos": "files", "folder": "files", "type": "types", "format": "types"], run: imageProcessor),
        Tool(name: "photon_doc_statistics", command: "doc statistics",
             summary: "Photoshop's File ▸ Scripts ▸ Statistics: several shots of one scene as one smart object with a stack mode, in a new document. median takes passers-by out, mean smooths noise, maximum joins light trails. align moves, turns and bends handheld shots onto the middle one first. The photos stay photos inside; doc stack-mode changes the mode afterwards.",
             properties: [
                "doc": prop("string", "Where to save the document (.photon is added if missing). It mustn't exist."),
                "files": files, "subfolders": subfolders,
                "mode": prop("string", "Choose Stack Mode (default mean).", ["enum": .array(StackMode.allCases.map { .string($0.cliName) })]),
                "align": prop("boolean", "Attempt to Automatically Align Source Images."),
             ], required: ["doc", "files"], positionals: ["doc", "files"], aliases: ["photos": "files", "folder": "files", "stack_mode": "mode"], run: statistics),
        Tool(name: "photon_doc_script", command: "doc script",
             summary: "Photoshop's File ▸ Scripts for a document's layers, in groups and hidden ones too: delete-empty-layers (pixel layers with nothing on them, type without characters, groups with nothing left in them), flatten-effects (each layer's styles go into its pixels) or flatten-masks (layer and vector masks go into the pixels). Fully locked layers are left as they are.",
             properties: [
                "doc": DocTools.doc,
                "script": prop("string", "delete-empty-layers, flatten-effects or flatten-masks.", ["enum": .array(scripts.map { .string($0.0) })]),
             ], required: ["doc", "script"], positionals: ["doc", "script"], aliases: [:], run: script),
    ]

    // MARK: Files

    /// The sources named by `files`, folders opened up.
    static func sources(_ a: Arguments) throws -> [ContactSheet.Source] {
        let named = try a.strings("files").map(Operations.path)
        for u in named where !FileManager.default.fileExists(atPath: u.path) && VirtualCopy.parse(u) == nil { throw AgentError.notFound("No file at \(u.path).") }
        let found = SourceFiles.list(named, subfolders: try a.bool("subfolders"))
        guard !found.isEmpty else { throw AgentError.badArgument("There are no photos or documents there.") }
        return found.map { ContactSheet.Source($0) }
    }

    /// A folder for results: made when it isn't there, refused when a file or a document is.
    static func folder(_ u: URL) throws -> URL {
        var dir: ObjCBool = false
        if FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), !dir.boolValue || DocumentPackage.isDocument(u) { throw AgentError.badArgument("“out” is a folder; \(u.lastPathComponent) isn't one.") }
        return u
    }

    static func failures(_ f: [SourceFailure]) -> JSON { .array(f.map { ["file": .string($0.file.path), "why": .string($0.why)] }) }

    /// "1024x768", or one number both ways.
    static func size(_ a: Arguments, _ key: String) throws -> (Int, Int)? {
        guard let s = try a.optString(key) else { return nil }
        let p = s.lowercased().split(whereSeparator: { "x×,".contains($0) }).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard (1...2).contains(p.count), let w = p[0], let h = p.last ?? nil else { throw AgentError.badArgument("“\(key)” is WIDTHxHEIGHT in pixels, like 1024x1024.") }
        return (w, h)
    }

    // MARK: Running

    static func imageProcessor(_ a: Arguments) throws -> ToolOutput {
        var p = ImageProcessor()
        if a.has("types") {
            let named = try words(a, "types"), t = Set(named.map { ["jpg": "jpeg", "tif": "tiff"][$0] ?? $0 })
            guard t.isSubset(of: Set(ImageProcessor.Kind.allCases.map(\.rawValue))) else { throw AgentError.badArgument("“types” is jpeg, psd and tiff, any of them.") }
            p.jpeg = t.contains("jpeg"); p.psd = t.contains("psd"); p.tiff = t.contains("tiff")
        }
        if let q = try a.optInt("quality") { p.quality = q }
        p.convertToSRGB = try a.bool("srgb"); p.maximizeCompatibility = try !a.bool("no_compatibility"); p.lzw = try a.bool("lzw"); p.includeICC = try !a.bool("no_icc")
        p.copyright = try a.optString("copyright") ?? ""
        let every = try size(a, "fit")
        func fit(_ k: String) throws -> ImageProcessor.Fit { try (size(a, k) ?? every).map { .init(on: true, width: $0.0, height: $0.1) } ?? .init() }
        p.jpegFit = try fit("fit_jpeg"); p.psdFit = try fit("fit_psd"); p.tiffFit = try fit("fit_tiff")
        if let e = p.problem { throw AgentError.badArgument(e) }
        let action = try a.optString("action").map { n in
            guard let x = DocActionStore.find(n, in: DocActionStore.load()) else { throw AgentError.notFound("No action “\(n)” (doc action lists them).") }
            return x
        }
        let from = try sources(a), out = try a.optString("out").map { try folder(Operations.path($0)) }
        let named = try a.strings("files").map(Operations.path), keep = try a.bool("keep_folders")
        if keep, named.count != 1 || out == nil { throw AgentError.badArgument("keep_folders goes with out and one folder of files.") }
        let made = try p.run(from, to: .init(out, keeping: keep ? named[0] : nil), action: action) { _ in !Task.isCancelled }
        let bad = made.filter { $0.error != nil }
        if bad.count == made.count, let b = bad.first { throw AgentError.badArgument("None of the \(made.count) could be saved. \(b.source.lastPathComponent): \(b.error ?? "")") }
        var o: [String: JSON] = ["done": .number(Double(made.count - bad.count)), "files": .array(made.flatMap(\.files).map { .string($0.path) })]
        let notes = made.flatMap { m in m.notes.map { "\(m.source.lastPathComponent): \($0)" } }
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        if !bad.isEmpty { o["failed"] = failures(bad.map { SourceFailure(file: $0.source, why: $0.error ?? "") }) }
        return ToolOutput(.object(o))
    }

    static func statistics(_ a: Arguments) throws -> ToolOutput {
        let mode = try a.optString("mode").map(DocStackTools.mode) ?? .mean
        guard let mode else { throw AgentError.badArgument("Statistics needs a stack mode: \(StackMode.allCases.map(\.cliName).joined(separator: ", ")).") }
        var to = Operations.path(try a.string("doc"))
        if to.pathExtension.lowercased() != DocumentPackage.pathExtension { to.appendPathExtension(DocumentPackage.pathExtension) }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: to.path) else { throw AgentError.badArgument("\(to.path) already exists; choose another name.") }
        let from = try sources(a)
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        // made beside its place and moved there when it's whole
        let work = to.deletingLastPathComponent().appendingPathComponent(".statistics-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let package = DocumentPackage(directory: work.appendingPathComponent(to.lastPathComponent))
        let made: StackStatistics.Made
        do { made = try StackStatistics(mode, align: try a.bool("align")).run(from, into: package) { _ in !Task.isCancelled } } catch let e as DocExporter.Failure { throw AgentError.badArgument(e.localizedDescription) }
        try DocOperations.save(.init(package: package, doc: made.document))
        try fm.moveItem(at: package.directory, to: to)
        var o: [String: JSON] = ["doc": .string(to.path), "layer": .string(made.layer.uuidString), "stackMode": .string(mode.cliName), "layers": .number(Double(made.files.count)),
                                 "canvas": DocOperations.canvasJSON(made.document.canvas)]
        if try a.bool("align") { o["aligned"] = .array(made.aligned.map { .string($0) }) }
        if !made.failed.isEmpty { o["leftOut"] = failures(made.failed) }
        return ToolOutput(.object(o))
    }

    static func script(_ a: Arguments) throws -> ToolOutput {
        var d = try DocOperations.open(a)
        let s = try a.string("script").lowercased().replacingOccurrences(of: "_", with: "-")
        guard let script = scripts.first(where: { $0.0 == s })?.1 else { throw AgentError.badArgument("“script” is \(scripts.map(\.0).joined(separator: ", ")).") }
        guard !d.doc.canvas.isFlat else { throw AgentError.badArgument("\(script.label) isn't available in this mode: the document has no layers.") }
        let r = try script.run(on: &d.doc, renderer: DocumentRenderer(package: d.package))
        if !r.layers.isEmpty { try DocOperations.save(d) }
        var o: [String: JSON] = [script == .deleteEmptyLayers ? "deleted" : "flattened": .array(r.layers.map { .string($0) })]
        if !r.left.isEmpty { o["left"] = .array(r.left.map { .string($0) }) }
        return try DocOperations.result(d, o)
    }

    /// The words of a list, commas between them allowed.
    static func words(_ a: Arguments, _ key: String) throws -> [String] {
        try a.strings(key).flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
    }
}
