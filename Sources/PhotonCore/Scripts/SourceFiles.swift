import Foundation

/// What Photoshop's batch commands (Image Processor, Statistics, PDF Presentation, Lens Correction) work
/// on: files, folders of them, and documents that are open. Unlike a contact sheet's, a RAW and the JPEG
/// beside it are two files, and Photoshop's own files count.
public enum SourceFiles {
    static let layered: Set<String> = ["psd", "psb"]

    public static func opens(_ url: URL) -> Bool {
        DocumentPackage.isDocument(url) || DocumentFactory.isPhoto(url) || FloatFiles.opens(url) || layered.contains(url.pathExtension.lowercased())
    }

    /// The files in `urls` it can open, folders opened up: each in name order, its subfolders' after its own.
    public static func list(_ urls: [URL], subfolders: Bool = false) -> [URL] {
        func byName(_ a: URL, _ b: URL) -> Bool { a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending }
        func isFolder(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && u.pathExtension.lowercased() != DocumentPackage.pathExtension }
        func open(_ folder: URL) -> [URL] {
            let inside = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []).sorted(by: byName)
            return inside.filter { opens($0) && !isFolder($0) } + (subfolders ? inside.filter(isFolder).flatMap(open) : [])
        }
        return urls.flatMap { u -> [URL] in
            guard FileManager.default.fileExists(atPath: u.path) else { return VirtualCopy.parse(u) == nil ? [] : [u] }
            return isFolder(u) ? open(u) : opens(u) ? [u] : []
        }
    }
}

/// A source as a document to work on: a photo with its Photon edits, a Photoshop file with its layers, a
/// Photon document or one that is open, as it is now. The source's own files are never written.
public final class OpenedSource {
    public var doc: PhotonDocument
    public let package: DocumentPackage
    public let name: String
    /// The photo or document file it came from.
    public let url: URL
    private let scratch: URL?

    /// `borrowing`: only looks at the source, so a document isn't copied. Without it the document's
    /// folder is a copy that can take new bitmaps.
    public init(_ s: ContactSheet.Source, borrowing: Bool = false) throws {
        url = s.url; name = s.name
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("photon-source-\(UUID().uuidString).\(DocumentPackage.pathExtension)")
        let from: (document: PhotonDocument, package: DocumentPackage)?
        if let o = s.open { from = o } else if DocumentPackage.isDocument(s.url) {
            let p = DocumentPackage(directory: s.url)
            from = (try p.read(), p)
        } else { from = nil }
        if let from, borrowing {
            doc = from.document; package = from.package; scratch = nil
            return
        }
        let p = DocumentPackage(directory: work)
        do {
            try p.ensureFolders()
            if let from {
                // copies on an APFS disk share their blocks, so this costs no room
                for (a, b) in [(from.package.assetsDirectory, p.assetsDirectory), (from.package.masksDirectory, p.masksDirectory)] where fm.fileExists(atPath: a.path) {
                    try fm.removeItem(at: b)
                    try fm.copyItem(at: a, to: b)
                }
                doc = from.document
            } else if SourceFiles.layered.contains(s.url.pathExtension.lowercased()) {
                doc = try PSDImport.read(s.url, into: p).document
                doc.source = s.url.path
            } else {
                let file = VirtualCopy.master(of: s.url)
                doc = try DocumentFactory.fromFile(file, settings: try Sidecar.loadOrXMP(for: s.url) ?? EditSettings(), into: p)
            }
        } catch { try? fm.removeItem(at: work); throw error }
        package = p; scratch = work
    }

    deinit { if let scratch { try? FileManager.default.removeItem(at: scratch) } }

    /// Its name without the extension: what results are called.
    public var stem: String { (name as NSString).deletingPathExtension }

    /// The photo its title, copyright and camera settings are read from.
    var photo: URL { DocumentPackage.isDocument(url) ? doc.source.map { URL(fileURLWithPath: $0) } ?? url : VirtualCopy.master(of: url) }

    /// The folder it's in. A document that has never been saved is in none, unless it came from a file.
    var home: URL? {
        guard DocumentPackage(directory: url).isUntitled else { return url.standardizedFileURL.deletingLastPathComponent() }
        return doc.source.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
    }

    /// The files no result may replace.
    var originals: [URL] { doc.sourceFiles + [url] }
}

/// One source a batch command couldn't do.
public struct SourceFailure: Sendable, Equatable {
    public var file: URL
    public var why: String
    public init(file: URL, why: String) { self.file = file; self.why = why }
}
