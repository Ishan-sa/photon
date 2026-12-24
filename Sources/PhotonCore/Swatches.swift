import CoreGraphics
import Foundation

// Photoshop's Swatches panel: named colours in groups. The set is kept in Application
// Support/Photon/Swatches.json; until it's changed, it's Photon's own default one.

/// A named colour. `color` is the compositor's numbers, as layers keep them.
public struct Swatch: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var color: RGB
    public init(_ name: String, _ color: RGB, id: UUID = UUID()) { self.id = id; self.name = name; self.color = color }
}

/// A folder of swatches.
public struct SwatchGroup: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var swatches: [Swatch]
    public init(_ name: String, _ swatches: [Swatch] = [], id: UUID = UUID()) { self.id = id; self.name = name; self.swatches = swatches }

    private enum Keys: String, CodingKey { case id, name, swatches }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        swatches = try c.decodeIfPresent(LossyArray<Swatch>.self, forKey: .swatches)?.values ?? []
    }
}

/// Everything in the Swatches panel: the groups, and the swatches in none.
public struct SwatchSheet: Codable, Equatable, Sendable {
    public var groups: [SwatchGroup]
    /// Swatches outside every group (below the folders).
    public var loose: [Swatch]
    public init(groups: [SwatchGroup] = [], loose: [Swatch] = []) { self.groups = groups; self.loose = loose }

    private enum Keys: String, CodingKey { case groups, loose }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Keys.self)
        groups = try c.decodeIfPresent(LossyArray<SwatchGroup>.self, forKey: .groups)?.values ?? []
        loose = try c.decodeIfPresent(LossyArray<Swatch>.self, forKey: .loose)?.values ?? []
    }

    /// Every swatch, group by group.
    public var all: [Swatch] { groups.flatMap(\.swatches) + loose }
    public func swatch(_ id: UUID) -> Swatch? { all.first { $0.id == id } }
    public func group(_ id: UUID) -> SwatchGroup? { groups.first { $0.id == id } }
    /// The group a swatch is in; nil when it's in none.
    public func group(of swatch: UUID) -> SwatchGroup? { groups.first { $0.swatches.contains { $0.id == swatch } } }

    /// What Search finds: the swatches with `text` in their name, and whole groups with it in theirs.
    public func filtered(_ text: String) -> SwatchSheet {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return self }
        func hit(_ s: String) -> Bool { s.localizedCaseInsensitiveContains(q) }
        return SwatchSheet(groups: groups.compactMap { g in
            var g = g
            if !hit(g.name) { g.swatches.removeAll { !hit($0.name) } }
            return g.swatches.isEmpty ? nil : g
        }, loose: loose.filter { hit($0.name) })
    }

    // MARK: Editing

    /// Adds a swatch at the end of a group (nil, or one that's gone: outside them).
    public mutating func add(_ s: Swatch, to group: UUID? = nil) {
        if let i = groups.firstIndex(where: { $0.id == group }) { groups[i].swatches.append(s) } else { loose.append(s) }
    }

    /// Renames a swatch or a group.
    public mutating func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if let i = groups.firstIndex(where: { $0.id == id }) { groups[i].name = n; return }
        change(id) { $0.name = n }
    }

    private mutating func change(_ id: UUID, _ body: (inout Swatch) -> Void) {
        for g in groups.indices { if let i = groups[g].swatches.firstIndex(where: { $0.id == id }) { body(&groups[g].swatches[i]); return } }
        if let i = loose.firstIndex(where: { $0.id == id }) { body(&loose[i]) }
    }

    /// Deletes a swatch, or a group with what's in it.
    public mutating func remove(_ id: UUID) {
        groups.removeAll { $0.id == id }
        for g in groups.indices { groups[g].swatches.removeAll { $0.id == id } }
        loose.removeAll { $0.id == id }
    }

    /// A drag: the swatch goes in front of `target`, or at the end of the group `target` is (nil:
    /// the end of the ones outside the groups). A group goes in front of the group `target` is or is in.
    public mutating func move(_ id: UUID, before target: UUID?) {
        guard id != target else { return }
        if let g = group(id) {
            let to = target.flatMap { t in group(t) ?? group(of: t) }
            guard to?.id != id else { return }
            groups.removeAll { $0.id == id }
            groups.insert(g, at: groups.firstIndex { $0.id == to?.id } ?? groups.count)
            return
        }
        guard let s = swatch(id) else { return }
        remove(id)
        if let t = target {
            if let g = groups.firstIndex(where: { $0.id == t }) { groups[g].swatches.append(s); return }
            for g in groups.indices { if let i = groups[g].swatches.firstIndex(where: { $0.id == t }) { groups[g].swatches.insert(s, at: i); return } }
            if let i = loose.firstIndex(where: { $0.id == t }) { loose.insert(s, at: i); return }
        }
        loose.append(s)
    }

    /// Adds another set's groups after these; its ungrouped swatches become a group called `name`.
    public mutating func append(_ other: SwatchSheet, name: String) {
        func fresh(_ g: SwatchGroup) -> SwatchGroup { SwatchGroup(g.name, g.swatches.map { Swatch($0.name, $0.color) }) }
        if !other.loose.isEmpty { groups.append(fresh(SwatchGroup(name, other.loose))) }
        groups += other.groups.map(fresh)
    }

    // MARK: Photon's own set

    /// The default swatches: the twelve hues of the colour wheel at full strength, light, pastel and
    /// dark, and an even row of greys.
    public static let standard: SwatchSheet = {
        let hues = ["Red", "Orange", "Yellow", "Chartreuse", "Green", "Spring Green", "Cyan", "Azure", "Blue", "Violet", "Magenta", "Rose"]
        func row(_ group: String, _ prefix: String, s: Double, b: Double) -> SwatchGroup {
            SwatchGroup(group, hues.enumerated().map { i, n in Swatch(prefix + n, PSColorMath.rgb(h: Double(i) / 12, s: s, b: b)) })
        }
        return SwatchSheet(groups: [
            row("Pure", "", s: 1, b: 1),
            row("Light", "Light ", s: 0.5, b: 1),
            row("Pastel", "Pastel ", s: 0.25, b: 1),
            row("Dark", "Dark ", s: 1, b: 0.5),
            SwatchGroup("Grays", (0...10).map { i in
                let v = Double(10 - i) / 10
                return Swatch(i == 0 ? "White" : i == 10 ? "Black" : "\(i * 10)% Gray", RGB(v, v, v))
            }),
        ])
    }()
}

/// The user's swatches, shared by the app, photon-cli and photon-mcp.
public final class SwatchLibrary: @unchecked Sendable {
    public let file: URL
    public init(file: URL) { self.file = file }
    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Swatches.json") }
    nonisolated(unsafe) public static var shared = SwatchLibrary(file: defaultFile)

    /// What's saved; Photon's own set until something is.
    public var sheet: SwatchSheet {
        guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(SwatchSheet.self, from: d) else { return .standard }
        return s
    }

    /// Reads, changes and saves the set, one program at a time.
    @discardableResult
    public func change<T>(_ body: (inout SwatchSheet) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var s = sheet
            let r = try body(&s)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try LibraryFile.write(try e.encode(s), to: file, replacing: SwatchSheet.self)
            return r
        }
    }

    /// Import Swatches…: a file's groups are added, and what's in none goes in a group named after the file.
    @discardableResult
    public func importFile(_ url: URL) throws -> SwatchSheet {
        let s = try SwatchFile.read(url)
        try change { $0.append(s, name: url.deletingPathExtension().lastPathComponent) }
        return s
    }
}
