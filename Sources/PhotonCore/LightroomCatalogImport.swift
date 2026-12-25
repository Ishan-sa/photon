import CryptoKit
import Foundation
import ImageIO

/// What to bring over from a Lightroom Classic catalog.
public struct LightroomImportOptions: Sendable, Equatable {
    // kept in Photon's library folder
    public var folders = true, collections = true, smartCollections = true, keywords = true
    /// Publish services: a Hard Drive one as Photon's own, others as collections.
    public var publishServices = true
    /// Photon keeps what belongs to a photo (edits, stars, titles, virtual copies…) in a small file beside it. Off
    /// until the person says yes: nothing is written into the photo folders.
    public var writeSidecars = false
    public var marks = true, develop = true, virtualCopies = true, snapshots = true, stacks = true
    /// Lightroom gives every RAW some sharpening and colour noise reduction to start with. On, photos nobody
    /// edited get those too; off, they start as Photon's do.
    public var startingSettings = false
    /// Folders that aren't where the catalog says: Lightroom's path → where they are now.
    public var moved: [String: URL] = [:]
    public init() {}
}

/// What an import did (or, tried out, would do).
public struct LightroomImportReport: Sendable, Equatable {
    public struct Count: Sendable, Equatable, Identifiable { public var name: String, count: Int; public var id: String { name } }
    /// A folder of the catalog, and whether its photos are there.
    public struct Folder: Sendable, Equatable, Identifiable {
        public var path: String, photos: Int
        /// Where it was found (nil: it isn't there).
        public var found: URL?
        /// Photos of it that aren't there though the folder is.
        public var missing = 0
        /// The drive it was on, when that isn't connected.
        public var offline: String?
        public var id: String { path }
    }
    public var tried = false, cancelled = false
    /// In the catalog.
    public var photos = 0, virtualCopies = 0
    public var folders: [Folder] = []
    // what went (or would go) beside the photos
    public var sidecars = 0, folderCount = 0
    public var edited = 0, marked = 0, copies = 0, snapshots = 0, stacks = 0
    // and into the library
    public var collections = 0, sets = 0, smartCollections = 0, collectionPhotos = 0, keywords = 0
    /// `publishedPhotos`: already published by Lightroom, and still so in Photon.
    public var publishServices = 0, publishFolders = 0, publishedPhotos = 0
    /// Changed in both programs since the last import: Photon's stayed.
    public var kept = 0
    /// Photos (and virtual copies) that already have all of it.
    public var unchanged = 0
    /// Settings and other things that stay in Lightroom, most first: Photon has no place for them, or (Point Color,
    /// Guided Upright, Color Range masks, the Remove tool's areas) can't read them from a catalog.
    public var dropped: [Count] = []
    /// What came, but was worked out again and may look a little different.
    public var approximate: [Count] = []
    public var failures: [String] = []
    public var failureCount = 0

    public var missingFolders: [Folder] { folders.filter { $0.found == nil } }
    /// Photos the import couldn't reach.
    public var missingPhotos: Int { folders.reduce(0) { $0 + ($1.found == nil ? $1.photos : $1.missing) } }
}

/// What earlier imports brought over, so that the next one adds what's new and leaves what was changed or
/// deleted in Photon alone: `lightroom-import.json` in Photon's library folder.
struct LightroomLedger: Codable {
    struct Photo: Codable {
        /// Lightroom's develop settings then, and Photon's made from them.
        var lightroom: String?, photon: String?
        var marks: LibraryMetadata?
        /// A virtual copy's number.
        var copy: Int?
        var snapshots: [String]?
    }
    struct Collection: Codable {
        var id: UUID
        var photos: [String] = []
        /// The stacks in it that came.
        var stacks: [String]?
    }
    struct Catalog: Codable {
        var photos: [String: Photo] = [:], collections: [String: Collection] = [:], keywords: Set<String> = []
        /// Publish services and their folders.
        var published: [String: Collection] = [:]
        init() {}
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            photos = (try? c.decodeIfPresent([String: Photo].self, forKey: .photos)) ?? [:]
            collections = (try? c.decodeIfPresent([String: Collection].self, forKey: .collections)) ?? [:]
            keywords = (try? c.decodeIfPresent(Set<String>.self, forKey: .keywords)) ?? []
            published = (try? c.decodeIfPresent([String: Collection].self, forKey: .published)) ?? [:]
        }
    }
    var version = 1
    var catalogs: [String: Catalog] = [:]
}

/// Brings a Lightroom Classic catalog into Photon's library and the photos' sidecars. The catalog and the photos
/// themselves are only read. Trying it out goes the same way without writing.
public final class LightroomImporter {
    public let catalog: LightroomCatalog
    public let options: LightroomImportOptions
    let library: URL
    var report = LightroomImportReport()
    var ledger = LightroomLedger.Catalog()
    var dropped: [String: Int] = [:], approximate: [String: Int] = [:]
    /// Each photo of the catalog as Photon knows it, once found.
    private(set) var places: [Int64: URL] = [:]
    private var tags: [Int64: String] = [:]
    private var touched = Set<String>()

    public init(_ catalog: LightroomCatalog, options: LightroomImportOptions = .init(), library: URL = LibraryOrderStore.defaultFolder) {
        self.catalog = catalog; self.options = options; self.library = library
    }

    private var ledgerFile: URL { library.appending(path: "lightroom-import.json", directoryHint: .notDirectory) }

    /// `dryRun`: works everything out and writes nothing. `progress`: photos done, of how many. Cancelled, it keeps what
    /// it did, and the next run goes on from there.
    public func run(dryRun: Bool = false, progress: (Int, Int) -> Void = { _, _ in }, isCancelled: () -> Bool = { false }) throws -> LightroomImportReport {
        report = LightroomImportReport(); report.tried = dryRun
        dropped = [:]; approximate = [:]; places = [:]; touched = []
        report.virtualCopies = catalog.photos.filter { $0.master != nil }.count
        report.photos = catalog.photos.count - report.virtualCopies
        let store = try loadLedger()
        ledger = store.catalogs[catalog.key] ?? .init()
        find()
        nameKeywords()
        try sidecars(dryRun: dryRun, progress: progress, isCancelled: isCancelled)
        if isCancelled() { report.cancelled = true } else { try libraryFiles(dryRun: dryRun) }
        if !dryRun { try saveLedger() }
        extras()
        func list(_ d: [String: Int]) -> [LightroomImportReport.Count] {
            d.map { .init(name: $0.key, count: $0.value) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
        }
        report.dropped = list(dropped); report.approximate = list(approximate)
        report.folderCount = touched.count
        return report
    }

    /// What the catalog alone tells: how much there is and what won't come across, without looking in its folders.
    public static func survey(_ catalog: LightroomCatalog, isCancelled: () -> Bool = { false }) -> (dropped: [LightroomImportReport.Count], edited: Int) {
        var names: [String: Int] = [:], edited = 0
        for p in catalog.photos {
            if isCancelled() { break }
            guard let d = catalog.develop(p), d.adjusted != false else { continue }
            guard var r = LightroomDevelop.convert(d.text, photo: .init(p, d)), d.adjusted == true || !r.isStarting else { continue }
            if p.format == "VIDEO" { r.forVideo() }
            edited += 1
            for n in r.dropped { names[n, default: 0] += 1 }
        }
        return (names.map { .init(name: $0.key, count: $0.value) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }, edited)
    }

    // MARK: The ledger

    private func loadLedger() throws -> LightroomLedger {
        guard FileManager.default.fileExists(atPath: ledgerFile.path) else { return LightroomLedger() }
        guard let d = try? Data(contentsOf: ledgerFile) else { throw SafeFiles.Refusal.unreadable(ledgerFile) }
        // (one that can't be read is kept when it's replaced; without it an import only fills what's empty)
        return (try? JSONDecoder().decode(LightroomLedger.self, from: d)) ?? LightroomLedger()
    }

    private func saveLedger() throws {
        try FileLock.hold(ledgerFile) {
            var l = try loadLedger()
            l.catalogs[catalog.key] = ledger
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try LibraryFile.write(try enc.encode(l), to: ledgerFile, replacing: LightroomLedger.self) { $0.version <= 1 }
        }
    }

    static func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }
    static func hash(_ e: EditSettings) -> String {
        // (a layer's id is made anew each time)
        var e = e
        for i in e.layers.indices { e.layers[i].id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return hash(String(decoding: (try? enc.encode(e)) ?? Data(), as: UTF8.self))
    }

    // MARK: Finding the photos

    private static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }

    private func find() {
        let fm = FileManager.default
        var roots: [Int64: Int] = [:]
        for r in catalog.roots {
            var f = LightroomImportReport.Folder(path: r.path, photos: 0, found: catalog.folder(of: r, moved: options.moved))
            if f.found == nil, let v = r.volume, !fm.fileExists(atPath: "/Volumes/" + v) { f.offline = v }
            roots[r.id] = report.folders.count
            report.folders.append(f)
        }
        var listings: [String: [String: String]] = [:]
        for p in catalog.photos {
            guard let i = roots[p.root] else { continue }
            if p.master == nil { report.folders[i].photos += 1 }
            let ext = (p.name as NSString).pathExtension.lowercased()
            guard PhotoScanner.lists(ext) else {
                if p.master == nil { dropped[p.format == "VIDEO" ? "Videos" : "\(ext.isEmpty ? p.format : ext.uppercased()) files (Photon doesn't open them as photos)", default: 0] += 1 }
                continue
            }
            guard let root = report.folders[i].found else { continue }
            let dir = p.folder.isEmpty ? root : root.appendingPathComponent(p.folder, isDirectory: true)
            if listings[dir.path] == nil {
                listings[dir.path] = Dictionary(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).map { (Self.key($0), $0) }, uniquingKeysWith: { a, _ in a })
            }
            if let n = listings[dir.path]![Self.key(p.name)] { places[p.id] = dir.appendingPathComponent(n, isDirectory: false) } else if p.master == nil { report.folders[i].missing += 1 }
        }
        report.folders.removeAll { $0.photos == 0 }
    }

    // MARK: Keywords

    /// Lightroom's keywords by the names Photon's list can hold: each name once, whatever it's inside.
    private func nameKeywords() {
        var seen: [String: String] = [:]
        tags = [:]
        for k in catalog.keywords {
            let clean = k.name.components(separatedBy: CharacterSet(charactersIn: ",;|<>\n\t")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            guard !clean.isEmpty else { continue }
            if let same = seen[KeywordList.key(clean)] { tags[k.id] = same } else { seen[KeywordList.key(clean)] = clean; tags[k.id] = clean }
        }
    }

    // MARK: Beside the photos

    /// Lightroom's label names, and Bridge's (a catalog keeps the text of the set that was in use).
    static func label(_ text: String) -> ColorLabel? {
        let l = ColorLabel(xmp: text)
        if l != .none { return l }
        return ["select": .red, "second": .yellow, "approved": .green, "review": .blue, "to do": .purple][text.trimmingCharacters(in: .whitespaces).lowercased()]
    }

    private func sidecars(dryRun: Bool, progress: (Int, Int) -> Void, isCancelled: () -> Bool) throws {
        let quick = Set(catalog.collections.filter { $0.kind == .quick }.flatMap(\.photos))
        guard options.writeSidecars else {
            if options.collections, !quick.isEmpty { dropped["Quick Collection photos (kept beside the photos)", default: 0] += quick.count }
            // virtual copies have a place only once they're written; ones an earlier run made are known
            for p in catalog.photos {
                guard p.master != nil, let u = places[p.id] else { continue }
                places[p.id] = ledger.photos[p.key]?.copy.map { VirtualCopy.id(for: u, index: $0) }
            }
            return
        }
        var stacks: [Int64: PhotoStack] = [:]
        if options.stacks {
            for s in catalog.stacks {
                let there = s.photos.filter { id in places[id] != nil }
                guard there.count > 1 else { continue }
                for (i, p) in there.enumerated() { stacks[p] = PhotoStack(id: "lr-" + s.key, top: i == 0, collapsed: s.collapsed, place: i) }
            }
        }
        // the numbers virtual copies have already
        var numbers: [URL: Set<Int>] = [:]
        for p in catalog.photos where p.master != nil {
            guard let u = places[p.id] else { continue }
            if numbers[u] == nil { numbers[u] = Set(VirtualCopy.indices(of: u)) }
            if let n = ledger.photos[p.key]?.copy { numbers[u]!.insert(n) }
        }
        let list = catalog.photos.filter { places[$0.id] != nil }
        var stacked = Set<String>()
        for (done, p) in list.enumerated() {
            if done % 20 == 0 { progress(done, list.count) }
            if isCancelled() { report.cancelled = true; return }
            if !dryRun, done % 200 == 199 { try saveLedger() }
            let file = places[p.id]!
            var id = file, number: Int?
            if p.master != nil {
                guard options.virtualCopies else { places[p.id] = nil; continue }
                if let n = ledger.photos[p.key]?.copy { number = n } else {
                    // "Copy 2" stays number 2 when it's free
                    let named = p.copyName.flatMap { $0.hasPrefix("Copy ") ? Int($0.dropFirst(5)) : nil }.flatMap { $0 > 0 && $0 < 10_000 && String($0) == p.copyName!.dropFirst(5) ? $0 : nil }
                    if let n = named, !numbers[file]!.contains(n) { number = n } else { number = (numbers[file]!.max() ?? 0) + 1 }
                    if named == nil, let n = p.copyName, !n.isEmpty { dropped["Virtual copy names", default: 0] += 1 }
                }
                numbers[file]!.insert(number!)
                id = VirtualCopy.id(for: file, index: number!)
                places[p.id] = id
            }
            do {
                try autoreleasepool {
                    try FileLock.hold(Sidecar.url(for: id)) {
                        try one(p, file: file, id: id, number: number, stack: stacks[p.id], quick: quick.contains(p.id), dryRun: dryRun)
                    }
                }
                if let s = stacks[p.id], stacked.insert(s.id).inserted { report.stacks += 1 }
            } catch {
                report.failureCount += 1
                if report.failures.count < 20 { report.failures.append("\(id.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        progress(list.count, list.count)
    }

    private func one(_ p: LightroomCatalog.Photo, file: URL, id: URL, number: Int?, stack: PhotoStack?, quick: Bool, dryRun: Bool) throws {
        let isCopy = number != nil
        let old: Sidecar.Document?
        if Sidecar.hasFile(for: id) {
            let u = FileManager.default.fileExists(atPath: Sidecar.url(for: id).path) ? Sidecar.url(for: id) : Sidecar.legacyURL(for: id)
            guard let d = try? Data(contentsOf: u) else { throw SidecarError.cannotRead(id) }
            guard let doc = try? JSONDecoder().decode(Sidecar.Document.self, from: d) else { throw SidecarError.damaged(id) }
            old = doc
        } else { old = nil }
        let last = ledger.photos[p.key]
        // a virtual copy deleted in Photon stays deleted
        if isCopy, last?.copy != nil, old == nil { places[p.id] = nil; return }
        var now = last ?? LightroomLedger.Photo()
        now.copy = number
        // (a first mark keeps the settings an earlier Lightroom left in the photo's XMP, as Photon's own do)
        var doc = old ?? Sidecar.Document(settings: options.develop || isCopy ? EditSettings() : XMPDevelop.settings(for: file) ?? EditSettings(), snapshots: [])
        var hasEdits = false, isKept = false

        // the develop settings
        let how = options.develop || options.snapshots && catalog.snapshotCounts[p.id] != nil ? catalog.develop(p) : nil
        var exif: Int?
        func photo(_ d: LightroomCatalog.Develop?) -> LightroomDevelop.Photo {
            if exif == nil { exif = Self.orientation(file) }
            var f = LightroomDevelop.Photo(p, d)
            f.file = exif!
            if LightroomDevelop.exif(p.orientation) == nil { f.shown = f.file }
            return f
        }
        if options.develop, let how {
            let text = Self.hash(how.text + (p.orientation ?? "") + (options.startingSettings ? "+" : "") + (p.clip.map { "\($0.trimStart ?? 0) \($0.trimEnd ?? 0) \($0.poster ?? 0)" } ?? ""))
            if last?.lightroom != text {
                let c = LightroomDevelop.convert(how.text, photo: photo(how))
                if c == nil { dropped["Develop settings that couldn't be read", default: 0] += 1 }
                var r = c ?? .init()
                let isClip = PhotoScanner.isVideo(file)
                if isClip { r.forVideo() }
                let isEdited = how.adjusted == true || (how.adjusted == nil && !r.isStarting) || !r.isStarting || p.clip != nil
                if !isEdited, !options.startingSettings {
                    // only how it's turned
                    var e = EditSettings(); e.quarterTurns = r.settings.quarterTurns
                    r.settings = e
                }
                if isClip { r.settings.video = p.clip }
                let was = Self.hash(doc.settings), new = Self.hash(r.settings)
                let isFree = last?.photon.map { $0 == was } ?? (doc.settings.isDefault && doc.snapshots.isEmpty || old == nil)
                if was == new || isFree {
                    if was != new { doc.settings = r.settings }
                    if isEdited {
                        hasEdits = !r.settings.isDefault
                        for n in r.dropped { dropped[n, default: 0] += 1 }
                        for n in r.approximate { approximate[n, default: 0] += 1 }
                    }
                    now.lightroom = text; now.photon = new
                } else { isKept = true; now.lightroom = text; now.photon = last?.photon ?? new }
            }
        }

        if options.snapshots {
            var had = Set(last?.snapshots ?? [])
            for s in catalog.snapshots(p) where !had.contains(s.key) {
                had.insert(s.key)
                let uid = UUID(uuidString: s.key) ?? UUID()
                guard !doc.snapshots.contains(where: { $0.id == uid }), let r = LightroomDevelop.convert(s.text, photo: photo(nil)) else { continue }
                doc.snapshots.append(Snapshot(name: s.name.isEmpty ? "Snapshot" : s.name, settings: PhotoScanner.isVideo(file) ? r.settings.forVideo : r.settings, id: uid))
                report.snapshots += 1
                for n in r.dropped { dropped[n + " (in snapshots)", default: 0] += 1 }
            }
            if !had.isEmpty { now.snapshots = had.sorted() }
        }

        // the marks: what changed in Lightroom since the last import, where it wasn't changed in Photon too
        if options.marks || stack != nil {
            var new = last?.marks ?? LibraryMetadata()
            if options.marks { marks(p, file: file, into: &new); new.quick = quick }
            new.stack = stack
            let current = doc.metadata ?? LibraryMetadata()
            let base = last == nil && doc.metadata != nil ? nil : last?.marks ?? LibraryMetadata()
            // (what Photon only shows from the photo's XMP isn't Photon's own yet)
            let merged = Self.merge(current, from: base, to: new)
            if merged != current {
                doc.metadata = merged
                report.marked += 1
            }
            now.marks = new.isEmpty ? nil : new
        }

        let isNew = old == nil && (isCopy || !doc.settings.isDefault || !doc.snapshots.isEmpty || doc.metadata != nil)
        let isChanged = isNew || old.map { $0.settings != doc.settings || $0.snapshots != doc.snapshots || $0.metadata != doc.metadata } ?? false
        if isChanged {
            if !dryRun { try Sidecar.write(doc.settings, snapshots: doc.snapshots, metadata: doc.metadata, before: doc.before, for: id) }
            report.sidecars += 1
            touched.insert(id.deletingLastPathComponent().path)
            if isCopy, old == nil { report.copies += 1 }
            if hasEdits { report.edited += 1 }
        } else if isKept { report.kept += 1 } else { report.unchanged += 1 }
        if isChanged, isKept { report.kept += 1 }
        if !dryRun { ledger.photos[p.key] = now }
    }

    /// Lightroom's marks for a photo.
    private func marks(_ p: LightroomCatalog.Photo, file: URL, into m: inout LibraryMetadata) {
        m.rating = p.rating
        m.flag = p.pick > 0 ? .pick : p.pick < 0 ? .reject : .none
        m.label = Self.label(p.label) ?? .none
        if m.label == .none, !p.label.isEmpty { dropped["Custom colour labels", default: 0] += 1 }
        m.keywords = (catalog.photoKeywords[p.id] ?? []).compactMap { tags[$0] }
        m.faces = faces(p, file: file)
        // the photo's own texts and location need no keeping
        var t = PhotoTexts()
        if let d = catalog.xmp(p), d.range(of: Data("dc:title".utf8)) != nil || d.range(of: Data("dc:creator".utf8)) != nil, let meta = CGImageMetadataCreateFromXMPData(d as CFData) {
            let x = PhotoTexts(xmp: meta)
            t.title = x.title; t.creator = x.creator
        }
        t.caption = catalog.captions[p.id]?.caption; t.copyright = catalog.captions[p.id]?.copyright
        m.texts = t.isEmpty ? t : t.different(from: PhotoTexts.inFiles(file)).filled
        m.location = nil
        if let l = catalog.locations[p.id] {
            if let own = PhotoLocation.inFiles(file)?.location, own.distance(to: l) < 2 { } else { m.location = .set(l) }
        }
        if p.retimed { dropped["Changed capture times", default: 0] += 1 }
    }

    /// The faces with a name: from the photo's XMP in the catalog when it has them, else from the catalog's own table.
    private func faces(_ p: LightroomCatalog.Photo, file: URL) -> [PhotoFace] {
        guard let list = catalog.faces[p.id] else { return [] }
        let o = Self.orientation(file)
        let named: [PhotoFace] = list.compactMap { f in f.keyword.flatMap { tags[$0] }.map { FaceRegionsXMP.face(f.rect, name: $0, orientation: o) } }
        guard let d = catalog.xmp(p), d.range(of: Data("mwg-rs:".utf8)) != nil, let meta = CGImageMetadataCreateFromXMPData(d as CFData) else { return named }
        let x = FaceRegionsXMP.read(meta, of: file)
        // (its own copy of the XMP says where in a way that's written down)
        return named.map { f in
            guard let n = f.name, let same = x.first(where: { $0.name.map(KeywordList.key) == KeywordList.key(n) }) else { return f }
            var f = same; f.name = n
            return f
        }
    }

    /// `current` with what changed from `base` to `new`, where Photon still has `base`. Without a base (a photo Photon
    /// had marks for before the first import) only what's empty is filled; keywords are added either way.
    static func merge(_ current: LibraryMetadata, from base: LibraryMetadata?, to new: LibraryMetadata) -> LibraryMetadata {
        var m = current
        let empty = LibraryMetadata()
        func take<T: Equatable>(_ path: WritableKeyPath<LibraryMetadata, T>) {
            if m[keyPath: path] == (base ?? empty)[keyPath: path] { m[keyPath: path] = new[keyPath: path] }
        }
        take(\.rating); take(\.flag); take(\.label); take(\.stack); take(\.location)
        take(\.texts.title); take(\.texts.caption); take(\.texts.creator); take(\.texts.copyright)
        if base != nil || new.quick { take(\.quick) }
        if let base, m.keywords == base.keywords { m.keywords = new.keywords } else {
            let had = Set((base?.keywords ?? []).map(KeywordList.key))
            m.keywords += new.keywords.filter { !had.contains(KeywordList.key($0)) }
        }
        if m.faces == (base?.faces ?? []) { m.faces = new.faces } else {
            m.faces += new.faces.filter { f in !(base?.faces ?? []).contains(f) && !m.faces.contains { FaceRects.overlap($0.rect, f.rect) > 0.35 } }
        }
        return m
    }

    /// The way the photo's file says it's turned.
    static func orientation(_ photo: URL) -> Int {
        guard let src = CGImageSourceCreateWithURL(photo as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let o = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int, (1...8).contains(o) else { return 1 }
        return o
    }

    // MARK: In the library

    private func libraryFiles(dryRun: Bool) throws {
        if options.keywords, !catalog.keywords.isEmpty {
            let store = KeywordStore(folder: library)
            if dryRun { var l = store.load(); keywords(&l) } else { try store.update { keywords(&$0) } }
        }
        let services = servicesAsCollections()
        if options.folders || options.collections || options.smartCollections || !services.isEmpty {
            let store = CollectionStore(folder: library)
            // (a library never saved is made by its first look, so a try works on the one it would get)
            if dryRun {
                var l = FileManager.default.fileExists(atPath: store.file.path) ? store.load() : .withDefaults()
                collections(&l, services)
            } else { try store.update { collections(&$0, services) } }
        }
        try publishServices(dryRun: dryRun)
    }

    private func keywords(_ list: inout KeywordList) {
        let byID = Dictionary(catalog.keywords.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var done = Set<Int64>(), inList = Set<String>()
        func add(_ k: LightroomCatalog.Keyword, depth: Int) {
            guard done.insert(k.id).inserted, depth < 100, let name = tags[k.id] else { return }
            let parent = k.parent.flatMap { byID[$0] }
            if let parent { add(parent, depth: depth + 1) }
            let key = KeywordList.key(name)
            guard inList.insert(key).inserted else { dropped["Keywords of the same name in two places (now one)", default: 0] += 1; return }
            // one deleted in Photon stays deleted; one changed there stays as it is
            guard !ledger.keywords.contains(key) else { return }
            ledger.keywords.insert(key)
            var t = KeywordTag(name, parent: parent.flatMap { tags[$0.id] }, synonyms: k.synonyms, export: k.export, exportContaining: k.exportContaining, exportSynonyms: k.exportSynonyms, person: k.isPerson)
            if t.parent.map(KeywordList.key) == key { t.parent = nil }
            if let have = list[name] {
                if have == KeywordTag(have.name), t != KeywordTag(name) { t.name = have.name; if (try? list.edit(have.name, to: t)) != nil { report.keywords += 1 } }
            } else if (try? list.create(t)) != nil { report.keywords += 1 }
        }
        for k in catalog.keywords { add(k, depth: 0) }
    }

    /// `services`: publish services that come as collections (always, whatever else was asked for).
    private func collections(_ lib: inout CollectionLibrary, _ services: [LightroomCatalog.Collection]) {
        let all = catalog.collections + services
        if options.folders { lib.noteFolders(Set(places.values.map { VirtualCopy.master(of: $0).deletingLastPathComponent() }).sorted { $0.path < $1.path }) }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        /// The Photon collection for each of Lightroom's; nil: deleted in Photon, or left out.
        var made: [Int64: UUID?] = [:]
        func add(_ c: LightroomCatalog.Collection, depth: Int) -> UUID? {
            if let m = made[c.id] { return m }
            made[c.id] = .some(nil)
            guard depth < 100 else { return nil }
            var kind = CollectionKind.collection
            switch c.kind {
            case .quick: return nil
            case .set: kind = .set
            case .smart: kind = .smart
            case .collection, .creation: break
            }
            guard c.id < 0 || (kind == .set ? options.collections || options.smartCollections : kind == .smart ? options.smartCollections : options.collections) else { return nil }
            let key = String(c.id)
            if let known = ledger.collections[key] {
                let id = lib[known.id] == nil ? nil : known.id
                made[c.id] = id
                return id
            }
            var parent: UUID?
            if let p = c.parent.flatMap({ byID[$0] }) {
                guard let u = add(p, depth: depth + 1) else { return nil }
                parent = u
            }
            var rules: SmartRuleGroup?
            if kind == .smart {
                guard let t = c.rules, let r = try? LightroomSmartCollection.read(t) else { dropped["Smart collections that couldn't be read", default: 0] += 1; return nil }
                for s in r.skipped { dropped["Smart collection rule: \(s)", default: 0] += 1 }
                if r.rules.items.isEmpty, !r.skipped.isEmpty { dropped["Smart collections with no rule Photon has", default: 0] += 1; return nil }
                rules = r.rules
            }
            if case .creation = c.kind { approximate["Slideshows, prints, books and web galleries (as plain collections)", default: 0] += 1 }
            var name = c.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = "Untitled" }
            func same(_ n: String) -> PhotoCollection? { lib.collections.first { $0.parent == parent && $0.name.caseInsensitiveCompare(n) == .orderedSame } }
            var id: UUID?
            if let s = same(name) {
                if s.kind == kind { id = s.id } else {
                    name += " (Lightroom)"
                    var n = 2
                    let stem = name
                    while same(name) != nil { name = "\(stem) \(n)"; n += 1 }
                }
            }
            if id == nil {
                id = try? lib.create(name, kind: kind, in: parent, rules: rules)
                if id != nil { switch kind { case .collection: report.collections += 1; case .set: report.sets += 1; case .smart: report.smartCollections += 1 } }
            } else if kind == .smart, let i = id, lib[i]?.rules != rules { dropped["Smart collections Photon already has by that name (Photon's stayed)", default: 0] += 1 }
            if let i = id { ledger.collections[key] = .init(id: i) }
            made[c.id] = id
            return id
        }
        for c in all {
            guard let id = add(c, depth: 0), lib[id]?.kind == .collection else { continue }
            var known = ledger.collections[String(c.id)] ?? .init(id: id)
            var had = Set(known.photos)
            let byPhoto = c.photos.compactMap { p in places[p].map { (p, $0) } }
            let new = byPhoto.filter { had.insert(CollectionLibrary.key($0.1)).inserted }.map(\.1)
            report.collectionPhotos += (try? lib.add(new, to: id)) ?? 0
            known.photos += new.map(CollectionLibrary.key)
            if options.stacks { stacks(of: c, in: id, &lib, &known) }
            ledger.collections[String(c.id)] = known
        }
    }

    /// A collection's own stacks, each once: one taken apart in Photon since stays so, and a photo already stacked there too.
    private func stacks(of c: LightroomCatalog.Collection, in id: UUID, _ lib: inout CollectionLibrary, _ known: inout LightroomLedger.Collection) {
        guard !c.stacks.isEmpty, let here = lib[id] else { return }
        let inIt = Set(here.photos), had = Set(known.stacks ?? [])
        for s in c.stacks where !had.contains(s.key) {
            let there = s.photos.compactMap { places[$0] }.filter { let k = CollectionLibrary.key($0); return inIt.contains(k) && here.stacks[k] == nil }
            guard there.count > 1 else { continue }
            try? lib.setStacks(there.enumerated().map { ($1, PhotoStack(id: "lr-" + s.key, top: $0 == 0, collapsed: s.collapsed, place: $0)) }, in: id)
            known.stacks = (known.stacks ?? []) + [s.key]
            report.stacks += 1
        }
    }

    /// What else a catalog holds that doesn't come over.
    private func extras() {
        let x = catalog.extras
        if x.historySteps > 0 { dropped["History steps", default: 0] += x.historySteps }
        if x.publishedCollections > 0, !options.publishServices { dropped["Published collections", default: 0] += x.publishedCollections }
        if x.collectionStacks > 0 { dropped["Stacks inside the Quick Collection and published collections", default: 0] += x.collectionStacks }
        let left = x.faces - catalog.faces.values.reduce(0) { $0 + $1.count }
        if left > 0 { dropped["Faces without a name (People finds them again)", default: 0] += left }
        if !options.writeSidecars, options.collections || options.publishServices {
            let out = Set((options.collections ? catalog.collections.filter { $0.kind != .quick } : []).flatMap(\.photos) + (options.publishServices ? catalog.publishServices.flatMap(\.folders) : []).flatMap(\.photos)), copies = catalog.photos.filter { $0.master != nil && out.contains($0.id) && places[$0.id] == nil }.count
            if copies > 0 { dropped["Virtual copies in collections (they need the files beside the photos)", default: 0] += copies }
        }
    }
}

extension PhotoTexts {
    /// Without the empty ones: Lightroom has nothing there, and the photo's own stays.
    var filled: PhotoTexts {
        var t = self
        for f in Self.fields where t[keyPath: f.path]?.isEmpty == true { t[keyPath: f.path] = nil }
        return t
    }
}

extension LightroomDevelop.Result {
    /// On a clip: only what applies to video, the rest named. (Which way a clip lies is in its file.)
    mutating func forVideo() {
        if !isStarting { for n in settings.notForVideo where n != "Rotation" { dropped.append(n + " (on videos)") } }
        settings = settings.forVideo
    }
}

extension LightroomDevelop.Photo {
    init(_ p: LightroomCatalog.Photo, _ d: LightroomCatalog.Develop?) {
        let turned = LightroomDevelop.exif(p.orientation) ?? 1
        self.init(isRAW: PhotoScanner.rawExtensions.contains((p.name as NSString).pathExtension.lowercased()), width: p.width > 0 ? p.width : 6000, height: p.height > 0 ? p.height : 4000,
                  shown: turned, file: turned, cropped: d?.cropped)
    }
}
