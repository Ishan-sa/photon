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

    /// Which raster file pairs with a RAW, best first.
    static let companionPreference = ["jpg", "jpeg", "heic", "tif", "tiff", "png"]

    public static func scan(_ folder: URL) throws -> [PhotoItem] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        var raws: [String: URL] = [:]
        var rasters: [String: [URL]] = [:]
        for name in names where !name.hasPrefix(".") {
            let ext = (name as NSString).pathExtension.lowercased()
            let key = (name as NSString).deletingPathExtension.lowercased()
            let url = folder.appendingPathComponent(name)
            if rawExtensions.contains(ext) {
                if raws[key] == nil { raws[key] = url } else { rasters[key, default: []].append(url) }   // 2nd RAW stands alone
            } else if rasterExtensions.contains(ext) {
                rasters[key, default: []].append(url)
            }
        }
        var items: [PhotoItem] = []
        var standaloneRaws: [URL] = []
        for (key, raw) in raws {
            var list = rasters[key] ?? []
            // pick one companion; every other raster with that name is its own photo
            let rank = { (u: URL) in companionPreference.firstIndex(of: u.pathExtension.lowercased()) ?? 99 }
            list.sort { rank($0) < rank($1) }
            let companion = list.first.flatMap { rawExtensions.contains($0.pathExtension.lowercased()) ? nil : $0 }
            if let companion { list.removeAll { $0 == companion } }
            items.append(PhotoItem(master: raw, companion: companion))
            for extra in list {
                if rawExtensions.contains(extra.pathExtension.lowercased()) { standaloneRaws.append(extra) } else { items.append(PhotoItem(master: extra)) }
            }
            rasters[key] = nil
        }
        items += standaloneRaws.map { PhotoItem(master: $0) }
        items += rasters.values.flatMap { $0 }.map { PhotoItem(master: $0) }
        return items.sorted {
            let c = $0.master.lastPathComponent.localizedStandardCompare($1.master.lastPathComponent)
            return c == .orderedSame ? $0.master.path < $1.master.path : c == .orderedAscending
        }
    }
}
