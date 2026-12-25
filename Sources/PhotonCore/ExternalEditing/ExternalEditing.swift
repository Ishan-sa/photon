import Foundation

// Photo ▸ Edit In (Lightroom Classic) for other programs: which ones, what file they're handed, and
// what comes back. Compose is the editor on ⌘E until another is chosen in Settings ▸ External
// Editing; ⌥⌘E is the additional one, and saved presets are listed under both.
//
// The rules: a camera RAW is never handed over (its program could write into it), an original is only
// handed over when the person chose Edit Original, and a program is only launched by `ExternalLauncher`.

/// Copy File Options: what the file handed to the other program is like.
public struct ExternalFileOptions: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case tiff, psd, jpeg
        public var label: String { switch self { case .tiff: "TIFF"; case .psd: "PSD"; case .jpeg: "JPEG" } }
        public var fileExtension: String { switch self { case .tiff: "tif"; case .psd: "psd"; case .jpeg: "jpg" } }
    }
    /// TIFF only.
    public enum Compression: String, Codable, CaseIterable, Sendable {
        case none, lzw, zip
        public var label: String { switch self { case .none: "None"; case .lzw: "LZW"; case .zip: "ZIP" } }
        /// The TIFF tag's number.
        var tag: Int { switch self { case .none: 1; case .lzw: 5; case .zip: 8 } }
    }

    public var format: Format = .tiff
    public var colorSpace: ExportOptions.ColorProfile = .proPhotoRGB
    /// 16 or 8 (a JPEG has 8).
    public var bitDepth = 16
    /// Pixels per inch, written in the file.
    public var resolution = 240.0
    public var compression: Compression = .none
    /// JPEG only, 0–100.
    public var quality = 100
    public var naming = FileNameTemplate("{name}-Edit")

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        self.init()
        format = get(.format, format); colorSpace = get(.colorSpace, colorSpace); bitDepth = get(.bitDepth, bitDepth)
        resolution = get(.resolution, resolution); compression = get(.compression, compression)
        quality = get(.quality, quality); naming = get(.naming, naming)
        self = checked
    }

    /// The bits the file really has.
    public var bits: Int { format == .jpeg ? 8 : bitDepth }

    /// Everything within what a file can have.
    public var checked: ExternalFileOptions {
        var o = self
        o.bitDepth = bitDepth == 8 ? 8 : 16
        o.resolution = resolution.isFinite ? min(max(resolution, 1), 30_000) : 240
        o.quality = min(max(quality, 0), 100)
        if o.naming.problem != nil { o.naming = FileNameTemplate("{name}-Edit") }
        return o
    }

    /// "TIFF, ProPhoto RGB, 16 bits/component, 240 ppi, ZIP".
    public var summary: String {
        var s = "\(format.label), \(colorSpace.label), \(bits) bits/component, \(Int(resolution.rounded())) ppi"
        if format == .tiff, compression != .none { s += ", \(compression.label)" }
        if format == .jpeg { s += ", quality \(quality)" }
        return s
    }
}

/// A program on this Mac, by its bundle.
public struct ExternalApp: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    /// Finds it again when it was moved or updated.
    public var bundleID: String?

    public init(name: String, path: String, bundleID: String? = nil) { self.name = name; self.path = path; self.bundleID = bundleID }

    /// Reads (never starts) the program at `url`.
    public init(bundle url: URL) throws {
        var isDir: ObjCBool = false
        guard url.pathExtension.lowercased() == "app", FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw ExternalEditError.notAnApp(url.lastPathComponent)
        }
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let d = try? Data(contentsOf: plist), d.count < 4 << 20,
              let info = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any],
              info["CFBundleExecutable"] is String else { throw ExternalEditError.notAnApp(url.lastPathComponent) }
        let id = info["CFBundleIdentifier"] as? String
        guard id != Self.photonID else { throw ExternalEditError.photonItself }
        self.init(name: url.deletingPathExtension().lastPathComponent, path: url.standardizedFileURL.path, bundleID: id)
    }

    static let photonID = "com.ishansachdeva.photon"
}

/// An editor and the file it wants: the primary one, the additional one, or a saved preset.
public struct ExternalEditor: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var app: ExternalApp
    public var options: ExternalFileOptions

    public init(id: UUID = UUID(), name: String? = nil, app: ExternalApp, options: ExternalFileOptions = ExternalFileOptions()) {
        self.id = id; self.name = name ?? app.name; self.app = app; self.options = options
    }
}

/// Settings ▸ External Editing (besides Edit in Compose's own Color Space and Bit Depth).
public struct ExternalEditingSettings: Codable, Equatable, Sendable {
    /// ⌘E; nil: Compose.
    public var primary: ExternalEditor?
    /// ⌥⌘E, the Additional External Editor; nil: asks for a program.
    public var additional: ExternalEditor?
    public var presets: [ExternalEditor] = []
    public var stackWithOriginal = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        primary = (try? c.decodeIfPresent(ExternalEditor.self, forKey: .primary)) ?? nil
        additional = (try? c.decodeIfPresent(ExternalEditor.self, forKey: .additional)) ?? nil
        presets = ((try? c.decodeIfPresent(LossyArray<ExternalEditor>.self, forKey: .presets)) ?? nil)?.values ?? []
        stackWithOriginal = ((try? c.decodeIfPresent(Bool.self, forKey: .stackWithOriginal)) ?? nil) ?? true
    }

    /// By name, whatever its case.
    public func preset(named n: String) -> ExternalEditor? { presets.first { $0.name.caseInsensitiveCompare(n) == .orderedSame } }

    /// Adds a preset, or takes the place of the one with its name.
    public mutating func save(_ p: ExternalEditor) throws {
        var p = p
        p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.name.isEmpty, p.name.count <= 100 else { throw ExternalEditError.badName }
        p.options = p.options.checked
        if let i = presets.firstIndex(where: { $0.name.caseInsensitiveCompare(p.name) == .orderedSame }) { p.id = presets[i].id; presets[i] = p }
        else { presets.append(p) }
    }
}

/// `External Editing.json` in Photon's support folder: the app, photon-cli and photon-mcp share it.
public struct ExternalEditingStore: Sendable {
    public let file: URL
    public init(file: URL = DocumentPackage.supportDirectory.appendingPathComponent("External Editing.json")) { self.file = file }

    public func load() -> ExternalEditingSettings {
        guard let d = try? Data(contentsOf: file), let s = try? LibraryFile.decode(ExternalEditingSettings.self, d) else { return ExternalEditingSettings() }
        return s.value
    }

    @discardableResult
    public func change(_ body: (inout ExternalEditingSettings) throws -> Void) throws -> ExternalEditingSettings {
        try FileLock.hold(file) {
            var s = load()
            try body(&s)
            let e = JSONEncoder()
            e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try LibraryFile.write(try e.encode(s), to: file, replacing: ExternalEditingSettings.self)
            return s
        }
    }
}

/// The dialog's What to Edit.
public enum ExternalEditWhat: String, Codable, CaseIterable, Sendable {
    case copyWithAdjustments = "copy-with-adjustments", copy, original

    public var label: String {
        switch self {
        case .copyWithAdjustments: "Edit a Copy with Photon Adjustments"
        case .copy: "Edit a Copy"
        case .original: "Edit Original"
        }
    }
    public var help: String {
        switch self {
        case .copyWithAdjustments: "Apply Photon adjustments to a copy of the file and edit the copy. The copy will not contain layers or alpha channels, even if the original did."
        case .copy: "Edit a copy of the original file. Photon adjustments will not be visible in the other program."
        case .original: "Edit the original file. Photon adjustments will not be visible in the other program, and what it saves replaces the original."
        }
    }
}

public enum ExternalEditError: Error, LocalizedError, Equatable {
    case raw(String), video(String), notAnApp(String), photonItself, badName, launching(String), missing(String), failed(String)
    public var errorDescription: String? {
        switch self {
        case .raw(let n): "“\(n)” is a camera RAW. Other programs get a copy with Photon's adjustments, never the RAW itself."
        case .video(let n): "“\(n)” is a video. Edit In is for photos."
        case .notAnApp(let n): "“\(n)” isn't an application."
        case .photonItself: "That's Photon. Use Edit in Compose for its own layers."
        case .badName: "A preset needs a name (up to 100 characters)."
        case .launching(let s): s
        case .missing(let n): "“\(n)” isn't on this Mac any more. Choose it again in Settings ▸ External Editing."
        case .failed(let s): s
        }
    }
}
