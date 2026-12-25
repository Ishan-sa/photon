import CoreGraphics
import Foundation
import ImageIO

// Edit ▸ Presets: Compose's preset libraries as one. A `PresetSet` is what some of them hold, or what a
// file brings: brushes with their tips, patterns with their tiles, and so on. The Preset Manager, the
// Export/Import Presets dialog, photon-cli and photon-mcp all work with it.

public enum PresetKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case brushes, swatches, gradients, styles, patterns, shapes, crops, toning, actions, tools

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .brushes: "Brushes"
        case .swatches: "Swatches"
        case .gradients: "Gradients"
        case .styles: "Styles"
        case .patterns: "Patterns"
        case .shapes: "Custom Shapes"
        case .crops: "Crop Tool Presets"
        case .toning: "HDR Toning"
        case .actions: "Actions"
        case .tools: "Tools"
        }
    }
    /// One of them, in a sentence.
    public var one: String {
        switch self {
        case .brushes: "brush"
        case .swatches: "swatch"
        case .gradients: "gradient"
        case .styles: "style"
        case .patterns: "pattern"
        case .shapes: "custom shape"
        case .crops: "crop preset"
        case .toning: "HDR Toning preset"
        case .actions: "action"
        case .tools: "tool preset"
        }
    }
    public func count(_ n: Int) -> String {
        "\(n) \(n == 1 ? one : self == .brushes ? "brushes" : self == .swatches ? "swatches" : one + "s")"
    }

    /// The common formats its presets go in besides Photon's own, the first being what Save Set suggests.
    public var formats: [String] {
        switch self {
        case .brushes: ["abr"]
        case .swatches: ["ase", "aco"]
        case .gradients: ["grd"]
        default: []
        }
    }
    /// HDR Toning's are kept by name.
    public var hasOrder: Bool { self != .toning }
    /// Two of these can't have one name: they're known by it.
    public var uniqueNames: Bool { [.gradients, .crops, .toning].contains(self) }
    public var hasGroups: Bool { [.brushes, .swatches, .gradients].contains(self) }

    /// "brushes", "Custom Shapes", "shape".
    public init?(named n: String) {
        let k = n.trimmingCharacters(in: .whitespaces).lowercased()
        guard let hit = Self.allCases.first(where: { [$0.rawValue, $0.label.lowercased(), $0.one.lowercased(), String($0.rawValue.dropLast())].contains(k) }) else { return nil }
        self = hit
    }
}

/// One preset, whatever kind it is.
public struct PresetItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let group: String?
    /// Photon's own, which can be saved in a set but not renamed, moved or deleted.
    public let builtIn: Bool
}

public struct PresetProblem: LocalizedError, Equatable {
    public let message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

/// A pattern with its tile.
public struct PresetPattern: Identifiable, @unchecked Sendable {
    public var id: String
    public var name: String
    public var image: CGImage
    /// Its files as they're kept, the CMYK or Lab numbers beside the tile too ("png", "cmy.png"…).
    /// Empty for one a brush file brought.
    var files: [String: Data] = [:]

    init(id: String, name: String, image: CGImage, files: [String: Data] = [:]) { self.id = id; self.name = name; self.image = image; self.files = files }

    init?(id: String, name: String, files: [String: Data]) {
        guard let d = files["png"], let s = CGImageSourceCreateWithData(d as CFData, nil), let cg = CGImageSourceCreateImageAtIndex(s, 0, nil),
              cg.width <= 30_000, cg.height <= 30_000, let t = PatternTiles.normalized(cg) else { return nil }
        self.init(id: id, name: name, image: t, files: files)
    }

    static let inkNames = ["cmy.png", "cmy.k.png", "lab.png"]

    /// The same picture (give or take rounding), with numbers of its own or without.
    func looksLike(_ o: PresetPattern) -> Bool {
        guard image.width == o.image.width, image.height == o.image.height,
              Self.inkNames.allSatisfy({ (files[$0] == nil) == (o.files[$0] == nil) }), let a = Self.pixels(image), let b = Self.pixels(o.image) else { return false }
        return a == b || zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 }
    }
    private static func pixels(_ i: CGImage) -> Data? {
        guard let c = LayerRaster.rgbaContext(i.width, i.height) else { return nil }
        c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        return c.data.map { Data(bytes: $0, count: c.bytesPerRow * i.height) }
    }
}

public struct PresetSet: Sendable {
    public var brushes = BrushSheet()
    public var swatches = SwatchSheet()
    public var gradients: [GradientPreset] = []
    /// The gradients' groups, in order.
    public var gradientGroups: [String] = []
    public var styles: [StylePreset] = []
    public var patterns: [PresetPattern] = []
    public var shapes: [CustomShape] = []
    public var crops: [CropPreset] = []
    public var toning: [HDRToningPreset] = []
    public var actions: [DocAction] = []
    public var tools: [ToolPreset] = []

    /// The pictures of the brushes' sampled tips.
    var tips: [String: BrushTipImage] = [:]
    /// Tiles that brushes, styles and actions draw with, which go where they go.
    var carried: [PresetPattern] = []
    /// Kinds that came from a file that rounds or leaves things out (.abr, .grd, .aco, .ase).
    var rounded: Set<PresetKind> = []
    /// Photon's own presets, not the user's.
    var isBuiltIn = false
    /// What couldn't be read, or came in differently.
    public var notes: [String] = []

    public init() {}

    // MARK: What's in it

    public func items(_ k: PresetKind) -> [PresetItem] {
        func item(_ id: String, _ name: String, _ group: String? = nil) -> PresetItem { PresetItem(id: key(id), name: name, group: group, builtIn: isBuiltIn) }
        switch k {
        case .brushes: return brushes.groups.flatMap { g in g.brushes.map { item($0.id.uuidString, $0.name, g.name) } } + brushes.loose.map { item($0.id.uuidString, $0.name) }
        case .swatches: return swatches.groups.flatMap { g in g.swatches.map { item($0.id.uuidString, $0.name, g.name) } } + swatches.loose.map { item($0.id.uuidString, $0.name) }
        case .gradients:
            return gradientGroups.flatMap { g in gradients.filter { $0.group == g }.map { item($0.id, $0.name, g) } }
                + gradients.filter { $0.group.map { !gradientGroups.contains($0) } ?? true }.map { item($0.id, $0.name, $0.group) }
        case .styles: return styles.map { item($0.id, $0.name) }
        case .patterns: return patterns.map { item($0.id, $0.name) }
        case .shapes: return shapes.map { item($0.id, $0.name) }
        case .crops: return crops.map { item($0.id, $0.name) }
        case .toning: return toning.map { item($0.id, $0.name) }
        case .actions: return actions.map { item($0.id.uuidString, $0.name) }
        case .tools: return ToolBarLayout.allTools.flatMap { t in tools.filter { $0.tool == t }.map { item($0.id, $0.name, ToolBarLayout.name(t)) } }
        }
    }

    /// A built-in's id can't be taken for the user's of the same name.
    private func key(_ id: String) -> String { isBuiltIn && !id.hasPrefix("builtin.") ? "builtin." + id : id }

    public var kinds: [PresetKind] { PresetKind.allCases.filter { !items($0).isEmpty } }
    public var isEmpty: Bool { kinds.isEmpty }

    /// Only the presets with these ids, a kind at a time; a kind that isn't there has none. The tips and
    /// tiles they need stay with them.
    public func picking(_ ids: [PresetKind: Set<String>]) -> PresetSet {
        func on(_ k: PresetKind, _ id: String) -> Bool { ids[k]?.contains(key(id)) == true }
        var s = self
        for i in s.brushes.groups.indices { s.brushes.groups[i].brushes.removeAll { !on(.brushes, $0.id.uuidString) } }
        s.brushes.groups.removeAll { $0.brushes.isEmpty }
        s.brushes.loose.removeAll { !on(.brushes, $0.id.uuidString) }
        for i in s.swatches.groups.indices { s.swatches.groups[i].swatches.removeAll { !on(.swatches, $0.id.uuidString) } }
        s.swatches.groups.removeAll { $0.swatches.isEmpty }
        s.swatches.loose.removeAll { !on(.swatches, $0.id.uuidString) }
        s.gradients.removeAll { !on(.gradients, $0.id) }
        s.gradientGroups.removeAll { g in !s.gradients.contains { $0.group == g } }
        s.styles.removeAll { !on(.styles, $0.id) }
        s.shapes.removeAll { !on(.shapes, $0.id) }
        s.crops.removeAll { !on(.crops, $0.id) }
        s.toning.removeAll { !on(.toning, $0.id) }
        s.actions.removeAll { !on(.actions, $0.id.uuidString) }
        s.tools.removeAll { !on(.tools, $0.id) }
        let need = s.tiles
        s.patterns.removeAll { !on(.patterns, $0.id) }
        let have = Set(s.patterns.map(\.id))
        s.carried = (patterns + carried).filter { need.contains($0.id) && !have.contains($0.id) }
        let samples = s.samples
        s.tips = tips.filter { samples.contains($0.key) }
        return s
    }

    /// The tiles the presets draw with, and the sampled tips they paint with.
    var tiles: Set<String> {
        PatternReferences.ids(in: brushes).union(PatternReferences.ids(in: styles)).union(PatternReferences.ids(in: actions)).union(PatternReferences.ids(in: tools))
    }
    var samples: Set<String> { Set(brushes.all.flatMap(\.brush.samples) + tools.compactMap(\.brush).flatMap(\.samples)) }

    /// Everything of these kinds.
    public func only(_ kinds: [PresetKind]) -> PresetSet {
        picking(Dictionary(uniqueKeysWithValues: Set(kinds).map { k in (k, Set(items(k).map(\.id))) }))
    }

    /// Another's presets after these.
    public mutating func append(_ o: PresetSet) {
        for g in o.brushes.groups {
            if let i = brushes.groups.firstIndex(where: { PresetNames.same($0.name, g.name) }) { brushes.groups[i].brushes += g.brushes } else { brushes.groups.append(g) }
        }
        brushes.loose += o.brushes.loose
        for g in o.swatches.groups {
            if let i = swatches.groups.firstIndex(where: { PresetNames.same($0.name, g.name) }) { swatches.groups[i].swatches += g.swatches } else { swatches.groups.append(g) }
        }
        swatches.loose += o.swatches.loose
        gradients += o.gradients
        for g in o.gradientGroups where !gradientGroups.contains(g) { gradientGroups.append(g) }
        styles += o.styles; shapes += o.shapes; crops += o.crops; toning += o.toning; actions += o.actions; tools += o.tools
        var have = Set(patterns.map(\.id))
        patterns += o.patterns.filter { have.insert($0.id).inserted }
        carried = (carried + o.carried).filter { have.insert($0.id).inserted }
        tips.merge(o.tips) { a, _ in a }
        rounded.formUnion(o.rounded)
        notes += o.notes
    }
}

// MARK: - The libraries

/// Where the presets are kept.
public struct PresetHome: Sendable {
    public var brushes: BrushLibrary, swatches: SwatchLibrary, gradients: GradientPresetLibrary, styles: StylePresetLibrary
    public var patterns: PatternLibrary, shapes: CustomShapeLibrary, crops: CropPresetLibrary, toning: HDRToningPresetStore
    public var actions: URL
    public var tools: ToolPresetLibrary

    /// The app's own libraries.
    public static var user: PresetHome {
        PresetHome(brushes: .shared, swatches: .shared, gradients: .shared, styles: .shared, patterns: .shared, shapes: .shared, crops: .shared,
                   toning: HDRToningPresetStore(), actions: DocActionStore.defaultURL, tools: .shared)
    }
}

extension PresetHome {
    /// Libraries of their own in a folder.
    public init(folder f: URL) {
        self.init(brushes: BrushLibrary(file: f.appendingPathComponent("Brushes.json")), swatches: SwatchLibrary(file: f.appendingPathComponent("Swatches.json")),
                  gradients: GradientPresetLibrary(file: f.appendingPathComponent("Gradients.json")), styles: StylePresetLibrary(file: f.appendingPathComponent("Styles.json")),
                  patterns: PatternLibrary(folder: f.appendingPathComponent("Patterns")), shapes: CustomShapeLibrary(folder: f.appendingPathComponent("Shapes")),
                  crops: CropPresetLibrary(file: f.appendingPathComponent("CropPresets.json")),
                  toning: HDRToningPresetStore(file: f.appendingPathComponent("HDR Toning Presets.json")), actions: f.appendingPathComponent("Actions.json"),
                  tools: ToolPresetLibrary(file: f.appendingPathComponent("Tool Presets.json")))
    }
}

extension PresetSet {
    /// The user's presets, all of them or some kinds.
    public static func library(_ kinds: [PresetKind] = PresetKind.allCases, in home: PresetHome = .user) -> PresetSet {
        var s = PresetSet()
        for k in Set(kinds) {
            switch k {
            case .brushes: s.brushes = home.brushes.sheet
            case .swatches: s.swatches = home.swatches.sheet
            case .gradients: s.gradients = home.gradients.saved; s.gradientGroups = home.gradients.groups
            case .styles: s.styles = home.styles.saved
            case .patterns: s.patterns = home.patterns.entries.compactMap(home.patterns.preset)
            case .shapes: s.shapes = home.shapes.defined
            case .crops: s.crops = home.crops.saved
            case .toning: s.toning = home.toning.saved()
            case .actions: s.actions = DocActionStore.load(from: home.actions)
            case .tools: s.tools = home.tools.saved
            }
        }
        s.gather(home)
        return s
    }

    /// Photon's own presets, for the kinds that keep them apart from the user's. (The brushes, swatches
    /// and actions it comes with are the user's to change.)
    public static func builtIn(_ kinds: [PresetKind] = PresetKind.allCases) -> PresetSet {
        var s = PresetSet()
        s.isBuiltIn = true
        for k in Set(kinds) {
            switch k {
            case .gradients: s.gradients = GradientPreset.builtIn(); s.gradientGroups = GradientPreset.builtInGroups
            case .styles: s.styles = StylePreset.builtIn
            case .patterns: s.patterns = BuiltInPattern.allCases.compactMap { b in
                b.makeTile().flatMap(PNGWriter.data).flatMap { PresetPattern(id: b.id, name: b.label, files: ["png": $0]) } }
            case .shapes: s.shapes = CustomShapes.builtIns
            case .crops: s.crops = CropPreset.ratios + CropPreset.sizes
            case .toning: s.toning = HDRToningPreset.builtIn
            case .tools: s.tools = ToolPreset.builtIn
            case .brushes, .swatches, .actions: break
            }
        }
        return s
    }

    /// Finds the tips and tiles the presets need in the user's folders.
    private mutating func gather(_ home: PresetHome) {
        for id in samples where tips[id] == nil { tips[id] = BrushTips.image(id) }
        let need = tiles
        let have = Set((patterns + carried).map(\.id)), l = home.patterns
        carried += l.entries.filter { need.contains($0.id) && !have.contains($0.id) }.compactMap(l.preset)
    }
}

extension PatternLibrary {
    func preset(_ e: PatternEntry) -> PresetPattern? {
        let u = folder.appendingPathComponent(SafeFiles.plainName(e.file))
        var files: [String: Data] = [:]
        files["png"] = try? Data(contentsOf: u)
        for (n, f) in zip(PresetPattern.inkNames, PatternTiles.inkFiles(beside: u)) { files[n] = try? Data(contentsOf: f) }
        return PresetPattern(id: e.id, name: e.name, files: files)
    }
}

/// The patterns presets draw with, found and changed wherever they sit in them (a brush's Texture, a
/// style's overlay, a layer an action makes).
enum PatternReferences {
    static func ids<T: Encodable>(in value: T) -> Set<String> {
        guard let d = try? JSONEncoder().encode(value), let o = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed) else { return [] }
        var out: Set<String> = []
        func walk(_ x: Any) {
            if let a = x as? [Any] { a.forEach(walk) }
            guard let m = x as? [String: Any] else { return }
            if let id = m["patternID"] as? String { out.insert(id) }
            m.values.forEach(walk)
        }
        walk(o)
        return out.filter { BuiltInPattern(id: $0) == nil }
    }

    /// `value` with each pattern id in `ids` replaced.
    static func renamed<T: Codable>(_ value: T, _ ids: [String: String]) throws -> T {
        guard ids.contains(where: { $0 != $1 }), !self.ids(in: value).isDisjoint(with: ids.keys) else { return value }
        func walk(_ x: Any) -> Any {
            if let a = x as? [Any] { return a.map(walk) }
            guard var m = x as? [String: Any] else { return x }
            for (k, v) in m { m[k] = walk(v) }
            if let id = m["patternID"] as? String, let new = ids[id] { m["patternID"] = new }
            return m
        }
        let o = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: walk(o), options: .fragmentsAllowed))
    }
}

enum PresetNames {
    static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    /// `name`, or "name 2", "name 3"… when it's taken.
    static func free(_ name: String, _ taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken($0) }!
    }

    /// Whether `mine` is `name`, or what `free` makes of it.
    static func from(_ name: String, _ mine: String) -> Bool {
        if same(name, mine) { return true }
        guard mine.count > name.count + 1, same(String(mine.prefix(name.count)), name) else { return false }
        let rest = mine.dropFirst(name.count)
        return rest.first == " " && Int(rest.dropFirst()).map { $0 > 1 } == true
    }
}
