import Foundation

/// Where an export goes (Export Location): a folder beside the photos, one chosen for good, or one
/// asked for each time; and a subfolder in it.
public struct ExportDestination: Codable, Equatable, Sendable {
    public enum Base: String, Codable, CaseIterable, Sendable {
        case photos, folder, later
        public var label: String {
            switch self {
            case .photos: "Folder of the original photos"
            case .folder: "Specific folder"
            case .later: "Choose folder later (useful for presets)"
            }
        }
    }
    public var base: Base
    public var path: String
    public var subfolder: String
    public init(_ base: Base = .photos, path: String = "", subfolder: String = "Exports") { self.base = base; self.path = path; self.subfolder = subfolder }

    /// `photos`: the photos' folder; `chosen`: the one asked for. nil when there's none to use.
    public func url(photos: URL?, chosen: URL? = nil) -> URL? {
        let root: URL? = switch base {
        case .photos: photos?.standardizedFileURL
        case .folder: path.isEmpty ? nil : URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        case .later: chosen
        }
        // names only: a subfolder never leads out of the folder
        let names = subfolder.split(separator: "/").map(String.init).filter { $0 != "." && $0 != ".." && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return names.reduce(root) { $0?.appendingPathComponent($1, isDirectory: true) }
    }
}

/// A named set of export settings with its own folder.
public struct ExportPreset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var options: ExportOptions
    public var destination: ExportDestination

    public init(id: UUID = UUID(), name: String, options: ExportOptions, destination: ExportDestination) {
        self.id = id; self.name = name; self.options = options; self.destination = destination
    }

    public var isBuiltIn: Bool { Self.groups.contains { $0.presets.contains { $0.id == id } } }

    // MARK: Photon's own

    private static func made(_ n: Int, _ name: String, _ folder: String, _ change: (inout ExportOptions) -> Void) -> ExportPreset {
        var o = ExportOptions()
        o.metadata = .allExceptCamera
        o.stripLocation = true
        o.removePeople = true
        change(&o)
        return ExportPreset(id: UUID(uuidString: String(format: "E0000000-0000-4000-8000-%012d", n))!, name: name, options: o,
                            destination: ExportDestination(.photos, subfolder: "Exports/" + folder))
    }

    /// The presets Photon comes with. The sizes, and where they're from, are in docs/export.md.
    public static let groups: [(name: String, presets: [ExportPreset])] = [
        ("Property", [
            // boards ask for 1024 to 2048 px on the long edge; Zillow suggests 1536 × 1152 and takes files up to 5 MB from a feed
            made(1, "MLS and Portals (2048 px)", "MLS") { $0.quality = 85; $0.resize = .longEdge; $0.resizeValue = 2048; $0.maxKB = 5000; $0.sharpening = .init(.screen) },
            // the width of a full HD screen
            made(2, "Website (1920 px)", "Web") { $0.quality = 78; $0.resize = .longEdge; $0.resizeValue = 1920; $0.sharpening = .init(.screen) },
            // 297 mm at 300 ppi
            made(3, "Brochure, A4 at 300 ppi", "Brochure") { $0.quality = 95; $0.resize = .longEdge; $0.resizeValue = 3508; $0.sharpening = .init(.matte) },
            made(4, "Print, Full Size", "Print") { $0.quality = 95; $0.sharpening = .init(.glossy); $0.metadata = .all; $0.stripLocation = false; $0.removePeople = false },
        ]),
        ("Social Media", [
            made(5, "Instagram Feed (1080 px wide)", "Instagram") { $0.quality = 90; $0.resize = .width; $0.resizeValue = 1080; $0.sharpening = .init(.screen) },
            made(6, "Story, Reel (1080 × 1920)", "Story") { $0.quality = 90; $0.resize = .widthHeight; $0.resizeValue = 1080; $0.resizeHeight = 1920; $0.sharpening = .init(.screen) },
        ]),
    ]
    public static var builtIns: [ExportPreset] { groups.flatMap(\.presets) }
}

/// The user's export presets, one JSON file each in Application Support/Photon/Export Presets.
public struct ExportPresetStore: Sendable {
    public let folder: URL
    public static let fileExtension = "photonexport"
    public static var defaultFolder: URL { DocumentPackage.supportDirectory.appendingPathComponent("Export Presets", isDirectory: true) }
    public init(folder: URL = ExportPresetStore.defaultFolder) { self.folder = folder }

    public struct StoreError: LocalizedError { public let errorDescription: String? }

    private func entries() -> [(url: URL, preset: ExportPreset)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { $0.pathExtension == Self.fileExtension }
            .compactMap { u in (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(ExportPreset.self, from: $0) }.map { (u, $0) } }
    }

    /// By name. A file that isn't a preset is left out.
    public func list() -> [ExportPreset] { entries().map(\.preset).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    /// One by its name (any case), the user's before Photon's.
    public func named(_ name: String) -> ExportPreset? {
        (list() + ExportPreset.builtIns).first { $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }
    }

    /// A new preset, or the one with its id changed. Names are kept apart: two presets never have the same.
    @discardableResult
    public func save(_ p: ExportPreset) throws -> ExportPreset {
        var p = p
        p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.name.isEmpty else { throw StoreError(errorDescription: "Give the preset a name.") }
        guard !p.isBuiltIn else { throw StoreError(errorDescription: "“\(p.name)” is one of Photon's own. Save it under a new name instead.") }
        let all = entries()
        if (all.map(\.preset) + ExportPreset.builtIns).contains(where: { $0.id != p.id && $0.name.caseInsensitiveCompare(p.name) == .orderedSame }) {
            throw StoreError(errorDescription: "There's a preset called “\(p.name)” already.")
        }
        let old = all.first { $0.preset.id == p.id }?.url
        let stem = (PresetStore.fileName(for: p.name) as NSString).deletingPathExtension
        var url = folder.appendingPathComponent(stem + "." + Self.fileExtension), n = 2
        // another preset's file ("A/B" and "A:B" are both "A-B"), or one that can't be read: kept
        while FileManager.default.fileExists(atPath: url.path), url.lastPathComponent.lowercased() != old?.lastPathComponent.lowercased() {
            url = folder.appendingPathComponent("\(stem) \(n)." + Self.fileExtension); n += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encode(p).write(to: url, options: .atomic)
        if let old, old.lastPathComponent.lowercased() != url.lastPathComponent.lowercased() { try? FileManager.default.removeItem(at: old) }
        return p
    }

    public func delete(_ id: UUID) throws {
        guard let e = entries().first(where: { $0.preset.id == id }) else { throw StoreError(errorDescription: "That preset isn't there any more.") }
        try FileManager.default.removeItem(at: e.url)
    }

    static func encode(_ p: ExportPreset) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(p)
    }

    /// Writes a preset to a file someone else can import.
    public func export(_ p: ExportPreset, to url: URL) throws { try Self.encode(p).write(to: url, options: .atomic) }

    /// Adds a preset from a file, as a new one (" 2" after its name when that's taken).
    @discardableResult
    public func add(from url: URL) throws -> ExportPreset {
        guard var p = try? JSONDecoder().decode(ExportPreset.self, from: Data(contentsOf: url)) else {
            throw StoreError(errorDescription: "\(url.lastPathComponent) isn't a Photon export preset.")
        }
        p.id = UUID()
        let base = p.name
        var n = 2
        while named(p.name) != nil { p.name = "\(base) \(n)"; n += 1 }
        return try save(p)
    }
}

/// One go of the Export dialog: the same photos with each preset ticked, into its own folder.
public enum ExportRun {
    public struct Item: Sendable {
        public var name: String
        public var options: ExportOptions
        public var folder: URL
        public init(name: String, options: ExportOptions, folder: URL) { self.name = name; self.options = options; self.folder = folder }
    }
    public struct Outcome: Sendable, Identifiable {
        public var item: Item
        public var results: [ExportResult]
        public var id: String { item.name + "\n" + item.folder.path }
        public var exported: Int { results.filter { $0.error == nil }.count }
    }

    /// `existing`: for the presets that say Ask. Two presets into one folder never write over each other's files.
    public static func run(_ jobs: [ExportJob], _ items: [Item], existing: Exporter.Existing = .rename, cancelled: @escaping @Sendable () -> Bool = { false },
                           progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> [Outcome] {
        var out: [Outcome] = [], written: [String: Set<String>] = [:]
        for (n, item) in items.enumerated() {
            if cancelled() { break }
            let key = item.folder.resolvingSymlinksInPath().path.lowercased()
            var results: [ExportResult]
            do {
                results = try await Exporter(options: item.options).run(jobs, to: item.folder, existing: item.options.existing.choice ?? existing,
                                                                        reserved: written[key] ?? [], cancelled: cancelled) { d, _ in progress(n * jobs.count + d, items.count * jobs.count) }
            } catch { results = [ExportResult(name: item.name, error: error.localizedDescription)] }
            written[key, default: []].formUnion(results.filter { $0.error == nil }.map { $0.name.lowercased() })
            out.append(Outcome(item: item, results: results))
        }
        return out
    }
}
