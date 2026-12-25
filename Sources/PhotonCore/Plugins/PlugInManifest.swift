import CryptoKit
import Foundation

// Photon's own plug-ins: a folder with a `plugin.json` and one file, which is either a filter written in
// the small language of PlugInSource.swift or a `.cube` table. Photon does the running, so a plug-in is
// numbers and arithmetic: it has no way to open a file, reach the network or start anything.
//
//     {
//       "format": 1,
//       "identifier": "com.example.duotone",
//       "name": "Duotone",
//       "version": "1.2",
//       "kind": "filter",                      ("lut" for a .cube)
//       "file": "duotone.metal",
//       "reach": 0,                            (how far pixel(x, y) looks, in px at 100%)
//       "parameters": [
//         { "key": "amount", "label": "Amount", "min": 0, "max": 100, "default": 100, "unit": "%" },
//         { "key": "mode", "label": "Mode", "choices": ["Soft", "Hard"], "default": 0 },
//         { "key": "mono", "label": "Monochrome", "toggle": true, "default": 1 }
//       ]
//     }

public struct PlugInError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// One setting of a plug-in, as the manifest writes it and a document keeps it.
public struct PlugInParameter: Codable, Equatable, Hashable, Sendable {
    public var key: String
    public var label: String
    public var min, max: Double
    public var defaultValue: Double
    public var unit: String?
    public var decimals: Int?
    public var choices: [String]?
    public var toggle: Bool?

    enum CodingKeys: String, CodingKey { case key, label, min, max, defaultValue = "default", unit, decimals, choices, toggle }

    public init(_ key: String, _ label: String, _ min: Double, _ max: Double, _ def: Double, unit: String? = nil, decimals: Int? = nil, choices: [String]? = nil, toggle: Bool? = nil) {
        self.key = key; self.label = label; self.min = min; self.max = max; defaultValue = def
        self.unit = unit; self.decimals = decimals; self.choices = choices; self.toggle = toggle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? key.capitalized
        choices = try c.decodeIfPresent([String].self, forKey: .choices)
        toggle = try c.decodeIfPresent(Bool.self, forKey: .toggle)
        let whole = choices.map { Double(Swift.max($0.count - 1, 0)) } ?? (toggle == true ? 1 : nil)
        min = whole == nil ? try c.decodeIfPresent(Double.self, forKey: .min) ?? 0 : 0
        max = try whole ?? c.decodeIfPresent(Double.self, forKey: .max) ?? 100
        if let b = try? c.decode(Bool.self, forKey: .defaultValue) { defaultValue = b ? 1 : 0 } else { defaultValue = try c.decodeIfPresent(Double.self, forKey: .defaultValue) ?? min }
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        decimals = try c.decodeIfPresent(Int.self, forKey: .decimals)
        if let p = problem { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: p)) }
    }

    /// Why it can't be used; nil when it can.
    var problem: String? {
        guard key.count <= 32, key.range(of: "^[a-z][a-z0-9]*$", options: .regularExpression) != nil else { return "a setting's key is small letters and digits (“\(key.prefix(40))”)." }
        if PlugInSource.isTaken(key) || Self.filterKeys.contains(key) { return "“\(key)” can't be a setting's key: it has another meaning." }
        if !PlugInManifest.isPlain(label, 1...60) || !PlugInManifest.isPlain(unit ?? "", 0...16) { return "the label or unit of “\(key)” is empty, too long or has odd characters." }
        if let c = choices, !(2...32).contains(c.count) || c.contains(where: { !PlugInManifest.isPlain($0, 1...60) }) { return "“\(key)” needs 2 to 32 choices, each with a name." }
        if choices != nil, toggle == true { return "“\(key)” is either a list of choices or a switch." }
        guard [min, max, defaultValue].allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }), min < max, (min...max).contains(defaultValue) else { return "“\(key)” needs a min below its max, and a default between them." }
        if !(0...6).contains(decimals ?? 0) { return "“\(key)” has 0 to 6 decimals." }
        return nil
    }

    /// What a filter's settings on the command line and in the document are called already.
    static let filterKeys: Set<String> = ["enabled", "visible", "on", "blend", "exact", "opacity", "foreground", "background", "seed", "plugin", "update", "id", "kind", "channels"]

    public var param: SmartFilterParam {
        SmartFilterParam(key, label, min, max, defaultValue, unit: unit ?? "", decimals: decimals ?? 0, choices: choices ?? [], toggle: toggle ?? false)
    }
}

public struct PlugInManifest: Codable, Equatable, Hashable, Sendable {
    /// `unit`: a filter of an Image Unit (ImageUnits.swift); no plugin.json can say so.
    public enum Kind: String, Codable, Sendable { case filter, lut, unit
        public var label: String { self == .lut ? "Color table" : self == .unit ? "Image Unit" : "Filter" }
    }
    public var format = 1
    public var identifier: String
    public var name: String
    public var version: String
    public var kind: Kind
    public var file: String
    public var author: String?
    public var license: String?
    public var description: String?
    public var reach: Double?
    public var parameters: [PlugInParameter]?

    public static let fileName = "plugin.json"
    public static let maxBytes = 65_536, maxTableBytes = 8 << 20, maxReach = 256.0, maxParameters = 24

    /// Reads and checks a manifest; every field that names something is checked before it's used.
    public static func read(_ data: Data) throws -> PlugInManifest {
        guard data.count <= maxBytes else { throw PlugInError("plugin.json is over \(maxBytes / 1024) KB.") }
        // the version first: a later format may have other fields altogether
        guard let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw PlugInError("plugin.json isn't JSON.") }
        guard let f = (top["format"] as? NSNumber)?.intValue else { throw PlugInError("plugin.json has no “format” (1).") }
        guard f == 1 else { throw PlugInError("plugin.json is format \(f), which this version of Photon doesn't know. A newer Photon may.") }
        let m: PlugInManifest
        do { m = try JSONDecoder().decode(PlugInManifest.self, from: data) } catch let e as DecodingError { throw PlugInError("plugin.json: " + say(e)) }
        try m.check()
        return m
    }

    private static func say(_ e: DecodingError) -> String {
        func at(_ c: DecodingError.Context, _ k: CodingKey? = nil) -> String {
            let p = (c.codingPath + (k.map { [$0] } ?? [])).map { $0.intValue.map { "[\($0 + 1)]" } ?? $0.stringValue }.joined(separator: " ")
            return p.isEmpty ? "it" : "“\(p)”"
        }
        switch e {
        case .keyNotFound(let k, let c): return "\(at(c, k)) is missing."
        case .typeMismatch(_, let c), .valueNotFound(_, let c): return "\(at(c)) isn't the kind of value it should be."
        case .dataCorrupted(let c): return c.debugDescription.hasSuffix(".") && c.debugDescription.contains("“") || c.debugDescription.contains("setting") ? c.debugDescription : "\(at(c)) isn't one of the values it can have."
        @unknown default: return "it can't be read."
        }
    }

    /// One line of ordinary text: no control characters, and none that turn the writing direction round.
    static func isPlain(_ s: String, _ length: ClosedRange<Int>) -> Bool {
        length.contains(s.count) && s.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) && $0.properties.generalCategory != .format }
            && (s.isEmpty || !s.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    static func isIdentifier(_ s: String) -> Bool {
        (3...80).contains(s.count) && s.range(of: "^[a-z0-9]+([.-][a-z0-9]+)*$", options: .regularExpression) != nil
    }

    /// A file straight inside the plug-in's folder.
    static func isFileName(_ s: String) -> Bool {
        (1...100).contains(s.count) && s.range(of: "^[A-Za-z0-9_][A-Za-z0-9 ._-]*$", options: .regularExpression) != nil && !s.contains("..")
    }

    private func check() throws {
        guard kind != .unit, !identifier.hasPrefix(ImageUnit.prefix) else { throw PlugInError("plugin.json: “unit” is what Photon calls Image Units, so it can't be the kind, or the start of the identifier.") }
        guard Self.isIdentifier(identifier) else { throw PlugInError("plugin.json: “identifier” is small letters, digits, dots and hyphens, such as com.example.duotone.") }
        guard Self.isPlain(name, 1...60) else { throw PlugInError("plugin.json: “name” is one line of up to 60 letters.") }
        guard PlugInVersion(version) != nil else { throw PlugInError("plugin.json: “version” is numbers with dots, such as 1.2.") }
        for (k, v, n) in [("author", author, 100), ("license", license, 100)] where v != nil { guard Self.isPlain(v!, 0...n) else { throw PlugInError("plugin.json: “\(k)” is one line of up to \(n) letters.") } }
        if let d = description, d.count > 1000 || !Self.isPlain(d.replacingOccurrences(of: "\n", with: " "), 0...1000) { throw PlugInError("plugin.json: “description” is up to 1000 letters.") }
        guard Self.isFileName(file) else { throw PlugInError("plugin.json: “file” is the name of a file in the plug-in's own folder, without a path.") }
        let ext = (file as NSString).pathExtension.lowercased()
        guard kind == .lut ? ext == "cube" : ["metal", "txt"].contains(ext) else { throw PlugInError(kind == .lut ? "plugin.json: a lut's “file” is a .cube." : "plugin.json: a filter's “file” is a .metal.") }
        guard let r = Optional(reach ?? 0), r.isFinite, (0...Self.maxReach).contains(r) else { throw PlugInError("plugin.json: “reach” is 0 to \(Int(Self.maxReach)) px.") }
        let p = parameters ?? []
        guard p.count <= Self.maxParameters else { throw PlugInError("plugin.json: at most \(Self.maxParameters) parameters.") }
        guard Set(p.map(\.key)).count == p.count else { throw PlugInError("plugin.json: two parameters have the same key.") }
        if kind == .lut, !p.isEmpty { throw PlugInError("plugin.json: a lut has no parameters of its own (it gets Amount).") }
    }

    /// The dialog's settings. A table gets an Amount.
    public var settings: [PlugInParameter] { kind == .lut ? [PlugInParameter("amount", "Amount", 0, 100, 100, unit: "%")] : parameters ?? [] }
}

/// "1.10" is newer than "1.9".
public struct PlugInVersion: Comparable {
    let parts: [Int]
    public init?(_ s: String) {
        guard s.count <= 20, s.range(of: "^[0-9]{1,6}(\\.[0-9]{1,6}){0,3}$", options: .regularExpression) != nil else { return nil }
        var p = s.split(separator: ".").compactMap { Int($0) }
        while p.last == 0, p.count > 1 { p.removeLast() }
        parts = p
    }
    public static func < (a: Self, b: Self) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

/// What a document keeps of the plug-in a filter was made with: enough to say what's missing, and to show its settings.
public struct PlugInUse: Codable, Equatable, Hashable, Sendable {
    public var identifier: String
    public var name: String
    public var version: String
    public var parameters: [PlugInParameter]

    public init(_ m: PlugInManifest) { identifier = m.identifier; name = m.name; version = m.version; parameters = m.settings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identifier = try c.decode(String.self, forKey: .identifier)
        guard PlugInManifest.isIdentifier(identifier) else { throw DecodingError.dataCorruptedError(forKey: .identifier, in: c, debugDescription: "not a plug-in's identifier") }
        let n = (try? c.decode(String.self, forKey: .name)) ?? identifier
        name = PlugInManifest.isPlain(n, 1...60) ? n : identifier
        let v = (try? c.decode(String.self, forKey: .version)) ?? "0"
        version = PlugInVersion(v) == nil ? "0" : v
        let p = (try? c.decodeIfPresent(LossyArray<PlugInParameter>.self, forKey: .parameters))?.values ?? []
        parameters = Array(p.prefix(PlugInManifest.maxParameters))
    }
}

/// Files of a plug-in's folder, read without following a link out of it.
enum PlugInFiles {
    /// `name` straight inside `folder`: an ordinary file no bigger than `max`.
    static func read(_ name: String, in folder: URL, max: Int) throws -> Data {
        guard PlugInManifest.isFileName(name) else { throw PlugInError("“\(name)” isn't a file in the plug-in's folder.") }
        // not a link, and not a pipe that would wait forever
        let fd = open(folder.appendingPathComponent(name).path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw PlugInError(errno == ELOOP ? "“\(name)” is a link. A plug-in's files have to be in its own folder." : errno == ENOENT ? "There's no \(name) in the folder." : "“\(name)” can't be read.") }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw PlugInError("“\(name)” isn't an ordinary file.") }
        guard s.st_size <= max else { throw PlugInError("“\(name)” is too big (\(ByteCountFormatter.string(fromByteCount: Int64(s.st_size), countStyle: .file)); the most is \(ByteCountFormatter.string(fromByteCount: Int64(max), countStyle: .file))).") }
        return try h.read(upToCount: max) ?? Data()
    }

    static func isLink(_ u: URL) -> Bool { var s = stat(); return lstat(u.path, &s) == 0 && s.st_mode & S_IFMT == S_IFLNK }
}

/// A plug-in read whole and checked, with nothing run or compiled.
public struct PlugInPackage: Sendable {
    public let manifest: PlugInManifest
    let manifestData: Data, payload: Data
    public let source: PlugInSource?
    /// Of everything it is: a plug-in is turned on for these bytes and no others.
    public let digest: String

    /// A filter of an Image Unit, whose files are read by its own process.
    init(unit m: PlugInManifest, digest d: String) { manifest = m; digest = d; manifestData = Data(); payload = Data(); source = nil }

    public init(folder: URL) throws {
        manifestData = try PlugInFiles.read(PlugInManifest.fileName, in: folder, max: PlugInManifest.maxBytes)
        manifest = try PlugInManifest.read(manifestData)
        payload = try PlugInFiles.read(manifest.file, in: folder, max: manifest.kind == .lut ? PlugInManifest.maxTableBytes : PlugInSource.maxBytes)
        if manifest.kind == .filter {
            guard let text = String(data: payload, encoding: .utf8) else { throw PlugInError("“\(manifest.file)” isn't text.") }
            do { source = try PlugInSource(text, settings: manifest.settings.map(\.param)) } catch let e as PlugInSourceError { throw PlugInError("\(manifest.file): \(e.localizedDescription)") }
        } else {
            source = nil
            do { _ = try ColorLUT.read(payload, format: .cube) } catch { throw PlugInError("\(manifest.file): \(error.localizedDescription)") }
        }
        var h = SHA256()
        h.update(data: Data("\(manifestData.count) \(payload.count)\n".utf8)); h.update(data: manifestData); h.update(data: payload)
        digest = h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
