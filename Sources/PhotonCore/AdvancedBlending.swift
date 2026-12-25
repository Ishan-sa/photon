import Foundation

// Layer Style ▸ Blending Options ▸ Advanced Blending: Photoshop's Channels, Knockout and the five
// checkboxes, plus Fill opacity's own formulas for the "special eight" blend modes.
//
// What each option does (Adobe, "Use advanced blending options",
// helpx.adobe.com/photoshop/desktop/create-manage-layers/apply-layer-effects/use-advanced-blending-options.html;
// Sherry London, "Advanced Blending Options — Checkboxes", Photoshop 7 course notes):
//
// - Channels: blending happens only in the checked channels; an unchecked one keeps what is below.
// - Knockout: where the layer has pixels, the layers under it are punched through to a stopping
//   point. Shallow stops at the bottom of the layer's group (a Pass Through group is no stop) or
//   at the base of its clipping set, at the top level at the Background (or transparency); Deep
//   goes to the Background, or to transparency when there is none. Fill shows the knockout:
//   at Fill 0 the stop shows through entirely; Opacity fades the whole thing.
// - Blend Interior Effects as Group: the interior effects (Inner Glow, Satin, Color, Gradient and
//   Pattern Overlay, Inner Shadow) are merged into the layer's pixels first, so Fill, the blend mode
//   and Blend If act on them too. Off (default): they paint over the blended layer.
// - Blend Clipped Layers as Group (default on): the clipping set is built on the base and blends
//   in the base's mode. Off: the base blends first, then each clipped layer blends in its own mode
//   straight onto the composite, limited to the base's shape.
// - Transparency Shapes Layer (default on): the layer's transparency shapes its effects and
//   knockout. Off: they spread over the whole layer, shaped only by its masks.
// - Layer Mask / Vector Mask Hides Effects: the mask no longer shapes the effects (they are
//   computed from the unmasked pixels); it hides the layer and its effects together instead.

/// A layer's Advanced Blending options (Fill opacity and Blend If live on `DocLayer`).
public struct AdvancedBlending: Codable, Equatable, Hashable, Sendable {
    public enum Knockout: String, Codable, CaseIterable, Sendable, Identifiable {
        case none, shallow, deep
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .none: "None"
            case .shallow: "Shallow"
            case .deep: "Deep"
            }
        }
    }

    /// Channels ▸ R, G, B: false = the channel is left out of the blend.
    public var red = true
    public var green = true
    public var blue = true
    /// A CMYK document's fourth channel (red, green and blue are then Cyan, Magenta and Yellow); nil = checked.
    public var black: Bool?
    public var knockout: Knockout = .none
    public var blendInteriorAsGroup = false
    public var blendClippedAsGroup = true
    public var transparencyShapesLayer = true
    public var layerMaskHidesEffects = false
    public var vectorMaskHidesEffects = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func lenient<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? fallback }
        red = lenient(.red, true)
        green = lenient(.green, true)
        blue = lenient(.blue, true)
        black = lenient(.black, Bool?.none)
        knockout = lenient(.knockout, Knockout.none)
        blendInteriorAsGroup = lenient(.blendInteriorAsGroup, false)
        blendClippedAsGroup = lenient(.blendClippedAsGroup, true)
        transparencyShapesLayer = lenient(.transparencyShapesLayer, true)
        layerMaskHidesEffects = lenient(.layerMaskHidesEffects, false)
        vectorMaskHidesEffects = lenient(.vectorMaskHidesEffects, false)
    }

    /// Photoshop's defaults.
    public var isDefault: Bool { self == AdvancedBlending() }
    public var allChannels: Bool { red && green && blue && black != false }

    /// "rgb", "rg", "b"… (the checked channels).
    public var channelLetters: String {
        (red ? "r" : "") + (green ? "g" : "") + (blue ? "b" : "")
    }
    /// "cmyk", "k"… in a CMYK document.
    public var inkLetters: String { (red ? "c" : "") + (green ? "m" : "") + (blue ? "y" : "") + (black != false ? "k" : "") }

    /// Sets the channels from letters ("rgb", "gb", "none"…, or "cmyk", "k"); false when they aren't.
    public mutating func setChannels(_ s: String) -> Bool {
        let t = s.lowercased().replacingOccurrences(of: ",", with: "").replacingOccurrences(of: " ", with: "")
        if t == "none" || t.isEmpty { red = false; green = false; blue = false; return true }
        if t == "all" { red = true; green = true; blue = true; black = nil; return true }
        if t.allSatisfy({ "cmyk".contains($0) }) {
            red = t.contains("c"); green = t.contains("m"); blue = t.contains("y"); black = t.contains("k") ? nil : false
            return true
        }
        guard t.allSatisfy({ "rgb".contains($0) }) else { return false }
        red = t.contains("r"); green = t.contains("g"); blue = t.contains("b")
        return true
    }
}

// MARK: - Keys (photon-cli `doc set`, the harness)

extension AdvancedBlending {
    /// The `doc set` keys, in the dialog's order.
    public static let keys = ["channels", "knockout", "blend-interior", "blend-clipped", "transparency-shapes",
                              "mask-hides-effects", "vector-mask-hides-effects"]

    public struct BadValue: Error, CustomStringConvertible {
        public let description: String
    }

    /// A key in any spelling ("blend-interior", "blendInteriorAsGroup", "blend_interior_effects"…)
    /// as one of `keys`; nil when it isn't one.
    public static func key(_ raw: String) -> String? {
        let k = raw.lowercased().filter { $0.isLetter }
        switch k {
        case "channels", "channel": return "channels"
        case "knockout": return "knockout"
        case "blendinterior", "blendinteriorasgroup", "blendinteriorgroup", "blendinterioreffects", "blendinterioreffectsasgroup", "infx":
            return "blend-interior"
        case "blendclipped", "blendclippedasgroup", "blendclippedgroup", "blendclippedlayers", "blendclippedlayersasgroup", "clbl":
            return "blend-clipped"
        case "transparencyshapes", "transparencyshapeslayer", "tsly": return "transparency-shapes"
        case "maskhideseffects", "layermaskhideseffects", "lmgm": return "mask-hides-effects"
        case "vectormaskhideseffects", "vmgm": return "vector-mask-hides-effects"
        default: return nil
        }
    }

    static func flag(_ v: String, _ key: String) throws -> Bool {
        switch v.lowercased() {
        case "on", "true", "yes", "1": return true
        case "off", "false", "no", "0": return false
        default: throw BadValue(description: "\(key) is on or off, not “\(v)”.")
        }
    }

    /// Sets one option from a key (see `key`) and a value: channels letters (rgb, rg, none…),
    /// knockout none/shallow/deep, the checkboxes on/off.
    public mutating func set(_ rawKey: String, _ v: String) throws {
        guard let k = Self.key(rawKey) else { throw BadValue(description: "“\(rawKey)” isn't a blending option; they are \(Self.keys.joined(separator: ", ")).") }
        switch k {
        case "channels":
            guard setChannels(v) else { throw BadValue(description: "channels are letters of r, g and b (rgb, rg, b…), or none.") }
        case "knockout":
            guard let x = Knockout(rawValue: v.lowercased()) else { throw BadValue(description: "knockout is none, shallow or deep.") }
            knockout = x
        case "blend-interior": blendInteriorAsGroup = try Self.flag(v, k)
        case "blend-clipped": blendClippedAsGroup = try Self.flag(v, k)
        case "transparency-shapes": transparencyShapesLayer = try Self.flag(v, k)
        case "mask-hides-effects": layerMaskHidesEffects = try Self.flag(v, k)
        default: vectorMaskHidesEffects = try Self.flag(v, k)
        }
    }

    /// Every option as `keys` → value (for `doc info`).
    public var described: [(String, String)] {
        func onOff(_ b: Bool) -> String { b ? "on" : "off" }
        return [("channels", channelLetters.isEmpty ? "none" : channelLetters), ("knockout", knockout.rawValue),
                ("blend-interior", onOff(blendInteriorAsGroup)), ("blend-clipped", onOff(blendClippedAsGroup)),
                ("transparency-shapes", onOff(transparencyShapesLayer)), ("mask-hides-effects", onOff(layerMaskHidesEffects)),
                ("vector-mask-hides-effects", onOff(vectorMaskHidesEffects))]
    }
}

extension DocLayer {
    /// The Advanced Blending options (Photoshop's defaults when the layer has none stored).
    public var blending: AdvancedBlending {
        get { advancedBlending ?? AdvancedBlending() }
        set { advancedBlending = newValue.isDefault ? nil : newValue }
    }
}

// MARK: - Fill opacity in the special eight modes

extension BlendMode {
    /// Photoshop's "special eight": Fill works inside the blend formula instead of fading the
    /// layer like Opacity does (Color Burn, Linear Burn, Color Dodge, Linear Dodge (Add),
    /// Vivid Light, Linear Light, Hard Mix, Difference).
    public var fillWorksInFormula: Bool {
        switch self {
        case .colorBurn, .linearBurn, .colorDodge, .linearDodge, .vividLight, .linearLight, .hardMix, .difference: true
        default: false
        }
    }
}

/// Fill opacity inside the special eight formulas, on the CPU (the compositor's kernel,
/// `DocKernels.blendFill`, does the same).
///
/// In those modes Photoshop does not fade the result towards the backdrop: Fill pulls the
/// layer's own colour towards the mode's neutral colour before the formula runs. Adobe's forum
/// measured it for Color Burn: Fill at X% looks exactly like Fill 100% with a white layer at
/// (100 − X)% clipped to it (community.adobe.com/t5/photoshop-ecosystem-discussions/
/// fill-slider-with-color-burn-blend-mode/m-p/12848094). With s the layer's value, b the one below
/// and f the Fill (0…1):
///
///   Color Burn    burn(b, 1 − f(1 − s))        neutral white
///   Linear Burn   b − f(1 − s)                 neutral white
///   Color Dodge   dodge(b, f·s)                neutral black
///   Linear Dodge  b + f·s                      neutral black
///   Vivid Light   vivid(b, ½ + f(s − ½))       neutral 50% grey
///   Linear Light  b + f(2s − 1)                neutral 50% grey
///   Difference    |b − f·s|                    neutral black
///   Hard Mix      (b − f(1 − s)) / (1 − f)     Hard Mix has no neutral colour: it is the limit of a
///                                              contrast ramp whose slope 1/(1 − f) is infinite at
///                                              Fill 100% (the b + s ≥ 1 threshold) and 1 at Fill 0
///                                              (b unchanged). The same thread counts 2 output levels
///                                              at 100%, 27 at 90% and 129 at 50% over a ramp, which
///                                              is 256·(1 − f) + 1: this slope.
///
/// all clamped to 0…1. Where the backdrop is transparent the layer still shows at f × its alpha.
public enum FillBlend {
    /// One channel: backdrop `b`, source `s`, fill `f` (all 0…1).
    public static func channel(_ b: Double, _ s: Double, _ m: BlendMode, fill f: Double) -> Double {
        let b = min(max(b, 0), 1), s = min(max(s, 0), 1), f = min(max(f, 0), 1)
        guard m.fillWorksInFormula else { return b + (BlendMath.channel(b, s, m) - b) * f }
        func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
        switch m {
        case .colorBurn: return BlendMath.channel(b, 1 - f * (1 - s), .colorBurn)
        case .linearBurn: return clamp(b - f * (1 - s))
        case .colorDodge: return BlendMath.channel(b, f * s, .colorDodge)
        case .linearDodge: return clamp(b + f * s)
        case .vividLight: return BlendMath.channel(b, 0.5 + f * (s - 0.5), .vividLight)
        case .linearLight: return clamp(b + f * (2 * s - 1))
        case .difference: return abs(b - f * s)
        case .hardMix:
            if f >= 0.9999 { return b + s >= 1 ? 1 : 0 }
            return clamp((b - f * (1 - s)) / (1 - f))
        default: return b
        }
    }

    /// The layer's straight colour `s` (alpha `a`) at Fill `f` in mode `m` over an opaque backdrop
    /// `b`, at Opacity `o`: what one channel of the composite becomes.
    public static func composite(_ b: Double, _ s: Double, alpha a: Double = 1, _ m: BlendMode, fill f: Double, opacity o: Double = 1) -> Double {
        b + (channel(b, s, m, fill: f) - b) * a * o
    }
}
