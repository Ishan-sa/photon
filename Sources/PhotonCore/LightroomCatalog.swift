import Foundation
import ImageIO

/// A Lightroom Classic catalog (`.lrcat`), read from a private copy: its folders, photos and virtual copies,
/// develop settings, snapshots, collections, keywords and stacks. The catalog is never written to or opened in
/// place. Tables or columns an older or newer catalog doesn't have read as empty.
///
/// Everything but the develop settings, snapshots and XMP is read when it's opened; those are looked up photo by photo.
public final class LightroomCatalog: @unchecked Sendable {
    /// A top folder of Lightroom's Folders panel.
    public struct Root: Sendable, Hashable, Identifiable {
        public var id: Int64
        /// Where Lightroom says it is ("/Users/sam/Pictures/", or a Windows path).
        public var path: String
        public var name: String
        /// The same from the catalog's folder ("../Pictures/").
        public var relative: String?
        /// On a drive of its own, which may not be connected.
        public var volume: String? {
            let p = path.split(separator: "/")
            return p.count > 1 && p[0] == "Volumes" ? String(p[1]) : nil
        }
    }

    public struct Photo: Sendable, Identifiable {
        public var id: Int64
        /// Lightroom's own id for it, the same whatever else changes.
        public var key: String
        public var root: Int64
        /// Its folder inside the root ("2026/May/", or nothing).
        public var folder: String
        public var name: String
        /// The photo this is a virtual copy of.
        public var master: Int64?
        public var copyName: String?
        public var rating: Int
        /// 1 flagged, -1 rejected.
        public var pick: Int
        public var label: String
        /// "RAW", "DNG", "JPG", "TIFF", "PSD", "PNG", "HEIC", "VIDEO"…
        public var format: String
        /// How the picture is turned, in Lightroom's two letters ("AB": as it was taken).
        public var orientation: String?
        /// The size in pixels, before it's turned.
        public var width: Double, height: Double
        /// Its capture time was changed in Lightroom.
        public var retimed: Bool
        var developRow: Int64?, xmpRow: Int64?
        /// A clip's trim and poster frame.
        var clip: VideoEdits?
    }

    /// A photo's develop settings, as Lightroom's table.
    public struct Develop: Sendable {
        public var text: String
        /// Whether Lightroom calls the photo adjusted (nil: it hasn't worked it out).
        public var adjusted: Bool?
        /// The finished picture's size.
        public var cropped: (width: Double, height: Double)?
    }

    public struct Collection: Sendable, Identifiable {
        public enum Kind: Sendable, Equatable {
            case collection, set, smart, quick
            /// A saved slideshow, print, book or web gallery.
            case creation(String)
        }
        public var id: Int64
        public var name: String
        public var kind: Kind
        public var parent: Int64?
        /// Its photos, in its own order.
        public var photos: [Int64]
        /// A smart collection's rules (Lightroom's table).
        public var rules: String?
        /// Its own stacks: Lightroom shows them only here.
        public var stacks: [Stack] = []
    }

    public struct Keyword: Sendable, Identifiable {
        public var id: Int64
        public var name: String
        public var parent: Int64?
        public var synonyms: [String]
        public var export: Bool, exportContaining: Bool, exportSynonyms: Bool
        public var isPerson: Bool
    }

    public struct Stack: Sendable {
        public var key: String
        public var collapsed: Bool
        /// From the top of the stack down.
        public var photos: [Int64]
    }

    public struct Snapshot: Sendable {
        public var key: String
        public var name: String
        public var text: String
    }

    public let url: URL
    /// The same for a catalog however it's moved or renamed.
    public let key: String
    /// Lightroom has it open: its newest changes may not be in the copy.
    public let isOpenInLightroom: Bool
    /// "14" for a Lightroom Classic 14 catalog; nil when it doesn't say.
    public let version: String?
    public let roots: [Root]
    public let photos: [Photo]
    public let collections: [Collection]
    public let publishServices: [PublishService]
    public let keywords: [Keyword]
    /// Photo → its keywords.
    public let photoKeywords: [Int64: [Int64]]
    public let stacks: [Stack]
    public let locations: [Int64: GPSLocation]
    public let captions: [Int64: (caption: String?, copyright: String?)]
    /// Photo → how many snapshots it has.
    public let snapshotCounts: [Int64: Int]
    /// What a catalog can hold that Photon has no place for: how many of each.
    public let extras: Extras
    /// Photo → the faces on it that are named or were drawn.
    public let faces: [Int64: [Face]]
    public struct Face: Sendable, Equatable {
        /// In fractions of the photo's stored pixels, from the top left.
        public var rect: CGRect
        /// Whose it is: a keyword.
        public var keyword: Int64?
    }
    public struct Extras: Sendable, Equatable { public var historySteps = 0, publishedCollections = 0, collectionStacks = 0, faces = 0 }

    private let db: LightroomCatalogDatabase

    public init(_ url: URL, isCancelled: () -> Bool = { false }) throws {
        let url = url.standardizedFileURL
        let db = try LightroomCatalogDatabase(copying: url)
        func stop() throws { if isCancelled() { throw LightroomCatalogError.cancelled } }
        try stop()
        self.db = db
        self.url = url
        isOpenInLightroom = FileManager.default.fileExists(atPath: url.path + ".lock") || FileManager.default.fileExists(atPath: url.path + "-lock")
        var variables: [String: String] = [:]
        try db.read("Adobe_variablesTable", ["name", "value"], "WHERE name IN ('Adobe_DBVersion', 'Adobe_storeProviderID', 'AgLibraryKeyword_rootTagID')") { r in
            if let n = r.text(0) { variables[n] = r.text(1) }
        }
        key = variables["Adobe_storeProviderID"].flatMap { $0.isEmpty ? nil : $0 } ?? url.path
        // 1400000 is 14.0, 1100000 is 11.0
        version = variables["Adobe_DBVersion"].flatMap(Int.init).map { String($0 / 100_000) }

        var roots: [Root] = []
        try db.read("AgLibraryRootFolder", ["id_local", "absolutePath", "name", "relativePathFromCatalog"]) { r in
            guard let id = r.int(0), let p = r.text(1), !p.isEmpty else { return }
            roots.append(Root(id: id, path: p.hasSuffix("/") ? p : p + "/", name: r.text(2) ?? "", relative: r.text(3)))
        }
        self.roots = roots

        var folders: [Int64: (root: Int64, path: String)] = [:]
        try db.read("AgLibraryFolder", ["id_local", "rootFolder", "pathFromRoot"]) { r in
            if let id = r.int(0), let root = r.int(1) { folders[id] = (root, r.text(2) ?? "") }
        }
        var files: [Int64: (folder: Int64, name: String)] = [:]
        try db.read("AgLibraryFile", ["id_local", "folder", "idx_filename", "baseName", "extension"]) { r in
            guard let id = r.int(0), let f = r.int(1) else { return }
            var name = r.text(2) ?? ""
            if name.isEmpty { name = [r.text(3) ?? "", r.text(4) ?? ""].filter { !$0.isEmpty }.joined(separator: ".") }
            files[id] = (f, name)
        }
        try stop()
        var develop: [Int64: Int64] = [:], xmp: [Int64: Int64] = [:]
        try db.read("Adobe_imageDevelopSettings", ["id_local", "image"]) { r in if let i = r.int(1) { develop[i] = r.int(0) } }
        try db.read("Adobe_AdditionalMetadata", ["id_local", "image"]) { r in if let i = r.int(1) { xmp[i] = r.int(0) } }
        // a clip's trim and poster frame, as fractions of a second ("0000000000000050/0000000000000025")
        var clips: [Int64: VideoEdits] = [:]
        try db.read("AgVideoInfo", ["image", "trim_start", "trim_end", "poster_frame", "poster_frame_set_by_user", "duration"]) { r in
            func seconds(_ i: Int) -> Double? {
                let n = (r.text(i) ?? "").split(separator: "/").compactMap { Double($0) }
                guard n.count == 2, n[1] > 0, n[0] > 0 else { return nil }
                return (n[0] / n[1]).within(1e7)
            }
            guard let id = r.int(0) else { return }
            var v = VideoEdits(trimStart: seconds(1), trimEnd: seconds(2), poster: r.bool(4) ? seconds(3) : nil)
            if let e = v.trimEnd, let d = seconds(5), e >= d - 0.0005 { v.trimEnd = nil }
            if !v.isDefault { clips[id] = v }
        }
        var photos: [Photo] = []
        try db.read("Adobe_images", ["id_local", "id_global", "rootFile", "masterImage", "copyName", "rating", "pick", "colorLabels", "fileFormat", "orientation",
                                     "fileWidth", "fileHeight", "captureTime", "originalCaptureTime"], "ORDER BY id_local") { r in
            guard let id = r.int(0), let f = r.int(2).flatMap({ files[$0] }), let folder = folders[f.folder], !f.name.isEmpty else { return }
            // (a name or folder that would lead out of its root is a damaged one)
            guard !f.name.contains("/"), !folder.path.split(separator: "/").contains("..") else { return }
            let taken = r.text(12) ?? "", first = r.text(13) ?? ""
            photos.append(Photo(id: id, key: r.text(1) ?? String(id), root: folder.root, folder: folder.path, name: f.name, master: r.int(3),
                                copyName: r.text(4), rating: LibraryMetadata.clamp(Int(r.number(5) ?? 0)), pick: Int((r.number(6) ?? 0).within(1)),
                                label: r.text(7) ?? "", format: (r.text(8) ?? "").uppercased(), orientation: r.text(9),
                                width: max(r.number(10) ?? 0, 0), height: max(r.number(11) ?? 0, 0),
                                retimed: !first.isEmpty && !taken.isEmpty && taken.prefix(19) != first.prefix(19), developRow: develop[id], xmpRow: xmp[id], clip: clips[id]))
        }
        self.photos = photos
        try stop()

        var members: [Int64: [Int64]] = [:], order: [(c: Int64, p: Int64, at: String)] = []
        try db.read("AgLibraryCollectionImage", ["collection", "image", "positionInCollection"], "ORDER BY id_local") { r in
            if let c = r.int(0), let p = r.int(1) { order.append((c, p, r.text(2) ?? "")) }
        }
        // (stable: photos without a place of their own stay as they were added)
        for (_, o) in order.enumerated().sorted(by: { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }) { members[o.c, default: []].append(o.p) }
        var held: [Int64: [(Int64, Double)]] = [:], stacksIn: [Int64: [Stack]] = [:]
        try db.read("AgLibraryCollectionStackImage", ["stack", "image", "position"]) { r in if let s = r.int(0), let i = r.int(1) { held[s, default: []].append((i, r.number(2) ?? .infinity)) } }
        try db.read("AgLibraryCollectionStack", ["id_local", "id_global", "collapsed", "collection"], "ORDER BY id_local") { r in
            guard let id = r.int(0), let c = r.int(3), let p = held[id], p.count > 1 else { return }
            stacksIn[c, default: []].append(Stack(key: r.text(1) ?? String(id), collapsed: r.bool(2), photos: p.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)))
        }
        var rules: [Int64: String] = [:]
        try db.read("AgLibraryCollectionContent", ["collection", "content", "owningModule"]) { r in
            if let c = r.int(0), r.text(2) == "ag.library.smart_collection" { rules[c] = r.unpacked(1) }
        }
        var collections: [Collection] = []
        try db.read("AgLibraryCollection", ["id_local", "creationId", "name", "parent", "systemOnly"], "ORDER BY id_local") { r in
            guard let id = r.int(0) else { return }
            let kind = r.text(1) ?? "", system = (r.number(4) ?? 0) != 0, name = r.text(2) ?? ""
            let k: Collection.Kind
            if kind.hasSuffix(".smart_collection") { k = .smart }
            else if kind.hasSuffix(".group") { k = .set }
            else if kind.isEmpty || kind == "com.adobe.ag.library.collection" { k = system ? .quick : .collection }
            else { k = .creation(kind.split(separator: ".").last.map(String.init) ?? kind) }
            // the unsaved slideshow and the like are Lightroom's own scratch paper
            if system, k != .quick { return }
            if k == .quick, name.lowercased() != "quick collection" { return }
            collections.append(Collection(id: id, name: name, kind: k, parent: r.int(3), photos: members[id] ?? [], rules: rules[id], stacks: stacksIn[id] ?? []))
        }
        self.collections = collections
        publishServices = try Self.publishServices(db)

        var synonyms: [Int64: [String]] = [:]
        try db.read("AgLibraryKeywordSynonym", ["keyword", "name"], "ORDER BY id_local") { r in if let k = r.int(0), let n = r.text(1) { synonyms[k, default: []].append(n) } }
        var keywords: [Keyword] = []
        let top = variables["AgLibraryKeyword_rootTagID"].flatMap { Double($0) }.map { Int64($0.within(9e15)) }
        try db.read("AgLibraryKeyword", ["id_local", "name", "parent", "includeOnExport", "includeParents", "includeSynonyms", "keywordType"], "ORDER BY id_local") { r in
            guard let id = r.int(0), id != top, let n = r.text(1), !n.isEmpty else { return }
            func on(_ i: Int) -> Bool { r.number(i).map { $0 != 0 } ?? true }
            keywords.append(Keyword(id: id, name: n, parent: r.int(2) == top ? nil : r.int(2), synonyms: synonyms[id] ?? [],
                                    export: on(3), exportContaining: on(4), exportSynonyms: on(5), isPerson: r.text(6) == "person"))
        }
        self.keywords = keywords
        var tagged: [Int64: [Int64]] = [:]
        try db.read("AgLibraryKeywordImage", ["image", "tag"], "ORDER BY id_local") { r in if let i = r.int(0), let t = r.int(1) { tagged[i, default: []].append(t) } }
        photoKeywords = tagged
        try stop()

        var piles: [Int64: [(Int64, Double)]] = [:]
        try db.read("AgLibraryFolderStackImage", ["stack", "image", "position"]) { r in if let s = r.int(0), let i = r.int(1) { piles[s, default: []].append((i, r.number(2) ?? .infinity)) } }
        var stacks: [Stack] = []
        try db.read("AgLibraryFolderStack", ["id_local", "id_global", "collapsed"], "ORDER BY id_local") { r in
            guard let id = r.int(0), let p = piles[id], p.count > 1 else { return }
            stacks.append(Stack(key: r.text(1) ?? String(id), collapsed: r.bool(2), photos: p.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)))
        }
        self.stacks = stacks

        var places: [Int64: GPSLocation] = [:]
        try db.read("AgHarvestedExifMetadata", ["image", "gpsLatitude", "gpsLongitude", "hasGPS"]) { r in
            if let i = r.int(0), let a = r.number(1), let o = r.number(2), r.number(3) != 0 { places[i] = GPSLocation(latitude: a, longitude: o) }
        }
        locations = places
        var texts: [Int64: (caption: String?, copyright: String?)] = [:]
        try db.read("AgLibraryIPTC", ["image", "caption", "copyright"]) { r in
            let c = r.text(1).flatMap { $0.isEmpty ? nil : $0 }, o = r.text(2).flatMap { $0.isEmpty ? nil : $0 }
            if let i = r.int(0), c != nil || o != nil { texts[i] = (c, o) }
        }
        captions = texts
        var snaps: [Int64: Int] = [:]
        try db.read("Adobe_libraryImageDevelopSnapshot", ["image"]) { r in if let i = r.int(0) { snaps[i, default: 0] += 1 } }
        snapshotCounts = snaps
        // who each face was said to be (one only suggested isn't anybody yet)
        var who: [Int64: Int64] = [:]
        try db.read("AgLibraryKeywordFace", ["face", "tag", "userPick", "userReject"], "ORDER BY id_local") { r in
            if let f = r.int(0), let t = r.int(1), r.number(2) ?? 0 != 0, r.number(3) ?? 0 == 0 { who[f] = t }
        }
        var faces: [Int64: [Face]] = [:]
        try db.read("AgLibraryFace", ["id_local", "image", "tl_x", "tl_y", "tr_x", "tr_y", "bl_x", "bl_y", "br_x", "br_y"], "ORDER BY id_local") { r in
            guard let id = r.int(0), let image = r.int(1), let tag = who[id] else { return }
            let x = [2, 4, 6, 8].compactMap { r.number($0) }, y = [3, 5, 7, 9].compactMap { r.number($0) }
            guard x.count == 4, y.count == 4, (x + y).allSatisfy({ $0 > -0.5 && $0 < 1.5 }) else { return }
            let b = CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            if !b.isNull, b.width > 0.001, b.height > 0.001 { faces[image, default: []].append(Face(rect: b, keyword: tag)) }
        }
        self.faces = faces
        extras = Extras(historySteps: db.count("Adobe_libraryImageDevelopHistoryStep"),
                        publishedCollections: db.count("AgLibraryPublishedCollection", db.has("AgLibraryPublishedCollection", "creationId") ? "WHERE creationId NOT LIKE '%group%' AND creationId NOT LIKE '%.service.connection'" : ""),
                        collectionStacks: stacksIn.values.joined().count - collections.reduce(0) { $0 + ($1.kind == .quick ? 0 : $1.stacks.count) }, faces: db.count("AgLibraryFace"))
    }

    // MARK: Photo by photo

    public func develop(_ p: Photo) -> Develop? {
        guard let row = p.developRow else { return nil }
        var out: Develop?
        try? db.read("Adobe_imageDevelopSettings", ["text", "hasDevelopAdjustments", "croppedWidth", "croppedHeight"], "WHERE id_local = ?", [row]) { r in
            guard let t = r.unpacked(0), !t.isEmpty else { return }
            let a = r.number(1), w = r.number(2) ?? 0, h = r.number(3) ?? 0
            out = Develop(text: t, adjusted: a == 1 ? true : a == 0 ? false : nil, cropped: w > 0 && h > 0 ? (w, h) : nil)
        }
        return out
    }

    /// Oldest first.
    public func snapshots(_ p: Photo) -> [Snapshot] {
        guard snapshotCounts[p.id] != nil else { return [] }
        var out: [Snapshot] = []
        try? db.read("Adobe_libraryImageDevelopSnapshot", ["id_global", "name", "text"], "WHERE image = ? ORDER BY id_local", [p.id]) { r in
            if let t = r.unpacked(2), !t.isEmpty { out.append(Snapshot(key: r.text(0) ?? "", name: r.text(1) ?? "", text: t)) }
        }
        return out
    }

    /// The photo's metadata as an XMP packet.
    public func xmp(_ p: Photo) -> Data? {
        guard let row = p.xmpRow else { return nil }
        var out: Data?
        try? db.read("Adobe_AdditionalMetadata", ["xmp"], "WHERE id_local = ?", [row]) { r in out = r.unpacked(0).flatMap { $0.isEmpty ? nil : Data($0.utf8) } }
        return out
    }

    // MARK: Where the photos are

    /// The root's folder on this Mac: where it was moved to, where Lightroom says, or the same place seen from the
    /// catalog (a catalog moved along with its photos). nil when it isn't there.
    public func folder(of root: Root, moved: [String: URL] = [:]) -> URL? {
        let fm = FileManager.default
        func there(_ u: URL) -> URL? {
            var d: ObjCBool = false
            return fm.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue ? u.standardizedFileURL : nil
        }
        if let m = moved[root.path] { return there(m) }
        if let u = there(URL(fileURLWithPath: root.path, isDirectory: true)) { return u }
        guard let r = root.relative, !r.isEmpty else { return nil }
        return there(url.deletingLastPathComponent().appendingPathComponent(r, isDirectory: true))
    }

    /// How many folders have photos in them.
    public var folderCount: Int { Set(photos.map { "\($0.root) \($0.folder)" }).count }

    /// A root moved to `place`, and the other missing ones that moved along with it.
    public func relocating(_ root: Root, to place: URL, with moved: [String: URL] = [:]) -> [String: URL] {
        var out = moved
        out[root.path] = place.standardizedFileURL
        var a = root.path.split(separator: "/").map(String.init), b = place.standardizedFileURL.path.split(separator: "/").map(String.init)
        while let x = a.last, x == b.last { a.removeLast(); b.removeLast() }
        guard !a.isEmpty else { return out }
        let from = "/" + a.joined(separator: "/") + "/", to = "/" + b.joined(separator: "/")
        for r in roots where out[r.path] == nil && r.path.hasPrefix(from) && folder(of: r, moved: moved) == nil {
            let u = URL(fileURLWithPath: to + "/" + r.path.dropFirst(from.count), isDirectory: true)
            var d: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &d), d.boolValue { out[r.path] = u.standardizedFileURL }
        }
        return out
    }
}

// MARK: - Finding catalogs

/// The Lightroom Classic catalogs on this Mac.
public enum LightroomCatalogFinder {
    public struct Found: Sendable, Equatable, Identifiable {
        public var url: URL
        public var size: Int64?
        public var modified: Date?
        /// The one Lightroom opened last.
        public var isLast: Bool
        /// False: Lightroom names it, but it's in a place macOS asks about first, so nothing has looked.
        public var isChecked: Bool
        public var id: String { url.path }
    }

    /// In `~/Pictures/Lightroom` (and `~/Pictures`), and what Lightroom's own preferences name. Folders macOS asks the
    /// person about (Desktop, Documents, Downloads, other drives, iCloud) aren't looked in: a catalog there that
    /// Lightroom names is listed unchecked.
    public static func find(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Found] {
        let fm = FileManager.default
        let pictures = home.appending(path: "Pictures", directoryHint: .isDirectory)
        var urls: [URL] = [], last: String?
        let prefs = home.appending(path: "Library/Preferences", directoryHint: .isDirectory)
        for name in ((try? fm.contentsOfDirectory(atPath: prefs.path)) ?? []).filter({ $0.hasPrefix("com.adobe.LightroomClassic") && $0.hasSuffix(".plist") }).sorted(by: >) {
            guard let d = try? Data(contentsOf: prefs.appendingPathComponent(name)),
                  let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { continue }
            let named = catalogs(in: p, home: home)
            if last == nil { last = named.first?.path }
            urls += named
        }
        // the usual places, one folder deep
        for dir in [pictures.appending(path: "Lightroom", directoryHint: .isDirectory), pictures] {
            for n in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where !n.hasPrefix(".") {
                let u = dir.appendingPathComponent(n)
                if n.lowercased().hasSuffix(".lrcat") { urls.append(u) }
                else if dir.lastPathComponent == "Lightroom" || n.lowercased().contains("lightroom") {
                    guard (n as NSString).pathExtension.isEmpty else { continue }
                    urls += ((try? fm.contentsOfDirectory(atPath: u.path)) ?? []).filter { $0.lowercased().hasSuffix(".lrcat") }.sorted().map { u.appendingPathComponent($0) }
                }
            }
        }
        var seen = Set<String>()
        let list = urls.map(\.standardizedFileURL).filter { seen.insert($0.path.lowercased()).inserted }.compactMap { u -> Found? in
            guard !asksFirst(u, home: home) else { return Found(url: u, size: nil, modified: nil, isLast: u.path == last, isChecked: false) }
            guard let a = try? fm.attributesOfItem(atPath: u.path), a[.type] as? FileAttributeType == .typeRegular else { return nil }
            return Found(url: u, size: (a[.size] as? NSNumber)?.int64Value, modified: a[.modificationDate] as? Date, isLast: u.path == last, isChecked: true)
        }
        return list.enumerated().sorted { a, b in
            if a.element.isLast != b.element.isLast { return a.element.isLast }
            let x = a.element.modified ?? .distantPast, y = b.element.modified ?? .distantPast
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }

    /// The catalogs Lightroom's preferences name, the last one opened first: `libraryToLoad20` holds a path,
    /// `recentLibraries20` a Lua list of them (the number is the version's).
    static func catalogs(in prefs: [String: Any], home: URL) -> [URL] {
        var out: [String] = []
        for k in prefs.keys.sorted(by: >) where k.hasPrefix("libraryToLoad") { if let s = prefs[k] as? String { out.append(s) } }
        for k in prefs.keys.sorted(by: >) where k.hasPrefix("recentLibraries") {
            guard let s = prefs[k] as? String else { continue }
            var p = LuaParser(s)
            out += ((try? p.document())?.array ?? []).compactMap(\.string)
        }
        return out.filter { $0.lowercased().hasSuffix(".lrcat") }.map { URL(fileURLWithPath: $0.hasPrefix("~/") ? home.path + $0.dropFirst() : $0).standardizedFileURL }
    }

    /// Whether macOS asks the person before an app may look there.
    static func asksFirst(_ u: URL, home: URL) -> Bool {
        let p = u.path, h = home.path
        return ["/Volumes/", h + "/Desktop/", h + "/Documents/", h + "/Downloads/", h + "/Library/Mobile Documents/", h + "/Library/CloudStorage/"].contains { p.hasPrefix($0) }
    }
}
