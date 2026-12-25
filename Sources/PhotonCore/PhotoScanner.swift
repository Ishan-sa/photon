import Foundation

public struct PhotoItem: Identifiable, Hashable, Sendable {
    /// The file being edited (the RAW in a RAW+JPEG pair). A virtual copy shares its master's file.
    public let master: URL
    /// The other half of a RAW+JPEG pair.
    public let companion: URL?
    /// nil for the photo itself; 1, 2… for its virtual copies (Lightroom's "Copy 1").
    public let copyIndex: Int?
    /// The photo's own URL, or for a virtual copy `<photo>.copy-N` (not a file: its edits are in
    /// `<photo>.copy-N.photon.json`). Use `master` to read pixels.
    public let id: URL
    public var isRAW: Bool { PhotoScanner.rawExtensions.contains(master.pathExtension.lowercased()) }
    public var isVirtualCopy: Bool { copyIndex != nil }
    public var displayName: String { master.deletingPathExtension().lastPathComponent }
    /// The type of the file being edited, for the thumbnail's corner: "RAW" (also for a RAW+JPEG
    /// pair, whose RAW is what's edited), nil for a JPEG or other photo on its own.
    public var badge: String? { isRAW ? "RAW" : nil }
    /// What kind of file the partner is: "JPEG", "HEIC", "TIFF" or "PNG" (nil without one).
    public var partnerKind: String? {
        companion.map {
            switch $0.pathExtension.lowercased() {
            case "jpg", "jpeg": "JPEG"
            case "tif", "tiff": "TIFF"
            default: $0.pathExtension.uppercased()
            }
        }
    }
    /// Which file is edited, for tooltips: "Editing DSC09305.ARW · DSC09305.JPG is its JPEG partner".
    public var editingNote: String {
        var s = "Editing \(master.lastPathComponent)"
        if let c = companion, let k = partnerKind { s += " · \(c.lastPathComponent) is its \(k) partner" }
        else if isRAW { s += " (RAW)" }
        return s
    }
    /// The file name as Lightroom shows a RAW with its JPEG sidecar: "DSC09305.ARW + JPG".
    public var fileNameWithPartner: String {
        master.lastPathComponent + (companion.map { " + " + $0.pathExtension.uppercased() } ?? "")
    }
    /// "Copy 1" for a virtual copy.
    public var copyLabel: String? { copyIndex.map { "Copy \($0)" } }
    public init(master: URL, companion: URL? = nil, copyIndex: Int? = nil) {
        self.master = master; self.companion = companion; self.copyIndex = copyIndex
        id = copyIndex.map { VirtualCopy.id(for: master, index: $0) } ?? master
    }

    /// This photo's virtual copy number `index`.
    public func virtualCopy(_ index: Int) -> PhotoItem { PhotoItem(master: master, companion: companion, copyIndex: index) }
}

/// Virtual copies: extra, independent sets of edits for one photo. Copy N of `photo.ARW` is
/// identified by the URL `photo.ARW.copy-N` and saves to `photo.ARW.copy-N.photon.json`; there
/// is no second image file. Readers that only know `<photo>.photon.json` never see the copies.
public enum VirtualCopy {
    static let marker = ".copy-"

    /// The id (and sidecar stem) of copy `index` of `master`.
    public static func id(for master: URL, index: Int) -> URL {
        master.deletingLastPathComponent().appendingPathComponent(master.lastPathComponent + marker + "\(index)", isDirectory: false)
    }

    /// The sidecar that holds copy `index` of `master`.
    public static func sidecarURL(for master: URL, index: Int) -> URL { Sidecar.url(for: id(for: master, index: index)) }

    /// The master and copy number of a virtual copy's id; nil for anything else (a real photo).
    public static func parse(_ id: URL) -> (master: URL, index: Int)? {
        let name = id.lastPathComponent
        guard let r = name.range(of: marker, options: .backwards),
              let n = Int(name[r.upperBound...]), n > 0, String(n) == name[r.upperBound...] else { return nil }
        let photo = String(name[..<r.lowerBound])
        let ext = (photo as NSString).pathExtension.lowercased()
        guard PhotoScanner.lists(ext) else { return nil }
        return (id.deletingLastPathComponent().appendingPathComponent(photo, isDirectory: false), n)
    }

    /// The master photo of an id (the id itself for a real photo).
    public static func master(of id: URL) -> URL { parse(id)?.master ?? id }

    /// Copy numbers of `master` that have a sidecar among `names` (a listing of its folder), ascending.
    static func indices(of master: URL, in names: [String]) -> [Int] {
        let prefix = master.lastPathComponent + marker
        return names.compactMap { name -> Int? in
            guard name.hasPrefix(prefix), name.hasSuffix(Sidecar.suffix) else { return nil }
            let mid = name.dropFirst(prefix.count).dropLast(Sidecar.suffix.count)
            guard let n = Int(mid), n > 0, String(n) == mid else { return nil }
            return n
        }.sorted()
    }

    /// Every photo's copy numbers among `names` (a listing of one folder), by the photo's file
    /// name, ascending: the same as `indices(of:in:)` for each photo, in one pass.
    static func indicesByPhoto(in names: [String]) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for name in names where name.hasSuffix(Sidecar.suffix) {
            let stem = name.dropLast(Sidecar.suffix.count)
            // the copy number follows the last marker (a number can't contain one)
            guard let r = stem.range(of: marker, options: .backwards) else { continue }
            let mid = stem[r.upperBound...]
            guard let n = Int(mid), n > 0, String(n) == mid else { continue }
            out[String(stem[..<r.lowerBound]), default: []].append(n)
        }
        for k in out.keys { out[k]!.sort() }
        return out
    }

    /// Copy numbers of `master` saved on disk, ascending.
    public static func indices(of master: URL) -> [Int] {
        indices(of: master, in: (try? FileManager.default.contentsOfDirectory(atPath: master.deletingLastPathComponent().path)) ?? [])
    }

    /// Export file name stem for an item: `photo` or `photo-copy-1`.
    public static func exportStem(_ item: PhotoItem) -> String {
        item.master.deletingPathExtension().lastPathComponent + (item.copyIndex.map { "-copy-\($0)" } ?? "")
    }
}

public enum PhotoScanner {
    public static let rasterExtensions: Set<String> = ["jpg", "jpeg", "heic", "tif", "tiff", "png"]
    public static let rawExtensions: Set<String> = ["arw", "dng", "cr2", "cr3", "nef", "raf", "orf", "rw2"]

    /// Photoshop files, listed like Lightroom Classic does (their flat picture shows). Never a RAW's partner:
    /// one with its name was made from it.
    public static let layeredExtensions: Set<String> = ["psd"]

    /// Which raster file pairs with a RAW, best first.
    static let companionPreference = ["jpg", "jpeg", "heic", "tif", "tiff", "png"]

    /// True if `url` is, or is inside, a `.photon` document package (or a Remove-fill folder):
    /// the files in there are a document's embedded copies, never photos of their own.
    public static func isInsidePackage(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { ($0 as NSString).pathExtension.lowercased() == DocumentPackage.pathExtension }
    }

    /// The photos in `folder`. With `virtualCopies`, each photo's virtual copies follow it.
    /// `.photon` packages are skipped, and nothing inside one is ever listed. A JPEG (or other
    /// raster) with a RAW's name is that RAW's partner unless `separateJPEGs` (Lightroom's
    /// "Treat JPEG files next to raw files as separate photos", off by default).
    public static func scan(_ folder: URL, virtualCopies: Bool = false,
                            separateJPEGs: Bool = LibraryPreferences.separateJPEGs) throws -> [PhotoItem] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        if isInsidePackage(folder) { return [] }
        var raws: [String: URL] = [:]
        var rasters: [String: [URL]] = [:]
        var clips: [URL] = []
        for name in names where !name.hasPrefix(".") && (name as NSString).pathExtension.lowercased() != DocumentPackage.pathExtension {
            let ext = (name as NSString).pathExtension.lowercased()
            let key = (name as NSString).deletingPathExtension.lowercased()
            let url = folder.appendingPathComponent(name)
            if rawExtensions.contains(ext) {
                if raws[key] == nil { raws[key] = url } else { rasters[key, default: []].append(url) }   // 2nd RAW stands alone
            } else if rasterExtensions.contains(ext) {
                rasters[key, default: []].append(url)
            } else if videoExtensions.contains(ext) || layeredExtensions.contains(ext) {
                clips.append(url)               // never half of a pair, also with a photo's name (a Live Photo's)
            }
        }
        var items: [PhotoItem] = []
        var standaloneRaws: [URL] = []
        for (key, raw) in raws {
            var list = rasters[key] ?? []
            // pick one companion; every other raster with that name is its own photo
            let rank = { (u: URL) in companionPreference.firstIndex(of: u.pathExtension.lowercased()) ?? 99 }
            list.sort { rank($0) < rank($1) }
            let companion = separateJPEGs ? nil : list.first.flatMap { rawExtensions.contains($0.pathExtension.lowercased()) ? nil : $0 }
            if let companion { list.removeAll { $0 == companion } }
            items.append(PhotoItem(master: raw, companion: companion))
            for extra in list {
                if rawExtensions.contains(extra.pathExtension.lowercased()) { standaloneRaws.append(extra) } else { items.append(PhotoItem(master: extra)) }
            }
            rasters[key] = nil
        }
        items += standaloneRaws.map { PhotoItem(master: $0) }
        items += rasters.values.flatMap { $0 }.map { PhotoItem(master: $0) }
        items += clips.map { PhotoItem(master: $0) }
        if virtualCopies {
            // each photo's copies from one pass over the names (asking per photo went over every
            // name for every photo: seconds for a 5,000-photo folder)
            let copies = VirtualCopy.indicesByPhoto(in: names)
            if !copies.isEmpty {
                items += items.flatMap { item in (copies[item.master.lastPathComponent] ?? []).map { item.virtualCopy($0) } }
            }
        }
        return inOrder(items)
    }

    /// Photos as a folder lists them: by name, each one's virtual copies after it.
    public static func inOrder(_ items: [PhotoItem]) -> [PhotoItem] {
        // the names and paths worked out once, not in every comparison
        let keyed = items.map { (item: $0, name: $0.master.lastPathComponent, path: $0.master.path) }
        return keyed.sorted {
            let c = $0.name.localizedStandardCompare($1.name)
            if c != .orderedSame { return c == .orderedAscending }
            if $0.path != $1.path { return $0.path < $1.path }
            return ($0.item.copyIndex ?? 0) < ($1.item.copyIndex ?? 0)
        }.map(\.item)
    }
}

extension PhotoScanner {
    /// Every file that goes with a photo when it's moved to the Trash, the photo first: its JPEG
    /// partner, its edits and its virtual copies', its Remove fills, and its `.xmp` (and .thm,
    /// .wav), unless another photo of that name stays and they're its too. Left behind, they would
    /// be taken up by the next photo of the same name (cameras start their numbers over).
    public static func files(of item: PhotoItem) -> [URL] {
        let dir = item.master.deletingLastPathComponent(), fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        var out = [item.master] + [item.companion].compactMap { $0 }
        for v in [item.master] + VirtualCopy.indices(of: item.master, in: names).map({ VirtualCopy.id(for: item.master, index: $0) }) {
            out += [Sidecar.url(for: v), Sidecar.legacyURL(for: v)]
        }
        out.append(FillStore.folder(for: item.master))
        let stem = item.displayName.lowercased(), going = Set([item.master, item.companion].compactMap { $0?.lastPathComponent })
        let shared = names.contains { n in
            let ext = (n as NSString).pathExtension.lowercased()
            return !going.contains(n) && !n.hasPrefix(".") && (n as NSString).deletingPathExtension.lowercased() == stem
                && lists(ext)
        }
        if !shared { out += PhotoImporter.sidecars(of: item.master, in: names) }
        if let c = item.companion { out += PhotoImporter.sidecars(of: c, in: names).filter { !out.contains($0) } }
        return out.filter { fm.fileExists(atPath: $0.path) }
    }

    /// The Photoshop-mode documents (`.photon` packages with a document.json) in `folder`, by name.
    public static func documents(in folder: URL) -> [URL] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter {
            !$0.hasPrefix(".") && ($0 as NSString).pathExtension.lowercased() == DocumentPackage.pathExtension
        }
        return names.map { folder.appendingPathComponent($0, isDirectory: true) }
            .filter { DocumentPackage.isDocument($0) && fm.fileExists(atPath: $0.appendingPathComponent("document.json").path) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// The photo a document was made from, read cheaply from its document.json (nil if none).
    public static func documentSource(_ package: URL) -> String? {
        struct Head: Decodable { var source: String? }
        guard let data = try? Data(contentsOf: package.appendingPathComponent("document.json")) else { return nil }
        return (try? JSONDecoder().decode(Head.self, from: data))?.source
    }
}
