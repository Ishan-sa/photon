import Foundation

/// The parts of a photo's settings a Develop preset can carry. Crop, Transform, guides and
/// rotation are photo-specific and never travel in a preset.
public enum PresetGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case whiteBalance
    /// Exposure on its own (Lightroom lists it separately): it is usually photo-specific.
    case exposure
    /// The rest of Basic: tone, presence, vibrance and saturation.
    case light
    /// Profile and Black & White treatment (Lightroom's "Treatment & Profile").
    case profile
    case toneCurve
    case hsl
    case pointColor
    case colorGrading
    case detail
    case lens
    case effects
    case calibration
    case lensBlur
    /// HDR editing, its limit and the look on SDR screens.
    case hdr
    case layers

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .whiteBalance: "White Balance"
        case .exposure: "Exposure"
        case .light: "Light"
        case .profile: "Treatment & Profile"
        case .toneCurve: "Tone Curve"
        case .pointColor: "Point Color"
        case .colorGrading: "Color Grading"
        case .calibration: "Calibration"
        case .hsl: "HSL / Color"
        case .detail: "Detail"
        case .lens: "Lens Corrections"
        case .effects: "Effects"
        case .lensBlur: "Lens Blur"
        case .hdr: "HDR"
        case .layers: "Adjustment Layers"
        }
    }

    /// What a new preset includes unless the user changes it: the look, not the photo-specific parts.
    public static let defaultSelection: Set<PresetGroup> = [.light, .profile, .toneCurve, .hsl, .colorGrading, .detail,
                                                            .lens, .effects, .calibration]
}

/// A saved look: some groups of Develop settings, applied to any photo in one step.
public struct Preset: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var groups: Set<PresetGroup>
    /// The Presets panel group (folder) it's filed in; nil is Lightroom's "User Presets".
    public var folder: String?
    /// The values of the included groups; everything else is left at its default.
    public private(set) var values: EditSettings

    /// A preset of `groups` taken from `settings`.
    public init(name: String, from settings: EditSettings, groups: Set<PresetGroup>, id: UUID = UUID(), folder: String? = nil) {
        self.id = id
        self.name = name
        self.groups = groups
        self.folder = PresetFolders.clean(folder)
        self.values = Self.capture(settings, groups)
    }

    /// Copies only the included groups onto `target`. Adjustment layers replace the target's
    /// own (keeping its Retouch layers, which belong to that photo) and get fresh ids.
    public func apply(to target: EditSettings) -> EditSettings {
        var t = target
        if groups.contains(.light) {
            let (ev, wb, profile, treatment) = (t.light.exposure, t.light, t.light.profile, t.light.treatment)
            t.light = values.light
            t.light.exposure = ev; t.light.takeWhiteBalance(from: wb)
            t.light.profile = profile; t.light.treatment = treatment
        }
        if groups.contains(.profile) { t.light.profile = values.light.profile; t.light.treatment = values.light.treatment }
        if groups.contains(.toneCurve) { t.toneCurve = values.toneCurve }
        if groups.contains(.pointColor) { t.pointColor = values.pointColor }
        if groups.contains(.colorGrading) { t.colorGrading = values.colorGrading }
        if groups.contains(.calibration) { t.calibration = values.calibration }
        if groups.contains(.exposure) { t.light.exposure = values.light.exposure }
        // relative temperature/tint plus a RAW's Kelvin, tint and menu choice (As Shot, Daylight…)
        if groups.contains(.whiteBalance) { t.light.takeWhiteBalance(from: values.light) }
        if groups.contains(.hsl) { t.hsl = values.hsl }
        if groups.contains(.detail) { t.detail = values.detail }
        if groups.contains(.lens) { t.lens = values.lens }
        if groups.contains(.effects) { t.effects = values.effects }
        // the Focus and Blur brushes stay with their photo
        if groups.contains(.lensBlur) { let own = t.lensBlur.strokes; t.lensBlur = values.lensBlur; t.lensBlur.strokes = own }
        if groups.contains(.hdr) { t.hdr = values.hdr }
        if groups.contains(.layers) {
            t.layers = target.layers.filter(\.isRetouch) + values.layers.compactMap { src in
                guard !src.isRetouch else { return nil }
                var l = src
                l.id = UUID()
                return l
            }
        }
        return t
    }

    /// True when applying the preset would change nothing (shows which preset a photo is wearing).
    public func isApplied(to settings: EditSettings) -> Bool {
        func anon(_ e: EditSettings) -> EditSettings {
            var e = e
            e.layers = e.layers.map { var l = $0; l.id = Self.zeroID; return l }
            return e
        }
        return anon(apply(to: settings)) == anon(settings)
    }

    /// Only the included groups, so nothing else is stored or compared.
    static func capture(_ s: EditSettings, _ groups: Set<PresetGroup>) -> EditSettings {
        var v = EditSettings()
        if groups.contains(.light) {
            v.light = s.light
            v.light.exposure = 0; v.light.resetWhiteBalance()
            v.light.profile = ProfileSetting(); v.light.treatment = Treatment()
        }
        if groups.contains(.profile) { v.light.profile = s.light.profile; v.light.treatment = s.light.treatment }
        if groups.contains(.toneCurve) { v.toneCurve = s.toneCurve }
        if groups.contains(.pointColor) { v.pointColor = s.pointColor }
        if groups.contains(.colorGrading) { v.colorGrading = s.colorGrading }
        if groups.contains(.calibration) { v.calibration = s.calibration }
        if groups.contains(.exposure) { v.light.exposure = s.light.exposure }
        if groups.contains(.whiteBalance) { v.light.takeWhiteBalance(from: s.light) }
        if groups.contains(.hsl) { v.hsl = s.hsl }
        if groups.contains(.detail) { v.detail = s.detail }
        if groups.contains(.lens) { v.lens = s.lens }
        if groups.contains(.effects) { v.effects = s.effects }
        if groups.contains(.lensBlur) { v.lensBlur = s.lensBlur.forOtherPhotos }
        if groups.contains(.hdr) { v.hdr = s.hdr }
        // Retouch layers are made for one photo's content, so they never go into a preset.
        if groups.contains(.layers) { v.layers = s.layers.filter { !$0.isRetouch } }
        return v
    }

    private static let zeroID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case version, id, name, groups, folder, light, hsl, detail, lens, effects, layers
        case toneCurve, pointColor, colorGrading, calibration, lensBlur, hdr
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(1, forKey: .version)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(PresetGroup.allCases.filter(groups.contains), forKey: .groups)
        try c.encodeIfPresent(folder, forKey: .folder)
        if !groups.isDisjoint(with: [.whiteBalance, .exposure, .light, .profile]) { try c.encode(values.light, forKey: .light) }
        if groups.contains(.toneCurve) { try c.encode(values.toneCurve, forKey: .toneCurve) }
        if groups.contains(.pointColor) { try c.encode(values.pointColor, forKey: .pointColor) }
        if groups.contains(.colorGrading) { try c.encode(values.colorGrading, forKey: .colorGrading) }
        if groups.contains(.calibration) { try c.encode(values.calibration, forKey: .calibration) }
        if groups.contains(.hsl) { try c.encode(values.hsl, forKey: .hsl) }
        if groups.contains(.detail) { try c.encode(values.detail, forKey: .detail) }
        if groups.contains(.lens) { try c.encode(values.lens, forKey: .lens) }
        if groups.contains(.effects) { try c.encode(values.effects, forKey: .effects) }
        if groups.contains(.lensBlur) { try c.encode(values.lensBlur, forKey: .lensBlur) }
        if groups.contains(.hdr) { try c.encode(values.hdr, forKey: .hdr) }
        if groups.contains(.layers) { try c.encode(values.layers, forKey: .layers) }
    }

    /// Lenient: unknown groups and unreadable values are skipped, missing ones use defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Untitled"
        folder = PresetFolders.clean((try? c.decodeIfPresent(String.self, forKey: .folder)) ?? nil)
        var s = EditSettings()
        s.light = (try? c.decodeIfPresent(LightParams.self, forKey: .light)) ?? LightParams()
        s.hsl = (try? c.decodeIfPresent(HSLParams.self, forKey: .hsl)) ?? HSLParams()
        s.detail = (try? c.decodeIfPresent(DetailParams.self, forKey: .detail)) ?? DetailParams()
        s.lens = (try? c.decodeIfPresent(LensParams.self, forKey: .lens)) ?? LensParams()
        s.effects = (try? c.decodeIfPresent(EffectsParams.self, forKey: .effects)) ?? EffectsParams()
        s.lensBlur = (try? c.decodeIfPresent(LensBlurParams.self, forKey: .lensBlur)) ?? LensBlurParams()
        s.hdr = (try? c.decodeIfPresent(HDRParams.self, forKey: .hdr)) ?? HDRParams()
        s.toneCurve = (try? c.decodeIfPresent(ToneCurveParams.self, forKey: .toneCurve)) ?? ToneCurveParams()
        s.pointColor = (try? c.decodeIfPresent(PointColorParams.self, forKey: .pointColor)) ?? PointColorParams()
        s.colorGrading = (try? c.decodeIfPresent(ColorGradingParams.self, forKey: .colorGrading)) ?? ColorGradingParams()
        s.calibration = (try? c.decodeIfPresent(CalibrationParams.self, forKey: .calibration)) ?? CalibrationParams()
        s.layers = (try? c.decodeIfPresent(LossyArray<Layer>.self, forKey: .layers))?.values ?? []
        if let raw = try? c.decodeIfPresent([String].self, forKey: .groups) {
            groups = Set(raw.compactMap(PresetGroup.init(rawValue:)))
        } else {
            // hand-written file without a group list: include whatever it has values for
            var g = Set<PresetGroup>()
            if c.contains(.light) { g.formUnion([.whiteBalance, .exposure, .light]) }
            if c.contains(.hsl) { g.insert(.hsl) }
            if c.contains(.detail) { g.insert(.detail) }
            if c.contains(.lens) { g.insert(.lens) }
            if c.contains(.effects) { g.insert(.effects) }
            if c.contains(.lensBlur) { g.insert(.lensBlur) }
            if c.contains(.hdr) { g.insert(.hdr) }
            if c.contains(.toneCurve) { g.insert(.toneCurve) }
            if c.contains(.pointColor) { g.insert(.pointColor) }
            if c.contains(.colorGrading) { g.insert(.colorGrading) }
            if c.contains(.calibration) { g.insert(.calibration) }
            if c.contains(.layers) { g.insert(.layers) }
            groups = g
        }
        values = Self.capture(s, groups)
    }
}

fileprivate extension Layer {
    var isRetouch: Bool {
        if case .retouch = adjustment { return true }
        return false
    }
}

// MARK: - Built-in presets

extension Preset {
    /// Photon's own looks. Read-only; they set Light, HSL / Color and Effects (so switching
    /// between them never leaves a previous look's grain or vignette behind) and leave white
    /// balance, exposure, sharpening, noise reduction, lens corrections and layers alone.
    public static let builtIns: [Preset] = [
        builtIn("Clean & Bright", "6C0F3F5E-1B7A-4C1E-9D0B-0A1C2E3F4A01") { e in
            e.light.contrast = 8; e.light.highlights = -30; e.light.shadows = 30
            e.light.whites = 15; e.light.blacks = -4
            e.light.texture = 6; e.light.clarity = 4; e.light.dehaze = 3
            e.light.vibrance = 18; e.light.saturation = 0
            e.hsl.luminance[ColorBand.orange.rawValue] = 6
            e.hsl.saturation[ColorBand.orange.rawValue] = -4
            e.hsl.luminance[ColorBand.blue.rawValue] = -6
        },
        builtIn("Soft Matte", "6C0F3F5E-1B7A-4C1E-9D0B-0A1C2E3F4A02") { e in
            e.light.contrast = -18; e.light.highlights = -35; e.light.shadows = 25
            e.light.whites = -12; e.light.blacks = 28
            e.light.texture = -4; e.light.clarity = -8
            e.light.vibrance = -6; e.light.saturation = -12
            e.hsl.saturation[ColorBand.green.rawValue] = -20
            e.hsl.saturation[ColorBand.aqua.rawValue] = -15
            e.hsl.saturation[ColorBand.blue.rawValue] = -15
            e.hsl.luminance[ColorBand.orange.rawValue] = 5
            e.effects.grainAmount = 12; e.effects.grainSize = 25; e.effects.grainRoughness = 50
        },
        builtIn("Punchy", "6C0F3F5E-1B7A-4C1E-9D0B-0A1C2E3F4A03") { e in
            e.light.contrast = 28; e.light.highlights = -30; e.light.shadows = 22
            e.light.whites = 15; e.light.blacks = -10
            e.light.texture = 10; e.light.clarity = 12; e.light.dehaze = 6
            e.light.vibrance = 30; e.light.saturation = 4
            e.hsl.saturation[ColorBand.blue.rawValue] = 8
            e.hsl.luminance[ColorBand.blue.rawValue] = -10
            e.hsl.saturation[ColorBand.orange.rawValue] = -6
            e.effects.vignetteAmount = -8; e.effects.vignetteMidpoint = 50; e.effects.vignetteFeather = 70
        },
        builtIn("Moody", "6C0F3F5E-1B7A-4C1E-9D0B-0A1C2E3F4A04") { e in
            e.light.contrast = 10; e.light.highlights = -60; e.light.shadows = -20
            e.light.whites = -25; e.light.blacks = 15
            e.light.texture = 4; e.light.clarity = 10; e.light.dehaze = 5
            e.light.vibrance = -15; e.light.saturation = -10
            e.hsl.hue[ColorBand.green.rawValue] = -15
            e.hsl.saturation[ColorBand.green.rawValue] = -40
            e.hsl.luminance[ColorBand.green.rawValue] = -25
            e.hsl.saturation[ColorBand.yellow.rawValue] = -30
            e.hsl.luminance[ColorBand.yellow.rawValue] = -10
            e.hsl.hue[ColorBand.aqua.rawValue] = 10
            e.hsl.luminance[ColorBand.blue.rawValue] = -20
            e.hsl.saturation[ColorBand.orange.rawValue] = -10
            e.effects.vignetteAmount = -18; e.effects.vignetteMidpoint = 40; e.effects.vignetteFeather = 70
            e.effects.grainAmount = 8
        },
        builtIn("B&W Classic", "6C0F3F5E-1B7A-4C1E-9D0B-0A1C2E3F4A05") { e in
            e.light.contrast = 15; e.light.highlights = -20; e.light.shadows = 15
            e.light.whites = 10; e.light.blacks = -8
            e.light.clarity = 10
            e.light.saturation = -100
            e.effects.grainAmount = 15; e.effects.grainSize = 20; e.effects.grainRoughness = 45
        },
        builtIn("B&W High Contrast", "6C0F3F5E-1B7A-4C1E-9D0B-0A1C2E3F4A06") { e in
            e.light.contrast = 35; e.light.highlights = -10; e.light.shadows = 10
            e.light.whites = 25; e.light.blacks = -20
            e.light.texture = 12; e.light.clarity = 20; e.light.dehaze = 8
            e.light.saturation = -100
            e.effects.vignetteAmount = -12; e.effects.vignetteMidpoint = 45; e.effects.vignetteFeather = 65
            e.effects.grainAmount = 10
        },
    ]

    private static func builtIn(_ name: String, _ id: String, _ build: (inout EditSettings) -> Void) -> Preset {
        var e = EditSettings()
        build(&e)
        return Preset(name: name, from: e, groups: [.light, .hsl, .effects], id: UUID(uuidString: id)!)
    }

    public var isBuiltIn: Bool { Self.builtIns.contains { $0.id == id } }
}

// MARK: - Groups

/// The Presets panel's groups (Lightroom's preset folders): every group's name and the ones hidden
/// with Manage Presets. A preset names its own group (`Preset.folder`); this keeps empty groups
/// and the hidden list.
public struct PresetFolders: Codable, Equatable, Sendable {
    public var names: [String] = []
    public var hidden: Set<String> = []
    public init(names: [String] = [], hidden: Set<String> = []) { self.names = names; self.hidden = hidden }

    /// Where presets with no group go.
    public static let userPresets = "User Presets"
    /// The group Photon's built-in presets are in.
    public static let builtIn = "Photon Presets"

    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return String(t.prefix(80))
    }
    static func sorted(_ set: Set<String>) -> [String] { set.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    private enum CodingKeys: String, CodingKey { case names, hidden }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        names = (try? c.decodeIfPresent([String].self, forKey: .names)) ?? []
        hidden = Set((try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? [])
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(names, forKey: .names)
        try c.encode(hidden.sorted(), forKey: .hidden)
    }
}

// MARK: - Store

/// The user's presets: one JSON file each in `folder`
/// (~/Library/Application Support/Photon/Presets by default).
public struct PresetStore: Sendable {
    public let folder: URL

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Photon/Presets", directoryHint: .isDirectory)
    }

    public init(folder: URL = PresetStore.defaultFolder) { self.folder = folder }

    public enum StoreError: LocalizedError {
        case notFound(String)
        case badGroupName
        public var errorDescription: String? {
            switch self {
            case .notFound(let name): "The preset “\(name)” no longer exists."
            case .badGroupName: "Give the group a name."
            }
        }
    }

    /// Every readable preset, sorted by name. Files that don't decode are skipped.
    public func list() -> [Preset] {
        entries().map(\.preset).sorted {
            let o = $0.name.localizedStandardCompare($1.name)
            return o == .orderedSame ? $0.id.uuidString < $1.id.uuidString : o == .orderedAscending
        }
    }

    /// Saves `preset`: a new file, or the existing one with the same id (renamed if its name changed).
    @discardableResult
    public func save(_ preset: Preset) throws -> URL {
        try write(preset, replacing: entries().first { $0.preset.id == preset.id }?.url)
    }

    /// Overwrites an existing preset. Throws if it is gone.
    @discardableResult
    public func update(_ preset: Preset) throws -> URL {
        guard let old = entries().first(where: { $0.preset.id == preset.id }) else { throw StoreError.notFound(preset.name) }
        return try write(preset, replacing: old.url)
    }

    @discardableResult
    public func rename(_ id: UUID, to name: String) throws -> Preset {
        guard let old = entries().first(where: { $0.preset.id == id }) else { throw StoreError.notFound(name) }
        var p = old.preset
        p.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try write(p, replacing: old.url)
        return p
    }

    // MARK: Groups (Lightroom's preset folders)

    /// The groups file: empty groups and the ones Manage Presets hides. Hidden, so `list()` never reads it.
    var groupsFile: URL { folder.appending(path: ".preset-groups.json", directoryHint: .notDirectory) }

    public func folders() -> PresetFolders {
        var f = (try? Data(contentsOf: groupsFile)).flatMap { try? JSONDecoder().decode(PresetFolders.self, from: $0) } ?? PresetFolders()
        f.names = PresetFolders.sorted(Set(f.names).union(list().map { $0.folder ?? PresetFolders.userPresets }).union([PresetFolders.userPresets]))
        return f
    }

    private func saveFolders(_ f: PresetFolders) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try enc.encode(f), to: groupsFile, replacing: PresetFolders.self)
    }

    /// New Group: an empty group (nothing happens if it's there already).
    public func newFolder(_ name: String) throws {
        guard let n = PresetFolders.clean(name) else { throw StoreError.badGroupName }
        var f = folders()
        guard !f.names.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) else { return }
        f.names = PresetFolders.sorted(Set(f.names).union([n]))
        try saveFolders(f)
    }

    /// Rename a group: its presets move with it, and it stays hidden or shown.
    public func renameFolder(_ old: String, to new: String) throws {
        guard let n = PresetFolders.clean(new), n != PresetFolders.userPresets || old == n else { throw StoreError.badGroupName }
        for p in list() where (p.folder ?? PresetFolders.userPresets) == old {
            var q = p; q.folder = n; _ = try update(q)
        }
        var f = folders()
        f.names = PresetFolders.sorted(Set(f.names.filter { $0 != old }).union([n]))
        if f.hidden.remove(old) != nil { f.hidden.insert(n) }
        try saveFolders(f)
    }

    /// Delete a group and the presets in it (Lightroom's Delete Group).
    public func deleteFolder(_ name: String) throws {
        for p in list() where (p.folder ?? PresetFolders.userPresets) == name { try delete(p.id) }
        var f = folders()
        f.names.removeAll { $0 == name }
        f.hidden.remove(name)
        try saveFolders(f)
    }

    /// Moves a preset into a group (made if new).
    @discardableResult
    public func move(_ id: UUID, toFolder name: String) throws -> Preset {
        guard let n = PresetFolders.clean(name) else { throw StoreError.badGroupName }
        guard var p = list().first(where: { $0.id == id }) else { throw StoreError.notFound(name) }
        p.folder = n == PresetFolders.userPresets ? nil : n
        _ = try update(p)
        try newFolder(n)
        return p
    }

    /// Manage Presets: shows or hides a group in the Presets panel (built-in groups too).
    public func setFolder(_ name: String, hidden: Bool) throws {
        var f = folders()
        if hidden { f.hidden.insert(name) } else { f.hidden.remove(name) }
        try saveFolders(f)
    }

    /// The file a user preset is saved in (Show in Finder, Export…), if it exists.
    public func url(of id: UUID) -> URL? { entries().first { $0.preset.id == id }?.url }

    public func delete(_ id: UUID) throws {
        for e in entries() where e.preset.id == id { try FileManager.default.removeItem(at: e.url) }
    }

    /// A file name for a preset called `name`: no path separators, reserved or control
    /// characters, no leading dot, at most 80 characters.
    public static func fileName(for name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var s = String(String.UnicodeScalarView(name.unicodeScalars.map { bad.contains($0) ? "-" : $0 }))
        s = s.trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        s = String(s.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return (s.isEmpty ? "Preset" : s) + ".json"
    }

    // MARK: Files

    private func entries() -> [(url: URL, preset: Preset)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension.lowercased() == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let p = try? JSONDecoder().decode(Preset.self, from: data) else { return nil }
            return (url, p)
        }
    }

    private func write(_ preset: Preset, replacing old: URL?) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (Self.fileName(for: preset.name) as NSString).deletingPathExtension
        let taken = Set(((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0 != old?.lastPathComponent }
            .map { $0.lowercased() })
        var name = base + ".json"
        var n = 2
        while taken.contains(name.lowercased()) { name = "\(base) \(n).json"; n += 1 }
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(preset).write(to: url, options: .atomic)
        if let old, old.lastPathComponent != name { try? fm.removeItem(at: old) }
        return url
    }
}
