import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum DocumentError: Error, LocalizedError {
    case notADocument(URL)
    case unreadable(URL, String)
    case assetMissing(String)
    public var errorDescription: String? {
        switch self {
        case .notADocument(let u): "“\(u.lastPathComponent)” isn't a Photon document."
        case .unreadable(let u, let why): "Can't read “\(u.lastPathComponent)”: \(why)"
        case .assetMissing(let id): "The document is missing its embedded file \(id)."
        }
    }
}

/// A `.photon` document package on disk:
///
///     Name.photon/
///       document.json      the PhotonDocument
///       preview.jpg        flattened preview (filmstrip, Quick Look)
///       assets/            embedded placed files, pasted bitmaps, merge results, Remove fills
///       masks/             frozen image-derived masks (PNG, grey)
///
/// Every open document works on a package directory: a saved one in place, an untitled one in
/// `~/Library/Application Support/Photon/Untitled`. Assets are copied in as soon as they are
/// added; `document.json` is only written on save. Save As copies the whole package.
public final class DocumentPackage: @unchecked Sendable {
    public static let pathExtension = "photon"
    public static let contentType = UTType(exportedAs: "com.ishansachdeva.photon.document", conformingTo: .package)

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public var documentURL: URL { directory.appendingPathComponent("document.json") }
    public var previewURL: URL { directory.appendingPathComponent("preview.jpg") }
    public var assetsDirectory: URL { directory.appendingPathComponent("assets", isDirectory: true) }
    public var masksDirectory: URL { directory.appendingPathComponent("masks", isDirectory: true) }

    /// True for a `.photon` directory with a document.json (not a `.photon.json` sidecar).
    public static func isDocument(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == pathExtension else { return false }
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Photon", isDirectory: true)
    }
    public static var untitledDirectory: URL { supportDirectory.appendingPathComponent("Untitled", isDirectory: true) }
    public static var recoveryDirectory: URL { supportDirectory.appendingPathComponent("Recovery", isDirectory: true) }

    /// A fresh working package for an unsaved document.
    public static func newUntitled() throws -> DocumentPackage {
        let dir = untitledDirectory.appendingPathComponent("\(UUID().uuidString).\(pathExtension)", isDirectory: true)
        let p = DocumentPackage(directory: dir)
        try p.ensureFolders()
        return p
    }

    /// Opens an existing package (doesn't read it yet).
    public static func open(_ url: URL) throws -> DocumentPackage {
        guard isDocument(url) else { throw DocumentError.notADocument(url) }
        return DocumentPackage(directory: url)
    }

    /// A working package straight inside Untitled (not a smart object's document nested in one).
    public var isUntitled: Bool {
        directory.standardizedFileURL.deletingLastPathComponent().path == Self.untitledDirectory.standardizedFileURL.path
    }

    func ensureFolders() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: masksDirectory, withIntermediateDirectories: true)
    }

    // MARK: Document

    public func read() throws -> PhotonDocument {
        do {
            let data = try Data(contentsOf: documentURL)
            return try JSONDecoder().decode(PhotonDocument.self, from: data)
        } catch {
            throw DocumentError.unreadable(directory, error.localizedDescription)
        }
    }

    public static func encode(_ doc: PhotonDocument) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(doc)
    }

    /// Writes document.json (atomically) and, when given, the flattened preview.
    public func write(_ doc: PhotonDocument, preview: CGImage? = nil) throws {
        try ensureFolders()
        try Self.encode(doc).write(to: documentURL, options: .atomic)
        if let preview { try Self.writeJPEG(preview, to: previewURL, quality: 0.85) }
    }

    /// Save As: copies this package (assets and all) to `url`, writes `doc` there and returns it.
    public func saveAs(to url: URL, _ doc: PhotonDocument, preview: CGImage? = nil) throws -> DocumentPackage {
        let fm = FileManager.default
        if url.standardizedFileURL != directory.standardizedFileURL {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            try fm.copyItem(at: directory, to: url)
        }
        let p = DocumentPackage(directory: url)
        try p.write(doc, preview: preview)
        p.collectGarbage(keeping: doc)
        return p
    }

    // MARK: Assets

    /// An absolute path (a linked smart object's file, see LinkedAssets.swift) is returned as it is.
    /// Any other name is a file straight inside `assets/`, whatever the document says.
    public func assetURL(_ id: String) -> URL {
        id.hasPrefix("/") ? URL(fileURLWithPath: id) : assetsDirectory.appendingPathComponent(SafeFiles.plainName(id))
    }
    public func maskURL(_ id: String) -> URL { masksDirectory.appendingPathComponent(SafeFiles.plainName(id)) }

    /// Copies a file in; returns its asset id ("<uuid>.<ext>").
    public func addAsset(copying url: URL) throws -> String {
        try ensureFolders()
        let id = "\(UUID().uuidString).\(url.pathExtension.lowercased())"
        try FileManager.default.copyItem(at: url, to: assetURL(id))
        return id
    }

    public func addAsset(data: Data, pathExtension ext: String) throws -> String {
        try ensureFolders()
        let id = "\(UUID().uuidString).\(ext)"
        try data.write(to: assetURL(id), options: .atomic)
        return id
    }

    /// Embeds a pixel layer's bitmap (merge/stamp results, pastes, strokes…) as PNG in the
    /// document's profile at its bit depth (`DocumentPixels.storable`); returns its asset id.
    /// Pass `doc.canvas.pixelFormat`.
    public func addAsset(image: CGImage, format: DocPixelFormat) throws -> String {
        try ensureFolders()
        guard let stored = DocumentPixels.storable(image, format) else {
            throw DocumentError.unreadable(assetsDirectory, "can't convert the bitmap to \(format.space.label)/\(format.bits)")
        }
        let id = "\(UUID().uuidString).png"
        try Self.writePNG(stored, to: assetURL(id))
        return id
    }

    /// A stored bitmap (any depth, in its own profile).
    public func bitmap(_ id: String) -> CGImage? { DocumentPixels.read(assetURL(id)) }

    /// Stores a frozen mask (grey, white = reveal); returns its id for `MaskShape.raster`.
    public func addMask(_ image: CGImage) throws -> String {
        try ensureFolders()
        let id = "\(UUID().uuidString).png"
        try Self.writePNG(image, to: maskURL(id))
        return id
    }

    /// Removes assets and masks no layer refers to.
    public func collectGarbage(keeping doc: PhotonDocument) {
        let used = doc.referencedFiles
        let fm = FileManager.default
        for dir in [assetsDirectory, masksDirectory] {
            for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !used.contains(f) {
                try? fm.removeItem(at: dir.appendingPathComponent(f))
            }
        }
    }

    // MARK: Recovery

    /// Writes an unsaved state where it can be offered back after a crash.
    public func writeRecovery(_ doc: PhotonDocument, documentID: UUID) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.recoveryDirectory, withIntermediateDirectories: true)
        let entry = RecoveryEntry(packagePath: directory.path, document: doc, date: Date())
        try JSONEncoder().encode(entry).write(to: Self.recoveryDirectory.appendingPathComponent("\(documentID.uuidString).json"), options: .atomic)
    }

    public static func clearRecovery(documentID: UUID) {
        try? FileManager.default.removeItem(at: recoveryDirectory.appendingPathComponent("\(documentID.uuidString).json"))
    }

    public static func recoveryEntries() -> [RecoveryEntry] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: recoveryDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(RecoveryEntry.self, from: Data(contentsOf: $0)) }
    }

    // MARK: Image files

    /// RGBA bitmaps (8 or 16 bits) go through `PNGWriter` (parallel, many times faster than
    /// ImageIO, the same pixels and profile); anything else through ImageIO.
    public static func writePNG(_ image: CGImage, to url: URL) throws {
        if let data = PNGWriter.data(image) {
            try data.write(to: url, options: .atomic)
            return
        }
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw DocumentError.unreadable(url, "can't write PNG")
        }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw DocumentError.unreadable(url, "can't write PNG") }
    }

    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) throws {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw DocumentError.unreadable(url, "can't write JPEG")
        }
        CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw DocumentError.unreadable(url, "can't write JPEG") }
    }
}

public struct RecoveryEntry: Codable, Sendable {
    public var packagePath: String
    public var document: PhotonDocument
    public var date: Date
}

extension PhotonDocument {
    /// Asset and mask file names the document uses (for garbage collection).
    public var referencedFiles: Set<String> {
        var s = Set<String>()
        func mask(_ m: Mask) {
            for item in m.items { if case .raster(let id) = item.shape { s.insert(id) } }
        }
        for l in allLayers {
            if let m = l.mask { mask(m.mask) }
            switch l.content {
            case .image(let i):
                s.insert(i.assetID)
                for x in i.settings.layers { if let m = x.mask { mask(m) } }
                s.formUnion(i.settings.layers.flatMap { x -> [String] in
                    if case .retouch(let r) = x.adjustment { return r.fills.map(\.file) }
                    return []
                })
            case .paint(let p):
                if let b = p.bitmapAssetID { s.insert(b) }
                for m in p.masks { mask(m) }
                for st in p.strokes { if let src = st.sourceAssetID { s.insert(src) } }     // History Brush rasters
            case .adjustment(let a):
                if case .retouch(let r) = a { s.formUnion(r.fills.map(\.file)) }
            default: break
            }
        }
        for sel in savedSelections { mask(sel.mask) }
        s.formUnion(patternAssets)
        return s
    }
}
            if let m = l.filterMask { mask(m.mask) }
