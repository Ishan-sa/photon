import Foundation

// Lightroom Classic's Keyword List: every keyword, inside one another, with synonyms and what an
// export takes along. A photo carries its keywords by name (its sidecar, else its XMP); how they
// nest and their options are kept once, in Photon's library folder (`keywords.json`). A name is in
// the list once, so nesting a keyword never changes the photos that have it.

/// A keyword's place in the list and its options (Lightroom's Create / Edit Keyword Tag dialog).
public struct KeywordTag: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// The keyword it's inside (nil: the top of the list).
    public var parent: String?
    public var synonyms: [String]
    /// Include on Export.
    public var export: Bool
    /// Export Containing Keywords.
    public var exportContaining: Bool
    /// Export Synonyms.
    public var exportSynonyms: Bool
    /// Somebody's name (People).
    public var person: Bool

    public init(_ name: String, parent: String? = nil, synonyms: [String] = [], export: Bool = true, exportContaining: Bool = true, exportSynonyms: Bool = true, person: Bool = false) {
        self.name = name; self.parent = parent; self.synonyms = synonyms
        self.export = export; self.exportContaining = exportContaining; self.exportSynonyms = exportSynonyms; self.person = person
    }

    private enum CodingKeys: String, CodingKey { case name, parent, synonyms, export, exportContaining, exportSynonyms, person }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        parent = try? c.decodeIfPresent(String.self, forKey: .parent)
        synonyms = (try? c.decodeIfPresent([String].self, forKey: .synonyms)) ?? []
        export = (try? c.decodeIfPresent(Bool.self, forKey: .export)) ?? true
        exportContaining = (try? c.decodeIfPresent(Bool.self, forKey: .exportContaining)) ?? true
        exportSynonyms = (try? c.decodeIfPresent(Bool.self, forKey: .exportSynonyms)) ?? true
        person = (try? c.decodeIfPresent(Bool.self, forKey: .person)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(parent, forKey: .parent)
        try c.encode(synonyms, forKey: .synonyms)
        try c.encode(export, forKey: .export)
        try c.encode(exportContaining, forKey: .exportContaining)
        try c.encode(exportSynonyms, forKey: .exportSynonyms)
        if person { try c.encode(person, forKey: .person) }
    }
}

public enum KeywordError: Error, LocalizedError, Equatable {
    case badName(String), taken(String), notFound(String), loop(String), notAList

    public var errorDescription: String? {
        switch self {
        case .badName(let n): n.isEmpty ? "Give the keyword a name." : "“\(n)” can't be a keyword: names can't have , ; | < or > in them."
        case .taken(let n): "There's already a keyword “\(n)”."
        case .notFound(let n): "No keyword “\(n)”."
        case .loop(let n): "“\(n)” can't go inside itself."
        case .notAList: "That isn't a keyword list: it should be a text file with one keyword on each line."
        }
    }
}

public struct KeywordList: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = KeywordList.currentVersion
    public private(set) var tags: [KeywordTag] = []
    /// Where each name is in `tags` (lists run to thousands of keywords).
    private var places: [String: Int] = [:]

    public static func == (a: KeywordList, b: KeywordList) -> Bool { a.version == b.version && a.tags == b.tags }

    private mutating func reindex() {
        places = Dictionary(tags.enumerated().map { (Self.key($1.name), $0) }, uniquingKeysWith: { a, _ in a })
    }

    private mutating func append(_ t: KeywordTag) { places[Self.key(t.name)] = tags.count; tags.append(t) }

    public init(_ tags: [KeywordTag] = []) { self.tags = tags; repair() }

    private enum CodingKeys: String, CodingKey { case version, tags }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        tags = (try? c.decodeIfPresent(LossyArray<KeywordTag>.self, forKey: .tags))?.values ?? []
        repair()
    }

    /// Keywords are the same whatever their case.
    static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Each name once, and nothing inside a keyword that isn't there or inside itself.
    private mutating func repair() {
        var seen = Set<String>()
        tags = tags.filter { !Self.key($0.name).isEmpty && seen.insert(Self.key($0.name)).inserted }
        reindex()
        for i in tags.indices {
            guard let p = tags[i].parent else { continue }
            if !seen.contains(Self.key(p)) || ancestors(of: p, orSelf: true).contains(where: { Self.key($0) == Self.key(tags[i].name) }) { tags[i].parent = nil }
        }
    }

    private func index(_ name: String) -> Int? { places[Self.key(name)] }

    public subscript(_ name: String) -> KeywordTag? { index(name).map { tags[$0] } }

    /// What it's inside, the nearest first.
    public func ancestors(of name: String, orSelf: Bool = false) -> [String] {
        var out: [String] = orSelf ? [self[name]?.name ?? name] : [], seen: Set<String> = [Self.key(name)]
        var at = self[name]?.parent
        while let p = at, seen.insert(Self.key(p)).inserted { out.append(self[p]?.name ?? p); at = self[p]?.parent }
        return out
    }

    /// Everything inside it, however deep.
    public func descendants(of name: String) -> [String] {
        let k = Self.key(name)
        return tags.filter { t in ancestors(of: t.name).contains { Self.key($0) == k } }.map(\.name)
    }

    /// "Places|Dubai|Marina", as Lightroom writes it.
    public func path(of name: String) -> String { ancestors(of: name, orSelf: true).reversed().joined(separator: "|") }

    // MARK: Changes

    static func checked(_ name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n.rangeOfCharacter(from: CharacterSet(charactersIn: ",;|<>\n\t")) == nil else { throw KeywordError.badName(n) }
        return n
    }

    /// Lists a keyword photos have that isn't in the list yet.
    @discardableResult
    public mutating func note(_ name: String) -> Bool {
        guard index(name) == nil, let n = try? Self.checked(name) else { return false }
        append(KeywordTag(n))
        return true
    }

    public mutating func create(_ tag: KeywordTag) throws {
        var t = tag
        t.name = try Self.checked(tag.name)
        guard index(t.name) == nil else { throw KeywordError.taken(self[t.name]!.name) }
        t.synonyms = LibraryMetadata.cleanKeywords(t.synonyms)
        if let p = t.parent {
            note(p)
            guard let q = self[p] else { throw KeywordError.badName(p) }
            guard Self.key(q.name) != Self.key(t.name) else { throw KeywordError.loop(t.name) }
            t.parent = q.name
        }
        append(t)
    }

    /// Changes a keyword's name, place and options (the name can change its case too).
    public mutating func edit(_ name: String, to new: KeywordTag) throws {
        note(name)
        guard let i = index(name) else { throw KeywordError.notFound(name) }
        var t = new
        t.name = try Self.checked(new.name)
        if let other = index(t.name), other != i { throw KeywordError.taken(tags[other].name) }
        t.synonyms = LibraryMetadata.cleanKeywords(t.synonyms).filter { Self.key($0) != Self.key(t.name) }
        if let p = t.parent {
            note(p)
            guard let q = self[p] else { throw KeywordError.badName(p) }
            if ancestors(of: q.name, orSelf: true).contains(where: { Self.key($0) == Self.key(name) }) { throw KeywordError.loop(tags[i].name) }
            t.parent = q.name
        }
        if tags[i].name != t.name {
            let old = Self.key(tags[i].name)
            for j in tags.indices where tags[j].parent.map(Self.key) == old { tags[j].parent = t.name }
            places[old] = nil
            places[Self.key(t.name)] = i
        }
        tags[i] = t
    }

    /// Puts a keyword inside another (nil: at the top).
    public mutating func move(_ name: String, into parent: String?) throws {
        note(name)
        guard var t = self[name] else { throw KeywordError.notFound(name) }
        t.parent = parent
        try edit(name, to: t)
    }

    /// Takes keywords and all that's inside them out of the list; returns every name that went.
    @discardableResult
    public mutating func delete(_ names: [String]) -> [String] {
        let gone = LibraryMetadata.cleanKeywords(names.flatMap { [self[$0]?.name ?? $0] + descendants(of: $0) })
        let keys = Set(gone.map(Self.key))
        tags.removeAll { keys.contains(Self.key($0.name)) }
        reindex()
        return gone
    }

    /// Lightroom's Purge Unused Keywords: those no photo has, unless one inside them is used.
    @discardableResult
    public mutating func purge(used: Set<String>) -> [String] {
        let keep = Set(used.flatMap { ancestors(of: $0, orSelf: true) }.map(Self.key))
        let gone = tags.filter { !keep.contains(Self.key($0.name)) }.map(\.name)
        let keys = Set(gone.map(Self.key))
        tags.removeAll { keys.contains(Self.key($0.name)) }
        reindex()
        return gone
    }

    /// This with the change from `old` to `new` made again (or, the two swapped, taken back): only
    /// the keywords that change touched, so what's been added or changed since stays.
    public func changed(from old: KeywordList, to new: KeywordList) -> KeywordList {
        var out = self
        let gone = Set(old.places.keys).subtracting(new.places.keys)
        out.tags.removeAll { gone.contains(Self.key($0.name)) }
        out.reindex()
        for t in new.tags where old[t.name] != t {
            if let i = out.index(t.name) { out.tags[i] = t } else { out.append(t) }
        }
        out.repair()
        return out
    }

    // MARK: Typing

    /// Keywords as they're typed: separated by commas, and "Places > Dubai", "Dubai < Places" or
    /// "Places|Dubai" to put one inside another, as in Lightroom. Returns the keywords the photo
    /// gets (the innermost of each), putting the rest where they were typed.
    public mutating func take(_ text: String) -> [String] {
        var out: [String] = []
        for piece in text.components(separatedBy: CharacterSet(charactersIn: ",;\n")) {
            var chain: [String]
            if piece.contains("<") { chain = piece.components(separatedBy: "<").reversed() } else { chain = piece.components(separatedBy: CharacterSet(charactersIn: ">|")) }
            chain = chain.compactMap { try? Self.checked($0) }
            guard let last = chain.last else { continue }
            for (i, n) in chain.enumerated() {
                note(n)
                if i > 0 { try? move(n, into: chain[i - 1]) }
            }
            out.append(self[last]?.name ?? last)
        }
        return LibraryMetadata.cleanKeywords(out)
    }

    // MARK: Export

    /// What an exported photo gets for its keywords: the keywords, the ones they're inside and
    /// synonyms, as each one's options say; and Lightroom's hierarchy ("Places|Dubai").
    public func exported(_ keywords: [String]) -> (flat: [String], hierarchy: [String]) {
        var own: [String] = [], more: [String] = [], paths: [String] = []
        for k in keywords {
            let t = self[k] ?? KeywordTag(k)
            guard t.export else { continue }
            own.append(k)
            if t.exportSynonyms { more += t.synonyms }
            var path = [k]
            if t.exportContaining {
                for a in ancestors(of: k) {
                    guard let p = self[a], p.export else { continue }
                    more.append(p.name)
                    path.insert(p.name, at: 0)
                    if p.exportSynonyms { more += p.synonyms }
                }
            }
            paths.append(path.joined(separator: "|"))
        }
        return (LibraryMetadata.cleanKeywords(own + more), LibraryMetadata.cleanKeywords(paths))
    }

    // MARK: Lightroom's keyword file

    /// Lightroom's Export Keywords: one on a line, tabs for what's inside what, synonyms in {} on
    /// the lines below, [ ] round the ones that aren't exported.
    public func text(also names: [String] = []) -> String {
        var all = self
        for n in names { all.note(n) }
        var out = ""
        let inside = all.byParent
        func write(_ parent: String, _ depth: Int) {
            for t in inside[parent] ?? [] {
                let tabs = String(repeating: "\t", count: depth)
                out += tabs + (t.export ? t.name : "[\(t.name)]") + "\n"
                for s in t.synonyms { out += tabs + "\t{\(s)}\n" }
                write(Self.key(t.name), depth + 1)
            }
        }
        write("", 0)
        return out
    }

    /// What's inside each keyword (lowercased; "" for the top of the list), by name.
    var byParent: [String: [KeywordTag]] {
        Dictionary(grouping: tags) { $0.parent.map(Self.key) ?? "" }
            .mapValues { $0.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    }

    /// Lightroom's Import Keywords: adds the file's keywords; ones already there stay where they are
    /// and gain its synonyms. Returns how many are new.
    @discardableResult
    public mutating func read(_ text: String) throws -> Int {
        guard !text.contains("\0") else { throw KeywordError.notAList }
        var chain: [(depth: Int, name: String)] = [], added = 0
        for raw in text.components(separatedBy: .newlines) {
            let depth = raw.prefix { $0 == "\t" }.count
            var n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty else { continue }
            if n.hasPrefix("{"), n.hasSuffix("}") {
                guard let i = chain.last.flatMap({ index($0.name) }) else { continue }
                tags[i].synonyms = LibraryMetadata.cleanKeywords(tags[i].synonyms + [String(n.dropFirst().dropLast())])
                continue
            }
            let kept = !(n.hasPrefix("[") && n.hasSuffix("]"))
            if !kept { n = String(n.dropFirst().dropLast()) }
            guard let name = try? Self.checked(n) else { continue }
            chain.removeAll { $0.depth >= depth }
            if index(name) == nil { try create(KeywordTag(name, parent: chain.last?.name, export: kept)); added += 1 }
            chain.append((depth, self[name]!.name))
        }
        return added
    }
}

/// What each keyword is inside, worked out once to test many photos: in Lightroom a photo with
/// Marina is found by Dubai and Places too, when Marina is inside them.
public struct KeywordChains: Equatable, Sendable {
    /// The keywords each one is inside, by its name in the list and by its lowercased name.
    private var above: [String: [String]] = [:]

    public init() {}

    public init(_ list: KeywordList) {
        guard list.tags.contains(where: { $0.parent != nil }) else { return }
        for t in list.tags {
            let a = list.ancestors(of: t.name)
            above[t.name] = a
            above[KeywordList.key(t.name)] = a
        }
    }

    /// A photo's keywords, then the ones they're inside.
    public func all(_ keywords: [String]) -> [String] {
        guard !above.isEmpty, !keywords.isEmpty else { return keywords }
        var out = keywords
        for k in keywords {
            // (spelled as in the list, nearly always: the lowercasing is the slow part)
            for a in above[k] ?? above[KeywordList.key(k)] ?? [] where !out.contains(a) { out.append(a) }
        }
        return out
    }
}

/// How many photos have each keyword, and the keywords photos have that aren't in the list.
public struct KeywordTally: Equatable, Sendable {
    /// By the keyword's lowercased name: photos that have it or one inside it.
    private var counts: [String: Int] = [:]
    /// Every keyword a photo has, as it's written there first.
    public private(set) var used: [String] = []

    public init() {}

    public init(_ photos: [[String]], in list: KeywordList) {
        var chains: [String: [String]] = [:]
        for keywords in photos where !keywords.isEmpty {
            var mine = Set<String>()
            for k in keywords {
                let key = KeywordList.key(k)
                if chains[key] == nil {
                    chains[key] = list.ancestors(of: k, orSelf: true).map(KeywordList.key)
                    used.append(list[k]?.name ?? k)
                }
                mine.formUnion(chains[key]!)
            }
            for k in mine { counts[k, default: 0] += 1 }
        }
    }

    public func count(_ name: String) -> Int { counts[KeywordList.key(name)] ?? 0 }

    public struct Row: Equatable, Sendable, Identifiable {
        public var name: String, depth: Int, count: Int, hasChildren: Bool
        public var id: String { name.lowercased() }
    }

    /// The panel's rows: the list and the keywords only photos have, by name, those inside a closed
    /// one left out. A filter shows what has the text in its name or synonyms, with what it's inside.
    public func rows(_ list: KeywordList, closed: Set<String> = [], filter: String = "") -> [Row] {
        var all = list
        for n in used { all.note(n) }
        let text = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        var shown: Set<String>?
        if !text.isEmpty {
            func has(_ s: String) -> Bool { s.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            shown = Set(all.tags.filter { has($0.name) || $0.synonyms.contains(where: has) }.flatMap { all.ancestors(of: $0.name, orSelf: true) }.map(KeywordList.key))
        }
        let byParent = all.byParent
        var out: [Row] = []
        func walk(_ parent: String, _ depth: Int) {
            for t in byParent[parent] ?? [] {
                let k = KeywordList.key(t.name)
                guard shown?.contains(k) ?? true else { continue }
                out.append(Row(name: t.name, depth: depth, count: count(t.name), hasChildren: byParent[k] != nil))
                if shown != nil || !closed.contains(k) { walk(k, depth + 1) }
            }
        }
        walk("", 0)
        return out
    }
}

/// Where the list is kept: `keywords.json` in Photon's library folder, shared by the app,
/// photon-cli and photon-mcp.
public struct KeywordStore: Sendable {
    public let folder: URL
    public init(folder: URL = LibraryOrderStore.defaultFolder) { self.folder = folder }
    public var file: URL { folder.appending(path: "keywords.json", directoryHint: .notDirectory) }

    public func load() -> KeywordList {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(KeywordList.self, from: $0) } ?? KeywordList()
    }

    /// Reads, changes and saves (only when it changed); another program doing the same waits its turn.
    @discardableResult
    public func update<T>(_ body: (inout KeywordList) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var list = load()
            let before = list
            let r = try body(&list)
            if list != before {
                list.version = KeywordList.currentVersion
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try LibraryFile.write(try enc.encode(list), to: file, replacing: KeywordList.self) { $0.version <= KeywordList.currentVersion }
            }
            return r
        }
    }

    /// A person's keyword, made when there's none. Returns its name as the list spells it.
    public func person(_ name: String) throws -> String {
        try update { l in
            if var t = l[name] {
                if !t.person { t.person = true; try l.edit(t.name, to: t) }
                return t.name
            }
            try l.create(KeywordTag(name, person: true))
            return l[name]?.name ?? name
        }
    }
}

/// A keyword renamed or deleted on the photos that have it.
public enum KeywordPhotos {
    /// The keywords with each of `names` (lowercased) given its new name, or taken out (nil).
    public static func changed(_ keywords: [String], _ names: [String: String?]) -> [String] {
        LibraryMetadata.cleanKeywords(keywords.compactMap { k in names[KeywordList.key(k)] ?? k })
    }

    /// `names` as `changed` takes them.
    public static func renaming(_ old: String, to new: String) -> [String: String?] { [KeywordList.key(old): new] }
    public static func deleting(_ names: [String]) -> [String: String?] { Dictionary(names.map { (KeywordList.key($0), nil) }, uniquingKeysWith: { a, _ in a }) }

    public struct Change: Sendable {
        public let id: URL, before: LibraryMetadata, after: LibraryMetadata
        public init(id: URL, before: LibraryMetadata, after: LibraryMetadata) { self.id = id; self.before = before; self.after = after }
    }

    /// Makes the change on every photo in `items` that has one of the keywords, and saves it. Returns
    /// what changed, and the photos whose marks couldn't be saved.
    public static func apply(_ names: [String: String?], to items: [PhotoItem]) -> (changed: [Change], failed: [URL]) {
        var changed: [Change] = [], failed: [URL] = []
        for it in items {
            guard has(names, marks(it)) else { continue }
            do {
                try FileLock.hold(Sidecar.url(for: it.id)) {
                    let before = marks(it)
                    var m = before
                    m.rename(names)
                    guard m != before else { return }
                    try Sidecar.saveMetadata(m, for: it.id)
                    changed.append(Change(id: it.id, before: before, after: m))
                }
            } catch { failed.append(it.id) }
        }
        return (changed, failed)
    }

    /// Takes changes back, or makes them again, keeping what else was set on the photos since.
    public static func put(_ list: [Change], back: Bool) {
        for c in list {
            try? FileLock.hold(Sidecar.url(for: c.id)) {
                guard let now = Sidecar.metadata(for: c.id) else { return }
                try Sidecar.saveMetadata(now.changed(from: back ? c.after : c.before, to: back ? c.before : c.after), for: c.id)
            }
        }
    }

    private static func has(_ names: [String: String?], _ m: LibraryMetadata) -> Bool { m.keywords.contains { names.keys.contains(KeywordList.key($0)) } }

    /// The photo's marks as the library shows them.
    public static func marks(_ it: PhotoItem) -> LibraryMetadata {
        Sidecar.metadata(for: it.id) ?? (it.isVirtualCopy ? nil : LibraryMetadataXMP.read(it.master, companion: it.companion)) ?? LibraryMetadata()
    }
}
