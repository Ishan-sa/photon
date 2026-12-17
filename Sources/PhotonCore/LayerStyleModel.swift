import CoreGraphics
import Foundation

// Photoshop's layer styles (fx) and Blend If, as stored on `DocLayer`.
//
// Every struct decodes leniently: a missing or unreadable field takes its default, so documents
// from earlier phases (which only knew a few fields) and from newer builds both open.
// Sizes and distances are canvas px at 100%; opacities 0…1; angles in degrees, counter-clockwise
// from the right like Photoshop (120 = light from the top left).

private extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

/// Drop Shadow and Inner Shadow.
public struct StyleShadow: Codable, Equatable, Hashable, Sendable {
    public var enabled = true
    public var color = RGB(0, 0, 0)
    public var blend: BlendMode = .multiply
    public var opacity: Double = 0.75
    /// Degrees, 120 = light from the top left (Photoshop's default global light).
    public var angle: Double = 120
    /// Use the document's Global Light angle instead of `angle`. New styles from the dialog, menus
    /// and CLI turn it on (`LayerStyleKind.defaultStyle`, as Photoshop); a bare `StyleShadow()` keeps its own angle.
    public var useGlobalLight = false
    public var distance: Double = 5
    /// Percent of `size` that is a hard edge: Spread on Drop Shadow, Choke on Inner Shadow.
    public var spread: Double = 0
    public var size: Double = 5
    /// 0…1.
    public var noise: Double = 0
    /// Drop Shadow: hidden under the layer's own pixels (shows when Fill is lowered).
    public var knocksOut = true
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenient(.enabled, true)
        color = c.lenient(.color, RGB(0, 0, 0))
        blend = c.lenient(.blend, .multiply)
        opacity = c.lenient(.opacity, 0.75)
        angle = c.lenient(.angle, 120)
        useGlobalLight = c.lenient(.useGlobalLight, false)
        distance = c.lenient(.distance, 5)
        spread = c.lenient(.spread, 0)
        size = c.lenient(.size, 5)
        noise = c.lenient(.noise, 0)
        knocksOut = c.lenient(.knocksOut, true)
    }
}

public enum GlowTechnique: String, Codable, CaseIterable, Sendable {
    case softer, precise
    public var label: String { self == .softer ? "Softer" : "Precise" }
}

public enum GlowSource: String, Codable, CaseIterable, Sendable {
    case center, edge
    public var label: String { self == .center ? "Center" : "Edge" }
}

/// Outer Glow and Inner Glow.
public struct StyleGlow: Codable, Equatable, Hashable, Sendable {
    public var enabled = true
    public var color = RGB(1, 1, 190.0 / 255)
    /// A gradient glow instead of the colour (position 0 = at the layer's edge).
    public var gradient: GradientFill?
    public var blend: BlendMode = .screen
    public var opacity: Double = 0.75
    /// Percent: Spread on Outer Glow, Choke on Inner Glow.
    public var spread: Double = 0
    public var size: Double = 5
    public var technique: GlowTechnique = .softer
    /// Percent (Photoshop's contour Range): lower is a tighter glow.
    public var range: Double = 50
    /// Inner Glow only: from the edge (default) or from the centre.
    public var source: GlowSource = .edge
    public var noise: Double = 0
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenient(.enabled, true)
        color = c.lenient(.color, RGB(1, 1, 190.0 / 255))
        gradient = c.lenient(.gradient, nil)
        blend = c.lenient(.blend, .screen)
        opacity = c.lenient(.opacity, 0.75)
        spread = c.lenient(.spread, 0)
        size = c.lenient(.size, 5)
        technique = c.lenient(.technique, .softer)
        range = c.lenient(.range, 50)
        source = c.lenient(.source, .edge)
        noise = c.lenient(.noise, 0)
    }
}

/// Stroke: a crisp outline outside, inside or centred on the layer's edge.
public struct StyleStroke: Codable, Equatable, Hashable, Sendable {
    public var enabled = true
    /// Size, px.
    public var width: Double = 3
    public var position: StrokeAlignment = .outside
    public var color = RGB(0, 0, 0)
    /// Fill Type Gradient when set (else Color).
    public var gradient: GradientFill?
    /// The gradient spans the layer's bounds (else the canvas).
    public var alignWithLayer = true
    public var blend: BlendMode = .normal
    public var opacity: Double = 1
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenient(.enabled, true)
        width = c.lenient(.width, 3)
        // documents from phase 1 stored a shape stroke here (its `alignment`)
        let old = try? decoder.container(keyedBy: OldKeys.self)
        position = c.lenient(.position, old.flatMap { try? $0.decodeIfPresent(StrokeAlignment.self, forKey: .alignment) } ?? .outside)
        color = c.lenient(.color, RGB(0, 0, 0))
        gradient = c.lenient(.gradient, nil)
        alignWithLayer = c.lenient(.alignWithLayer, true)
        blend = c.lenient(.blend, .normal)
        opacity = c.lenient(.opacity, 1)
    }
    private enum OldKeys: String, CodingKey { case alignment }
}

public struct StyleColorOverlay: Codable, Equatable, Hashable, Sendable {
    public var enabled = true
    public var color = RGB(1, 0, 0)
    public var blend: BlendMode = .normal
    public var opacity: Double = 1
    public init() {}
    public init(color: RGB, blend: BlendMode = .normal, opacity: Double = 1) { self.color = color; self.blend = blend; self.opacity = opacity }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenient(.enabled, true)
        color = c.lenient(.color, RGB(1, 0, 0))
        blend = c.lenient(.blend, .normal)
        opacity = c.lenient(.opacity, 1)
    }
}

public struct StyleGradientOverlay: Codable, Equatable, Hashable, Sendable {
    public var enabled = true
    /// Style, angle, scale and reverse live in the gradient.
    public var gradient = GradientFill()
    public var blend: BlendMode = .normal
    public var opacity: Double = 1
    /// The gradient spans the layer's bounds (else the canvas).
    public var alignWithLayer = true
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenient(.enabled, true)
        gradient = c.lenient(.gradient, GradientFill())
        blend = c.lenient(.blend, .normal)
        opacity = c.lenient(.opacity, 1)
        alignWithLayer = c.lenient(.alignWithLayer, true)
    }
}

public enum BevelStyle: String, Codable, CaseIterable, Sendable {
    case innerBevel, outerBevel, emboss, pillowEmboss
    public var label: String {
        switch self {
        case .innerBevel: "Inner Bevel"
        case .outerBevel: "Outer Bevel"
        case .emboss: "Emboss"
        case .pillowEmboss: "Pillow Emboss"
        }
    }
}

public enum BevelTechnique: String, Codable, CaseIterable, Sendable {
    case smooth, chiselHard, chiselSoft
    public var label: String {
        switch self {
        case .smooth: "Smooth"
        case .chiselHard: "Chisel Hard"
        case .chiselSoft: "Chisel Soft"
        }
    }
}

/// Bevel & Emboss: highlights and shadows from a height map of the layer's edge.
public struct StyleBevel: Codable, Equatable, Hashable, Sendable {
    public var enabled = true
    public var style: BevelStyle = .innerBevel
    public var technique: BevelTechnique = .smooth
    /// Percent, 1…1000.
    public var depth: Double = 100
    /// Direction Up (else Down).
    public var up = true
    public var size: Double = 5
    public var soften: Double = 0
    /// Shading: degrees, and altitude above the canvas in degrees.
    public var angle: Double = 120
    public var altitude: Double = 30
    /// As on `StyleShadow`: on for styles made by `LayerStyleKind.defaultStyle`.
    public var useGlobalLight = false
    public var highlightColor = RGB(1, 1, 1)
    public var highlightBlend: BlendMode = .screen
    public var highlightOpacity: Double = 0.75
    public var shadowColor = RGB(0, 0, 0)
    public var shadowBlend: BlendMode = .multiply
    public var shadowOpacity: Double = 0.75
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.lenient(.enabled, true)
        style = c.lenient(.style, .innerBevel)
        technique = c.lenient(.technique, .smooth)
        depth = c.lenient(.depth, 100)
        up = c.lenient(.up, true)
        size = c.lenient(.size, 5)
        soften = c.lenient(.soften, 0)
        angle = c.lenient(.angle, 120)
        altitude = c.lenient(.altitude, 30)
        useGlobalLight = c.lenient(.useGlobalLight, false)
        highlightColor = c.lenient(.highlightColor, RGB(1, 1, 1))
        highlightBlend = c.lenient(.highlightBlend, .screen)
        highlightOpacity = c.lenient(.highlightOpacity, 0.75)
        shadowColor = c.lenient(.shadowColor, RGB(0, 0, 0))
        shadowBlend = c.lenient(.shadowBlend, .multiply)
        shadowOpacity = c.lenient(.shadowOpacity, 0.75)
    }
}

public enum LayerStyle: Codable, Equatable, Hashable, Sendable {
    case dropShadow(StyleShadow)
    case innerShadow(StyleShadow)
    case outerGlow(StyleGlow)
    case innerGlow(StyleGlow)
    case stroke(StyleStroke)
    case colorOverlay(StyleColorOverlay)
    case gradientOverlay(StyleGradientOverlay)
    case bevel(StyleBevel)
}

/// The kinds of layer style, in the Layer Style dialog's order (Photoshop lists the one that
/// composites on top first).
public enum LayerStyleKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case bevel, stroke, innerShadow, innerGlow, colorOverlay, gradientOverlay, outerGlow, dropShadow
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .bevel: "Bevel & Emboss"
        case .stroke: "Stroke"
        case .innerShadow: "Inner Shadow"
        case .innerGlow: "Inner Glow"
        case .colorOverlay: "Color Overlay"
        case .gradientOverlay: "Gradient Overlay"
        case .outerGlow: "Outer Glow"
        case .dropShadow: "Drop Shadow"
        }
    }

    /// Where it composites, bottom (0) to top: drop shadow and outer glow under the content,
    /// then the overlays and inner effects, then stroke and bevel.
    public var stackOrder: Int {
        switch self {
        case .dropShadow: 0
        case .outerGlow: 1
        case .gradientOverlay: 2
        case .colorOverlay: 3
        case .innerGlow: 4
        case .innerShadow: 5
        case .stroke: 6
        case .bevel: 7
        }
    }

    /// Composites under the layer's content.
    public var isBehind: Bool { self == .dropShadow || self == .outerGlow }
    /// Composites over the content, inside its shape.
    public var isInterior: Bool { [.gradientOverlay, .colorOverlay, .innerGlow, .innerShadow].contains(self) }

    /// Photoshop's defaults for a newly added style.
    public var defaultStyle: LayerStyle {
        switch self {
        case .dropShadow: var x = StyleShadow(); x.useGlobalLight = true; return .dropShadow(x)
        case .innerShadow: var x = StyleShadow(); x.useGlobalLight = true; return .innerShadow(x)
        case .outerGlow: return .outerGlow(StyleGlow())
        case .innerGlow: return .innerGlow(StyleGlow())
        case .stroke: return .stroke(StyleStroke())
        case .colorOverlay: return .colorOverlay(StyleColorOverlay())
        case .gradientOverlay: return .gradientOverlay(StyleGradientOverlay())
        case .bevel: var x = StyleBevel(); x.useGlobalLight = true; return .bevel(x)
        }
    }

    /// The name used by the CLI (drop-shadow, inner-glow, bevel…), also accepting the raw value.
    public static func named(_ s: String) -> LayerStyleKind? {
        let k = s.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "&", with: "")
        switch k {
        case "bevel", "bevelemboss", "bevelandemboss", "emboss": return .bevel
        case "shadow": return .dropShadow
        case "glow": return .outerGlow
        case "overlay", "color": return .colorOverlay
        case "gradient": return .gradientOverlay
        default: return allCases.first { $0.rawValue.lowercased() == k }
        }
    }

    public var cliName: String {
        switch self {
        case .bevel: "bevel"
        case .stroke: "stroke"
        case .innerShadow: "inner-shadow"
        case .innerGlow: "inner-glow"
        case .colorOverlay: "color-overlay"
        case .gradientOverlay: "gradient-overlay"
        case .outerGlow: "outer-glow"
        case .dropShadow: "drop-shadow"
        }
    }
}

extension LayerStyle {
    public var kind: LayerStyleKind {
        switch self {
        case .dropShadow: .dropShadow
        case .innerShadow: .innerShadow
        case .outerGlow: .outerGlow
        case .innerGlow: .innerGlow
        case .stroke: .stroke
        case .colorOverlay: .colorOverlay
        case .gradientOverlay: .gradientOverlay
        case .bevel: .bevel
        }
    }

    /// The style's own eye in the Layers panel and its checkbox in the dialog.
    public var enabled: Bool {
        get {
            switch self {
            case .dropShadow(let x), .innerShadow(let x): x.enabled
            case .outerGlow(let x), .innerGlow(let x): x.enabled
            case .stroke(let x): x.enabled
            case .colorOverlay(let x): x.enabled
            case .gradientOverlay(let x): x.enabled
            case .bevel(let x): x.enabled
            }
        }
        set {
            switch self {
            case .dropShadow(var x): x.enabled = newValue; self = .dropShadow(x)
            case .innerShadow(var x): x.enabled = newValue; self = .innerShadow(x)
            case .outerGlow(var x): x.enabled = newValue; self = .outerGlow(x)
            case .innerGlow(var x): x.enabled = newValue; self = .innerGlow(x)
            case .stroke(var x): x.enabled = newValue; self = .stroke(x)
            case .colorOverlay(var x): x.enabled = newValue; self = .colorOverlay(x)
            case .gradientOverlay(var x): x.enabled = newValue; self = .gradientOverlay(x)
            case .bevel(var x): x.enabled = newValue; self = .bevel(x)
            }
        }
    }

    /// Sizes and distances × `k` (Image Size, previews).
    public func scaled(by k: Double) -> LayerStyle {
        switch self {
        case .dropShadow(var x): x.distance *= k; x.size *= k; return .dropShadow(x)
        case .innerShadow(var x): x.distance *= k; x.size *= k; return .innerShadow(x)
        case .outerGlow(var x): x.size *= k; return .outerGlow(x)
        case .innerGlow(var x): x.size *= k; return .innerGlow(x)
        case .stroke(var x): x.width *= k; return .stroke(x)
        case .bevel(var x): x.size *= k; x.soften *= k; return .bevel(x)
        case .colorOverlay, .gradientOverlay: return self
        }
    }

    /// How far (px at 100%) the style reaches outside the layer's pixels.
    public var reach: Double {
        switch self {
        case .dropShadow(let x): x.distance + x.size + 2
        case .innerShadow(let x): x.distance + x.size + 2
        case .outerGlow(let x), .innerGlow(let x): x.size + 2
        case .stroke(let x): x.position == .inside ? 1 : x.width + 1
        case .bevel(let x): x.style == .innerBevel ? 1 : x.size + x.soften + 2
        default: 1
        }
    }
}

extension DocLayer {
    /// Styles that render (their own eye on).
    public var activeStyles: [LayerStyle] { styles.filter(\.enabled) }
    public var hasActiveStyles: Bool { styles.contains(where: \.enabled) }
}

// MARK: - Blend If

/// One Blend If slider pair (0…255): black point split into low/high (⌥-drag), white point split.
/// Pixels below `blackLow` or above `whiteHigh` drop out; between the halves they fade.
public struct BlendIfRange: Codable, Equatable, Hashable, Sendable {
    public var blackLow: Double = 0
    public var blackHigh: Double = 0
    public var whiteLow: Double = 255
    public var whiteHigh: Double = 255
    public init() {}
    public init(_ blackLow: Double, _ blackHigh: Double, _ whiteLow: Double, _ whiteHigh: Double) {
        self.blackLow = blackLow; self.blackHigh = blackHigh; self.whiteLow = whiteLow; self.whiteHigh = whiteHigh
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blackLow = c.lenient(.blackLow, 0)
        blackHigh = c.lenient(.blackHigh, blackLow)
        whiteLow = c.lenient(.whiteLow, 255)
        whiteHigh = c.lenient(.whiteHigh, whiteLow)
    }
    public var isDefault: Bool { blackHigh <= 0 && whiteLow >= 255 }

    /// The weight (0…1) of a value 0…255.
    public func weight(_ v: Double) -> Double {
        if v < blackLow { return 0 }
        if v < blackHigh { return (v - blackLow) / max(blackHigh - blackLow, 1e-6) }
        if v <= whiteLow { return 1 }
        if v < whiteHigh { return (whiteHigh - v) / max(whiteHigh - whiteLow, 1e-6) }
        return 0
    }
}

public enum BlendIfChannel: String, Codable, CaseIterable, Sendable, Identifiable {
    case gray, red, green, blue
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .gray: "Gray"
        case .red: "Red"
        case .green: "Green"
        case .blue: "Blue"
        }
    }
}

/// Blending Options ▸ Blend If: per channel, ranges for This Layer and the Underlying Layer.
/// Every range applies (they multiply).
public struct BlendIf: Codable, Equatable, Hashable, Sendable {
    public var gray = Pair()
    public var red = Pair()
    public var green = Pair()
    public var blue = Pair()

    public struct Pair: Codable, Equatable, Hashable, Sendable {
        public var this = BlendIfRange()
        public var underlying = BlendIfRange()
        public init() {}
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            this = c.lenient(.this, BlendIfRange())
            underlying = c.lenient(.underlying, BlendIfRange())
        }
        public var isDefault: Bool { this.isDefault && underlying.isDefault }
    }

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gray = c.lenient(.gray, Pair())
        red = c.lenient(.red, Pair())
        green = c.lenient(.green, Pair())
        blue = c.lenient(.blue, Pair())
    }

    public subscript(_ ch: BlendIfChannel) -> Pair {
        get {
            switch ch {
            case .gray: gray
            case .red: red
            case .green: green
            case .blue: blue
            }
        }
        set {
            switch ch {
            case .gray: gray = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    public var isDefault: Bool { BlendIfChannel.allCases.allSatisfy { self[$0].isDefault } }

    /// The weight of one pixel (0…255 sRGB numbers of this layer and of what is below).
    public func weight(this t: (Double, Double, Double), underlying u: (Double, Double, Double)) -> Double {
        func grey(_ c: (Double, Double, Double)) -> Double { 0.3 * c.0 + 0.59 * c.1 + 0.11 * c.2 }
        return gray.this.weight(grey(t)) * gray.underlying.weight(grey(u))
            * red.this.weight(t.0) * red.underlying.weight(u.0)
            * green.this.weight(t.1) * green.underlying.weight(u.1)
            * blue.this.weight(t.2) * blue.underlying.weight(u.2)
    }
}
