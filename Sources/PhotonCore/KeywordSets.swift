import Foundation

// Lightroom Classic's keyword sets and keyword shortcut: nine keywords at hand in the Keywording
// panel (⌥1 to ⌥9 put them on photos, ⌥0 goes to the next set), and the one ⇧K puts on photos. Kept
// in Photon's library folder (`keyword-sets.json`), beside the Keyword List.

/// Nine keywords under a name; a place can be empty ("").
public struct KeywordSet: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let count = 9
    public var name: String
    public private(set) var keywords: [String]
    public var id: String { name.lowercased() }

    public init(_ name: String, _ keywords: [String] = []) {
        self.name = name
        self.keywords = Self.nine(keywords)
    }

    private enum CodingKeys: String, CodingKey { case name, keywords }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(String.self, forKey: .name), (try? c.decodeIfPresent([String].self, forKey: .keywords)) ?? [])
    }

    private static func nine(_ k: [String]) -> [String] {
        let k = k.prefix(count).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return k + Array(repeating: "", count: count - k.count)
    }

    /// The keyword ⌥`n` puts on photos (1 to 9; nil: that place is empty).
    public func keyword(_ n: Int) -> String? {
        guard (1...Self.count).contains(n), !keywords[n - 1].isEmpty else { return nil }
        return keywords[n - 1]
    }

    /// The same set with each keyword as `change` gives it.
    func mapped(_ change: (String) -> String) -> KeywordSet { KeywordSet(name, keywords.map(change)) }

    /// Lightroom's own sets.
    public static let builtIn = [
        KeywordSet("Outdoor Photography", ["Landscape", "Macro", "Flowers & Plants", "Spring", "Summer", "Wildlife", "Fall", "Winter", "People"]),
        KeywordSet("Portrait Photography", ["Headshot", "Candid", "Couple", "Family", "Group", "Children", "Studio", "On Location", "Black & White"]),
        KeywordSet("Wedding Photography", ["Bride", "Groom", "Wedding Party", "Family", "Candid", "Pre-Ceremony", "Ceremony", "Reception", "Black & White"]),
    ]
}

public enum KeywordSetError: Error, LocalizedError, Equatable {
    case badName, taken(String), notFound(String), recent, builtIn(String), emptyPlace(Int)

    public var errorDescription: String? {
        switch self {
        case .badName: "Give the keyword set a name."
        case .taken(let n): "There's already a keyword set “\(n)”."
        case .notFound(let n): "No keyword set “\(n)”."
        case .recent: "Recent Keywords fills itself with the last keywords used."
        case .builtIn(let n): "“\(n)” comes with Photon: its keywords can be changed and restored, not its name."
        case .emptyPlace(let n): "There's no keyword \(n) in the set."
        }
    }
}

/// The sets, the one the panel shows, the keywords used last, and the keyword shortcut.
public struct KeywordSets: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let recentName = "Recent Keywords"
    public var version = KeywordSets.currentVersion
    /// Sets made here, and Lightroom's own ones that were changed.
    public private(set) var saved: [KeywordSet] = []
    /// The last nine keywords put on photos, the newest first.
    public private(set) var recent: [String] = []
    /// What ⇧K puts on photos (usually one keyword; Lightroom takes several).
    public private(set) var shortcut: [String] = []
    private var showing = KeywordSets.recentName

    public init() {}

    private enum CodingKeys: String, CodingKey { case version, saved = "sets", recent, shortcut, showing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        var seen: Set<String> = [Self.recentName.lowercased()]
        saved = ((try? c.decodeIfPresent(LossyArray<KeywordSet>.self, forKey: .saved))?.values ?? [])
            .filter { !$0.name.isEmpty && seen.insert($0.id).inserted }
        recent = Array(LibraryMetadata.cleanKeywords((try? c.decodeIfPresent([String].self, forKey: .recent)) ?? []).prefix(KeywordSet.count))
        shortcut = LibraryMetadata.cleanKeywords((try? c.decodeIfPresent([String].self, forKey: .shortcut)) ?? [])
        showing = (try? c.decodeIfPresent(String.self, forKey: .showing)) ?? Self.recentName
    }

    // MARK: Which there are

    /// Recent Keywords, Lightroom's own (as changed here), then the ones made here by name.
    public var all: [KeywordSet] {
        [KeywordSet(Self.recentName, recent)] + KeywordSet.builtIn.map { b in saved.first { $0.id == b.id } ?? b }
            + saved.filter { !Self.isBuiltIn($0.name) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public subscript(_ name: String) -> KeywordSet? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.first { $0.id == n }
    }

    /// The one the panel shows, which ⌥1 to ⌥9 take their keywords from.
    public var current: KeywordSet { self[showing] ?? all[0] }

    public static func isRecent(_ name: String) -> Bool { name.lowercased() == recentName.lowercased() }
    public static func isBuiltIn(_ name: String) -> Bool { KeywordSet.builtIn.contains { $0.id == name.lowercased() } }
    /// One of Lightroom's own that was changed here.
    public func isChanged(_ name: String) -> Bool { Self.isBuiltIn(name) && saved.contains { $0.id == name.lowercased() } }

    // MARK: Changes

    public mutating func show(_ name: String) throws {
        guard let s = self[name] else { throw KeywordSetError.notFound(name) }
        showing = s.name
    }

    /// ⌥0 the next set, ⌥⇧0 the one before, round and round.
    public mutating func cycle(back: Bool = false) {
        let all = all, i = all.firstIndex { $0.id == current.id } ?? 0
        showing = all[(i + (back ? all.count - 1 : 1)) % all.count].name
    }

    /// Saves a set's keywords; one with a new name is made.
    public mutating func save(_ set: KeywordSet) throws {
        var s = set
        s.name = s.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.name.isEmpty else { throw KeywordSetError.badName }
        guard !Self.isRecent(s.name) else { throw KeywordSetError.recent }
        if let b = KeywordSet.builtIn.first(where: { $0.id == s.id }) {
            s.name = b.name
            saved.removeAll { $0.id == s.id }
            if s != b { saved.append(s) }
        } else if let i = saved.firstIndex(where: { $0.id == s.id }) { saved[i] = s } else { saved.append(s) }
    }

    /// Makes a set, unless there's one of that name.
    public mutating func create(_ set: KeywordSet) throws {
        if let there = self[set.name] { throw KeywordSetError.taken(there.name) }
        try save(set)
    }

    public mutating func rename(_ name: String, to new: String) throws {
        let i = try own(name), n = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { throw KeywordSetError.badName }
        if let there = self[n], there.id != saved[i].id { throw KeywordSetError.taken(there.name) }
        if showing.lowercased() == saved[i].id { showing = n }
        saved[i].name = n
    }

    public mutating func delete(_ name: String) throws { saved.remove(at: try own(name)) }

    /// Gives one of Lightroom's own sets its keywords back.
    public mutating func restore(_ name: String) throws {
        guard let s = self[name], Self.isBuiltIn(s.name) else { throw KeywordSetError.notFound(name) }
        saved.removeAll { $0.id == s.id }
    }

    /// Where a set made here is in `saved`.
    private func own(_ name: String) throws -> Int {
        guard let s = self[name] else { throw KeywordSetError.notFound(name) }
        if Self.isRecent(s.name) { throw KeywordSetError.recent }
        if Self.isBuiltIn(s.name) { throw KeywordSetError.builtIn(s.name) }
        return saved.firstIndex { $0.id == s.id }!
    }

    public mutating func setShortcut(_ keywords: [String]) { shortcut = LibraryMetadata.cleanKeywords(keywords) }

    /// Keywords put on photos: the newest go first in Recent Keywords. `inPlace` (they came from
    /// Recent Keywords itself): the ones there stay where they are, so ⌥3 twice is the same keyword.
    public mutating func used(_ keywords: [String], inPlace: Bool = false) {
        let have = Set(recent.map(KeywordList.key))
        let new = inPlace ? keywords.filter { !have.contains(KeywordList.key($0)) } : keywords
        guard !new.isEmpty else { return }
        recent = Array(LibraryMetadata.cleanKeywords(new + recent).prefix(KeywordSet.count))
    }

    /// A keyword renamed in the Keyword List is renamed here.
    public mutating func renamed(_ old: String, to new: String) {
        let k = KeywordList.key(old)
        func now(_ s: String) -> String { KeywordList.key(s) == k ? new : s }
        saved = saved.map { $0.mapped(now) }
        recent = LibraryMetadata.cleanKeywords(recent.map(now))
        shortcut = LibraryMetadata.cleanKeywords(shortcut.map(now))
    }

    /// Keywords deleted from the Keyword List aren't recent or the shortcut any more. (The sets keep
    /// them: a set's keywords needn't be in the list.)
    public mutating func deleted(_ names: [String]) {
        let gone = Set(names.map(KeywordList.key))
        recent.removeAll { gone.contains(KeywordList.key($0)) }
        shortcut.removeAll { gone.contains(KeywordList.key($0)) }
    }
}

extension KeywordList {
    /// Keywords typed for a set or as the shortcut. Only "Places > Dubai" changes the list, to put
    /// Dubai where it was typed: the others get there when a photo has them.
    public mutating func typed(_ text: String) throws -> [String] {
        var out: [String] = []
        for piece in text.components(separatedBy: CharacterSet(charactersIn: ",;\n")) where !piece.trimmingCharacters(in: .whitespaces).isEmpty {
            if piece.contains(where: { "<>|".contains($0) }) { out += take(piece) } else {
                let n = try Self.checked(piece)
                out.append(self[n]?.name ?? n)
            }
        }
        return LibraryMetadata.cleanKeywords(out)
    }

    /// One place of a keyword set as it's typed ("": empty).
    public mutating func typedPlace(_ text: String) throws -> String {
        let k = try typed(text)
        guard k.count < 2 else { throw KeywordError.badName(text.trimmingCharacters(in: .whitespaces)) }
        return k.first ?? ""
    }
}

/// Where they're kept: `keyword-sets.json` in Photon's library folder, shared by the app,
/// photon-cli and photon-mcp.
public struct KeywordSetStore: Sendable {
    public let folder: URL
    public init(folder: URL = LibraryOrderStore.defaultFolder) { self.folder = folder }
    public var file: URL { folder.appending(path: "keyword-sets.json", directoryHint: .notDirectory) }

    public func load() -> KeywordSets {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(KeywordSets.self, from: $0) } ?? KeywordSets()
    }

    /// Reads, changes and saves (only when it changed); another program doing the same waits its turn.
    @discardableResult
    public func update<T>(_ body: (inout KeywordSets) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var sets = load()
            let before = sets
            let r = try body(&sets)
            if sets != before {
                sets.version = KeywordSets.currentVersion
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                try LibraryFile.write(try enc.encode(sets), to: file, replacing: KeywordSets.self) { $0.version <= KeywordSets.currentVersion }
            }
            return r
        }
    }
}
