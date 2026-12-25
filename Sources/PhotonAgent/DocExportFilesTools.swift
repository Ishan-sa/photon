import Foundation
import PhotonCore

/// `doc export-files` (File ▸ Export ▸ Layers to Files, Paths to Illustrator, Color Lookup Tables, Zoomify,
/// File ▸ Generate ▸ Image Assets, File ▸ Package) and `doc video-frames` (File ▸ Import ▸ Video Frames to Layers).
enum DocExportFilesTools {
    private static func prop(_ type: JSON, _ description: String, _ extra: [String: JSON] = [:]) -> JSON { DocScriptTools.prop(type, description, extra) }
    static let modes = ["layers", "paths", "lookup", "zoomify", "assets", "package"]

    static let all: [Tool] = [
        Tool(name: "photon_doc_export_files", command: "doc export-files",
             summary: "Files made from a document, which doesn't change (Photoshop's File ▸ Export, Generate and Package). mode layers: each layer as its own file, prefix_0000_name, numbered from the top, groups gone into; adjustment layers have no picture and are left out. paths: the paths as an .ai file (a PDF, which is what .ai files are: Illustrator, Affinity, Inkscape and PDF readers open it), thin black strokes, a layer for each path. lookup: what the visible adjustment layers do to colours as LUTs (cube, 3dl, csp and an ICC device link) for video editors and other programs; masks, other layers and anything that goes by a pixel's neighbours are left out and named in notes; RGB at 8 or 16 bits. zoomify: tiles, ImageProperties.xml and a web page that shows a big picture without loading all of it. assets: layers and groups named like files (“logo.png”, “50% hero@0.5x.jpg8”, “200x100 a.png, icons/b.gif”) as those files in <document>-assets; a layer called “default 50% lo/ + 200% hi/@2x” adds sizes and folders for all; on keeps them up to date while Photon has the document open. package: a folder with a copy of the document, its linked files and a report.",
             properties: [
                "mode": prop("string", modes.joined(separator: ", ") + ".", ["enum": .array(modes.map { .string($0) })]),
                "doc": DocTools.doc,
                "out": prop("string", "The folder the files go in; paths: the .ai file. assets: default is <document>-assets beside the document."),
                "existing": ExportArguments.existingProp,
                "name": prop("string", "layers: the File Name Prefix; lookup, zoomify, package: the files' name (default the document's)."),
                "visible": prop("boolean", "layers: Visible Layers Only."),
                "trim": prop("boolean", "layers: Trim Layers: each file as big as what its layer shows."),
                "format": prop(["array", "string"], "layers: jpeg (default), png24, png8, tiff, psd, pdf, bmp or targa. lookup: cube, 3dl, csp and icc, any of them (default all).", ["items": ["type": "string"]]),
                "quality": prop("integer", "layers, zoomify: JPEG quality 0–12 (default 8)."),
                "no_transparency": prop("boolean", "layers: white where a layer is transparent."),
                "interlaced": prop("boolean", "layers: interlaced PNG."),
                "compression": prop("string", "layers: TIFF's none, lzw (default) or zip; PDF's jpeg (default) or zip.", ["enum": ["none", "lzw", "zip", "jpeg"]]),
                "no_compatibility": prop("boolean", "layers: PSD's Maximize Compatibility off."),
                "no_icc": prop("boolean", "layers: Include ICC Profile off."),
                "path": prop("string", "paths: work, all (default), bounds, or a saved path's name or #n."),
                "grid": prop("integer", "lookup: grid points a side, 2–256 (default 32; Photoshop's qualities are 16, 32, 64 and 256)."),
                "description": prop("string", "lookup: Description, the LUT's title (default the name)."),
                "copyright": prop("string", "lookup: Copyright."),
                "uppercase": prop("boolean", "lookup: Use File Extension Lower Case off."),
                "viewer": prop("string", "zoomify: the viewer's WIDTHxHEIGHT on the page (default 800x600)."),
                "background": prop("string", "zoomify: the page's colour, black (default), white or gray.", ["enum": ["black", "white", "gray"]]),
                "no_navigator": prop("boolean", "zoomify: without the small picture of the whole."),
                "on": prop("boolean", "assets: turns File ▸ Generate ▸ Image Assets on (or off, with false) in the document, which Photon then keeps up to date. off makes no files."),
             ], required: ["mode", "doc"], positionals: ["mode", "doc", "out"], aliases: ["prefix": "name", "folder": "out", "formats": "format"], run: export),
        Tool(name: "photon_doc_video_frames", command: "doc video-frames",
             summary: "Photoshop's File ▸ Import ▸ Video Frames to Layers: a new document with a pixel layer for each frame of a clip (Layer 1, the first frame, at the bottom) and a frame animation that plays them at the clip's speed, ready for doc timeline and a GIF. The whole clip or start to end; every takes one frame in so many. Up to \(VideoFramesToLayers.maxLayers) layers, and an animation up to \(VideoFramesToLayers.maxAnimation) frames. The clip isn't changed.",
             properties: [
                "doc": prop("string", "Where to save the new document (.photon is added if missing)."),
                "video": prop("string", "The clip."),
                "start": prop("number", "Selected Range Only: from, seconds."), "end": prop("number", "Selected Range Only: to, seconds."),
                "every": prop("integer", "Limit To Every N Frames (default 1)."),
                "no_animation": prop("boolean", "Make Frame Animation off."),
                "replace": prop("boolean", "Start over if the document exists (the old one goes to the Trash)."),
             ], required: ["doc", "video"], positionals: ["doc", "video"], aliases: ["clip": "video"], run: videoFrames),
    ]

    static func export(_ a: Arguments) throws -> ToolOutput {
        let mode = try a.string("mode").lowercased()
        guard modes.contains(mode) else { throw AgentError.badArgument("mode is \(modes.joined(separator: ", ")), not “\(mode)”.") }
        var d = try DocOperations.open(a)
        let renderer = DocumentRenderer(package: d.package), name = try a.optString("name") ?? d.url.deletingPathExtension().lastPathComponent
        func files(_ u: [URL], _ notes: [String] = [], _ more: [String: JSON] = [:]) -> ToolOutput {
            var o = more
            o["doc"] = .string(d.url.path); o["files"] = .array(u.map { .string($0.path) })
            if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
            return ToolOutput(.object(o))
        }
        func out() throws -> URL { try DocScriptTools.folder(Operations.path(try a.string("out"))) }
        /// Flat files, one after another in their place.
        func deliver(_ make: (URL) throws -> (files: [URL], notes: [String])) throws -> ToolOutput {
            let to = try out(), how = try ExportArguments.existing(a)
            var notes: [String] = []
            let sent = try ExportArguments.deliver(how, to: to, madeFrom: d.doc.sourceFiles) { let m = try make($0); notes = m.notes; return m.files }
            return files(sent.files.compactMap { $0 }, notes, sent.skipped.isEmpty ? [:] : ["skipped": .array(sent.skipped.map { .string($0.path) })])
        }
        do {
            switch mode {
            case "layers":
                var x = LayersToFiles()
                x.prefix = try a.optString("name") ?? ""; x.visibleOnly = try a.bool("visible"); x.trim = try a.bool("trim")
                let f = try a.has("format") ? DocScriptTools.words(a, "format") : ["jpeg"]
                guard f.count == 1, let kind = LayerFileOptions.Kind.parse(f[0]) else { throw AgentError.badArgument("format is one of jpeg, png24, png8, tiff, psd, pdf, bmp and targa.") }
                x.file.kind = kind
                if let q = try a.optInt("quality") { x.file.quality = q }
                x.file.transparency = try !a.bool("no_transparency"); x.file.interlaced = try a.bool("interlaced"); x.file.includeICC = try !a.bool("no_icc"); x.file.maximizeCompatibility = try !a.bool("no_compatibility")
                if let c = try a.optString("compression")?.lowercased() {
                    switch (kind, c) {
                    case (.pdf, "jpeg"), (.pdf, "zip"): x.file.pdfJPEG = c == "jpeg"
                    case (.tiff, "none"), (.tiff, "lzw"), (.tiff, "zip"): x.file.compression = .init(rawValue: c)!
                    default: throw AgentError.badArgument("compression is for tiff (none, lzw, zip) and pdf (jpeg, zip).")
                    }
                }
                return try deliver { let m = try x.run(d.doc, renderer: renderer, to: $0) { _ in !Task.isCancelled }; return (m.files, m.notes) }
            case "paths":
                var to = Operations.path(try a.string("out"))
                if to.pathExtension.lowercased() != "ai" { to.appendPathExtension("ai") }
                let choice: PathsToIllustrator.Choice, p = try a.optString("path") ?? "all"
                switch p.lowercased() {
                case "work", "work path": choice = .workPath
                case "all": choice = .all
                case "bounds", "document bounds": choice = .bounds
                default:
                    guard let i = p.hasPrefix("#") ? Int(p.dropFirst()).map({ $0 - 1 }) : d.doc.paths.firstIndex(where: { $0.name == p }), d.doc.paths.indices.contains(i) else {
                        throw AgentError.notFound("No path “\(p)”. " + (d.doc.paths.isEmpty ? "The document has no saved paths." : "It has: \(d.doc.paths.map(\.name).joined(separator: ", ")), and work, all and bounds."))
                    }
                    choice = .saved(d.doc.paths[i].id)
                }
                guard let place = ExportArguments.place(to, try ExportArguments.existing(a)) else { return files([], [], ["skipped": [.string(to.path)]]) }
                let x = PathsToIllustrator(choice)
                try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                try x.write(d.doc, to: place)
                return files([place], [], ["paths": .array(x.paths(d.doc).map { .string($0.name) })])
            case "lookup":
                guard d.doc.canvas.isRGB else { throw AgentError.badArgument(NeedsColor("Color Lookup Tables", in: d.doc.canvas.colorSpace).localizedDescription) }
                var x = ColorLUTExport()
                if a.has("format") {
                    let f = try DocScriptTools.words(a, "format"), k = f.compactMap(ColorLUTExport.Format.init(rawValue:))
                    guard k.count == f.count else { throw AgentError.badArgument("format is cube, 3dl, csp and icc, any of them.") }
                    x.formats = Set(k)
                }
                if let g = try a.optInt("grid") { x.gridPoints = g }
                x.description = try a.optString("description") ?? ""; x.copyright = try a.optString("copyright") ?? ""; x.lowercaseExtension = try !a.bool("uppercase")
                return try deliver { let m = try x.run(d.doc, renderer: renderer, to: $0, name: name) { _ in !Task.isCancelled }; return (m.files, m.notes + [m.picturesNote].compactMap { $0 }) }
            case "zoomify":
                var x = ZoomifyExport()
                if let q = try a.optInt("quality") { x.quality = q }
                if let (w, h) = try DocScriptTools.size(a, "viewer") { x.width = w; x.height = h }
                if let b = try a.optString("background") {
                    guard let k = ZoomifyExport.Background(rawValue: b.lowercased() == "grey" ? "gray" : b.lowercased()) else { throw AgentError.badArgument("background is black, white or gray.") }
                    x.background = k
                }
                x.navigator = try !a.bool("no_navigator")
                let m = try x.run(d.doc, renderer: renderer, to: try out(), name: name) { _, _ in !Task.isCancelled }
                return files([m.page, m.folder], [], ["tiles": .number(Double(m.tiles)), "levels": .array(m.levels.map { .string("\(Int($0.width))x\(Int($0.height))") })])
            case "assets":
                if a.has("on") {
                    let on = try a.bool("on")
                    if (d.doc.imageAssets == true) != on { d.doc.imageAssets = on ? true : nil; try DocOperations.save(d) }
                    if !on { return files([], [], ["on": false]) }
                }
                let folder = try a.has("out") ? out() : ImageAssets.folder(for: d.url)
                let m = try ImageAssets.update(d.doc, renderer: renderer, folder: folder) { !Task.isCancelled }
                if m.state.files.isEmpty, m.wrong.isEmpty { throw AgentError.badArgument("No layer is named like a file, such as “logo.png” or “50% hero.jpg8”.") }
                return files(m.state.files.map { folder.appendingPathComponent($0) }, m.wrong.map(\.text), ["on": .bool(d.doc.imageAssets == true)])
            default:
                let m = try DocumentPackaging.run(d.doc, package: d.package, name: name, to: try out()) { _ in !Task.isCancelled }
                var more: [String: JSON] = ["folder": .string(m.folder.path)]
                if !m.missing.isEmpty { more["missing"] = .array(m.missing.map { .string($0) }) }
                if !m.missingFonts.isEmpty { more["missingFonts"] = .array(m.missingFonts.map { .string($0) }) }
                return files([m.document, m.report] + m.linked, [], more)
            }
        } catch let e as DocExporter.Failure { throw AgentError.badArgument(e.localizedDescription) }
    }

    static func videoFrames(_ a: Arguments) throws -> ToolOutput {
        let fm = FileManager.default, clip = Operations.path(try a.string("video"))
        guard fm.fileExists(atPath: clip.path) else { throw AgentError.notFound("No file at \(clip.path).") }
        guard PhotoScanner.isVideo(clip) else { throw AgentError.badArgument("\(clip.lastPathComponent) isn't a video.") }
        var x = VideoFramesToLayers()
        x.start = try a.optDouble("start"); x.end = try a.optDouble("end"); x.makeAnimation = try !a.bool("no_animation")
        if let n = try a.optInt("every") { x.every = n }
        var out = Operations.path(try a.string("doc"))
        if out.pathExtension.lowercased() != DocumentPackage.pathExtension { out.appendPathExtension(DocumentPackage.pathExtension) }
        let taken = fm.fileExists(atPath: out.path)
        if taken, try !a.bool("replace") { throw AgentError.badArgument("\(out.path) already exists; pass replace to start it over (the old one goes to the Trash).") }
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        // made beside its place and moved there when it's whole
        let hidden = out.deletingLastPathComponent().appendingPathComponent(".video-frames-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: hidden) }
        let m: VideoFramesToLayers.Made
        do { m = try x.run(clip, package: { DocumentPackage(directory: hidden.appendingPathComponent(out.lastPathComponent)) }) { _ in !Task.isCancelled } } catch let e as VideoError { throw AgentError.badArgument(e.localizedDescription) }
        try DocOperations.save(.init(package: m.package, doc: m.document))
        if taken { try fm.trashItem(at: out, resultingItemURL: nil) }
        try fm.moveItem(at: m.package.directory, to: out)
        var o: [String: JSON] = ["doc": .string(out.path), "canvas": DocOperations.canvasJSON(m.document.canvas), "layers": .number(Double(m.layers.count)),
                                 "from": .number(m.times.first ?? 0), "to": .number(m.times.last ?? 0)]
        if let f = m.document.animation { o["frames"] = .number(Double(f.frames.count)); o["duration"] = .number((f.duration * 100).rounded() / 100) }
        if !m.notes.isEmpty { o["notes"] = .array(m.notes.map { .string($0) }) }
        return ToolOutput(.object(o))
    }
}
