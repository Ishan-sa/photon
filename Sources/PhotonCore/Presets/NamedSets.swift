import Foundation

// Settings with named sets of them, kept the way the keyboard shortcuts are: `Current.json` is what's in
// use and the set it came from, `Sets/<name>.json` are the user's. Edit ▸ Menus… and Edit ▸ Toolbar…
// have one each, and photon-cli and photon-mcp change them through the same editor.

public protocol NamedSetValue: Codable, Equatable, Sendable {
    /// Photon's own.
    static var defaults: Self { get }
    /// Without what this Photon doesn't know, and with what the file leaves out.
    var checked: Self { get }
}

public struct NamedSetStore<Value: NamedSetValue>: Sendable {
    public let folder: URL
    /// What Photon's own set is called.
    public let defaultName: String
    public init(folder: URL, defaultName: String) { self.folder = folder; self.defaultName = defaultName }

    var currentFile: URL { folder.appendingPathComponent("Current.json") }
    var setsFolder: URL { folder.appendingPathComponent("Sets", isDirectory: true) }

    private struct File: Codable { var version = 1, name: String, value: Value }

    private static func read(_ url: URL) -> (name: String, value: Value)? {
        guard let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d) else { return nil }
        return (f.name, f.value.checked)
    }

    /// The set in use and its settings, changed since or not.
    public func current() -> (set: String, value: Value) {
        Self.read(currentFile).map { ($0.name, $0.value) } ?? (defaultName, .defaults)
    }

    public func sets() -> [String: Value] { Dictionary(files().map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a }) }

    private func files() -> [(url: URL, name: String, value: Value)] {
        ((try? FileManager.default.contentsOfDirectory(at: setsFolder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
            .compactMap { u in Self.read(u).map { (u, $0.name, $0.value) } }
            .filter { !$0.name.isEmpty && !PresetNames.same($0.name, defaultName) }
    }

    /// One set as a file to hand on, and back.
    public static func data(_ v: Value, name: String) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(File(name: name, value: v))
    }
    public static func read(file: URL) throws -> (name: String, value: Value) {
        guard let r = read(file) else { throw PresetProblem("“\(file.lastPathComponent)” isn't a set Photon can read here.") }
        return r
    }

    private func write(_ v: Value, name: String, to url: URL) throws {
        try FileLock.hold(folder) {
            try FileHygiene.makeDirectory(url.deletingLastPathComponent())
            try LibraryFile.write(Self.data(v, name: name), to: url, replacing: File.self)
        }
    }

    public func save(current v: Value, set: String) throws { try write(v, name: set, to: currentFile) }
    public func save(_ v: Value, as name: String) throws {
        try write(v, name: name, to: files().first { PresetNames.same($0.name, name) }?.url ?? freeFile(name))
    }
    /// Moves the set's file to the Trash.
    public func delete(_ name: String) throws {
        guard let f = files().first(where: { PresetNames.same($0.name, name) }) else { return }
        try FileManager.default.trashItem(at: f.url, resultingItemURL: nil)
    }

    private func freeFile(_ name: String) -> URL {
        let safe = String(name.map { "/:\\".contains($0) ? "-" : $0 }.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let base = safe.isEmpty ? "Set" : safe
        return setsFolder.appendingPathComponent(PresetNames.free(base) { FileManager.default.fileExists(atPath: setsFolder.appendingPathComponent($0 + ".json").path) } + ".json")
    }
}

/// A dialog's copy of the settings and the sets, written only by `commit()`.
public struct NamedSetEditor<Value: NamedSetValue>: Sendable {
    public let store: NamedSetStore<Value>
    public private(set) var value: Value
    public private(set) var setName: String
    /// The user's sets, as they'll be after OK.
    public private(set) var sets: [String: Value]
    private struct State: Equatable, Sendable { var value: Value, setName: String, sets: [String: Value] }
    private var past: [State] = []
    private var opened: State
    private var state: State { State(value: value, setName: setName, sets: sets) }

    public init(store: NamedSetStore<Value>) {
        self.store = store
        let c = store.current()
        sets = store.sets()
        value = c.value
        // a set that's gone leaves its settings as changes to Photon's
        setName = sets.keys.first { PresetNames.same($0, c.set) } ?? store.defaultName
        opened = State(value: value, setName: setName, sets: sets)
    }

    public var names: [String] { [store.defaultName] + sets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    public var isModified: Bool { value != saved(setName) }
    public var title: String { setName + (isModified ? " (modified)" : "") }
    public var isUserSet: Bool { sets[setName] != nil }
    public var hasChanges: Bool { state != opened }
    public var canUndo: Bool { !past.isEmpty }

    private func saved(_ name: String) -> Value { sets[name] ?? .defaults }
    private mutating func remember() { past.append(state) }

    /// Changes the settings; one step to undo.
    public mutating func change<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        var v = value
        let r = try body(&v)
        if v != value { remember(); value = v }
        return r
    }

    private func named(_ name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hit = names.first(where: { PresetNames.same($0, n) }) else {
            throw PresetProblem("There's no set “\(n)”. There are: \(names.map { "“\($0)”" }.joined(separator: ", ")).")
        }
        return hit
    }

    public mutating func use(_ name: String) throws {
        let n = try named(name)
        remember()
        setName = n
        value = saved(n)
    }

    /// Photon's own settings again.
    public mutating func restoreDefaults() {
        remember()
        setName = store.defaultName
        value = .defaults
    }

    public func nameProblem(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "Give the set a name." }
        if n.count > 80 { return "That name is too long." }
        return PresetNames.same(n, store.defaultName) ? "“\(store.defaultName)” is Photon's own set. Choose another name." : nil
    }

    public mutating func save(as name: String) throws {
        if let p = nameProblem(name) { throw PresetProblem(p) }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        remember()
        let key = sets.keys.first { PresetNames.same($0, n) } ?? n
        sets[key] = value
        setName = key
    }

    /// Load Preset…: a set someone saved to a file, under a name that's free.
    public mutating func load(_ file: URL) throws {
        let r = try NamedSetStore<Value>.read(file: file)
        remember()
        let name = nameProblem(r.name) == nil ? r.name : "Set"
        if let have = sets.first(where: { PresetNames.from(name, $0.key) && $0.value == r.value })?.key { setName = have } else {
            let free = PresetNames.free(name) { x in sets.keys.contains { PresetNames.same($0, x) } }
            sets[free] = r.value
            setName = free
        }
        value = r.value
    }

    public mutating func delete(_ name: String) throws {
        let n = try named(name)
        guard sets[n] != nil else { throw PresetProblem("“\(n)” is Photon's own set and stays.") }
        remember()
        sets[n] = nil
        if setName == n { setName = store.defaultName; value = .defaults }
    }

    public mutating func undo() {
        guard let s = past.popLast() else { return }
        (value, setName, sets) = (s.value, s.setName, s.sets)
    }

    public mutating func commit() throws {
        for n in opened.sets.keys.sorted() where sets[n] == nil { try store.delete(n) }
        for (n, v) in sets where opened.sets[n] != v { try store.save(v, as: n) }
        try store.save(current: value, set: setName)
        opened = state
    }
}
