import Foundation

// Lightroom Classic's Collections panel: collections (photos you put together), smart collections
// (photos that match rules), and collection sets that hold both. Kept in Photon's library folder
// (`collections.json` next to `user-order.json`; PHOTON_LIBRARY_DIR moves it), never in the photo
// folders. Photos are referred to by path; see `CollectionLibrary.key`.

public enum CollectionKind: String, Codable, CaseIterable, Sendable {
    case collection, smart, set

    public var label: String {
        switch self {
        case .collection: "Collection"
        case .smart: "Smart Collection"
        case .set: "Collection Set"
        }
    }
}

/// A collection, smart collection or collection set.
public struct PhotoCollection: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: CollectionKind
    /// The collection set it's inside (nil: the top of the panel).
    public var parent: UUID?
    /// A collection's photos (their keys, `CollectionLibrary.key`), in the order they were added.
    public var photos: [String]
    /// A collection's own stacks, by photo: only it shows them, as in Lightroom.
    public var stacks: [String: PhotoStack] = [:]
    /// A smart collection's rules.
    public var rules: SmartRuleGroup?

    public init(id: UUID = UUID(), name: String, kind: CollectionKind, parent: UUID? = nil, photos: [String] = [], stacks: [String: PhotoStack] = [:],
                rules: SmartRuleGroup? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.parent = parent; self.photos = photos; self.stacks = stacks
        self.rules = kind == .smart ? (rules ?? SmartRuleGroup()) : nil
    }

    private enum CodingKeys: String, CodingKey { case id, name, kind, parent, photos, stacks, rules }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decode(String.self, forKey: .name)) ?? "Untitled"
        kind = (try? c.decode(CollectionKind.self, forKey: .kind)) ?? .collection
        parent = try? c.decodeIfPresent(UUID.self, forKey: .parent)
        photos = (try? c.decodeIfPresent([String].self, forKey: .photos)) ?? []
        stacks = (try? c.decodeIfPresent([String: PhotoStack].self, forKey: .stacks)) ?? [:]
        rules = try? c.decodeIfPresent(SmartRuleGroup.self, forKey: .rules)
        if kind == .smart, rules == nil { rules = SmartRuleGroup() }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(parent, forKey: .parent)
        if kind == .collection {
            try c.encode(photos, forKey: .photos)
            if !stacks.isEmpty { try c.encode(stacks, forKey: .stacks) }
        }
        if kind == .smart { try c.encodeIfPresent(rules, forKey: .rules) }
    }
}

extension PhotoCollection {
    /// Photos leave the collection, and its stacks.
    mutating func take(out gone: Set<String>) {
        photos.removeAll { gone.contains($0) }
        if !stacks.isEmpty { stacks = stacks.filter { !gone.contains($0.key) } }
    }

    /// Why photos can't be stacked there (Lightroom: only in a folder or a collection).
    static func noStacks(_ k: CollectionKind) -> String { "Photos can be stacked in a folder or a collection, not in a \(k.label.lowercased())." }
}

public enum CollectionError: Error, LocalizedError, Equatable {
    case emptyName
    case nameTaken(String)
    case notFound(String)
    case notASet(String)
    case wrongKind(String)
    case loop

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Give it a name."
        case .nameTaken(let n): "There's already a collection named “\(n)” there."
        case .notFound(let n): "No collection “\(n)”."
        case .notASet(let n): "“\(n)” isn't a collection set."
        case .wrongKind(let s): s
        case .loop: "A collection set can't go inside itself."
        }
    }
}

/// Everything in the Collections panel, as saved.
public struct CollectionLibrary: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = CollectionLibrary.currentVersion
    public var collections: [PhotoCollection] = []
    /// The target collection (B adds to it); nil = the Quick Collection.
    public var target: UUID?
    /// The Collections panel's sort: by name, or by kind (sets, smart collections, collections).
    public var sortByKind = false
    /// The folders Photon's library knows (opened in Photon, or holding a collection's photos):
    /// what smart collections look through, as Lightroom's look through the catalog.
    public var catalogFolders: [String] = []

    public init(collections: [PhotoCollection] = [], target: UUID? = nil, sortByKind: Bool = false, catalogFolders: [String] = []) {
        self.collections = collections; self.target = target; self.sortByKind = sortByKind; self.catalogFolders = catalogFolders
    }

    private enum CodingKeys: String, CodingKey { case version, collections, target, sortByKind, catalogFolders }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        collections = (try? c.decodeIfPresent(LossyArray<PhotoCollection>.self, forKey: .collections))?.values ?? []
        target = try? c.decodeIfPresent(UUID.self, forKey: .target)
        sortByKind = (try? c.decodeIfPresent(Bool.self, forKey: .sortByKind)) ?? false
        catalogFolders = (try? c.decodeIfPresent([String].self, forKey: .catalogFolders)) ?? []
    }

    // MARK: Photo keys

    /// A photo's key: its path with the folder's symlinks resolved and /private left off, so
    /// /tmp/a.jpg and /private/tmp/a.jpg are the same photo, as `LibrarySort.same` has them
    /// (virtual copies, `photo.jpg.copy-1`, aren't files, so only the folder is resolved).
    public static func key(_ url: URL) -> String {
        let u = url.standardizedFileURL
        return canonical(u.deletingLastPathComponent().path) + "/" + u.lastPathComponent
    }

    public static func folderKey(_ url: URL) -> String { canonical(url.standardizedFileURL.path) }

    /// The path with the part that exists resolved (realpath), then without /private before tmp,
    /// var and etc (the spelling the Finder and `standardizedFileURL` use).
    static func canonical(_ path: String) -> String {
        canonicalLock.lock()
        if let c = canonicalMemo[path] { canonicalLock.unlock(); return c }
        canonicalLock.unlock()
        let c = resolve(path)
        // only folders that exist are remembered (one made later resolves differently)
        guard FileManager.default.fileExists(atPath: path) else { return c }
        canonicalLock.lock()
        if canonicalMemo.count > 20_000 { canonicalMemo = [:] }
        canonicalMemo[path] = c
        canonicalLock.unlock()
        return c
    }
    nonisolated(unsafe) private static var canonicalMemo: [String: String] = [:]
    private static let canonicalLock = NSLock()

    private static func resolve(_ path: String) -> String {
        var head = path, tail: [String] = []
        let fm = FileManager.default
        while head.count > 1, !fm.fileExists(atPath: head) {
            tail.insert((head as NSString).lastPathComponent, at: 0)
            head = (head as NSString).deletingLastPathComponent
        }
        var real = head
        if let r = realpath(head, nil) { real = String(cString: r); free(r) }
        for pre in ["/private/tmp", "/private/var", "/private/etc"] where real == pre || real.hasPrefix(pre + "/") {
            real = String(real.dropFirst("/private".count))
        }
        // the same for a path that only names /private/… but doesn't exist yet
        let joined = tail.isEmpty ? real : (real == "/" ? "" : real) + "/" + tail.joined(separator: "/")
        return joined.isEmpty ? "/" : joined
    }

    // MARK: Lightroom's defaults

    /// Lightroom's "Smart Collections" set: Colored Red, Five Stars, Past Month, Recently Modified,
    /// Video Files, Without Keywords.
    public static func withDefaults() -> CollectionLibrary {
        var lib = CollectionLibrary()
        let set = PhotoCollection(name: "Smart Collections", kind: .set)
        lib.collections.append(set)
        func smart(_ name: String, _ rule: SmartRule) {
            lib.collections.append(PhotoCollection(name: name, kind: .smart, parent: set.id, rules: SmartRuleGroup(match: .all, rules: [rule])))
        }
        smart("Colored Red", SmartRule(.labelColor, .is, "red"))
        smart("Five Stars", SmartRule(.rating, .is, "5"))
        smart("Past Month", SmartRule(.captureDate, .inLast, "1", unit: .months))
        smart("Recently Modified", SmartRule(.editDate, .inLast, "2", unit: .days))
        smart("Video Files", SmartRule(.fileType, .is, "video"))
        smart("Without Keywords", SmartRule(.keywords, .isEmpty))
        return lib
    }

    // MARK: Looking up

    public subscript(id: UUID) -> PhotoCollection? { collections.first { $0.id == id } }

    /// By id (or the start of one), or by name; a "Set/Name" path picks one inside a set.
    public func find(_ ref: String) -> PhotoCollection? {
        let r = ref.trimmingCharacters(in: .whitespaces)
        if let id = UUID(uuidString: r), let c = self[id] { return c }
        if r.count >= 6, let c = collections.first(where: { $0.id.uuidString.lowercased().hasPrefix(r.lowercased()) }) { return c }
        if let c = collections.first(where: { path(of: $0.id) == r }) { return c }
        return collections.first { $0.name == r } ?? collections.first { $0.name.caseInsensitiveCompare(r) == .orderedSame }
    }

    /// "Travel/Dubai".
    public func path(of id: UUID) -> String {
        var names: [String] = []
        var cur = self[id]
        var guardCount = 0
        while let c = cur, guardCount < 64 { names.insert(c.name, at: 0); cur = c.parent.flatMap { self[$0] }; guardCount += 1 }
        return names.joined(separator: "/")
    }

    /// What's directly inside a set (nil: the top), in the panel's sort.
    public func children(of parent: UUID?) -> [PhotoCollection] {
        sorted(collections.filter { $0.parent == parent })
    }

    public func sorted(_ list: [PhotoCollection]) -> [PhotoCollection] {
        list.sorted { a, b in
            if sortByKind, a.kind != b.kind {
                let rank: [CollectionKind: Int] = [.set: 0, .smart: 1, .collection: 2]
                return rank[a.kind]! < rank[b.kind]!
            }
            let c = a.name.localizedStandardCompare(b.name)
            return c != .orderedSame ? c == .orderedAscending : a.id.uuidString < b.id.uuidString
        }
    }

    /// Everything inside a set, however deep.
    public func descendants(of id: UUID) -> [PhotoCollection] {
        children(of: id).flatMap { [$0] + descendants(of: $0.id) }
    }

    /// The rows of the panel, depth first: (collection, depth). `expanded`: the sets showing their
    /// contents (nil: all); `filter`: only collections whose name contains it, with their sets.
    public func rows(expanded: Set<UUID>? = nil, filter: String = "") -> [(collection: PhotoCollection, depth: Int)] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        var keep: Set<UUID>?
        if !f.isEmpty {
            var k = Set<UUID>()
            for c in collections where c.name.range(of: f, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                var cur: PhotoCollection? = c
                while let x = cur, k.insert(x.id).inserted { cur = x.parent.flatMap { self[$0] } }
            }
            keep = k
        }
        var out: [(PhotoCollection, Int)] = []
        func walk(_ parent: UUID?, _ depth: Int) {
            for c in children(of: parent) where keep?.contains(c.id) ?? true {
                out.append((c, depth))
                if c.kind == .set, keep != nil || expanded?.contains(c.id) ?? true { walk(c.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return out
    }

    /// The names of the regular collections each photo is in (by key).
    public var membership: [String: [String]] {
        var out: [String: [String]] = [:]
        for c in collections where c.kind == .collection { for p in c.photos { out[p, default: []].append(c.name) } }
        return out
    }

    /// The regular collections a photo is in.
    public func collections(containing photo: URL) -> [PhotoCollection] {
        let k = Self.key(photo)
        return sorted(collections.filter { $0.kind == .collection && $0.photos.contains(k) })
    }

    public var targetCollection: PhotoCollection? { target.flatMap { self[$0] } }

    // MARK: Changing

    private func check(name: String, parent: UUID?, excluding: UUID? = nil) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw CollectionError.emptyName }
        if let p = parent {
            guard let set = self[p] else { throw CollectionError.notFound(p.uuidString) }
            guard set.kind == .set else { throw CollectionError.notASet(set.name) }
        }
        if collections.contains(where: { $0.parent == parent && $0.id != excluding && $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            throw CollectionError.nameTaken(n)
        }
        return n
    }

    /// Create Collection / Create Smart Collection / Create Collection Set.
    @discardableResult
    public mutating func create(_ name: String, kind: CollectionKind, in parent: UUID? = nil, photos: [URL] = [], rules: SmartRuleGroup? = nil) throws -> UUID {
        let n = try check(name: name, parent: parent)
        var c = PhotoCollection(name: n, kind: kind, parent: parent, rules: rules)
        if kind == .collection {
            var seen = Set<String>()
            c.photos = photos.map(Self.key).filter { seen.insert($0).inserted }
            noteFolders(of: photos)
        }
        collections.append(c)
        return c.id
    }

    public mutating func rename(_ id: UUID, to name: String) throws {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { throw CollectionError.notFound(id.uuidString) }
        collections[i].name = try check(name: name, parent: collections[i].parent, excluding: id)
    }

    /// Deletes it (a set with everything in it). The photos aren't touched.
    public mutating func delete(_ id: UUID) {
        let gone = Set([id] + descendants(of: id).map(\.id))
        collections.removeAll { gone.contains($0.id) }
        if let t = target, gone.contains(t) { target = nil }
    }

    /// Duplicate Collection: "<name> Copy" next to it (a set with copies of all it holds).
    @discardableResult
    public mutating func duplicate(_ id: UUID) throws -> UUID {
        guard let c = self[id] else { throw CollectionError.notFound(id.uuidString) }
        var name = "\(c.name) Copy", n = 2
        while collections.contains(where: { $0.parent == c.parent && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(c.name) Copy \(n)"; n += 1
        }
        func copy(_ c: PhotoCollection, name: String, parent: UUID?) -> UUID {
            var d = c
            d.id = UUID(); d.name = name; d.parent = parent
            collections.append(d)
            for child in children(of: c.id) where child.id != d.id { _ = copy(child, name: child.name, parent: d.id) }
            return d.id
        }
        return copy(c, name: name, parent: c.parent)
    }

    /// Moves it into a set (nil: the top).
    public mutating func move(_ id: UUID, into parent: UUID?) throws {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { throw CollectionError.notFound(id.uuidString) }
        if let p = parent, p == id || descendants(of: id).contains(where: { $0.id == p }) { throw CollectionError.loop }
        _ = try check(name: collections[i].name, parent: parent, excluding: id)
        collections[i].parent = parent
    }

    /// Adds photos to a collection (those already in it stay where they are); returns how many were added.
    @discardableResult
    public mutating func add(_ photos: [URL], to id: UUID) throws -> Int {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { throw CollectionError.notFound(id.uuidString) }
        guard collections[i].kind == .collection else {
            throw CollectionError.wrongKind("Photos can only be added to a collection, not a \(collections[i].kind.label.lowercased()).")
        }
        var have = Set(collections[i].photos), n = 0
        for p in photos.map(Self.key) where have.insert(p).inserted { collections[i].photos.append(p); n += 1 }
        noteFolders(of: photos)
        return n
    }

    @discardableResult
    public mutating func remove(_ photos: [URL], from id: UUID) throws -> Int {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { throw CollectionError.notFound(id.uuidString) }
        guard collections[i].kind == .collection else { throw CollectionError.wrongKind("Only a collection's photos can be removed from it.") }
        let gone = Set(photos.map(Self.key))
        let before = collections[i].photos.count
        collections[i].take(out: gone)
        return before - collections[i].photos.count
    }

    /// Takes photos out of every collection (they went to the Trash).
    public mutating func removeEverywhere(_ photos: [URL]) {
        let gone = Set(photos.map(Self.key))
        for i in collections.indices where collections[i].kind == .collection { collections[i].take(out: gone) }
    }

    /// Changes a collection's own stacks (nil: the photo is in none of them any more). Photos that aren't in it are left out.
    public mutating func setStacks(_ changes: [(id: URL, stack: PhotoStack?)], in id: UUID) throws {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { throw CollectionError.notFound(id.uuidString) }
        guard collections[i].kind == .collection else { throw CollectionError.wrongKind(PhotoCollection.noStacks(collections[i].kind)) }
        let here = Set(collections[i].photos)
        for c in changes { let k = Self.key(c.id); if here.contains(k) { collections[i].stacks[k] = c.stack } }
    }

    /// Set as Target Collection (nil: the Quick Collection again).
    public mutating func setTarget(_ id: UUID?) throws {
        if let id {
            guard let c = self[id] else { throw CollectionError.notFound(id.uuidString) }
            guard c.kind == .collection else { throw CollectionError.wrongKind("Only a collection can be the target, not a \(c.kind.label.lowercased()).") }
        }
        target = id
    }

    public mutating func setRules(_ rules: SmartRuleGroup, of id: UUID) throws {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { throw CollectionError.notFound(id.uuidString) }
        guard collections[i].kind == .smart else { throw CollectionError.wrongKind("“\(collections[i].name)” isn't a smart collection.") }
        collections[i].rules = rules
    }

    /// Remembers the folders photos are in, for smart collections to look through.
    public mutating func noteFolders(of photos: [URL]) {
        noteFolders(Set(photos.map { $0.deletingLastPathComponent() }).sorted { $0.path < $1.path })
    }

    public mutating func noteFolders(_ folders: [URL]) {
        var have = Set(catalogFolders)
        for f in folders {
            let k = Self.folderKey(f)
            if have.insert(k).inserted { catalogFolders.append(k) }
        }
    }
}

/// Where the Collections panel is kept: `collections.json` in Photon's library folder. The app,
/// photon-cli and photon-mcp share it. A library that has never been saved starts with
/// Lightroom's Smart Collections set.
public struct CollectionStore: Sendable {
    public let folder: URL

    public init(folder: URL = LibraryOrderStore.defaultFolder) { self.folder = folder }

    public var file: URL { folder.appending(path: "collections.json", directoryHint: .notDirectory) }

    /// The library; one never saved starts with Lightroom's defaults, saved at once so their ids
    /// stay the same for the app and photon-cli.
    public func load() -> CollectionLibrary {
        guard let d = try? Data(contentsOf: file) else {
            let lib = CollectionLibrary.withDefaults()
            if !FileManager.default.fileExists(atPath: file.path) { try? save(lib) }        // (one that can't be opened stays as it is)
            return lib
        }
        return (try? JSONDecoder().decode(CollectionLibrary.self, from: d)) ?? .withDefaults()
    }

    public func save(_ lib: CollectionLibrary) throws {
        var l = lib
        l.version = CollectionLibrary.currentVersion
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try enc.encode(l), to: file, replacing: CollectionLibrary.self) { $0.version <= CollectionLibrary.currentVersion }
    }

    /// Reads, changes and saves (only when it changed); another program doing the same waits its turn.
    @discardableResult
    public func update<T>(_ body: (inout CollectionLibrary) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var lib = load()
            let before = lib
            let r = try body(&lib)
            if lib != before || !FileManager.default.fileExists(atPath: file.path) { try save(lib) }
            return r
        }
    }

    /// A collection's key in the sort and User Order store.
    public static func orderKey(_ id: UUID) -> String { "collection:" + id.uuidString }
}

// MARK: - Reading the catalog

/// Reads what smart collection rules test about photos, off the main thread: their library marks
/// (sidecar, else XMP), and the EXIF and edit settings only when the rules need them.
public enum SmartCatalog {
    /// Every photo (and virtual copy) in the folders, each once.
    public static func items(inFolders folders: [String]) -> [PhotoItem] {
        var seen = Set<String>(), out: [PhotoItem] = []
        for f in folders {
            let url = URL(fileURLWithPath: f, isDirectory: true)
            for it in (try? PhotoScanner.scan(url, virtualCopies: true)) ?? [] where seen.insert(CollectionLibrary.key(it.id)).inserted {
                out.append(it)
            }
        }
        return out
    }

    /// The photos a collection holds, in its order, as they are on disk now (gone ones left out).
    public static func items(of c: PhotoCollection) -> [PhotoItem] {
        let wanted = c.photos
        var byFolder: [String: [PhotoItem]] = [:]
        var found: [String: PhotoItem] = [:]
        for k in wanted {
            let folder = (k as NSString).deletingLastPathComponent
            if byFolder[folder] == nil {
                let list = (try? PhotoScanner.scan(URL(fileURLWithPath: folder, isDirectory: true), virtualCopies: true)) ?? []
                byFolder[folder] = list
                for it in list {
                    found[CollectionLibrary.key(it.id)] = it
                    // a JPEG partner named in a collection stands for its RAW+JPEG pair
                    if let comp = it.companion, it.copyIndex == nil, found[CollectionLibrary.key(comp)] == nil { found[CollectionLibrary.key(comp)] = it }
                }
            }
        }
        var seen = Set<URL>()
        return wanted.compactMap { found[$0] }.filter { seen.insert($0.id).inserted }
    }

    /// The facts of each photo, as the rules need them. `metadata` overrides what's read from disk
    /// (the app passes what it shows).
    public static func facts(_ items: [PhotoItem], needs: SmartNeeds, membership: [String: [String]],
                             metadata: [URL: LibraryMetadata] = [:], cache: FactsCache? = nil) -> [SmartPhotoFacts] {
        items.map { fact($0, needs: needs, membership: membership, metadata: metadata[$0.id], cache: cache) }
    }

    public static func fact(_ it: PhotoItem, needs: SmartNeeds, membership: [String: [String]],
                            metadata known: LibraryMetadata? = nil, cache: FactsCache? = nil) -> SmartPhotoFacts {
        let sidecar = Sidecar.url(for: it.id)
        let stamp = (try? FileManager.default.attributesOfItem(atPath: sidecar.path))?[.modificationDate] as? Date
        var f = SmartPhotoFacts(it)
        f.editDate = stamp
        f.collections = membership[CollectionLibrary.key(it.id)] ?? []
        if let known { f.metadata = known } else if let c = cache?.metadata(it, stamp: stamp) { f.metadata = c } else {
            let m = (stamp != nil ? Sidecar.metadata(for: it.id) : nil)
                ?? (it.isVirtualCopy ? nil : LibraryMetadataXMP.read(it.master, companion: it.companion)) ?? LibraryMetadata()
            f.metadata = m
            cache?.setMetadata(m, it, stamp: stamp)
        }
        if needs.contains(.exif) {
            if let i = cache?.info(it.master) { f.info = i } else {
                let i = PhotoInfo.read(it.master)
                f.info = i
                cache?.setInfo(i, it.master)
            }
        }
        if needs.contains(.develop), stamp != nil {
            if let d = cache?.develop(it, stamp: stamp) { f.hasAdjustments = d.0; f.cropped = d.1; f.monochrome = d.2 } else {
                if let s = Sidecar.peek(for: it.id) { f.setDevelop(s) }
                cache?.setDevelop((f.hasAdjustments, f.cropped, f.monochrome), it, stamp: stamp)
            }
        }
        return f
    }

    /// What's been read, so evaluating again only reads what changed (by the sidecar's and the
    /// photo's modification time).
    public final class FactsCache: @unchecked Sendable {
        private let lock = NSLock()
        private var infos: [URL: (Date?, PhotoInfo)] = [:]
        private var marks: [URL: (Date?, LibraryMetadata)] = [:]
        private var develops: [URL: (Date?, (Bool, Bool, Bool))] = [:]
        public init() {}

        private static func modified(_ u: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
        }

        func info(_ master: URL) -> PhotoInfo? {
            lock.lock(); defer { lock.unlock() }
            guard let (d, i) = infos[master] else { return nil }
            return d == Self.modified(master) ? i : nil
        }
        func setInfo(_ i: PhotoInfo, _ master: URL) { let d = Self.modified(master); lock.lock(); infos[master] = (d, i); lock.unlock() }
        func metadata(_ it: PhotoItem, stamp: Date?) -> LibraryMetadata? {
            lock.lock(); defer { lock.unlock() }
            // with no sidecar the marks come from the XMP: read again only if the photo's sidecar appears
            guard let (d, m) = marks[it.id], d == stamp else { return nil }
            return m
        }
        func setMetadata(_ m: LibraryMetadata, _ it: PhotoItem, stamp: Date?) { lock.lock(); marks[it.id] = (stamp, m); lock.unlock() }
        func develop(_ it: PhotoItem, stamp: Date?) -> (Bool, Bool, Bool)? {
            lock.lock(); defer { lock.unlock() }
            guard let (d, v) = develops[it.id], d == stamp else { return nil }
            return v
        }
        func setDevelop(_ v: (Bool, Bool, Bool), _ it: PhotoItem, stamp: Date?) { lock.lock(); develops[it.id] = (stamp, v); lock.unlock() }
    }
}
