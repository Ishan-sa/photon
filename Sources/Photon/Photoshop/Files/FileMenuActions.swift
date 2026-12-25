import AppKit
import PhotonCore
import UniformTypeIdentifiers

// File ▸ Close Others, Revert and Open as Smart Object…; Layer ▸ Quick Export as PNG and Export As….

extension DocumentSession {
    /// Closes every document but this one, asking for each with unsaved changes; Cancel stops there.
    func closeOthers(_ doc: DocumentModel) {
        for d in documents where d !== doc { guard close(d) else { return } }
        activate(doc)
    }

    /// Whether there's a saved state to go back to, and something to go back from.
    func canRevert(_ doc: DocumentModel) -> Bool { doc.fileURL != nil && !doc.package.isUntitled && doc.isDirty }

    /// The document as it was last saved: one step in the history, so undo brings the changes back.
    func revert(_ doc: DocumentModel) {
        TypeEditor.shared.commit()
        if doc.transformState.isActive { doc.commitTransform() }
        GreysWork.shared.land()
        do {
            doc.revert(to: try doc.package.read())
            files.noteWritten(doc)
        } catch { alert = "“\(doc.title)” couldn't be read again. \(error.localizedDescription)" }
    }

    func presentOpenAsSmartObject() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.image, .rawImage, Self.psdType, Self.psbType]
        p.message = "Choose pictures to open as smart objects"
        if let dir = library?.folder { p.directoryURL = dir }
        guard p.runModal() == .OK else { return }
        for u in p.urls { openAsSmartObject(u) }
    }

    /// A new, unsaved document whose one layer is the file as a smart object.
    @discardableResult func openAsSmartObject(_ url: URL) -> DocumentModel? {
        var made: DocumentPackage?
        do {
            let settings = Self.isPSD(url) ? EditSettings() : try Sidecar.loadOrXMP(for: url) ?? EditSettings()
            let package = try DocumentPackage.newUntitled()
            made = package
            let d = try DocumentFactory.openedAsSmartObject(url, settings: settings, into: package)
            let m = open(d, in: package, named: url.deletingPathExtension().lastPathComponent + " as Smart Object")
            showPhotoshopMode()
            return m
        } catch {
            if let made { try? FileManager.default.removeItem(at: made.directory) }
            alert = "“\(url.lastPathComponent)” couldn't be opened. \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: Layers as files

    /// The selected layers Layer ▸ Quick Export and Export As would write.
    func exportableLayers(_ doc: DocumentModel) -> [UUID] {
        (doc.selectedLayerIDs.isEmpty ? doc.activeLayerID.map { [$0] } ?? [] : doc.selectedLayerIDs).filter { LayerExport.can($0, in: doc.document) }
    }

    /// One layer asks for a file, several for a folder.
    func quickExportLayers(_ doc: DocumentModel) {
        let ids = exportableLayers(doc)
        guard let first = ids.first.flatMap({ doc.document.layer($0) }) else { return }
        var o = ExportOptions()
        o.format = .png
        o.colorProfile = doc.document.canvas.colorSpace == .displayP3 ? .displayP3 : .sRGB
        if ids.count == 1 {
            let p = NSSavePanel()
            p.allowedContentTypes = [.png]
            p.nameFieldStringValue = ArtboardOps.fileName(first.name) + ".png"
            p.directoryURL = defaultDirectory(for: doc)
            guard p.runModal() == .OK, let url = p.url else { return }
            Task { if case .failure(let e) = await Self.exportLayer(ids[0], of: doc, options: o, to: url) { alert = "Couldn't export: \(e.localizedDescription)" } }
        } else {
            guard let folder = ArtboardExportAs.chooseFolder(doc) else { return }
            Task { if case .failure(let e) = await Self.exportLayers(ids, of: doc, options: o, to: folder) { alert = "Couldn't export: \(e.localizedDescription)" } }
        }
    }

    static func exportLayer(_ id: UUID, of doc: DocumentModel, options: ExportOptions, to url: URL) async -> Result<CGSize, Error> {
        let d = doc.document, renderer = doc.renderer
        return await Task.detached(priority: .userInitiated) {
            Result {
                guard let alone = LayerExport.document(for: id, in: d, renderer: renderer) else { throw AlertError("Nothing of the layer shows.") }
                return try DocExporter.write(alone, renderer: renderer, options: options, to: url)
            }
        }.value
    }

    static func exportLayers(_ ids: [UUID], of doc: DocumentModel, options: ExportOptions, to folder: URL) async -> Result<[(url: URL, size: CGSize)], Error> {
        let d = doc.document, renderer = doc.renderer
        return await Task.detached(priority: .userInitiated) { Result { try LayerExport.files(ids, of: d, renderer: renderer, options: options, to: folder) } }.value
    }

    struct AlertError: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }
}
