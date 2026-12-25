import Foundation

/// What Tethered Capture's and Auto Import's settings dialogs ask: where photos go as they arrive, what
/// they're called and what's put on them.
public struct ArrivalOptions: Codable, Equatable, Sendable {
    /// The folder the session's own folder is made in.
    public var destination: URL
    /// The session's name, and its folder's (Auto Import: the subfolder; empty puts photos in `destination` itself).
    public var session: String
    /// Segment Photos By Shots: a folder for each shot in the session's.
    public var segmentByShots = false
    public var shot = ""
    /// {folder} is the session's name.
    public var naming = FileNameTemplate("{name}")
    public var metadataPreset: String?
    public var keywords: [String] = []
    public var developPreset: UUID?
    /// Lightroom's box says it the other way round: Disable Auto Advance.
    public var autoAdvance = true

    public init(destination: URL, session: String = "") { self.destination = destination; self.session = session }

    private enum CodingKeys: String, CodingKey { case destination, session, segmentByShots, shot, naming, metadataPreset, keywords, developPreset, autoAdvance }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        destination = try c.decode(URL.self, forKey: .destination)
        session = (try? c.decodeIfPresent(String.self, forKey: .session)) ?? ""
        segmentByShots = (try? c.decodeIfPresent(Bool.self, forKey: .segmentByShots)) ?? false
        shot = (try? c.decodeIfPresent(String.self, forKey: .shot)) ?? ""
        naming = (try? c.decodeIfPresent(FileNameTemplate.self, forKey: .naming)) ?? FileNameTemplate("{name}")
        metadataPreset = try? c.decodeIfPresent(String.self, forKey: .metadataPreset)
        keywords = (try? c.decodeIfPresent([String].self, forKey: .keywords)) ?? []
        developPreset = try? c.decodeIfPresent(UUID.self, forKey: .developPreset)
        autoAdvance = (try? c.decodeIfPresent(Bool.self, forKey: .autoAdvance)) ?? true
    }

    public var sessionFolder: URL {
        let n = FileNameTemplate.clean(session)
        return n.isEmpty ? destination : destination.appendingPathComponent(n, isDirectory: true)
    }
    /// Where the next photo goes.
    public var folder: URL {
        let n = segmentByShots ? FileNameTemplate.clean(shot) : ""
        return n.isEmpty ? sessionFolder : sessionFolder.appendingPathComponent(n, isDirectory: true)
    }

    /// Why a session can't be started with these, if it can't.
    public var problem: String? {
        if FileNameTemplate.clean(session).isEmpty { return "Give the session a name." }
        if segmentByShots, FileNameTemplate.clean(shot).isEmpty { return "Give the first shot a name." }
        return naming.problem
    }

    /// The presets these name, looked up.
    public func recipe(metadata: MetadataPresetStore = MetadataPresetStore(), presets: [Preset]) -> ArrivalRecipe {
        let m = metadataPreset.flatMap(metadata.named)
        return ArrivalRecipe(texts: m?.texts ?? PhotoTexts(), keywords: (m?.keywords ?? []) + keywords, develop: developPreset.flatMap { id in presets.first { $0.id == id } })
    }
}

/// What's put on each photo as it's filed.
public struct ArrivalRecipe: Equatable, Sendable {
    public var texts: PhotoTexts
    public var keywords: [String]
    public var develop: Preset?
    public init(texts: PhotoTexts = PhotoTexts(), keywords: [String] = [], develop: Preset? = nil) { self.texts = texts; self.keywords = keywords; self.develop = develop }
    public var isEmpty: Bool { texts.isEmpty && keywords.isEmpty && develop == nil }

    /// Import's Apply During Import, on photos already in their place. A photo edited before keeps its edits:
    /// the develop preset is for the ones that have none. Returns the photos it couldn't be saved for.
    public func apply(to photos: [URL]) -> [(photo: URL, reason: String)] {
        guard !isEmpty else { return [] }
        var failed: [(photo: URL, reason: String)] = []
        for photo in photos {
            do {
                let edits = Sidecar.peek(for: photo)            // (asked first: saving the words keeps what an .xmp says as edits)
                if !keywords.isEmpty || !texts.isEmpty {
                    let m = Sidecar.metadata(for: photo) ?? LibraryMetadataXMP.read(photo, companion: nil) ?? LibraryMetadata()
                    try Sidecar.saveMetadata(MetadataPreset(name: "", texts: texts, keywords: keywords).on(m), for: photo)
                }
                if let develop, edits == nil || edits == EditSettings() {
                    try Sidecar.save(develop.apply(to: try Sidecar.loadOrXMP(for: photo) ?? EditSettings()).fitting(photo), for: photo)
                }
            } catch { failed.append((photo, error.localizedDescription)) }
        }
        return failed
    }
}

/// Both dialogs' settings as they were left.
public struct TetherPreferences: Codable, Equatable, Sendable {
    public struct AutoImport: Codable, Equatable, Sendable {
        public var enabled = false
        /// The folder that's watched.
        public var folder: URL?
        public var options: ArrivalOptions?
        public init() {}
        private enum CodingKeys: String, CodingKey { case enabled, folder, options }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
            folder = try? c.decodeIfPresent(URL.self, forKey: .folder)
            options = try? c.decodeIfPresent(ArrivalOptions.self, forKey: .options)
        }
    }

    public var tether: ArrivalOptions?
    public var autoImport = AutoImport()
    public init() {}

    private enum CodingKeys: String, CodingKey { case tether, autoImport }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tether = try? c.decodeIfPresent(ArrivalOptions.self, forKey: .tether)
        autoImport = (try? c.decodeIfPresent(AutoImport.self, forKey: .autoImport)) ?? AutoImport()
    }

    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Tethered Capture.json") }
    public static func load(from file: URL = defaultFile) -> TetherPreferences {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(TetherPreferences.self, from: $0) } ?? TetherPreferences()
    }
    public func save(to file: URL = defaultFile) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try e.encode(self), to: file, replacing: TetherPreferences.self)
    }
}
