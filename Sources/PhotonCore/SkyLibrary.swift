import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One sky the Sky Replacement picker offers: a preset, or a photo of the user's.
public struct SkyItem: Identifiable, Hashable, Sendable {
    /// "preset:clear-blue", or "mine:<folder>/<file name>".
    public let id: String
    public let name: String
    public let folder: String
    public var isPreset: Bool { id.hasPrefix("preset:") }
}

public struct SkyFolder: Identifiable, Hashable, Sendable {
    public let name: String
    public let items: [SkyItem]
    public let isPreset: Bool
    public var id: String { (isPreset ? "preset:" : "mine:") + name }
}

public enum SkyLibraryError: Error, LocalizedError, Equatable {
    case nothingToImport(String)
    case missing(String)
    case unreadable(String)
    public var errorDescription: String? {
        switch self {
        case .nothingToImport(let n): "“\(n)” has no pictures in it."
        case .missing(let n): "There is no sky named “\(n)”."
        case .unreadable(let n): "“\(n)” couldn't be read as a picture."
        }
    }
}

/// The skies: Photon's presets, then folders of the user's own sky photos, copied into
/// `~/Library/Application Support/Photon/Skies/<folder>` when they're imported (the originals are
/// only read). Preset pictures are drawn when they're first used and kept in the caches folder.
public final class SkyLibrary: @unchecked Sendable {
    public let folder: URL
    public let cache: URL
    private let lock = NSLock()

    public init(folder: URL, cache: URL) { self.folder = folder; self.cache = cache }

    /// The app's library; PHOTON_SKIES_DIR points it elsewhere (the harness, agents in a sandbox, tests).
    nonisolated(unsafe) public static var shared: SkyLibrary = {
        if let d = ProcessInfo.processInfo.environment["PHOTON_SKIES_DIR"] {
            let u = URL(fileURLWithPath: d, isDirectory: true)
            return SkyLibrary(folder: u, cache: u.appendingPathComponent(".presets", isDirectory: true))
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return SkyLibrary(folder: DocumentPackage.supportDirectory.appendingPathComponent("Skies", isDirectory: true),
                          cache: caches.appendingPathComponent("Photon/Skies", isDirectory: true))
    }()

    /// Where photos imported one by one go.
    public static let myFolder = "My Skies"

    // MARK: Listing

    public var folders: [SkyFolder] {
        SkyPreset.Folder.allCases.map { f in
            SkyFolder(name: f.rawValue, items: SkyPreset.all.filter { $0.folder == f }.map { SkyItem(id: "preset:\($0.id)", name: $0.name, folder: f.rawValue) }, isPreset: true)
        } + mine
    }

    public var mine: [SkyFolder] {
        let fm = FileManager.default
        let dirs = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return dirs.map { d in
            let files = Self.pictures(in: d)
            return SkyFolder(name: d.lastPathComponent, items: files.map {
                SkyItem(id: "mine:\(d.lastPathComponent)/\($0.lastPathComponent)", name: $0.deletingPathExtension().lastPathComponent, folder: d.lastPathComponent)
            }, isPreset: false)
        }
    }

    public var items: [SkyItem] { folders.flatMap(\.items) }

    /// By id, or by name (any case), presets first.
    public func find(_ s: String) -> SkyItem? {
        let all = items
        return all.first { $0.id == s } ?? all.first { $0.name.caseInsensitiveCompare(s) == .orderedSame }
            ?? all.first { $0.isPreset && $0.id == "preset:" + s.lowercased().replacingOccurrences(of: " ", with: "-") }
    }

    static let rendered: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "webp", "avif", "jxl"]

    static func pictures(in d: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { rendered.contains($0.pathExtension.lowercased()) || PhotoScanner.rawExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: Files

    /// The picture file of a sky (a preset is drawn the first time).
    public func file(for item: SkyItem) throws -> URL {
        if item.isPreset {
            guard let p = SkyPreset.named(String(item.id.dropFirst("preset:".count))) else { throw SkyLibraryError.missing(item.name) }
            let url = cache.appendingPathComponent("\(p.id)-v\(SkyPreset.version).heic")
            lock.lock(); defer { lock.unlock() }                 // one at a time: drawing takes a second or two
            if !FileManager.default.fileExists(atPath: url.path) { try p.write(to: url) }
            return url
        }
        let rel = String(item.id.dropFirst("mine:".count))
        let parts = rel.split(separator: "/")
        guard parts.count == 2, !parts.contains(".."), !parts.contains(".") else { throw SkyLibraryError.missing(item.name) }
        let url = folder.appendingPathComponent(rel)
        guard FileManager.default.fileExists(atPath: url.path) else { throw SkyLibraryError.missing(item.name) }
        return url
    }

    private final class Box: NSObject, @unchecked Sendable { let image: CGImage; init(_ i: CGImage) { image = i } }
    private let thumbs: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 400; return c }()

    /// A small picture for the picker.
    public func thumbnail(_ item: SkyItem, edge: Int = 240) -> CGImage? {
        let key = "\(item.id)|\(edge)" as NSString
        if let hit = thumbs.object(forKey: key) { return hit.image }
        var img: CGImage?
        if item.isPreset, let p = SkyPreset.named(String(item.id.dropFirst("preset:".count))) {
            let h = Int(Double(edge) * Double(SkyPreset.size.height / SkyPreset.size.width))
            img = SkyPreset.context.createCGImage(p.image(width: edge, height: h), from: CGRect(x: 0, y: 0, width: edge, height: h), format: .RGBA8,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        } else if let u = try? file(for: item), let src = CGImageSourceCreateWithURL(u as CFURL, nil) {
            img = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge,
                                                               kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        }
        if let img { thumbs.setObject(Box(img), forKey: key) }
        return img
    }

    // MARK: Importing

    /// Import Images… / Import Folder…: copies pictures in. A folder becomes a folder of the same
    /// name (its pictures, sub-folders' too); loose files go to "My Skies" or `into`. A file already
    /// there under that name with the same bytes is skipped. Camera RAWs are developed as Photon
    /// opens them and kept as 10-bit HEIC. Returns the skies added.
    @discardableResult
    public func add(_ urls: [URL], into name: String? = nil) throws -> [SkyItem] {
        let fm = FileManager.default
        var added: [SkyItem] = []
        for u in urls {
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &dir) else { throw SkyLibraryError.unreadable(u.lastPathComponent) }
            var files = [u], group = name ?? Self.myFolder
            if dir.boolValue {
                files = Self.pictures(in: u)
                if let e = fm.enumerator(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let d as URL in e where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { files += Self.pictures(in: d) }
                }
                group = name ?? u.lastPathComponent
                guard !files.isEmpty else { throw SkyLibraryError.nothingToImport(u.lastPathComponent) }
            }
            let dest = folder.appendingPathComponent(Self.safe(group), isDirectory: true)
            for f in files {
                guard let out = try copy(f, into: dest) else { continue }
                added.append(SkyItem(id: "mine:\(dest.lastPathComponent)/\(out.lastPathComponent)", name: out.deletingPathExtension().lastPathComponent, folder: dest.lastPathComponent))
            }
        }
        return added
    }

    static func safe(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.hasPrefix(".") ? myFolder : t
    }

    /// nil: that very file is already there.
    private func copy(_ f: URL, into dest: URL) throws -> URL? {
        let fm = FileManager.default
        let ext = f.pathExtension.lowercased()
        let raw = PhotoScanner.rawExtensions.contains(ext)
        guard raw || Self.rendered.contains(ext) else { throw SkyLibraryError.unreadable(f.lastPathComponent) }
        guard raw || CGImageSourceCreateWithURL(f as CFURL, nil).flatMap({ CGImageSourceCopyPropertiesAtIndex($0, 0, nil) }) != nil else {
            throw SkyLibraryError.unreadable(f.lastPathComponent)
        }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let base = f.deletingPathExtension().lastPathComponent
        var out = dest.appendingPathComponent(raw ? base + ".heic" : f.lastPathComponent), n = 2
        while fm.fileExists(atPath: out.path) {
            if raw || fm.contentsEqual(atPath: f.path, andPath: out.path) { return nil }
            out = dest.appendingPathComponent("\(base) \(n).\(ext)"); n += 1
        }
        guard raw else { try fm.copyItem(at: f, to: out); return out }
        let src = try DocumentFactory.loadSource(f)
        let img = Pipeline.render(src, EditSettings(), maxDimension: 8000)
        guard !img.extent.isInfinite, img.extent.width > 1 else { throw SkyLibraryError.unreadable(f.lastPathComponent) }
        let e = img.extent.integral
        let whole = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)), file = out
        try StackRoom.offWorkers {
            try SkyPreset.context.writeHEIF10Representation(of: whole, to: file, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92])
        }
        return out
    }

    /// Takes one of the user's skies (never a preset) out of the library, to the Trash.
    public func remove(_ item: SkyItem) throws {
        guard !item.isPreset else { return }
        let u = try file(for: item)
        try FileManager.default.trashItem(at: u, resultingItemURL: nil)          // no Trash there: it stays, and says so
        let d = u.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: d.path))?.filter({ !$0.hasPrefix(".") }).isEmpty == true { try? FileManager.default.removeItem(at: d) }
    }
}
