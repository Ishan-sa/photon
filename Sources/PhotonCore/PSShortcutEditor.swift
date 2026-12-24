import Foundation

/// The Keyboard Shortcuts dialog without its window: a copy of the keys and the sets to change,
/// written only by `commit()`. photon-cli and photon-mcp make the same changes with it.
public struct PSShortcutEditor: Sendable {
    public let store: PSShortcutStore
    public private(set) var map: PSKeymap
    /// The set the keys started from.
    public private(set) var setName: String
    /// The user's sets, as they'll be after OK.
    public private(set) var sets: [String: [String: [String]]]
    private var past: [State] = []
    /// As it is on disk.
    private var opened: State

    private struct State: Equatable, Sendable { var map: PSKeymap, setName: String, sets: [String: [String: [String]]] }
    private var state: State { State(map: map, setName: setName, sets: sets) }

    public init(store: PSShortcutStore = PSShortcutStore()) {
        self.store = store
        let c = store.current()
        sets = store.sets()
        map = PSKeymap(changes: c.changes)
        // a set that's gone (or was never there) leaves its keys as changes to the defaults
        setName = sets.keys.first { PSShortcutStore.same($0, c.set) } ?? PSShortcutStore.defaultName
        opened = State(map: map, setName: setName, sets: sets)
    }

    // MARK: Sets

    /// Photon Defaults, then the user's by name.
    public var names: [String] { [PSShortcutStore.defaultName] + sets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    public var isModified: Bool { map.changes != changes(of: setName) }
    /// "My Keys (modified)".
    public var title: String { setName + (isModified ? " (modified)" : "") }
    public var isUserSet: Bool { sets[setName] != nil }
    public var hasChanges: Bool { state != opened }

    private func changes(of name: String) -> [String: [String]] { sets[name] ?? [:] }

    private func named(_ name: String) throws -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hit = names.first(where: { PSShortcutStore.same($0, n) }) else {
            throw PSShortcutProblem("There's no set “\(n)”. There are: \(names.map { "“\($0)”" }.joined(separator: ", ")).")
        }
        return hit
    }

    /// Picks a set: its keys replace the ones there.
    public mutating func use(_ name: String) throws {
        let n = try named(name)
        remember()
        setName = n
        map = PSKeymap(changes: changes(of: n))
    }

    /// The set's own keys again, dropping what's been changed since.
    public mutating func reset() {
        remember()
        map = PSKeymap(changes: changes(of: setName))
    }

    /// Why a set can't have this name.
    public static func nameProblem(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return "Give the set a name." }
        if n.count > 80 { return "That name is too long." }
        return PSShortcutStore.same(n, PSShortcutStore.defaultName) ? "“\(PSShortcutStore.defaultName)” is Photon's own set. Choose another name." : nil
    }

    /// Saves the keys as the user's set `name` (new, or changed) and goes on with it.
    public mutating func save(as name: String) throws {
        if let p = Self.nameProblem(name) { throw PSShortcutProblem(p) }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        remember()
        let key = sets.keys.first { PSShortcutStore.same($0, n) } ?? n
        sets[key] = map.changes
        setName = key
    }

    /// Takes one of the user's sets away; the keys in use go back to Photon's when they were its.
    public mutating func delete(_ name: String) throws {
        let n = try named(name)
        guard sets[n] != nil else { throw PSShortcutProblem("“\(n)” is Photon's own set and stays.") }
        remember()
        sets[n] = nil
        if setName == n {
            setName = PSShortcutStore.defaultName
            map = .defaults
        }
    }

    // MARK: Keys

    /// A key someone typed for a command: refused, or free, or taken from other commands if accepted.
    public struct Proposal: Equatable, Sendable {
        public let command: PSCommand
        /// The command's keys once accepted.
        public let keys: [PSKeyCombo]
        /// Who loses which key.
        public let conflicts: [Conflict]
        public struct Conflict: Equatable, Sendable { public let key: PSKeyCombo; public let command: PSCommand }

        /// "⌘X is already in use and will be removed from Edit ▸ Cut if accepted."
        public var warning: String? {
            guard let k = conflicts.first?.key else { return nil }
            let from = conflicts.filter { $0.key == k }.map(\.command.place)
            let list = from.count > 1 ? from.dropLast().joined(separator: ", ") + " and " + from.last! : from[0]
            return "\(k.symbol) is already in use and will be removed from \(list) if accepted."
        }
    }

    private func proposal(_ c: PSCommand, _ keys: [PSKeyCombo]) -> Proposal {
        Proposal(command: c, keys: keys, conflicts: keys.flatMap { k in map.others(using: k, than: c.id).map { .init(key: k, command: $0) } })
    }

    /// `key` for command `id`, in place of `old` or, without one, added to its keys.
    public func propose(_ key: PSKeyCombo, for id: String, replacing old: PSKeyCombo? = nil) throws -> Proposal {
        let c = try command(id)
        if let why = PSKeyRules.refusal(of: key, for: c) { throw PSShortcutProblem(why) }
        var keys = map.keys(id)
        if c.area == .tools { keys = [key] }                              // one letter each
        else if let old, let i = keys.firstIndex(of: old) { keys[i] = key }
        else if !keys.contains(key) { keys.append(key) }
        var seen: [PSKeyCombo] = []
        for k in keys where !seen.contains(k) { seen.append(k) }
        return proposal(c, seen)
    }

    /// Photon's own keys for the command.
    public func proposeDefault(for id: String) throws -> Proposal {
        let c = try command(id)
        return proposal(c, c.defaults)
    }

    public mutating func accept(_ p: Proposal) {
        guard map.keys(p.command.id) != p.keys || !p.conflicts.isEmpty else { return }
        remember()
        map.set(p.command.id, p.keys)
    }

    /// Takes `key` away from the command, or all its keys.
    public mutating func remove(_ key: PSKeyCombo? = nil, from id: String) throws {
        _ = try command(id)
        let left = key.map { k in map.keys(id).filter { $0 != k } } ?? []
        guard left != map.keys(id) else { return }
        remember()
        map.set(id, left)
    }

    private func command(_ id: String) throws -> PSCommand {
        guard let c = PSCommandTable.command(id) else {
            throw PSShortcutProblem(PSShortcutTable.entry(id) == nil ? "There's no command “\(id)”." : "The keys of “\(PSShortcutTable.entry(id)!.title)” can't be changed.")
        }
        return c
    }

    // MARK: Undo, OK

    public var canUndo: Bool { !past.isEmpty }
    private mutating func remember() { past.append(state) }

    /// Takes back the last change made here.
    public mutating func undo() {
        guard let s = past.popLast() else { return }
        (map, setName, sets) = (s.map, s.setName, s.sets)
    }

    /// OK: the sets and the keys in use go to disk.
    public mutating func commit() throws {
        for n in opened.sets.keys.sorted() where sets[n] == nil { try store.delete(set: n) }
        for (n, c) in sets where opened.sets[n] != c { try store.save(set: n, c) }
        try store.save(.init(set: setName, changes: map.changes))
        opened = state
    }
}
