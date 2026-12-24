import Foundation

// Sets of keys on disk: `Shortcuts/Current.json` is what Compose uses now and the set it came from,
// `Shortcuts/Sets/<name>.json` are the user's sets. A set holds only what differs from Photon's
// defaults. The app's dialog, photon-cli and photon-mcp all change them through PSShortcutEditor.

public struct PSShortcutProblem: LocalizedError, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

public struct PSShortcutStore: Sendable {
    public static let defaultName = "Photon Defaults"
    public static let version = 1

    public let folder: URL
    public static var defaultFolder: URL { DocumentPackage.supportDirectory.appendingPathComponent("Shortcuts", isDirectory: true) }
    public init(folder: URL = PSShortcutStore.defaultFolder) { self.folder = folder }

    var currentFile: URL { folder.appendingPathComponent("Current.json") }
    var setsFolder: URL { folder.appendingPathComponent("Sets", isDirectory: true) }

    /// What's in use: the changes, and the name of the set they started from.
    public struct Current: Equatable, Sendable {
        public var set = PSShortcutStore.defaultName
        public var changes: [String: [String]] = [:]
        public init(set: String = PSShortcutStore.defaultName, changes: [String: [String]] = [:]) { self.set = set; self.changes = changes }
    }

    // MARK: Reading: whatever makes sense in the file, never an error

    private static func read(_ url: URL) -> (name: String?, changes: [String: [String]])? {
        guard let d = try? Data(contentsOf: url), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        var changes: [String: [String]] = [:]
        for (id, v) in o["shortcuts"] as? [String: Any] ?? [:] {
            if let keys = v as? [Any] { changes[id] = keys.compactMap { $0 as? String } } else if let key = v as? String { changes[id] = [key] }
        }
        return (o["name"] as? String ?? o["set"] as? String, changes)
    }

    public func current() -> Current {
        guard let r = Self.read(currentFile) else { return Current() }
        return Current(set: r.name ?? Self.defaultName, changes: r.changes)
    }

    /// The user's sets: name → changes.
    public func sets() -> [String: [String: [String]]] {
        Dictionary(files().map { ($0.name, $0.changes) }, uniquingKeysWith: { a, _ in a })
    }

    private func files() -> [(url: URL, name: String, changes: [String: [String]])] {
        ((try? FileManager.default.contentsOfDirectory(at: setsFolder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
            .compactMap { u in Self.read(u).map { (u, $0.name ?? u.deletingPathExtension().lastPathComponent, $0.changes) } }
            .filter { !$0.name.isEmpty && !Self.same($0.name, Self.defaultName) }
    }

    // MARK: Writing

    private func write(_ o: [String: Any], to url: URL) throws {
        try FileHygiene.makeDirectory(url.deletingLastPathComponent())
        try FileHygiene.write(JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), to: url)
    }

    public func save(_ c: Current) throws {
        try write(["version": Self.version, "set": c.set, "shortcuts": c.changes], to: currentFile)
    }

    public func save(set name: String, _ changes: [String: [String]]) throws {
        let url = files().first { Self.same($0.name, name) }?.url ?? freeFile(name)
        try write(["version": Self.version, "name": name, "shortcuts": changes], to: url)
    }

    /// Moves the set's file to the Trash.
    public func delete(set name: String) throws {
        guard let f = files().first(where: { Self.same($0.name, name) }) else { return }
        try FileManager.default.trashItem(at: f.url, resultingItemURL: nil)
    }

    /// `<name>.json`, without what a file name can't have; numbered when another set's file (or a
    /// damaged one) is already called that.
    private func freeFile(_ name: String) -> URL {
        let safe = String(name.map { "/:\\".contains($0) ? "-" : $0 }.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = safe.isEmpty ? "Set" : safe
        var url = setsFolder.appendingPathComponent(base + ".json"), n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = setsFolder.appendingPathComponent("\(base) \(n).json"); n += 1 }
        return url
    }

    static func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }
}
