import AppKit
import PhotonCore
import SwiftUI
import UniformTypeIdentifiers

// Owner: files agent. New / Open / Save / Save As / Close / recovery / outside-change reload,
// Edit in Photoshop Mode, Place Embedded / drag / paste, Export As / Quick Export.
// The sheets live in Files/NewDocumentSheet.swift and Files/DocExportSheet.swift; recovery,
// autosave and the file watch in Files/DocumentFileState.swift; the filmstrip's documents in
// Files/FolderDocuments.swift; harness flags in Files/FilesHarness.swift.

extension DocumentSession {
    private var files: DocumentFileState { .shared }

    // MARK: New / Open

    func newDocument(width: Int, height: Int, ppi: Double, background: DocumentBackground, color: RGB, colorSpace: DocColorSpace,
                     bitDepth: Int = 8, name: String? = nil, artboards: Bool = false) {
        do {
            let package = try DocumentPackage.newUntitled()
            files.noteCreatedUntitled(package)
            let doc = artboards      // File ▸ New's Artboards checkbox (ArtboardDocument.swift)
                ? DocumentFactory.blankArtboard(width: width, height: height, ppi: ppi, background: background, color: color, colorSpace: colorSpace,
                                                bitDepth: bitDepth)
                : DocumentFactory.blank(width: width, height: height, ppi: ppi, background: background, color: color, colorSpace: colorSpace,
                                        bitDepth: bitDepth)
            let m = DocumentModel(document: doc, package: package, fileURL: nil)
            let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            m.untitledName = trimmed.isEmpty ? files.nextUntitledName() : trimmed
            adopt(m)
        } catch {
            alert = "Can't make a new document: \(error.localizedDescription)"
        }
    }

    /// ⌘O in Photoshop mode: documents open; photos become documents beside them.
    func presentOpenPanel() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true            // `.photon` is a folder until the bundle registers it
        p.allowsMultipleSelection = true
        p.treatsFilePackagesAsDirectories = false
        p.allowedContentTypes = [DocumentPackage.contentType, Self.psdType, .image, .rawImage]
        p.prompt = "Open"
        p.message = "Choose a Photon document, a Photoshop file, or a photo to make a document from"
        if let dir = library?.folder { p.directoryURL = dir }
        guard p.runModal() == .OK else { return }
        for url in p.urls { open(url) }
    }

    /// Opens a `.photon` document (or focuses it if it's already open). A photo opens the way
    /// Edit in Photoshop does: a new document saved beside it (⌘S never writes over a photo).
    func open(_ url: URL) {
        let url = url.standardizedFileURL
        if url.pathExtension.lowercased() == DocumentPackage.pathExtension {
            if let open = documents.first(where: { SafeFiles.same($0.package.directory, url) }) {
                activate(open)
                showPhotoshopMode()
                return
            }
            do {
                let package = try DocumentPackage.open(url)
                let doc = try package.read()
                let m = DocumentModel(document: doc, package: package, fileURL: package.isUntitled ? nil : url)
                adopt(m)
                files.noteRecent(url)
                if package.isPartlyRead {
                    alert = "“\(m.title)” holds things this version of Photon can't read, so they're not shown. If you save it, a copy of the document as it was is kept inside it (document.json.bak)."
                }
            } catch {
                alert = error.localizedDescription
            }
        } else if Self.isPSD(url) {
            openPSD(url)                         // PSD agent: Photoshop files become documents beside them
        } else if DocumentFactory.isPhoto(url) {
            do { makeDocument(fromPhoto: url, settings: try Sidecar.load(for: url) ?? EditSettings()) } catch {
                alert = error.localizedDescription          // its edits can't be read: not opened as if it had none
            }
        } else {
            alert = "Photon can't open “\(url.lastPathComponent)” in Compose. Choose a Photon document or a photo."
        }
    }

    /// Files handed over by Finder (Open With, the Dock icon): `.photon` documents open here, and
    /// in Photoshop mode so do photos (as new documents). Returns what's left for the library.
    func takeOpened(_ urls: [URL]) -> [URL] {
        let photoshop = WorkspaceController.shared.mode == .photoshop
        var rest: [URL] = []
        for u in urls {
            if u.pathExtension.lowercased() == DocumentPackage.pathExtension || Self.isPSD(u) || (photoshop && DocumentFactory.isPhoto(u)) {
                open(u)
            } else {
                rest.append(u)
            }
        }
        return rest
    }

    /// ⌘E in Lightroom mode on the current photo: a document beside it whose locked Background is
    /// the photo with its current settings; switches to Photoshop mode with it open.
    func editInPhotoshop(from library: LibraryModel) {
        self.library = library
        guard let item = library.current else { alert = "Choose a photo first."; return }
        library.flushSaves()
        makeDocument(fromPhoto: item.master, settings: library.edit)
    }

    /// Makes the document for a photo, saved beside it (`<photo>.photon`, or `-2`…). If the photo's
    /// folder can't be written to, the document stays untitled and asks where to go on ⌘S.
    @discardableResult
    func makeDocument(fromPhoto photo: URL, settings: EditSettings) -> DocumentModel? {
        let fm = FileManager.default
        if let target = try? DocumentFactory.makeDocumentFolder(besides: photo) { do {
            let package = DocumentPackage(directory: target)
            let doc = try DocumentFactory.fromPhoto(photo, settings: settings, into: package, editing: .current)
            let m = DocumentModel(document: doc, package: package, fileURL: target)
            // the preview (the whole photo developed and shrunk: over a second for 100 MP) is
            // made off the main thread and added to the package when it's ready
            try package.write(doc, preview: nil)
            adopt(m)
            files.noteWritten(m)
            files.noteRecent(target)
            FolderDocuments.shared.refresh()
            writePreviewLater(m)
            return m
        } catch {
            try? fm.removeItem(at: target)          // our half-made package
        } }
        do {
            let package = try DocumentPackage.newUntitled()
            files.noteCreatedUntitled(package)
            let doc = try DocumentFactory.fromPhoto(photo, settings: settings, into: package, editing: .current)
            let m = DocumentModel(document: doc, package: package, fileURL: nil)
            m.untitledName = photo.deletingPathExtension().lastPathComponent
            m.markDirty()
            adopt(m)
            return m
        } catch {
            alert = error.localizedDescription
            return nil
        }
    }

    /// Adds an opened/created document as the active tab, in Photoshop mode.
    private func adopt(_ m: DocumentModel) {
        add(m)
        files.didOpen(m, session: self)
        showPhotoshopMode()
    }

    func showPhotoshopMode() {
        if WorkspaceController.shared.mode != .photoshop { WorkspaceController.shared.switchMode(.photoshop) }
    }

    // MARK: Save

    /// ⌘S. Untitled documents ask where to go (Save As). Only ever writes the `.photon` package.
    @discardableResult func save(_ doc: DocumentModel) -> Bool {
        guard let url = doc.fileURL, !doc.package.isUntitled else { return saveAs(doc) }
        files.checkOutsideChanges()          // photon-cli may have just saved it: ask before saving over that
        do {
            try doc.package.write(doc.document, preview: nil)
            refreshPreview(doc)
            doc.didSave(to: doc.package, url: url)
            files.noteWritten(doc)
            files.noteRecent(url)
            FolderDocuments.shared.refresh()
            return true
        } catch {
            alert = "Couldn't save “\(doc.title)”: \(error.localizedDescription)"
            return false
        }
    }

    /// ⇧⌘S: asks for a name and place, then copies the package there.
    @discardableResult func saveAs(_ doc: DocumentModel) -> Bool {
        let p = NSSavePanel()
        p.allowedContentTypes = [DocumentPackage.contentType]
        p.allowsOtherFileTypes = false
        p.canCreateDirectories = true
        p.isExtensionHidden = false
        p.nameFieldStringValue = doc.title + "." + DocumentPackage.pathExtension
        p.directoryURL = defaultDirectory(for: doc)
        guard p.runModal() == .OK, let url = p.url else { return false }
        return saveAs(doc, to: url)
    }

    /// Save As without a panel (the harness and agents). `url` gets the `.photon` extension.
    @discardableResult func saveAs(_ doc: DocumentModel, to url: URL) -> Bool {
        var url = url.standardizedFileURL
        if url.pathExtension.lowercased() != DocumentPackage.pathExtension { url = url.appendingPathExtension(DocumentPackage.pathExtension) }
        if let other = documents.first(where: { $0 !== doc && SafeFiles.same($0.package.directory, url) }) {
            alert = "“\(other.title)” is open there. Close it first, or choose another name."
            return false
        }
        let old = doc.package
        do {
            let package = try old.saveAs(to: url, doc.document, preview: nil, history: doc.historyStates)
            refreshPreview(doc, package: package)
            if old.isUntitled, !SafeFiles.same(old.directory, url) {
                try? FileManager.default.removeItem(at: old.directory)
            }
            doc.didSave(to: package, url: url)
            moveOpenContents(from: old, to: package)
            files.noteWritten(doc)
            files.noteRecent(url)
            files.watch(self)
            FolderDocuments.shared.refresh()
            return true
        } catch {
            alert = "Couldn't save “\(url.lastPathComponent)”: \(error.localizedDescription)"
            return false
        }
    }

    /// Smart objects of a document just saved elsewhere whose contents are open in tabs: they belong
    /// to the new package now (an untitled document's old one is gone).
    private func moveOpenContents(from old: DocumentPackage, to new: DocumentPackage) {
        let was = old.directory.standardizedFileURL.path + "/"
        for d in documents {
            let path = d.package.directory.standardizedFileURL.path
            guard path.hasPrefix(was) else { continue }
            let here = new.directory.appendingPathComponent(String(path.dropFirst(was.count)), isDirectory: true)
            if FileManager.default.fileExists(atPath: here.path) { d.moved(to: DocumentPackage(directory: here)) }
        }
    }

    /// Where Save As / exports start: the saved document's folder, else its photo's.
    func defaultDirectory(for doc: DocumentModel) -> URL? {
        if let u = doc.fileURL { return u.deletingLastPathComponent() }
        if let s = doc.document.source { return URL(fileURLWithPath: s).deletingLastPathComponent() }
        return library?.folder
    }

    /// The flattened preview stored in the package (filmstrip, Quick Look): at most 1600 px,
    /// on white where the canvas is transparent.
    func previewImage(_ doc: DocumentModel) -> CGImage? {
        Self.previewImage(doc.document, renderer: doc.renderer)
    }

    nonisolated static func previewImage(_ d: PhotonDocument, renderer: DocumentRenderer) -> CGImage? {
        let c = d.canvas
        let scale = min(1, 1600 / CGFloat(max(c.width, c.height)))
        let img = renderer.render(d, scale: scale)
        let white = CIImage(color: .white).cropped(to: img.extent)
        return renderer.cgImage(img.composited(over: white), colorSpace: c.colorSpace)
    }

    /// Renders the package's preview off the main thread and writes it in, unless a save
    /// meanwhile made its own, newer one.
    private func writePreviewLater(_ m: DocumentModel) {
        let d = m.document, renderer = m.renderer
        PackagePreviews.shared.fillIn(m.package, render: { DocumentSession.previewImage(d, renderer: renderer) },
                                      written: { DispatchQueue.main.async { FolderDocuments.shared.refresh() } })
    }

    /// After a save: the package's old preview goes at once and the saved state's is rendered
    /// off the main thread (a second for a big layered document); quitting waits for it
    /// (`PackagePreviews.waitForPending`), so the preview on disk is never an older state's.
    private func refreshPreview(_ m: DocumentModel, package: DocumentPackage? = nil) {
        // from the package it's written into (Save As removes an untitled document's old one)
        let d = m.document, renderer = package.map { DocumentRenderer(package: $0) } ?? m.renderer
        PackagePreviews.shared.refresh(package ?? m.package, render: { DocumentSession.previewImage(d, renderer: renderer) },
                                       written: { DispatchQueue.main.async { FolderDocuments.shared.refresh() } })
    }

    // MARK: Close

    /// Asks to save unsaved changes; false if the user cancelled.
    @discardableResult func close(_ doc: DocumentModel) -> Bool {
        if doc.isDirty {
            activate(doc)
            let a = NSAlert()
            a.messageText = "Save changes to the document “\(doc.title)” before closing?"
            a.informativeText = "Your changes will be lost if you don't save them."
            a.addButton(withTitle: "Save")
            a.addButton(withTitle: "Cancel")
            let dont = a.addButton(withTitle: "Don't Save")
            dont.keyEquivalent = "d"
            dont.keyEquivalentModifierMask = .command
            switch a.runModal() {
            case .alertFirstButtonReturn: if !save(doc) { return false }
            case .alertSecondButtonReturn: return false
            default: break
            }
        }
        discard(doc)
        return true
    }

    /// Before quitting: asks for each unsaved document; false cancels the quit.
    func closeAllForQuit() -> Bool {
        for d in documents where d.isDirty {
            guard close(d) else { return false }
        }
        for d in documents { discard(d) }
        return true
    }

    /// Takes a document out of the tabs without asking: an untitled working package is deleted,
    /// a saved one drops assets its saved state doesn't use.
    private func discard(_ doc: DocumentModel) {
        files.didClose(doc, session: self)
        let p = doc.package
        if p.isUntitled {
            try? FileManager.default.removeItem(at: p.directory)
        } else if let saved = try? p.read() {
            p.collectGarbage(keeping: saved, newerThan: 600)       // photon-cli may be adding a layer to it right now
        }
        remove(doc)
        files.watch(self)
        // Menus SwiftUI built while the document was active can keep the model alive until they're
        // built again; its renders (gigabytes for a 100 MP document) go now, not then.
        doc.renderer.invalidate()
        MemoryRelief.soon()
    }

    // MARK: Place / paste

    /// File ▸ Place Embedded…
    func placeEmbedded(into doc: DocumentModel) {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .rawImage]
        p.prompt = "Place"
        p.message = "Choose images to place as layers"
        p.directoryURL = defaultDirectory(for: doc)
        guard p.runModal() == .OK else { return }
        place(p.urls, into: doc, at: nil)
    }

    /// Each file becomes an image layer above the active layer (fitted inside the canvas, centred,
    /// or centred on `point` in canvas px); the last one is selected and starts in Free Transform.
    /// Filmstrip drags pass photo ids: a virtual copy places its master with the copy's settings.
    func place(_ files: [URL], into doc: DocumentModel, at point: CGPoint?) {
        for f in files where Self.isPSD(f) { openPSD(f) }   // a dropped .psd opens as its own document
        let files = files.filter { !Self.isPSD($0) }
        guard !files.isEmpty else { return }
        var layers: [DocLayer] = []
        var failed: [String] = []
        for f in files {
            do {
                // a photo (or a filmstrip virtual copy) comes with its Photon edits, if it has any
                let settings = try Sidecar.load(for: f)
                var l = try DocumentFactory.imageLayer(for: VirtualCopy.master(of: f), canvas: doc.document.canvas, into: doc.package,
                                                       settings: settings)
                if let point { l.content.transform?.x = Double(point.x); l.content.transform?.y = Double(point.y) }
                layers.append(l)
            } catch {
                failed.append(f.lastPathComponent)
            }
        }
        if !failed.isEmpty { alert = "Couldn't place \(failed.joined(separator: ", "))." }
        insertPlaced(layers, into: doc, label: "Place Embedded")
    }

    /// ⌘V with an image on the pasteboard: image files are placed; a bitmap becomes an embedded
    /// PNG image layer at the centre (Photoshop's "Layer 1").
    func paste(into doc: DocumentModel) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let photos = urls.filter(DocumentFactory.isPhoto)
            if !photos.isEmpty { place(photos, into: doc, at: nil); return }
        }
        guard let cg = Self.pasteboardImage(pb) else { NSSound.beep(); return }
        do {
            let l = try DocumentFactory.imageLayer(for: cg, name: doc.document.nextLayerName(), canvas: doc.document.canvas, into: doc.package)
            insertPlaced([l], into: doc, label: "Paste", transform: false)
        } catch {
            alert = "Couldn't paste: \(error.localizedDescription)"
        }
    }

    static func pasteboardImage(_ pb: NSPasteboard) -> CGImage? {
        for t in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pb.data(forType: t), let rep = NSBitmapImageRep(data: data), let cg = rep.cgImage { return cg }
        }
        guard let img = NSImage(pasteboard: pb) else { return nil }
        var r = CGRect(origin: .zero, size: img.size)
        return img.cgImage(forProposedRect: &r, context: nil, hints: nil)
    }

    private func insertPlaced(_ layers: [DocLayer], into doc: DocumentModel, label: String, transform: Bool = true) {
        guard let last = layers.last else { return }
        let above = doc.activeLayerID
        doc.change(label: label) { d in
            var anchor = above.flatMap { d.layer($0) != nil ? $0 : nil }
            for l in layers {
                d.insert(l, above: anchor)
                anchor = l.id
            }
        }
        activate(doc)
        doc.activeLayerID = last.id
        if transform { doc.beginFreeTransform() }
    }

    // MARK: Export

    /// File ▸ Export ▸ Quick Export as PNG: the flattened canvas at full size, transparency kept.
    func quickExportPNG(_ doc: DocumentModel) {
        let p = NSSavePanel()
        p.allowedContentTypes = [.png]
        p.nameFieldStringValue = doc.title + ".png"
        p.directoryURL = defaultDirectory(for: doc)
        guard p.runModal() == .OK, let url = p.url else { return }
        var options = ExportOptions()
        options.format = .png
        options.colorProfile = doc.document.canvas.colorSpace == .displayP3 ? .displayP3 : .sRGB
        let document = doc.document, renderer = doc.renderer
        Task {
            let result = await DocExporter.export(document, renderer: renderer, options: options, to: url)
            if case .failure(let e) = result { self.alert = "Couldn't export: \(e.localizedDescription)" }
        }
    }

    // MARK: Recovery

    /// Offers back unsaved work after a crash (called at launch).
    func offerRecovery() {
        files.offerRecovery(session: self)
    }

    /// Restores a recovered state into a tab, marked unsaved.
    func restore(_ entry: RecoveryEntry) {
        let dir = URL(fileURLWithPath: entry.packagePath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        let package = DocumentPackage(directory: dir)
        let m = DocumentModel(document: entry.document, package: package, fileURL: package.isUntitled ? nil : dir)
        if package.isUntitled { m.untitledName = files.nextUntitledName() + " (Recovered)" }
        m.markDirty()
        adopt(m)
    }

    /// Recently opened or saved documents, newest first (the start screen's list).
    var recentDocuments: [URL] { files.recentDocuments }
}

/// Renders a document flattened and writes it (Export As, Quick Export), off the main thread.
enum DocExporter {
    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    static func export(_ doc: PhotonDocument, renderer: DocumentRenderer, options: ExportOptions, to url: URL) async -> Result<CGSize, Error> {
        await Task.detached(priority: .userInitiated) {
            do {
                let size = try write(doc, renderer: renderer, options: options, to: url)
                return .success(size)
            } catch {
                return .failure(error)
            }
        }.value
    }

    /// The flattened canvas at `width` px (aspect kept), in the export's colour space. Formats
    /// without transparency (JPEG, HEIC) get a white matte, as in Photoshop's Export As.
    static func render(_ doc: PhotonDocument, renderer: DocumentRenderer, width: Int, options: ExportOptions) -> CGImage? {
        let scale = CGFloat(width) / CGFloat(doc.canvas.width)
        var img = renderer.render(doc, scale: scale)
        if options.format.isLossy { img = img.composited(over: CIImage(color: .white).cropped(to: img.extent)) }
        let space: DocColorSpace = options.colorProfile == .displayP3 ? .displayP3 : .sRGB
        return renderer.cgImage(img, colorSpace: space)
    }

    static func metadata(_ doc: PhotonDocument, size: CGSize) -> [CFString: Any] {
        [kCGImagePropertyDPIWidth: doc.canvas.ppi, kCGImagePropertyDPIHeight: doc.canvas.ppi, kCGImagePropertyOrientation: 1]
    }

    @discardableResult
    static func write(_ doc: PhotonDocument, renderer: DocumentRenderer, options: ExportOptions, to url: URL) throws -> CGSize {
        let target = options.targetSize(for: doc.size)
        let width = max(1, Int(target.width))
        let data: Data
        let size: CGSize
        if let kb = options.maxKB, options.format.isLossy {
            guard let r = ImageWriter.fitUnderCap(fullWidth: width, maxBytes: kb * 1024, format: options.format, quality: options.quality,
                                                  metadata: { metadata(doc, size: $0) },
                                                  render: { render(doc, renderer: renderer, width: $0, options: options) }) else {
                throw Failure("It can't be made smaller than \(kb) KB.")
            }
            data = r.data; size = r.size
        } else {
            guard let cg = render(doc, renderer: renderer, width: width, options: options) else { throw Failure("The document couldn't be rendered.") }
            size = CGSize(width: cg.width, height: cg.height)
            data = ImageWriter.encode(cg, format: options.format, quality: options.quality, metadata: metadata(doc, size: size))
        }
        try SafeFiles.checkOutput(url, madeFrom: doc.sourceFiles)       // the photo it was made from, above all
        try data.write(to: url, options: .atomic)
        return size
    }
}
