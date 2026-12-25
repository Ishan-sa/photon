import CoreGraphics
import CoreImage
import Foundation

/// File ▸ Automate ▸ Batch: plays an action on many files. Photos are opened as documents (their
/// Photon edits included), `.photon` documents as they are; then the action runs and the result is
/// exported and/or saved.
public enum DocActionBatch {
    public struct Options: Codable, Equatable, Sendable {
        /// Exports go here (the action's Export steps, or one flattened export per file when it
        /// has none). nil = Export steps write next to each document, and nothing else is exported.
        public var folder: URL?
        /// The per-file export when the action has no Export step (and `folder` is set).
        public var format: ExportOptions.Format = .jpeg
        public var quality = 90
        public var longEdge: Int?
        /// Keep photos as documents: each becomes a `.photon` document in `folder` (or beside the
        /// photo without one).
        public var saveDocuments = false
        /// `.photon` inputs are saved in place (Photoshop's Save and Close).
        public var saveInputDocuments = true
        /// Include All Subfolders.
        public var subfolders = false
        /// File Naming (`BatchNaming`), with the first file's serial number.
        public var naming = BatchNaming.standard
        public var serial = 1
        /// Stop for Errors; or go on, and Log Errors to File.
        public var stopsForErrors = false
        public var errorLog: URL?

        private enum CodingKeys: String, CodingKey { case folder, format, quality, longEdge, saveDocuments, saveInputDocuments, subfolders, naming, serial, stopsForErrors, errorLog }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            folder = try c.decodeIfPresent(URL.self, forKey: .folder)
            format = try c.decodeIfPresent(ExportOptions.Format.self, forKey: .format) ?? .jpeg
            quality = try c.decodeIfPresent(Int.self, forKey: .quality) ?? 90
            longEdge = try c.decodeIfPresent(Int.self, forKey: .longEdge)
            saveDocuments = try c.decodeIfPresent(Bool.self, forKey: .saveDocuments) ?? false
            saveInputDocuments = try c.decodeIfPresent(Bool.self, forKey: .saveInputDocuments) ?? true
            subfolders = try c.decodeIfPresent(Bool.self, forKey: .subfolders) ?? false
            naming = try c.decodeIfPresent([String].self, forKey: .naming) ?? BatchNaming.standard
            serial = try c.decodeIfPresent(Int.self, forKey: .serial) ?? 1
            stopsForErrors = try c.decodeIfPresent(Bool.self, forKey: .stopsForErrors) ?? false
            errorLog = try c.decodeIfPresent(URL.self, forKey: .errorLog)
        }

        public init(folder: URL? = nil, format: ExportOptions.Format = .jpeg, quality: Int = 90, longEdge: Int? = nil,
                    saveDocuments: Bool = false, saveInputDocuments: Bool = true) {
            self.folder = folder; self.format = format; self.quality = quality; self.longEdge = longEdge
            self.saveDocuments = saveDocuments; self.saveInputDocuments = saveInputDocuments
        }
    }

    public struct Result: Sendable {
        public var input: URL
        /// Exported files.
        public var outputs: [URL] = []
        /// The saved document, if one was kept.
        public var document: URL?
        public var notes: [String] = []
        public var error: String?
    }

    /// The photos and documents in `urls`, folders listed one level deep (or all the way with `subfolders`), in name order.
    public static func inputs(_ urls: [URL], subfolders: Bool = false) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for u in urls {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if dir.boolValue && !DocumentPackage.isDocument(u) {
                let items = ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                    .filter { DocumentPackage.isDocument($0) || DocumentFactory.isPhoto($0) || FloatFiles.opens($0) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                out += items
                if subfolders {
                    let inner = ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: [.skipsHiddenFiles])) ?? []).filter {
                        let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                        return v?.isDirectory == true && v?.isPackage != true && !DocumentPackage.isDocument($0)
                    }
                    out += inputs(inner.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }, subfolders: true)
                }
            } else if DocumentPackage.isDocument(u) || DocumentFactory.isPhoto(u) || FloatFiles.opens(u) {
                out.append(u)
            }
        }
        return out
    }

    public static func run(_ action: DocAction, inputs: [URL], options: Options,
                           progress: (Int, Int) -> Void = { _, _ in }) -> [Result] {
        var results: [Result] = []
        for (i, url) in inputs.enumerated() {
            progress(i, inputs.count)
            results.append(runOne(action, url, options, name: BatchNaming.name(options.naming, document: url.deletingPathExtension().lastPathComponent, serial: options.serial + i)))
            if options.stopsForErrors, results.last?.error != nil { break }
        }
        progress(inputs.count, inputs.count)
        if let log = options.errorLog, let e = write(results.filter { $0.error != nil }, of: action, to: log), !results.isEmpty {
            results[results.count - 1].notes.append("The errors couldn't be logged: \(e)")
        }
        return results
    }

    /// Adds the errors to a log file; nothing is written when there are none. Returns what went wrong with that.
    private static func write(_ failed: [Result], of action: DocAction, to log: URL) -> String? {
        guard !failed.isEmpty else { return nil }
        let text = "\(Date().formatted(date: .abbreviated, time: .standard)), “\(action.name)”\n" + failed.map { "\($0.input.path): \($0.error ?? "")\n" }.joined() + "\n"
        do {
            if let h = try? FileHandle(forWritingTo: log) {
                defer { try? h.close() }
                try h.seekToEnd()
                try h.write(contentsOf: Data(text.utf8))
            } else { try Data(text.utf8).write(to: log) }
            return nil
        } catch { return error.localizedDescription }
    }

    static func runOne(_ action: DocAction, _ url: URL, _ o: Options, name: String? = nil) -> Result {
        var r = Result(input: url)
        let fm = FileManager.default
        let base = name ?? url.deletingPathExtension().lastPathComponent
        do {
            let isDoc = DocumentPackage.isDocument(url)
            var package: DocumentPackage
            var scratch: URL?
            if isDoc {
                package = DocumentPackage(directory: url)
            } else {
                // a photo: a working package (kept when documents are saved)
                let dir: URL
                if o.saveDocuments {
                    dir = o.folder.map { DocActionPlayer.uniqueURL($0.appendingPathComponent("\(base).\(DocumentPackage.pathExtension)")) }
                        ?? DocumentFactory.documentURL(besides: url)
                } else {
                    dir = fm.temporaryDirectory.appendingPathComponent("photon-batch-\(UUID().uuidString).\(DocumentPackage.pathExtension)")
                    scratch = dir
                }
                package = DocumentPackage(directory: dir)
                try package.ensureFolders()
            }
            defer { if let scratch { try? fm.removeItem(at: scratch) } }
            let doc: PhotonDocument
            if isDoc {
                doc = try package.read()
            } else {
                let settings = try Sidecar.load(for: url)
                doc = try DocumentFactory.fromFile(url, settings: settings ?? EditSettings(), into: package)
            }
            var ctx = DocActionContext(doc: doc, package: package, exportFolder: o.folder, exportName: base)
            if !isDoc && o.folder == nil && !o.saveDocuments {
                ctx.exportFolder = url.deletingLastPathComponent()              // Export steps: beside the photo
            }
            try DocActionPlayer.play(action, &ctx)
            r.outputs = ctx.exported
            r.notes = ctx.notes
            let hasExport = action.steps.contains { s in if case .export = s.command { return s.enabled }; return false }
            if !hasExport, let folder = o.folder, let renderer = ctx.renderer {
                let out = DocActionPlayer.uniqueURL(folder.appendingPathComponent("\(base).\(o.format.fileExtension)"))
                try DocActionPlayer.export(ctx.doc, renderer: renderer, format: o.format, quality: o.quality, longEdge: o.longEdge, to: out)
                r.outputs.append(out)
            }
            if isDoc ? o.saveInputDocuments : o.saveDocuments {
                try package.write(ctx.doc, preview: preview(ctx.doc, renderer: ctx.renderer))
                // (a document given to the batch keeps its loose files: it may be open in the app, whose
                // undo history or unsaved layers use them; closing it there tidies up)
                if !isDoc { package.collectGarbage(keeping: ctx.doc) }
                r.document = package.directory
            }
        } catch {
            r.error = error.localizedDescription
        }
        return r
    }

    /// A small preview.jpg for a saved package.
    static func preview(_ doc: PhotonDocument, renderer: DocumentRenderer?) -> CGImage? {
        guard let renderer else { return nil }
        let long = CGFloat(max(doc.canvas.width, doc.canvas.height))
        let scale = min(1, 1024 / max(long, 1))
        let extent = CGRect(x: 0, y: 0, width: (CGFloat(doc.canvas.width) * scale).rounded(), height: (CGFloat(doc.canvas.height) * scale).rounded())
        let img = renderer.picture(doc, scale: scale).cropped(to: extent).composited(over: CIImage(color: .white).cropped(to: extent))
        return renderer.cgImage(img, colorSpace: doc.canvas.lookSpace)
    }
}
