import CryptoKit
import Foundation

// Lightroom Classic's Publish Services: a folder on disk (its Hard Drive service) that's kept the
// same as the published folders put together in Photon. Publish exports the photos that are new or
// were changed since they were published, under the names they have there, and takes away the ones
// that were removed. Kept in `publish.json` in Photon's library folder, next to `collections.json`.

/// A photo as it was published last.
public struct PublishedFile: Codable, Equatable, Sendable {
    /// The photo's key (`CollectionLibrary.key`).
    public var photo: String
    /// The file's name in its folder.
    public var name: String
    /// What the photo's edits and metadata were; empty: marked to publish again.
    public var stamp: String
    /// What the service's settings were, and the part of them that makes names.
    public var settings: String
    public var naming: String
    public var date: Date
}

/// A publish service: where it publishes to, its export settings, and its published folders.
public struct PublishService: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// The folder the published folders are in.
    public var path: String
    public var options: ExportOptions
    /// Published folders (collections), published smart folders and published folder sets.
    public var folders: CollectionLibrary
    /// What's been published, by published folder (its id's string).
    public var published: [String: [PublishedFile]]
    /// Where each published folder's files are, under `path`: it may have a new name since.
    public var places: [String: String]

    public init(id: UUID = UUID(), name: String, path: String, options: ExportOptions = ExportOptions(), folders: CollectionLibrary = CollectionLibrary()) {
        self.id = id; self.name = name; self.path = path; self.options = options; self.folders = folders
        published = [:]; places = [:]
    }

    private enum CodingKeys: String, CodingKey { case id, name, path, options, folders, published, places }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        path = try c.decode(String.self, forKey: .path)
        options = try c.decode(ExportOptions.self, forKey: .options)
        folders = try c.decode(CollectionLibrary.self, forKey: .folders)
        published = (try c.decodeIfPresent([String: [PublishedFile]].self, forKey: .published)) ?? [:]
        places = (try c.decodeIfPresent([String: String].self, forKey: .places)) ?? [:]
    }

    public var root: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true) }

    public func files(_ id: UUID) -> [PublishedFile] { published[id.uuidString] ?? [] }

    /// Where a published folder goes, under `path`: its name, inside its sets'.
    public func place(_ id: UUID) -> String {
        var parts: [String] = [], cur = folders[id], n = 0
        while let c = cur, n < 64 { parts.insert(Self.fileName(c.name), at: 0); cur = c.parent.flatMap { folders[$0] }; n += 1 }
        return parts.joined(separator: "/")
    }

    /// A name that can be a folder's, and never leads out of it.
    static func fileName(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasPrefix(".") { t.removeFirst() }
        return t.isEmpty ? "Untitled" : String(t.prefix(120))
    }

    var settingsStamp: String { PublishStamp.hash(options, but: ["existing"]) }
    var namingStamp: String { PublishStamp.hash(options, only: ["naming", "suffix", "uppercaseExtension"]) }
}

/// Everything in the Publish Services panel, as saved.
public struct PublishLibrary: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = PublishLibrary.currentVersion
    public var services: [PublishService] = []
    public init() {}

    private enum CodingKeys: String, CodingKey { case version, services }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        services = (try? c.decodeIfPresent(LossyArray<PublishService>.self, forKey: .services))?.values ?? []
    }

    public subscript(id: UUID) -> PublishService? {
        get { services.first { $0.id == id } }
        set { if let i = services.firstIndex(where: { $0.id == id }) { if let newValue { services[i] = newValue } else { services.remove(at: i) } } }
    }

    public func find(_ name: String) -> PublishService? {
        let n = name.trimmingCharacters(in: .whitespaces)
        return UUID(uuidString: n).flatMap { self[$0] } ?? services.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }
    }

    /// The service a published folder is in.
    public func service(of folder: UUID) -> PublishService? { services.first { $0.folders[folder] != nil } }

    private func check(_ name: String, but id: UUID? = nil) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw CollectionError.emptyName }
        guard !services.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { throw PublishError.taken(n) }
        return n
    }

    /// Set Up…: a new service, with one published folder in it as Lightroom starts it with.
    @discardableResult public mutating func create(_ name: String, path: URL, options: ExportOptions, first: String? = "Photos") throws -> UUID {
        var s = PublishService(name: try check(name), path: path.standardizedFileURL.path, options: options)
        if let p = options.naming?.problem { throw PublishError.other(p) }
        if let first { try s.folders.create(first, kind: .collection) }
        services.append(s)
        return s.id
    }

    /// Edit Settings…. Another folder: nothing has been published there yet; the files in the old one stay.
    public mutating func edit(_ id: UUID, name: String? = nil, path: URL? = nil, options: ExportOptions? = nil) throws {
        guard var s = self[id] else { throw PublishError.noService(id.uuidString) }
        if let name { s.name = try check(name, but: id) }
        if let p = options?.naming?.problem { throw PublishError.other(p) }
        if let options { s.options = options }
        if let path, path.standardizedFileURL.path != s.root.standardizedFileURL.path { s.path = path.standardizedFileURL.path; s.published = [:]; s.places = [:] }
        self[id] = s
    }

    /// Photos moved to the Trash leave every published folder; their files go with the next Publish.
    /// Locate: a photo that was moved, and the ones that moved with it, in every published folder that
    /// has them. What's published of them stays published. Returns how many were found.
    @discardableResult public mutating func locate(_ key: String, at place: URL) -> Int {
        var all = Set<String>()
        for i in services.indices {
            let moved = services[i].folders.found(key, at: place)
            all.formUnion(moved.keys)
            guard !moved.isEmpty else { continue }
            services[i].published = services[i].published.mapValues { $0.map { var f = $0; f.photo = moved[f.photo] ?? f.photo; return f } }
        }
        return all.count
    }

    public mutating func removeEverywhere(_ photos: [URL]) { for i in services.indices { services[i].folders.removeEverywhere(photos) } }
}

public enum PublishError: Error, LocalizedError, Equatable {
    case taken(String), noService(String), away(String), folderThere(String), other(String)
    public var errorDescription: String? {
        switch self {
        case .taken(let n): "There's already a publish service named “\(n)”."
        case .noService(let n): "No publish service “\(n)”."
        case .away(let p): "“\(p)” can't be found. Connect its drive, or choose the folder again in Edit Settings."
        case .folderThere(let n): "There's another folder named “\(n)” there already. Rename the published folder, or move that one."
        case .other(let s): s
        }
    }
}

public struct PublishStore: Sendable {
    public let folder: URL
    public init(folder: URL = LibraryOrderStore.defaultFolder) { self.folder = folder }
    public var file: URL { folder.appending(path: "publish.json", directoryHint: .notDirectory) }

    public func load() -> PublishLibrary {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(PublishLibrary.self, from: $0) } ?? PublishLibrary()
    }

    /// Reads, changes and saves (only when it changed); another program doing the same waits its turn.
    @discardableResult public func update<T>(_ body: (inout PublishLibrary) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var lib = load()
            let before = lib, r = try body(&lib)
            if lib != before {
                lib.version = PublishLibrary.currentVersion
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try LibraryFile.write(try enc.encode(lib), to: file, replacing: PublishLibrary.self) { $0.version <= PublishLibrary.currentVersion }
            }
            return r
        }
    }
}

/// What a photo or a set of settings was, in a few letters.
enum PublishStamp {
    private static func object<T: Encodable>(_ v: T) -> Any { (try? JSONEncoder().encode(v)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [String: Any]() }

    /// Only what differs from `plain`: a setting a newer Photon adds doesn't change every photo.
    private static func difference(_ a: Any, _ plain: Any?) -> Any? {
        guard let d = a as? [String: Any] else { return (a as? NSObject) == (plain as? NSObject) ? nil : a }
        let p = plain as? [String: Any], out = d.compactMapValues { $0 }.reduce(into: [String: Any]()) { r, e in if let v = difference(e.value, p?[e.key]) { r[e.key] = v } }
        return out.isEmpty && p != nil ? nil : out
    }

    private static func digest(_ o: [String: Any]) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return SHA256.hash(data: d).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func hash(_ o: ExportOptions, but: [String] = [], only: [String]? = nil) -> String {
        let all = difference(object(o), object(ExportOptions())) as? [String: Any] ?? [:]
        return digest(all.filter { !but.contains($0.key) && only?.contains($0.key) ?? true })
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [URL: (files: String, hash: String)] = [:]

    /// `hash`, from memory when none of the photo's files have been written since.
    static func current(_ item: PhotoItem) throws -> String {
        let base = item.master.deletingPathExtension()
        let files = ([Sidecar.url(for: item.id), Sidecar.legacyURL(for: item.id), item.master, base.appendingPathExtension("xmp"), item.master.appendingPathExtension("xmp")] + [item.companion].compactMap { $0 })
            .map { SafeFiles.stamp($0) ?? "-" }.joined(separator: "|")
        if let k = lock.withLock({ known[item.id] }), k.files == files { return k.hash }
        let h = try hash(item)
        lock.withLock { if known.count > 50_000 { known = [:] }; known[item.id] = (files, h) }
        return h
    }

    /// The photo's file, its edits, and the metadata an export can carry (not its flag, stack or Quick Collection).
    static func hash(_ item: PhotoItem) throws -> String {
        // (looking never moves a sidecar that can't be read aside, as loading it does)
        guard let s = Sidecar.peekOrXMP(for: item.id) ?? (Sidecar.hasFile(for: item.id) ? nil : EditSettings()) else { throw SidecarError.cannotRead(item.id) }
        var m = LibraryMetadataXMP.shown(for: item.id), plain = LibraryMetadata()
        m.flag = .none; m.quick = false; m.stack = nil
        plain.flag = .none
        let at = (try? FileManager.default.attributesOfItem(atPath: item.master.path)) ?? [:]
        return digest(["edits": difference(object(s), object(EditSettings())) ?? [String: Any](), "marks": difference(object(m), object(plain)) ?? [String: Any](),
                       "size": at[.size] as? Int ?? 0, "date": Int((at[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)])
    }
}

/// A published folder's photos, sorted as Lightroom shows them.
public struct PublishStatus: Sendable {
    /// New Photos to Publish.
    public var new: [PhotoItem] = []
    /// Modified Photos to Re-Publish.
    public var modified: [PhotoItem] = []
    /// Published Photos.
    public var published: [PhotoItem] = []
    /// Deleted Photos to Remove: files of photos that aren't in the folder any more.
    public var removed: [PublishedFile] = []
    /// Photos in it that can't be found now; what's published of them stays.
    public var missing: [String] = []
    /// Edits that can't be read: not published as if there were none.
    public var unread: [(photo: PhotoItem, why: String)] = []
    var stamps: [URL: String] = [:]
    public init() {}

    public var photos: [PhotoItem] { new + modified + published + unread.map(\.photo) }
    public var toDo: Int { new.count + modified.count + removed.count }
}

public enum Publisher {
    /// What Publish would do in a published folder. `known`: the folders smart folders look through.
    public static func status(_ id: UUID, in s: PublishService, known: [String]? = nil, cache: SmartCatalog.FactsCache? = nil) -> PublishStatus {
        guard let c = s.folders[id], c.kind != .set else { return PublishStatus() }
        var out = PublishStatus(), here = Set<String>(), old: [String: PublishedFile] = [:]
        for f in s.files(id) { old[f.photo] = f }
        let items: [PhotoItem]
        if c.kind == .smart {
            let lib = CollectionStore().load(), rules = c.rules ?? SmartRuleGroup(), ctx = SmartContext(keywords: KeywordChains(KeywordStore().load()))
            let all = SmartCatalog.items(inFolders: known ?? lib.catalogFolders)
            let match = Set(SmartCatalog.facts(all, needs: rules.needs, membership: lib.membership, cache: cache).filter { rules.matches($0, ctx) }.map(\.id))
            items = all.filter { match.contains($0.id) }
        } else { items = SmartCatalog.items(of: c) }
        let settings = s.settingsStamp, dir = s.root.appendingPathComponent(s.places[id.uuidString] ?? s.place(id), isDirectory: true)
        let files = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []), reachable = FileManager.default.fileExists(atPath: s.root.path)
        for it in items {
            let k = CollectionLibrary.key(it.id)
            here.insert(k)
            do {
                let now = try PublishStamp.current(it)
                out.stamps[it.id] = now
                guard let was = old[k] else { out.new.append(it); continue }
                // a published file somebody took away is made again (not when the whole folder is away)
                let same = was.stamp == now && was.settings == settings && (!reachable || files.contains(was.name))
                if same { out.published.append(it) } else { out.modified.append(it) }
            } catch { out.unread.append((it, error.localizedDescription)) }
        }
        let wanted = Set(c.photos)
        out.missing = c.kind == .collection ? c.photos.filter { !here.contains($0) } : []
        for f in s.files(id) where !here.contains(f.photo) && !wanted.contains(f.photo) {
            // a smart folder's photo on a drive that isn't connected is still in it
            if c.kind == .smart, !FileManager.default.fileExists(atPath: (f.photo as NSString).deletingLastPathComponent) { out.missing.append(f.photo) } else { out.removed.append(f) }
        }
        return out
    }

    public struct Report: Sendable {
        public var folder: URL
        public var added = 0, updated = 0, removed = 0
        /// Photos that weren't published, and why.
        public var failed: [ExportResult] = []
        public var cancelled = false
    }

    /// Takes a published file away: to the Trash (never deleted for good).
    nonisolated(unsafe) public static var discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// Publish: makes the folder on disk what the published folder is. `again`: Republish, every photo.
    /// What's done is saved as it goes, so one that's stopped goes on where it was.
    public static func publish(_ id: UUID, store: PublishStore = PublishStore(), again: Bool = false, known: [String]? = nil,
                               cancelled: @escaping @Sendable () -> Bool = { false }, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> Report {
        guard let s = store.load().service(of: id), let c = s.folders[id], c.kind != .set else { throw PublishError.other("There's no such published folder.") }
        let fm = FileManager.default, root = s.root, key = id.uuidString, place = s.place(id), dir = root.appendingPathComponent(place, isDirectory: true)
        if !fm.fileExists(atPath: root.path) {
            // a drive that isn't connected: nothing is made where it was
            guard s.published.values.allSatisfy(\.isEmpty), fm.fileExists(atPath: root.deletingLastPathComponent().path) else { throw PublishError.away(s.path) }
            try FileHygiene.makeDirectory(root)
        }
        // it has a new name, or is in another set: so do its files
        if let was = s.places[key], was != place {
            let from = root.appendingPathComponent(was, isDirectory: true)
            if fm.fileExists(atPath: from.path) {
                guard !fm.fileExists(atPath: dir.path) || SafeFiles.same(from, dir) else { throw PublishError.folderThere(place) }
                try FileHygiene.makeDirectory(dir.deletingLastPathComponent())
                try fm.moveItem(at: from, to: dir)
                tidy(from.deletingLastPathComponent(), under: root)
            }
        }
        try store.update { $0[s.id]?.places[key] = place }

        var report = Report(folder: dir)
        let st = status(id, in: store.load()[s.id] ?? s, known: known), record = Record(store, s.id, key)
        report.failed = st.unread.map { ExportResult(name: $0.photo.displayName, error: $0.why) }
        for f in st.removed {
            if cancelled() { report.cancelled = true; return report }
            let u = dir.appendingPathComponent(f.name)
            do {
                if fm.fileExists(atPath: u.path) { try discard(u) }
                record.forget(f.photo)
                report.removed += 1
            } catch { report.failed.append(ExportResult(name: f.name, error: "It couldn't be moved to the Trash: \(error.localizedDescription)")) }
        }
        try record.save()

        let old = Dictionary(s.files(id).map { ($0.photo, $0) }, uniquingKeysWith: { $1 }), settings = s.settingsStamp, naming = s.namingStamp
        let redo = st.modified + (again ? st.published : [])
        // the ones that keep their names, and the ones that get one
        var keep: [(PhotoItem, String)] = [], fresh: [PhotoItem] = [], leave: [String: String] = [:]
        for it in redo {
            guard let was = old[CollectionLibrary.key(it.id)] else { fresh.append(it); continue }
            let name = (was.name as NSString).deletingPathExtension + "." + s.options.fileExtension(for: it)
            if was.naming == naming, name == was.name || !fm.fileExists(atPath: dir.appendingPathComponent(name).path) { keep.append((it, name)) } else { fresh.append(it) }
            leave[was.photo] = was.name
        }
        fresh += st.new
        let total = keep.count + fresh.count, stamps = st.stamps, left = leave
        guard total > 0 else { return report }
        let done = Tally()
        let finish: @Sendable (PhotoItem, ExportResult) -> Void = { it, r in
            if r.error == nil {
                let k = CollectionLibrary.key(it.id)
                // under another name now: the old file goes
                if let o = left[k], o.lowercased() != r.name.lowercased() {
                    let u = dir.appendingPathComponent(o)
                    if FileManager.default.fileExists(atPath: u.path) { try? discard(u) }
                }
                record.note(PublishedFile(photo: k, name: r.name, stamp: stamps[it.id] ?? "", settings: settings, naming: naming, date: Date()))
            }
            progress(done.count(it, r, again: left[CollectionLibrary.key(it.id)] != nil), total)
        }
        func jobs(_ l: [PhotoItem]) throws -> [ExportJob] { try l.map { ExportJob(item: $0, settings: try Sidecar.loadOrXMP(for: $0.id) ?? EditSettings()) } }
        if !keep.isEmpty {
            let list = keep.map(\.0)
            _ = await try Exporter(options: s.options).run(try jobs(list), to: dir, existing: .replace, names: keep.map(\.1), cancelled: cancelled, each: { finish(list[$0], $1) })
        }
        if !fresh.isEmpty, !cancelled() {
            var o = s.options
            // photos published later go on counting
            o.naming?.start += max(0, s.files(id).count - st.removed.count - (redo.count - keep.count))
            let list = fresh
            _ = await try Exporter(options: o).run(try jobs(list), to: dir, existing: .rename, cancelled: cancelled, each: { finish(list[$0], $1) })
        }
        try record.save()
        report.added = done.added; report.updated = done.updated; report.failed += done.failed
        report.cancelled = cancelled() && done.added + done.updated + done.failed.count < total
        return report
    }

    /// Mark as Up-To-Date (`current`), or Mark to Republish: for photos that have been published.
    public static func mark(_ photos: [URL], current: Bool, in id: UUID, store: PublishStore = PublishStore()) throws -> Int {
        let keys = Set(photos.map(CollectionLibrary.key))
        guard let s = store.load().service(of: id) else { throw PublishError.other("There's no such published folder.") }
        var now: [String: String] = [:]
        if current { for it in status(id, in: s).photos { let k = CollectionLibrary.key(it.id); if keys.contains(k) { now[k] = try PublishStamp.current(it) } } }
        return try store.update { lib in
            guard var s = lib[s.id] else { return 0 }
            var files = s.files(id), n = 0
            for i in files.indices where keys.contains(files[i].photo) {
                if current { guard let t = now[files[i].photo] else { continue }; files[i].stamp = t; files[i].settings = s.settingsStamp } else { files[i].stamp = "" }
                n += 1
            }
            s.published[id.uuidString] = files
            lib[s.id] = s
            return n
        }
    }

    /// Deletes a published folder, smart folder or set. Its files go to the Trash (as Lightroom deletes
    /// them), the folders only when nothing else is in them.
    @discardableResult public static func delete(_ id: UUID, store: PublishStore = PublishStore()) throws -> Int {
        guard let s = store.load().service(of: id) else { throw PublishError.other("There's no such published folder.") }
        let ids = [id] + s.folders.descendants(of: id).map(\.id), fm = FileManager.default
        if !fm.fileExists(atPath: s.root.path), ids.contains(where: { !s.files($0).isEmpty }) { throw PublishError.away(s.path) }
        var n = 0
        for i in ids {
            guard let p = s.places[i.uuidString] else { continue }
            let dir = s.root.appendingPathComponent(p, isDirectory: true)
            for f in s.files(i) {
                let u = dir.appendingPathComponent(f.name)
                if fm.fileExists(atPath: u.path) { try discard(u); n += 1 }
            }
            tidy(dir, under: s.root)
        }
        try store.update { lib in
            guard var s = lib[s.id] else { return }
            s.folders.delete(id)
            for i in ids { s.published[i.uuidString] = nil; s.places[i.uuidString] = nil }
            lib[s.id] = s
        }
        return n
    }

    /// Removes folders with nothing left in them, up to `root`, which stays.
    private static func tidy(_ dir: URL, under root: URL) {
        var d = dir.standardizedFileURL
        while d.path.hasPrefix(root.standardizedFileURL.path + "/") {
            let left = (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? ["?"]
            guard left.allSatisfy({ $0 == ".DS_Store" }) else { return }
            if !left.isEmpty { try? FileManager.default.removeItem(at: d.appendingPathComponent(".DS_Store")) }
            guard rmdir(d.path) == 0 else { return }
            d = d.deletingLastPathComponent().standardizedFileURL
        }
    }

    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var added = 0, updated = 0, failed: [ExportResult] = []
        func count(_ it: PhotoItem, _ r: ExportResult, again: Bool) -> Int {
            lock.withLock {
                if r.error != nil { failed.append(r) } else if again { updated += 1 } else { added += 1 }
                return added + updated + failed.count
            }
        }
    }

    /// What a run has published so far, saved every other second.
    private final class Record: @unchecked Sendable {
        private let lock = NSLock(), store: PublishStore, service: UUID, folder: String
        private var made: [String: PublishedFile?] = [:], saved = Date()
        init(_ s: PublishStore, _ service: UUID, _ folder: String) { store = s; self.service = service; self.folder = folder }
        func note(_ f: PublishedFile) { change(f.photo, f) }
        func forget(_ photo: String) { change(photo, nil) }
        private func change(_ k: String, _ f: PublishedFile?) {
            lock.withLock { made[k] = .some(f) }
            if lock.withLock({ Date().timeIntervalSince(saved) > 2 }) { try? save() }
        }
        func save() throws {
            let new = lock.withLock { () -> [String: PublishedFile?] in defer { made = [:]; saved = Date() }; return made }
            guard !new.isEmpty else { return }
            try store.update { lib in
                guard var s = lib[service] else { return }
                var files = s.published[folder] ?? []
                files.removeAll { new[$0.photo] != nil }
                files += new.values.compactMap { $0 }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                s.published[folder] = files
                lib[service] = s
            }
        }
    }
}
