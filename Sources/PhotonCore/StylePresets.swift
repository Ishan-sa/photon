import CoreGraphics
import Foundation

// Photoshop's Styles panel: named sets of layer styles (and optionally the layer's blending
// options) that apply with one click. The built-ins are made here; the user's own (New Style…)
// live in Application Support/Photon/Styles.json.

public struct StylePreset: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var styles: [LayerStyle]
    /// Include Layer Blending Options: the blend mode, Opacity, Fill and Blend If go with it.
    public var blend: BlendMode?
    public var opacity: Double?
    public var fill: Double?
    public var blendIf: BlendIf?
    /// Advanced Blending (channels, knockout, the checkboxes), with the other blending options.
    public var advanced: AdvancedBlending?

    public init(id: String = UUID().uuidString, name: String, styles: [LayerStyle], blend: BlendMode? = nil, opacity: Double? = nil,
                fill: Double? = nil, blendIf: BlendIf? = nil, advanced: AdvancedBlending? = nil) {
        self.id = id; self.name = name; self.styles = styles; self.blend = blend; self.opacity = opacity; self.fill = fill; self.blendIf = blendIf
        self.advanced = advanced
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Style"
        styles = (try? c.decodeIfPresent(LossyArray<LayerStyle>.self, forKey: .styles))?.values ?? []
        blend = try? c.decodeIfPresent(BlendMode.self, forKey: .blend)
        opacity = try? c.decodeIfPresent(Double.self, forKey: .opacity)
        fill = try? c.decodeIfPresent(Double.self, forKey: .fill)
        blendIf = try? c.decodeIfPresent(BlendIf.self, forKey: .blendIf)
        advanced = try? c.decodeIfPresent(AdvancedBlending.self, forKey: .advanced)
    }

    /// The layer's styles (and blending options when `blending`) as a preset.
    public init(name: String, from l: DocLayer, effects: Bool = true, blending: Bool = true) {
        self.init(name: name, styles: effects ? l.styles : [], blend: blending ? l.blend : nil, opacity: blending ? l.opacity : nil,
                  fill: blending ? l.fill : nil, blendIf: blending ? l.blendIf : nil, advanced: blending ? l.advancedBlending : nil)
    }

    public var isBuiltIn: Bool { id.hasPrefix("builtin.") }

    /// Applies to a layer: replaces its styles (adds to them with `add`, Photoshop's ⇧-click),
    /// and its blending options when the preset has them.
    public func apply(to l: inout DocLayer, add: Bool = false) {
        l.styles = add ? l.styles + styles : styles
        if let blend, !l.isGroup { l.blend = blend }
        if let opacity { l.opacity = opacity }
        if let fill { l.fill = fill }
        if blend != nil || blendIf != nil { l.blendIf = blendIf }
        if blend != nil || advanced != nil { l.advancedBlending = advanced }
    }
}

extension StylePreset {
    private static func make(_ key: String, _ name: String, _ styles: [LayerStyle], fill: Double? = nil, blend: BlendMode? = nil) -> StylePreset {
        StylePreset(id: "builtin." + key, name: name, styles: styles, blend: blend, fill: fill)
    }

    /// The Styles panel's built-ins (Photoshop's Basics plus a few classics).
    public static let builtIn: [StylePreset] = {
        func shadow(_ f: (inout StyleShadow) -> Void) -> StyleShadow { var x = StyleShadow(); x.useGlobalLight = true; f(&x); return x }
        func glow(_ f: (inout StyleGlow) -> Void) -> StyleGlow { var x = StyleGlow(); f(&x); return x }
        func bevel(_ f: (inout StyleBevel) -> Void) -> StyleBevel { var x = StyleBevel(); x.useGlobalLight = true; f(&x); return x }
        func stroke(_ f: (inout StyleStroke) -> Void) -> StyleStroke { var x = StyleStroke(); f(&x); return x }
        func gradient(_ stops: [(Double, RGB)], angle: Double = 90) -> GradientFill {
            var g = GradientFill(); g.stops = stops.map { GradientStop($0.0, $0.1) }; g.angle = angle; return g
        }
        return [
            make("none", "Default Style (None)", []),
            make("dropShadow", "Drop Shadow", [.dropShadow(shadow { $0.distance = 8; $0.size = 10; $0.opacity = 0.6 })]),
            make("softShadow", "Soft Shadow", [.dropShadow(shadow { $0.distance = 12; $0.size = 28; $0.opacity = 0.35 })]),
            make("outline", "Outline", [.stroke(stroke { $0.width = 4; $0.color = .black })]),
            make("innerBevel", "Inner Bevel", [.bevel(bevel { $0.size = 8; $0.depth = 150 })]),
            make("neon", "Neon Glow", [
                .colorOverlay(StyleColorOverlay(color: RGB(0.75, 1, 0.98))),
                .innerGlow(glow { $0.color = RGB(0, 0.9, 1); $0.size = 6; $0.opacity = 0.9; $0.blend = .normal }),
                .outerGlow(glow { $0.color = RGB(0, 0.85, 1); $0.size = 22; $0.spread = 8; $0.opacity = 0.9 }),
            ]),
            make("gold", "Gold Bevel", [
                .gradientOverlay({ var o = StyleGradientOverlay()
                    o.gradient = gradient([(0, RGB(0.55, 0.36, 0.08)), (0.5, RGB(1, 0.86, 0.45)), (1, RGB(0.7, 0.48, 0.12))]); return o }()),
                .bevel(bevel { $0.size = 6; $0.depth = 220; $0.technique = .chiselHard; $0.glossContour = .ring; $0.highlightOpacity = 0.9 }),
                .dropShadow(shadow { $0.distance = 4; $0.size = 6; $0.opacity = 0.5 }),
            ]),
            make("chrome", "Chrome", [
                .gradientOverlay({ var o = StyleGradientOverlay()
                    o.gradient = gradient([(0, RGB(0.16, 0.36, 0.6)), (0.48, .white), (0.5, RGB(0.33, 0.24, 0.12)), (0.6, RGB(0.6, 0.48, 0.33)), (1, .white)]); return o }()),
                .bevel(bevel { $0.size = 5; $0.depth = 300; $0.glossContour = .ringDouble; $0.highlightOpacity = 1 }),
                .stroke(stroke { $0.width = 2; $0.color = RGB(0.25, 0.25, 0.28) }),
            ]),
            make("silk", "Silk", [
                .satin({ var x = StyleSatin(); x.color = RGB(0.35, 0.1, 0.3); x.opacity = 0.6; x.size = 18; x.distance = 14; return x }()),
                .gradientOverlay({ var o = StyleGradientOverlay(); o.gradient = gradient([(0, RGB(0.85, 0.35, 0.6)), (1, RGB(1, 0.75, 0.85))]); return o }()),
            ]),
            make("glass", "Glass Button", [
                .innerShadow(shadow { $0.distance = 3; $0.size = 8; $0.opacity = 0.45; $0.color = RGB(0, 0.1, 0.3) }),
                .innerGlow(glow { $0.color = .white; $0.size = 10; $0.opacity = 0.5; $0.blend = .screen }),
                .bevel(bevel { $0.size = 10; $0.soften = 4; $0.depth = 120 }),
                .dropShadow(shadow { $0.distance = 4; $0.size = 8; $0.opacity = 0.4 }),
            ], fill: 0.6),
            make("paper", "Embossed Paper", [
                .patternOverlay(StylePatternOverlay(PatternFill(.paper))),
                .bevel(bevel { $0.style = .emboss; $0.size = 3; $0.depth = 100; $0.textureEnabled = true; $0.texture = PatternFill(.paper); $0.textureDepth = 60 }),
            ]),
            make("stripes", "Retro Stripes", [
                .patternOverlay({ var o = StylePatternOverlay(PatternFill(.stripes)); o.blend = .multiply; return o }()),
                .stroke(stroke { $0.width = 5; $0.color = RGB(0.15, 0.1, 0.05) }),
                .dropShadow(shadow { $0.distance = 6; $0.size = 0; $0.opacity = 0.8; $0.color = RGB(0.15, 0.1, 0.05); $0.blend = .normal }),
            ]),
            make("sunset", "Sunset Outline", [
                .gradientOverlay({ var o = StyleGradientOverlay(); o.gradient = gradient([(0, RGB(1, 0.43, 0)), (1, RGB(0.45, 0.05, 0.55))]); return o }()),
                .stroke(stroke { $0.width = 4; $0.shapeBurst = true; $0.gradient = gradient([(0, .white), (1, RGB(1, 0.75, 0.2))]) }),
            ]),
        ]
    }()
}

/// The user's saved styles.
public final class StylePresetLibrary: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()
    public init(file: URL) { self.file = file }
    public static var defaultFile: URL { DocumentPackage.supportDirectory.appendingPathComponent("Styles.json") }
    nonisolated(unsafe) public static var shared = StylePresetLibrary(file: defaultFile)

    public var saved: [StylePreset] {
        lock.lock(); defer { lock.unlock() }
        guard let d = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode(LossyArray<StylePreset>.self, from: d))?.values ?? []
    }

    /// The panel's list: the built-ins, then the saved ones.
    public var all: [StylePreset] { StylePreset.builtIn + saved }

    /// Reads, changes and saves the list, one program at a time.
    @discardableResult
    func change<T>(_ body: (inout [StylePreset]) throws -> T) throws -> T {
        try FileLock.hold(file) {
            var list = saved
            let r = try body(&list)
            try write(list)
            return r
        }
    }

    @discardableResult
    public func add(_ p: StylePreset) throws -> StylePreset {
        try FileLock.hold(file) { try write(saved + [p]) }
        return p
    }

    public func rename(_ id: String, to name: String) throws {
        try FileLock.hold(file) {
            var list = saved
            guard let i = list.firstIndex(where: { $0.id == id }) else { return }
            list[i].name = name
            try write(list)
        }
    }

    public func remove(_ id: String) throws { try FileLock.hold(file) { try write(saved.filter { $0.id != id }) } }

    /// By id, or name (case-insensitive), for agents.
    public func find(_ ref: String) -> StylePreset? {
        let r = ref.trimmingCharacters(in: .whitespaces)
        let list = all
        return list.first { $0.id == r || $0.id == "builtin." + r } ?? list.first { $0.name.caseInsensitiveCompare(r) == .orderedSame }
    }

    private func write(_ list: [StylePreset]) throws {
        lock.lock(); defer { lock.unlock() }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LibraryFile.write(try e.encode(list), to: file, replacing: LossyArray<StylePreset>.self)
    }
}

// MARK: - Layer ▸ Layer Style ▸ Create Layers

public enum LayerStyleLayers {
    public enum CreateError: Error, LocalizedError {
        case noStyles
        public var errorDescription: String? { "The layer has no layer styles to turn into layers." }
    }

    /// One part of a style as its own layer: `style` drawn alone at full strength.
    struct Part { var name: String; var style: LayerStyle; var blend: BlendMode; var opacity: Double; var group: Int }

    static func parts(_ l: DocLayer) -> [Part] {
        var out: [Part] = []
        for st in l.activeStyles.sorted(by: { $0.kind.stackOrder < $1.kind.stackOrder }) {
            let group = st.kind.isBehind ? 0 : (st.kind.isInterior ? 1 : 2)
            func full(_ s: LayerStyle) -> LayerStyle {
                switch s {
                case .dropShadow(var x): x.opacity = 1; x.blend = .normal; return .dropShadow(x)
                case .innerShadow(var x): x.opacity = 1; x.blend = .normal; return .innerShadow(x)
                case .outerGlow(var x): x.opacity = 1; x.blend = .normal; return .outerGlow(x)
                case .innerGlow(var x): x.opacity = 1; x.blend = .normal; return .innerGlow(x)
                case .stroke(var x): x.opacity = 1; x.blend = .normal; return .stroke(x)
                case .colorOverlay(var x): x.opacity = 1; x.blend = .normal; return .colorOverlay(x)
                case .gradientOverlay(var x): x.opacity = 1; x.blend = .normal; return .gradientOverlay(x)
                case .satin(var x): x.opacity = 1; x.blend = .normal; return .satin(x)
                case .patternOverlay(var x): x.opacity = 1; x.blend = .normal; return .patternOverlay(x)
                case .bevel: return s
                }
            }
            func info(_ s: LayerStyle) -> (BlendMode, Double) {
                switch s {
                case .dropShadow(let x), .innerShadow(let x): (x.blend, x.opacity)
                case .outerGlow(let x), .innerGlow(let x): (x.blend, x.opacity)
                case .stroke(let x): (x.blend, x.opacity)
                case .colorOverlay(let x): (x.blend, x.opacity)
                case .gradientOverlay(let x): (x.blend, x.opacity)
                case .satin(let x): (x.blend, x.opacity)
                case .patternOverlay(let x): (x.blend, x.opacity)
                case .bevel: (.normal, 1)
                }
            }
            if case .bevel(let b) = st {
                var hi = b; hi.shadowOpacity = 0; hi.highlightOpacity = 1; hi.highlightBlend = .normal
                var sh = b; sh.highlightOpacity = 0; sh.shadowOpacity = 1; sh.shadowBlend = .normal
                out.append(Part(name: "\(l.name)'s \(b.style.label) Highlights", style: .bevel(hi), blend: b.highlightBlend, opacity: b.highlightOpacity, group: group))
                out.append(Part(name: "\(l.name)'s \(b.style.label) Shadows", style: .bevel(sh), blend: b.shadowBlend, opacity: b.shadowOpacity, group: group))
            } else {
                let (m, o) = info(st)
                // an outside stroke sits under the content but reads as the layer's outline: above it
                var g = group
                if case .stroke = st { g = 2 }
                out.append(Part(name: "\(l.name)'s \(st.kind.label)", style: full(st), blend: m, opacity: o, group: g))
            }
        }
        return out
    }

    /// Layer ▸ Layer Style ▸ Create Layers: each of the layer's effects becomes a pixel layer with
    /// the effect's blend mode and opacity: the ones behind it below it, the interior ones
    /// clipped to it, stroke and bevel above. The layer keeps no styles. Returns the new ids.
    @discardableResult
    public static func createLayers(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> [UUID] {
        guard let l = doc.layer(id), l.hasActiveStyles else { throw CreateError.noStyles }
        let strokes = l.activeStyles.filter { $0.kind == .stroke }
        var made: [(Part, DocLayer)] = []
        for p in parts(l) {
            var d = doc
            d.update(id) { x in
                x.styles = [p.style]
                // Stroke Emboss reads the stroke's shape: keep it, invisible
                if case .bevel(let b) = p.style, b.style == .strokeEmboss {
                    x.styles = strokes.map { s in if case .stroke(var k) = s { k.opacity = 0; return .stroke(k) }; return s } + [p.style]
                }
                x.fill = 0; x.opacity = 1; x.blend = .normal; x.blendIf = nil; x.visible = true; x.clipped = false
            }
            let asset = try DocumentLayerOps.renderAsset(d, ids: [id], renderer: renderer)
            var nl = DocumentLayerOps.bitmapLayer(asset: asset, name: p.name, canvas: doc.canvas)
            nl.blend = p.blend; nl.opacity = p.opacity; nl.clipped = p.group == 1
            nl.visible = l.visible
            made.append((p, nl))
        }
        // bottom to top: behind (under the layer), then clipped interior ones, then the top ones
        guard let loc = doc.location(of: id) else { return [] }
        var sibs = doc.children(of: loc.parent)
        var i = loc.index
        for (p, nl) in made where p.group == 0 { sibs.insert(nl, at: i); i += 1 }
        sibs[i].styles = []
        let base = i
        var j = base + 1
        for (p, nl) in made where p.group == 1 { sibs.insert(nl, at: j); j += 1 }
        for (p, nl) in made where p.group == 2 { sibs.insert(nl, at: j); j += 1 }
        doc.setChildren(of: loc.parent, sibs)
        return made.map(\.1.id)
    }
}
