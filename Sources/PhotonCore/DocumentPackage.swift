import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum DocumentError: Error, LocalizedError {
    case notADocument(URL)
    case unreadable(URL, String)
    case assetMissing(String)
    /// The package was moved or deleted while the document was open.
    case gone(URL)
    case nothingSelected
    public var errorDescription: String? {
        switch self {
        case .notADocument(let u): "“\(u.lastPathComponent)” isn't a Photon document."
        case .unreadable(let u, let why): "Can't read “\(u.lastPathComponent)”: \(why)"
        case .nothingSelected: "The selected area is empty."
        case .assetMissing(let id): "The document is missing its embedded file \(id)."
        case .gone(let u): "“\(u.lastPathComponent)” isn't in “\(u.deletingLastPathComponent().lastPathComponent)” any more: it was moved or deleted while it was open, and its images went with it. Put it back there, then save again."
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

    public init(directory: URL) {
        self.directory = directory
        BrushTips.look(in: directory.appendingPathComponent("assets", isDirectory: true))      // its strokes' brush tips
    }

    /// Set by `read` when document.json holds things this Photon can't (a newer one's layers):
    /// the next `write` keeps a copy of it first.
    private var partlyRead = false
    /// The CMYK profile of the document last read or written here, for bitmaps read on their own.
    var inkProfile: InkProfile?
    /// Its document has 16 bits/channel, so masks and channels made for it are kept with 16 bits too.
    public var deepMasks = false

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

    /// Photon's own folder (~/Library/Application Support/Photon); PHOTON_SUPPORT_DIR moves it, so
    /// harness runs and tests never touch the person's.
    public static var supportDirectory: URL {
        if let d = supportOverride ?? ProcessInfo.processInfo.environment["PHOTON_SUPPORT_DIR"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) { return d }
        // a harness run's untitled documents and recovery files stay out of the person's own
        if ProcessInfo.processInfo.arguments.contains("--harness") {
            return FileManager.default.temporaryDirectory.appendingPathComponent("photon-harness-support", isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Photon", isDirectory: true)
    }
    nonisolated(unsafe) static var supportOverride: URL?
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
            var (doc, whole) = try StackRoom.with(StackRoom.document) { try LibraryFile.decode(PhotonDocument.self, data) }
            partlyRead = !whole || doc.version > PhotonDocument.currentVersion
            if doc.canvas.isCMYK { loadProfiles() }
            inkProfile = doc.canvas.colorSpace.ink
            deepMasks = doc.canvas.deepMasks
            DocumentPackaging.find(&doc, package: self)
            return doc
        } catch {
            throw DocumentError.unreadable(directory, error.localizedDescription)
        }
    }

    public static func encode(_ doc: PhotonDocument) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try StackRoom.with(StackRoom.document) { try e.encode(doc) }
    }

    /// True when the document holds something `read` had to leave out.
    public var isPartlyRead: Bool { partlyRead }

    /// Writes document.json (atomically) and, when given, the flattened preview. Throws when the
    /// package (and so the images the document needs) has gone from its place.
    public func write(_ doc: PhotonDocument, preview: CGImage? = nil) throws {
        if !FileManager.default.fileExists(atPath: directory.path), doc.referencedFiles.contains(where: { !$0.hasPrefix("/") }) {
            throw DocumentError.gone(directory)
        }
        try ensureFolders()
        try keepProfile(doc.canvas.colorSpace)
        inkProfile = doc.canvas.colorSpace.ink
        deepMasks = doc.canvas.deepMasks
        if partlyRead {
            try LibraryFile.keep(documentURL, unless: { _ in false })
            partlyRead = false
        }
        var doc = doc
        doc.version = min(doc.version, PhotonDocument.currentVersion)       // what's written is this version's
        try Self.encode(doc).write(to: documentURL, options: .atomic)
        if let preview { try Self.writeJPEG(preview, to: previewURL, quality: 0.85) }
    }

    /// Save As: copies this package (assets and all) to `url`, writes `doc` there and returns it. A
    /// document already at `url` is replaced only once the new one is complete. `history`: other
    /// states of the document (undo steps, snapshots) whose images stay in the new package.
    public func saveAs(to url: URL, _ doc: PhotonDocument, preview: CGImage? = nil, history: [PhotonDocument] = []) throws -> DocumentPackage {
        // the same place, however it's spelled ("poster.photon" for "Poster.photon"): saved where it is
        if SafeFiles.same(url, directory) {
            try write(doc, preview: preview)
            return DocumentPackage(directory: url)
        }
        guard FileManager.default.fileExists(atPath: directory.path) else { throw DocumentError.gone(directory) }
        try SafeFiles.replacing(url) { tmp in
            try FileManager.default.copyItem(at: directory, to: tmp)
            let p = DocumentPackage(directory: tmp)
            p.partlyRead = partlyRead
            try p.write(doc, preview: preview)
            p.collectGarbage(keeping: doc, history: history)
        }
        return DocumentPackage(directory: url)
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
        if let ink = format.space.ink {                                      // two planes (InkDocument.swift)
            guard let b = image.carriedInk.flatMap({ ($0.profile?.isLab == true) == ink.isLab ? $0 : nil }) ?? InkPicture(light: CIImage(cgImage: image), profile: ink).bitmap(bits: format.bits) else {
                throw DocumentError.unreadable(assetsDirectory, "can't separate the bitmap")
            }
            // worked on in half floats, or at another depth: as this document keeps them
            return try addAsset(ink: b.stored(bits: format.bits) ?? b)
        }
        guard let stored = DocumentPixels.storable(image, format) else {
            throw DocumentError.unreadable(assetsDirectory, "can't convert the bitmap to \(format.space.label)/\(format.bits)")
        }
        if format.isFloat {
            guard let d = FloatTIFF.data(stored) else { throw DocumentError.unreadable(assetsDirectory, "can't write the 32-bit bitmap") }
            return try addAsset(data: d, pathExtension: "tif")
        }
        let id = "\(UUID().uuidString).png"
        try Self.writePNG(stored, to: assetURL(id))
        return id
    }

    /// A stored bitmap (any depth, in its own profile).
    /// A CMYK one is how it looks, carrying its inks.
    public func bitmap(_ id: String) -> CGImage? {
        if let b = inkBitmap(id) { return b.look(b.profile ?? inkProfile.flatMap { $0.isLab ? nil : $0 } ?? .working) }
        return DocumentPixels.read(assetURL(id))
    }

    /// Stores a frozen mask (grey, white = reveal); returns its id for `MaskShape.raster`.
    public func addMask(_ image: CGImage) throws -> String {
        try ensureFolders()
        let id = "\(UUID().uuidString).png"
        try Self.writePNG(image, to: maskURL(id))
        return id
    }

    /// Removes assets and masks no layer refers to, in `doc` or in the `history` states given. Files
    /// a kept copy of document.json names stay too, and so do ones made in the last `newerThan`
    /// seconds (another program may be adding a layer and not have saved the document yet).
    public func collectGarbage(keeping doc: PhotonDocument, history: [PhotonDocument] = [], newerThan: TimeInterval = 0) {
        let used = history.reduce(into: doc.referencedFiles) { $0.formUnion($1.referencedFiles) }
        let fm = FileManager.default
        let copies = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasPrefix("document.json.bak") }
            .map { (try? String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8)) ?? "" }
        let young = Date().addingTimeInterval(-newerThan)
        for dir in [assetsDirectory, masksDirectory] {
            for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !used.contains(Self.owner(of: f) ?? f) && !Self.isProfileFile(f) && !copies.contains(where: { $0.contains(Self.owner(of: f) ?? f) }) {
                let u = dir.appendingPathComponent(f)
                if newerThan > 0, let made = (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate, made > young { continue }
                try? fm.removeItem(at: u)
            }
        }
    }

    // MARK: Recovery

    /// Writes an unsaved state where it can be offered back after a crash.
    public func writeRecovery(_ doc: PhotonDocument, documentID: UUID) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.recoveryDirectory, withIntermediateDirectories: true)
        let entry = RecoveryEntry(packagePath: directory.path, document: doc, date: Date(), pid: getpid())
        try StackRoom.with(StackRoom.document, { try JSONEncoder().encode(entry) }).write(to: Self.recoveryDirectory.appendingPathComponent("\(documentID.uuidString).json"), options: .atomic)
    }

    public static func clearRecovery(documentID: UUID) {
        try? FileManager.default.removeItem(at: recoveryDirectory.appendingPathComponent("\(documentID.uuidString).json"))
    }

    /// What a crash left, sorted into what to do with it. Nothing that could still be somebody's
    /// unsaved work is thrown away: not another running Photon's, not a document whose drive isn't
    /// plugged in, not one this Photon can't read.
    public struct Recovery: Sendable {
        /// Unsaved work to offer back, oldest first.
        public var offered: [(file: URL, entry: RecoveryEntry)] = []
        /// Recovery files that aren't needed any more.
        public var stale: [URL] = []
        /// Packages the other recovery files need.
        public var needed: Set<String> = []
    }

    /// How long unsaved work whose package can't be found is kept.
    static let recoveryKept: TimeInterval = 60 * 24 * 3600

    public static func findRecovery(now: Date = Date()) -> Recovery {
        let fm = FileManager.default
        var r = Recovery()
        for f in (try? fm.contentsOfDirectory(at: recoveryDirectory, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f) else { continue }
            guard let e = try? StackRoom.with(StackRoom.document, { try JSONDecoder().decode(RecoveryEntry.self, from: data) }) else {
                if let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let p = o["packagePath"] as? String { r.needed.insert(p) }
                continue
            }
            if e.isOpenElsewhere {
                r.needed.insert(e.packagePath)
            } else if fm.fileExists(atPath: e.packagePath) {
                r.offered.append((f, e))
            } else if e.packagePath.hasPrefix(untitledDirectory.path) || now.timeIntervalSince(e.date) > recoveryKept {
                r.stale.append(f)
            }
        }
        r.offered.sort { $0.entry.date < $1.entry.date }
        return r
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
    /// The Photon that had it open (nil in files from before this was kept).
    public var pid: Int32?

    /// Another copy of Photon is running with this document open: the work isn't lost.
    public var isOpenElsewhere: Bool {
        guard let pid, pid != getpid(), kill(pid, 0) == 0 else { return false }
        var path = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return true }
        return URL(fileURLWithPath: String(cString: path)).lastPathComponent == "Photon"      // (else the number was used again)
    }
}

extension PhotonDocument {
    /// Asset and mask file names the document uses (for garbage collection).
    public var referencedFiles: Set<String> {
        var s = Set<String>()
        func mask(_ m: Mask) {
            for item in m.items {
                if case .raster(let id) = item.shape { s.insert(MaskRasterPlacement.file(id)) }
                if case .stroke(let b) = item.shape, let brush = b.brush { s.formUnion(brush.settings.files) }
            }
        }
        for l in allLayers {
            if l.isGenerative, let g = l.generative { s.formUnion(g.variations.map(\.assetID)) }
            if let m = l.mask { mask(m.mask) }
            for f in l.backgroundFills ?? [] { mask(f.area) }
            if let m = l.filterMask { mask(m.mask) }
            for f in l.filters { if let m = f.displaceMap { s.insert(m.assetID) }; if let a = f.neural?.assetID { s.insert(a) } }
            switch l.content {
            case .image(let i):
                s.insert(i.assetID)
                for a in i.eraseAreas ?? [] { mask(a.area) }
                for e in i.erase { if let b = e.brush { s.formUnion(b.settings.files) } }
                for x in i.settings.layers { if let m = x.mask { mask(m) } }
                s.formUnion(i.settings.layers.flatMap { x -> [String] in
                    if case .retouch(let r) = x.adjustment { return r.fills.map(\.file) }
                    return []
                })
            case .paint(let p):
                if let b = p.bitmapAssetID { s.insert(b) }
                for m in p.masks { mask(m) }
                for item in p.items {
                    if let src = item.sourceAssetID { s.insert(src) }                          // History Brush and History fill rasters
                    if case .stroke(let b) = item, let brush = b.stroke.brush { s.formUnion(brush.settings.files) }
                }
            case .text(let t):
                if let p = t.psd { s.insert(p.asset); if let b = p.block { s.insert(b) } }
            case .adjustment(let a):
                if case .retouch(let r) = a { s.formUnion(r.fills.map(\.file)); s.formUnion(r.strokes.compactMap { $0.from?.image }) }
                if case .colorLookup(let c) = a, let id = c.assetID { s.insert(id) }
            default: break
            }
        }
        for sel in savedSelections { mask(sel.mask) }
        s.formUnion(patternAssets)
        if let psdText { s.insert(psdText) }
        if let video { s.formUnion(video.tracks.compactMap(\.media?.asset) + video.audio.map(\.asset)) }
        return s
    }
}
