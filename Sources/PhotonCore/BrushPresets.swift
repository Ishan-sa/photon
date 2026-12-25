import CoreGraphics
import Foundation

// The Brushes panel's presets: brushes in groups, kept in Application Support/Photon/Brushes.json with
// the pictures of sampled tips in Brush Tips beside it. Until it's changed it's Photon's own set.

/// What New Brush Preset's Include Tool Settings keeps besides the brush.
public struct BrushToolOptions: Codable, Equatable, Hashable, Sendable {
    /// Fractions, 0…1.
    public var opacity: Double?
    public var flow: Double?
    public var mode: BlendMode?
    public init(opacity: Double? = nil, flow: Double? = nil, mode: BlendMode? = nil) { self.opacity = opacity; self.flow = flow; self.mode = mode }
}

public struct BrushPreset: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var brush: BrushSettings
    /// Capture Brush Size in Preset: off, picking it leaves the size alone.
    public var keepsSize = true
    public var tool: BrushToolOptions?
    /// Include Color.
    public var color: RGB?
    public init(_ name: String, _ brush: BrushSettings, keepsSize: Bool = true, tool: BrushToolOptions? = nil, color: RGB? = nil, id: UUID = UUID()) {
        self.id = id; self.name = name; self.brush = brush; self.keepsSize = keepsSize; self.tool = tool; self.color = color
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.or(.id, UUID())
        name = try c.decode(String.self, forKey: .name)
        brush = try c.decode(BrushSettings.self, forKey: .brush)
        keepsSize = c.or(.keepsSize, true)
        tool = try? c.decodeIfPresent(BrushToolOptions.self, forKey: .tool)
        color = try? c.decodeIfPresent(RGB.self, forKey: .color)
    }
}

public struct BrushGroup: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var brushes: [BrushPreset]
    public init(_ name: String, _ brushes: [BrushPreset] = [], id: UUID = UUID()) { self.id = id; self.name = name; self.brushes = brushes }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.or(.id, UUID())
        name = try c.decode(String.self, forKey: .name)
        brushes = (try? c.decodeIfPresent(LossyArray<BrushPreset>.self, forKey: .brushes))??.values ?? []
    }
}

/// Everything in the Brushes panel: the groups, and the brushes in none.
public struct BrushSheet: Codable, Equatable, Sendable {
    public var groups: [BrushGroup]
    public var loose: [BrushPreset]
    public init(groups: [BrushGroup] = [], loose: [BrushPreset] = []) { self.groups = groups; self.loose = loose }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        groups = (try? c.decodeIfPresent(LossyArray<BrushGroup>.self, forKey: .groups))??.values ?? []
        loose = (try? c.decodeIfPresent(LossyArray<BrushPreset>.self, forKey: .loose))??.values ?? []
    }

    public var all: [BrushPreset] { groups.flatMap(\.brushes) + loose }
    public func brush(_ id: UUID) -> BrushPreset? { all.first { $0.id == id } }
    public func group(_ id: UUID) -> BrushGroup? { groups.first { $0.id == id } }
    public func group(of brush: UUID) -> BrushGroup? { groups.first { $0.brushes.contains { $0.id == brush } } }

    /// By name (or "Group/Name"), whatever the case; the first there is.
    public func named(_ name: String) -> BrushPreset? {
        let n = name.trimmingCharacters(in: .whitespaces)
        func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        if let p = all.first(where: { same($0.name, n) }) { return p }
        guard let cut = n.firstIndex(of: "/") else { return nil }
        return groups.first { same($0.name, String(n[..<cut])) }?.brushes.first { same($0.name, String(n[n.index(after: cut)...])) }
    }

    /// What Search finds: the brushes with `text` in their name, and whole groups with it in theirs.
    public func filtered(_ text: String) -> BrushSheet {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return self }
        func hit(_ s: String) -> Bool { s.localizedCaseInsensitiveContains(q) }
        return BrushSheet(groups: groups.compactMap { g in
            var g = g
            if !hit(g.name) { g.brushes.removeAll { !hit($0.name) } }
            return g.brushes.isEmpty ? nil : g
        }, loose: loose.filter { hit($0.name) })
    }

    // MARK: Editing

    public mutating func add(_ p: BrushPreset, to group: UUID? = nil) {
        if let i = groups.firstIndex(where: { $0.id == group }) { groups[i].brushes.append(p) } else { loose.append(p) }
    }

    /// Renames a brush or a group.
    public mutating func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        if let i = groups.firstIndex(where: { $0.id == id }) { groups[i].name = n; return }
        change(id) { $0.name = n }
    }

    public mutating func change(_ id: UUID, _ body: (inout BrushPreset) -> Void) {
        for g in groups.indices { if let i = groups[g].brushes.firstIndex(where: { $0.id == id }) { body(&groups[g].brushes[i]); return } }
        if let i = loose.firstIndex(where: { $0.id == id }) { body(&loose[i]) }
    }

    /// Deletes a brush, or a group with what's in it.
    public mutating func remove(_ id: UUID) {
        groups.removeAll { $0.id == id }
        for g in groups.indices { groups[g].brushes.removeAll { $0.id == id } }
        loose.removeAll { $0.id == id }
    }

    /// A drag: the brush goes in front of `target`, or at the end of the group `target` is (nil: the
    /// end of the ones in no group). A group goes in front of the group `target` is or is in.
    public mutating func move(_ id: UUID, before target: UUID?) {
        guard id != target else { return }
        if let g = group(id) {
            let to = target.flatMap { t in group(t) ?? group(of: t) }
            guard to?.id != id else { return }
            groups.removeAll { $0.id == id }
            groups.insert(g, at: groups.firstIndex { $0.id == to?.id } ?? groups.count)
            return
        }
        guard let p = brush(id) else { return }
        remove(id)
        if let t = target {
            if let g = groups.firstIndex(where: { $0.id == t }) { groups[g].brushes.append(p); return }
            for g in groups.indices { if let i = groups[g].brushes.firstIndex(where: { $0.id == t }) { groups[g].brushes.insert(p, at: i); return } }
            if let i = loose.firstIndex(where: { $0.id == t }) { loose.insert(p, at: i); return }
        }
        loose.append(p)
    }

    /// Adds another set after this one; its ungrouped brushes become a group called `name`.
    public mutating func append(_ other: BrushSheet, name: String) {
        func fresh(_ g: BrushGroup) -> BrushGroup { BrushGroup(g.name, g.brushes.map { var p = $0; p.id = UUID(); return p }) }
        if !other.loose.isEmpty { groups.append(fresh(BrushGroup(name, other.loose))) }
        groups += other.groups.map(fresh)
    }

    // MARK: Photon's own set

    public static let standard: BrushSheet = {
        func round(_ name: String, hard: Double, _ change: (inout BrushSettings) -> Void = { _ in }) -> BrushPreset {
            var s = BrushSettings(tip: BrushTip(diameter: 30, hardness: hard, spacing: hard > 0.9 ? 0.05 : 0.1))
            change(&s)
            return BrushPreset(name, s)
        }
        func pressure(_ s: inout BrushSettings, size: Bool) {
            if size { s.shape = ShapeDynamics() } else { s.transfer = BrushTransfer(); s.transfer?.opacity = BrushDynamic(control: .penPressure) }
        }
        func sampled(_ name: String, _ tip: BuiltInBrushTip, _ size: Double, spacing: Double, _ change: (inout BrushSettings) -> Void) -> BrushPreset {
            var s = BrushSettings(tip: BrushTip(diameter: size, spacing: spacing, sample: tip.image.id))
            change(&s)
            return BrushPreset(name, s)
        }
        return BrushSheet(groups: [
            BrushGroup("General Brushes", [
                round("Soft Round", hard: 0), round("Hard Round", hard: 1),
                round("Soft Round Pressure Size", hard: 0) { pressure(&$0, size: true) }, round("Hard Round Pressure Size", hard: 1) { pressure(&$0, size: true) },
                round("Soft Round Pressure Opacity", hard: 0) { pressure(&$0, size: false) }, round("Hard Round Pressure Opacity", hard: 1) { pressure(&$0, size: false) },
            ]),
            BrushGroup("Dry Media Brushes", [
                sampled("Chalk", .chalk, 60, spacing: 0.08) {
                    var sh = ShapeDynamics(); sh.size = BrushDynamic(jitter: 0.1, control: .penPressure, minimum: 0.4); sh.angle.jitter = 0.05; $0.shape = sh
                    var t = BrushTexture(PatternFill(.noise, scale: 60)); t.contrast = 50; t.depth = 0.6; $0.texture = t
                },
                sampled("Charcoal", .grit, 48, spacing: 0.1) {
                    var sh = ShapeDynamics(); sh.size = BrushDynamic(control: .penPressure, minimum: 0.3); sh.angle.jitter = 1; $0.shape = sh
                    var t = BrushTransfer(); t.flow = BrushDynamic(jitter: 0.3, control: .penPressure); $0.transfer = t
                },
            ]),
            BrushGroup("Wet Media Brushes", [
                sampled("Bristle", .bristle, 70, spacing: 0.03) { var sh = ShapeDynamics(); sh.size = BrushDynamic(); sh.angle.control = .direction; $0.shape = sh },
                round("Watercolor", hard: 0.6) {
                    $0.tip.diameter = 80; $0.wetEdges = true
                    var d = DualBrush(BrushTip(diameter: 60, spacing: 0.3, sample: BuiltInBrushTip.grit.image.id)); d.mode = .overlay; d.flip = true; $0.dual = d
                },
            ]),
            BrushGroup("Special Effects Brushes", [
                sampled("Spatter", .spatter, 100, spacing: 0.4) {
                    var sh = ShapeDynamics(); sh.size = BrushDynamic(jitter: 0.6, minimum: 0.1); sh.angle.jitter = 1; $0.shape = sh
                    $0.scatter = BrushScatter(1.2, bothAxes: true, count: 2)
                },
                round("Confetti", hard: 1) {
                    $0.tip.diameter = 24; $0.tip.spacing = 0.9; $0.tip.roundness = 0.5
                    var sh = ShapeDynamics(); sh.size = BrushDynamic(jitter: 0.5); sh.angle.jitter = 1; $0.shape = sh
                    $0.scatter = BrushScatter(3, bothAxes: true, count: 3)
                    var c = ColorDynamics(); c.hue = 1; $0.color = c
                },
            ]),
        ])
    }()
}

/// Photon's own sampled tips, made from code: the same on every Mac.
public enum BuiltInBrushTip: String, CaseIterable, Sendable {
    case chalk, grit, bristle, spatter

    public var image: BrushTipImage { Self.made[self]! }

    static let made: [BuiltInBrushTip: BrushTipImage] = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.make()) })
    static func find(_ id: String) -> BrushTipImage? { made.values.first { $0.id == id } }

    private func make() -> BrushTipImage {
        let n = 128
        var px = [UInt8](repeating: 0, count: n * n)
        func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
        switch self {
        case .chalk, .grit:
            let low = ValueNoise(period: self == .chalk ? 14 : 9, seed: 41), high = ValueNoise(period: 48, seed: 97)
            for y in 0..<n { for x in 0..<n {
                let u = (Double(x) + 0.5) / Double(n), v = (Double(y) + 0.5) / Double(n)
                let g = 0.55 * low.at(u, v) + 0.45 * high.at(u, v)
                let d = self == .chalk ? max(abs(u - 0.5) * 2, abs(v - 0.5) * 3.2) : hypot(u - 0.5, v - 0.5) * 2
                let edge = 1 - smooth(0.6, 0.98, d + (g - 0.5) * 0.5)
                px[y * n + x] = UInt8(255 * edge * smooth(self == .chalk ? 0.3 : 0.42, 0.62, g))
            } }
        case .bristle:
            var r = PatternRNG(seed: 7)
            for _ in 0..<46 {
                let cx = (r.unit() * 0.24 + 0.38) * Double(n), cy = (r.unit() * 0.92 + 0.04) * Double(n), rad = 1.2 + r.unit() * 2.4, dark = 0.45 + 0.55 * r.unit()
                for y in max(Int(cy - rad - 1), 0)...min(Int(cy + rad + 1), n - 1) { for x in max(Int(cx - rad - 1), 0)...min(Int(cx + rad + 1), n - 1) {
                    let a = min(max(rad + 0.5 - hypot(Double(x) + 0.5 - cx, Double(y) + 0.5 - cy), 0), 1) * dark
                    px[y * n + x] = max(px[y * n + x], UInt8(255 * a))
                } }
            }
        case .spatter:
            var r = PatternRNG(seed: 23)
            for i in 0..<60 {
                let a = r.unit() * 2 * .pi, far = pow(r.unit(), 0.7) * 0.46 * Double(n)
                let cx = Double(n) / 2 + cos(a) * far, cy = Double(n) / 2 + sin(a) * far, rad = i < 4 ? 7 + r.unit() * 6 : 0.9 + r.unit() * 3.2
                for y in max(Int(cy - rad - 1), 0)...min(Int(cy + rad + 1), n - 1) { for x in max(Int(cx - rad - 1), 0)...min(Int(cx + rad + 1), n - 1) {
                    let c = min(max(rad + 0.5 - hypot(Double(x) + 0.5 - cx, Double(y) + 0.5 - cy), 0), 1)
                    px[y * n + x] = max(px[y * n + x], UInt8(255 * c))
                } }
            }
        }
        let t = BrushTipImage(width: n, height: n, bytes: px)!
        return t.trimmed ?? t
    }
}

/// The user's brushes, shared by the app, photon-cli and photon-mcp.
public final class BrushLibrary: @unchecked Sendable {
    public let file: URL
    public init(file: URL) { self.file = file }
    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Brushes.json") }
    nonisolated(unsafe) public static var shared = BrushLibrary(file: defaultFile)

    var tips: URL { file.deletingLastPathComponent().appendingPathComponent("Brush Tips", isDirectory: true) }
    private var recentFile: URL { file.deletingLastPathComponent().appendingPathComponent("Recent Brushes.json") }

    public var sheet: BrushSheet {
        BrushTips.look(in: tips)
        guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(BrushSheet.self, from: d) else { return .standard }
        return s
    }

    /// Reads, changes and saves the set, one program at a time.
    @discardableResult
    public func change<T>(_ body: (inout BrushSheet) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var s = sheet
            let r = try body(&s)
            for id in Set(s.all.flatMap(\.brush.samples)) { if let t = BrushTips.image(id) { try BrushTips.save(t, in: tips) } }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try LibraryFile.write(try e.encode(s), to: file, replacing: BrushSheet.self)
            return r
        }
    }

    /// Import Brushes…: a file's groups are added, and what's in none goes in a group named after the
    /// file. `replacing`: Load Brushes, which puts them in place of the set.
    @discardableResult
    public func importFile(_ url: URL, replacing: Bool = false) throws -> BrushFile.Contents {
        let c = try BrushFile.read(url)
        try keep(patterns: c.patterns)
        for t in c.tips.values { try BrushTips.save(t, in: tips) }        // a big file has more than stay in memory
        try change {
            if replacing { $0 = BrushSheet() }
            $0.append(c.sheet, name: url.deletingPathExtension().lastPathComponent)
        }
        return c
    }

    /// The textures a file brought, in the Patterns library (once).
    private func keep(patterns: [BrushFile.FilePattern]) throws {
        let have = Set(PatternLibrary.shared.entries.map(\.id))
        for p in patterns where !have.contains(p.id) { try PatternLibrary.shared.add(name: p.name, image: p.image, id: p.id) }
    }

    // MARK: Recent

    /// The brushes picked last, newest first.
    public var recent: [BrushPreset] {
        BrushTips.look(in: tips)
        guard let d = try? Data(contentsOf: recentFile) else { return [] }
        return (try? JSONDecoder().decode(LossyArray<BrushPreset>.self, from: d))?.values ?? []
    }

    public func used(_ p: BrushPreset) {
        try? FileLock.hold(recentFile) {
            var r = recent
            r.removeAll { $0.id == p.id || $0.name == p.name && $0.brush == p.brush }
            r.insert(p, at: 0)
            for id in p.brush.samples { if let t = BrushTips.image(id) { try BrushTips.save(t, in: tips) } }
            try LibraryFile.write(try JSONEncoder().encode(Array(r.prefix(12))), to: recentFile, replacing: LossyArray<BrushPreset>.self)
        }
    }
    public func clearRecent() { try? FileManager.default.removeItem(at: recentFile) }
}

extension BrushPreset {
    /// Edit ▸ Define Brush Preset…: the darkness of a picture as a tip. nil when nothing in it is dark
    /// enough to paint. `note` says so when it had to be made smaller.
    public static func define(_ name: String, from picture: CGImage) -> BrushPreset? {
        guard let t = BrushTipImage(picture)?.trimmed?.fitted(BrushTipImage.maxSide) else { return nil }
        BrushTips.add(t)
        return BrushPreset(name, BrushSettings(tip: BrushTip(diameter: Double(max(t.width, t.height)), spacing: 0.25, sample: t.id)))
    }
}
