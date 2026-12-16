import Foundation

public struct PhotoItem: Identifiable, Hashable, Sendable {
    /// The file being edited (the RAW in a RAW+JPEG pair).
    public let master: URL
    /// The other half of a RAW+JPEG pair.
    public let companion: URL?
    public var id: URL { master }
    public var isRAW: Bool { PhotoScanner.rawExtensions.contains(master.pathExtension.lowercased()) }
    public var displayName: String { master.deletingPathExtension().lastPathComponent }
    public var badge: String? { companion != nil ? "RAW+JPG" : (isRAW ? "RAW" : nil) }
    public init(master: URL, companion: URL? = nil) {
        self.master = master; self.companion = companion
    }
}

public enum PhotoScanner {
    public static let rasterExtensions: Set<String> = ["jpg", "jpeg", "heic", "tif", "tiff", "png"]
    public static let rawExtensions: Set<String> = ["arw", "dng", "cr2", "cr3", "nef", "raf", "orf", "rw2"]

    public static func scan(_ folder: URL) throws -> [PhotoItem] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        var groups: [String: (raw: URL?, raster: URL?)] = [:]
        var order: [String] = []
        for name in names where !name.hasPrefix(".") {
            let ext = (name as NSString).pathExtension.lowercased()
            let isRaw = rawExtensions.contains(ext)
            guard isRaw || rasterExtensions.contains(ext) else { continue }
            let base = (name as NSString).deletingPathExtension
            let key = base.lowercased()
            let url = folder.appendingPathComponent(name)
            if groups[key] == nil { order.append(key); groups[key] = (nil, nil) }
            if isRaw { groups[key]!.raw = url } else if groups[key]!.raster == nil { groups[key]!.raster = url }
        }
        let items: [PhotoItem] = order.compactMap { key in
            let g = groups[key]!
            if let raw = g.raw { return PhotoItem(master: raw, companion: g.raster) }
            if let r = g.raster { return PhotoItem(master: r) }
            return nil
        }
        return items.sorted {
            $0.master.lastPathComponent.localizedStandardCompare($1.master.lastPathComponent) == .orderedAscending
        }
    }
}
