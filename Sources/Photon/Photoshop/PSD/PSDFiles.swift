import AppKit
import PhotonCore
import UniformTypeIdentifiers

// Owner: PSD agent. Photoshop files in Photoshop mode: File ▸ Open (and drops) of a .psd or .psb make a
// Photon document beside it; File ▸ Save a Copy as PSD… and Export As ▸ PSD write one.
// The format itself lives in PhotonCore (PSDExport, PSDImport).

extension DocumentSession {
    static let psdType = UTType("com.adobe.photoshop-image") ?? .image
    /// Photoshop's Large Document Format.
    static let psbType = UTType("com.adobe.photoshop-large-image") ?? .image

    static func isPSD(_ url: URL) -> Bool { ["psd", "psb"].contains(url.pathExtension.lowercased()) }

    /// The save panel for a Photoshop file: PSD, or PSB (Large Document Format) under Format, which
    /// is chosen already for a document too big for a PSD.
    func psdSavePanel(_ doc: DocumentModel) -> NSSavePanel {
        let p = NSSavePanel()
        let large = PSDExport.needsLarge(doc.document.canvas)
        p.allowedContentTypes = large ? [Self.psbType] : [Self.psdType, Self.psbType]
        p.showsContentTypes = !large
        p.canCreateDirectories = true
        p.isExtensionHidden = false
        p.nameFieldStringValue = doc.title + (large ? ".psb" : ".psd")
        p.directoryURL = defaultDirectory(for: doc)
        return p
    }

    // MARK: Open

    /// Opens a Photoshop file as a new document saved beside it (`<name>.photon`, or `-2`…); the
    /// .psd is only read. If its folder can't be written to, the document stays untitled.
    /// A document already made from it this session is brought forward instead.
    func openPSD(_ url: URL) {
        let url = url.standardizedFileURL
        Task { await openPSDNow(url) }
    }

    /// `openPSD`, finishing once the document is open (the harness waits on it).
    @discardableResult
    func openPSDNow(_ url: URL) async -> DocumentModel? {
        let made = try? DocumentFactory.makeDocumentFolder(besides: url)
        let target = made ?? DocumentFactory.documentURL(besides: url)
        let attempt = await Task.detached(priority: .userInitiated) { () -> Result<(PSDImport.Result, DocumentPackage, Bool), Error> in
            do {
                guard made != nil else { throw CocoaError(.fileWriteNoPermission) }
                let package = DocumentPackage(directory: target)
                return .success((try PSDImport.read(url, into: package), package, true))
            } catch {
                if made != nil { try? FileManager.default.removeItem(at: target) }     // our half-made package
                if error is PSDError { return .failure(error) }
                do {
                    let package = try DocumentPackage.newUntitled()
                    return .success((try PSDImport.read(url, into: package), package, false))
                } catch {
                    return .failure(error)
                }
            }
        }.value
        switch attempt {
        case .failure(let e):
            alert = "Couldn't open “\(url.lastPathComponent)”: \(e.localizedDescription)"
            return nil
        case .success(let (result, package, saved)):
            let files = DocumentFileState.shared
            var m = DocumentModel(document: result.document, package: package, fileURL: saved ? target : nil)
            if saved {
                do {
                    try package.write(m.document, preview: previewImage(m))
                } catch {
                    alert = "Couldn't save “\(target.lastPathComponent)”: \(error.localizedDescription)"
                    m = DocumentModel(document: result.document, package: package, fileURL: nil)
                }
            } else {
                files.noteCreatedUntitled(package)
            }
            if m.fileURL == nil {
                m.untitledName = url.deletingPathExtension().lastPathComponent
                m.markDirty()
            }
            add(m)
            files.didOpen(m, session: self)
            showPhotoshopMode()
            if m.fileURL != nil {
                files.noteWritten(m)
                files.noteRecent(target)
                FolderDocuments.shared.refresh()
            }
            if !result.warnings.isEmpty {
                let note = "Opened “\(url.lastPathComponent)” as “\(m.title)”. " + result.warnings.joined(separator: " ")
                if DocumentFileState.isHarness { print("ps-psd:", note) } else { alert = note }
            }
            return m
        }
    }

    // MARK: Save a Copy as PSD

    /// File ▸ Save a Copy as PSD… (⌥⌘S): asks where, then writes the PSD; the document is unchanged.
    func saveCopyAsPSD(_ doc: DocumentModel) {
        let p = psdSavePanel(doc)
        guard p.runModal() == .OK, let url = p.url else { return }
        let document = doc.document, renderer = doc.renderer
        Task {
            switch await Self.writePSD(document, renderer: renderer, to: url) {
            case .success(let r):
                if !Self.describe(r).isEmpty {
                    alert = "Saved “\(url.lastPathComponent)”. " + Self.describe(r)
                }
            case .failure(let e):
                alert = "Couldn't save “\(url.lastPathComponent)”: \(e.localizedDescription)"
            }
        }
    }

    /// Writes the PSD off the main thread.
    static func writePSD(_ doc: PhotonDocument, renderer: DocumentRenderer, to url: URL) async -> Result<PSDExport.Report, Error> {
        await Task.detached(priority: .userInitiated) {
            do { return .success(try PSDExport.write(doc, renderer: renderer, to: url)) } catch { return .failure(error) }
        }.value
    }

    /// What Photoshop gets differently, in a sentence or two.
    static func describe(_ r: PSDExport.Report) -> String {
        var parts: [String] = []
        // (a Color Lookup layer became pixels too, for another reason: its note says which)
        let unknown = r.rasterized.filter { name in !r.notes.contains { $0.contains("“\(name)”") } }
        if !unknown.isEmpty {
            parts.append("Photoshop has no \(unknown.count == 1 ? "layer like" : "layers like") \(unknown.map { "“\($0)”" }.joined(separator: ", ")), so \(unknown.count == 1 ? "it was" : "they were") saved as pixels.")
        }
        if !r.bakedStyles.isEmpty {
            parts.append("Layer styles on \(r.bakedStyles.map { "“\($0)”" }.joined(separator: ", ")) are part of the pixels.")
        }
        if !r.pixels.isEmpty {
            let names = r.pixels.prefix(6).map { "“\($0)”" }.joined(separator: ", ") + (r.pixels.count > 6 ? " and \(r.pixels.count - 6) more" : "")
            parts.append("\(names) \(r.pixels.count == 1 ? "is" : "are") pixels in the PSD (type on a path, smart objects, smart filters and gradient or pattern fills stay editable only in the Photon document).")
        }
        parts.append(contentsOf: r.notes)
        return parts.joined(separator: " ")
    }
}
