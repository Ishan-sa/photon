import Foundation

/// Lightroom's metadata preset: a name for the words put on photos (creator, copyright…), as they come in or later.
public struct MetadataPreset: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var texts: PhotoTexts
    public var keywords: [String]
    public var id: String { name.lowercased() }

    public init(name: String, texts: PhotoTexts = PhotoTexts(), keywords: [String] = []) {
        self.name = name; self.texts = texts; self.keywords = LibraryMetadata.cleanKeywords(keywords)
    }

    private enum CodingKeys: String, CodingKey { case name, texts, keywords }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name), texts: (try? c.decodeIfPresent(PhotoTexts.self, forKey: .texts)) ?? PhotoTexts(),
                  keywords: (try? c.decodeIfPresent([String].self, forKey: .keywords)) ?? [])
    }
}

extension MetadataPreset {
    public var isEmpty: Bool { texts.isEmpty && keywords.isEmpty }

    /// The photo's metadata with the preset on it: its texts in place of the photo's, its keywords added.
    public func on(_ m: LibraryMetadata) -> LibraryMetadata {
        var m = m
        m.texts = texts.over(m.texts)
        m.keywords += keywords
        return m
    }

    /// With the preset taken off again (the Painter's eraser): only what's still as the preset has it goes.
    public func off(_ m: LibraryMetadata) -> LibraryMetadata {
        var m = m
        for f in PhotoTexts.fields { if let t = texts[keyPath: f.path], m.texts[keyPath: f.path] == t { m.texts[keyPath: f.path] = nil } }
        let gone = Set(keywords.map(Self.last))
        m.keywords.removeAll { gone.contains($0.lowercased()) }
        return m
    }

    /// Whether the photo has all of it. `texts`: what the photo shows, its file's own included.
    public func isOn(_ m: LibraryMetadata, texts shown: PhotoTexts) -> Bool {
        guard !isEmpty else { return false }
        let has = Set(m.keywords.map { $0.lowercased() })
        return keywords.allSatisfy { has.contains(Self.last($0)) }
            && PhotoTexts.fields.allSatisfy { f in texts[keyPath: f.path].map { $0 == shown[keyPath: f.path] } ?? true }
    }

    /// The keyword itself of "Places > Dubai", which is what a photo has.
    private static func last(_ k: String) -> String {
        (k.split(separator: ">").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? k).lowercased()
    }
}

/// The metadata presets, in one file beside Photon's other ones.
public struct MetadataPresetStore: Sendable {
    public let file: URL
    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Metadata Presets.json") }
    public init(file: URL = MetadataPresetStore.defaultFile) { self.file = file }

    public enum Failure: LocalizedError, Equatable {
        case noName, notFound(String)
        public var errorDescription: String? {
            switch self {
            case .noName: "Give the metadata preset a name."
            case .notFound(let n): "There's no metadata preset “\(n)”."
            }
        }
    }

    private struct Document: Codable {
        var presets: [MetadataPreset] = []
        init(_ p: [MetadataPreset]) { presets = p }
        init(from decoder: Decoder) throws {
            presets = (try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(LossyArray<MetadataPreset>.self, forKey: .presets))?.values ?? []
        }
    }

    public func list() -> [MetadataPreset] {
        ((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Document.self, from: $0) }?.presets ?? [])
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func named(_ name: String) -> MetadataPreset? { list().first { $0.id == name.trimmingCharacters(in: .whitespaces).lowercased() } }

    /// Adds it, or puts it in place of the one with its name.
    public func save(_ p: MetadataPreset) throws {
        var p = p
        p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.name.isEmpty else { throw Failure.noName }
        try change { $0.removeAll { $0.id == p.id }; $0.append(p) }
    }

    public func delete(_ name: String) throws {
        guard let there = named(name) else { throw Failure.notFound(name) }
        try change { $0.removeAll { $0.id == there.id } }
    }

    private func change(_ edit: (inout [MetadataPreset]) -> Void) throws {
        try FileLock.hold(file) {
            var all = list()
            edit(&all)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try LibraryFile.write(try e.encode(Document(all)), to: file, replacing: Document.self)
        }
    }
}
