import CoreGraphics
import Foundation

// Photoshop's Brush Settings as a stroke keeps them: the tip (round, or a sampled picture) and what
// changes from dab to dab. A stroke without any of it is drawn as it always was; one with it carries
// a `BrushMark` (BrushEngine.swift lays its dabs).

/// What drives a value along a stroke (the Control menus of Brush Settings).
public enum BrushControl: String, Codable, CaseIterable, Sendable {
    case off, fade, penPressure, penTilt, stylusWheel, initialDirection, direction, initialRotation, rotation

    public var label: String {
        switch self {
        case .off: "Off"
        case .fade: "Fade"
        case .penPressure: "Pen Pressure"
        case .penTilt: "Pen Tilt"
        case .stylusWheel: "Stylus Wheel"
        case .initialDirection: "Initial Direction"
        case .direction: "Direction"
        case .initialRotation: "Initial Rotation"
        case .rotation: "Rotation"
        }
    }
    /// The ones a size, an opacity… can follow; an angle follows the directions as well.
    public static let amounts: [BrushControl] = [.off, .fade, .penPressure, .penTilt, .stylusWheel, .initialRotation, .rotation]

    /// "Pen Pressure", "penPressure", "pen-pressure", "pressure"…
    public init?(parsing s: String) {
        let k = s.lowercased().filter(\.isLetter)
        let short = ["pressure": BrushControl.penPressure, "tilt": .penTilt, "wheel": .stylusWheel, "none": .off]
        guard let c = Self.allCases.first(where: { $0.rawValue.lowercased() == k }) ?? short[k] else { return nil }
        self = c
    }
}

/// A Jitter slider with its Control, Fade steps and Minimum. Fractions, 0…1.
public struct BrushDynamic: Codable, Equatable, Hashable, Sendable {
    public var jitter = 0.0
    public var control = BrushControl.off
    /// Fade: over how many dabs.
    public var fade = 25
    public var minimum = 0.0
    public init(jitter: Double = 0, control: BrushControl = .off, fade: Int = 25, minimum: Double = 0) {
        self.jitter = jitter; self.control = control; self.fade = fade; self.minimum = minimum
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        jitter = c.fraction(.jitter, 0)
        control = c.or(.control, .off)
        fade = min(max(c.or(.fade, 25), 1), 9999)
        minimum = c.fraction(.minimum, 0)
    }
    public var isOff: Bool { jitter == 0 && control == .off }
}

/// Brush Tip Shape.
public struct BrushTip: Codable, Equatable, Hashable, Sendable {
    /// Canvas px: a round tip's diameter, a sampled one's longer side.
    public var diameter = 30.0
    /// Degrees, counter-clockwise.
    public var angle = 0.0
    /// 0.01…1.
    public var roundness = 1.0
    /// Round tips only, 0…1.
    public var hardness = 1.0
    /// A fraction of the diameter, 0.01…10; nil = the Spacing box off.
    public var spacing: Double? = 0.25
    public var flipX = false
    public var flipY = false
    /// A sampled tip: its picture's name in `BrushTips`; nil = round.
    public var sample: String?

    public init(diameter: Double = 30, hardness: Double = 1, spacing: Double? = 0.25, angle: Double = 0, roundness: Double = 1, sample: String? = nil) {
        self.diameter = diameter; self.hardness = hardness; self.spacing = spacing; self.angle = angle; self.roundness = roundness; self.sample = sample
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        diameter = c.number(.diameter, 30, 1...5000)
        angle = c.number(.angle, 0, -360...360)
        roundness = c.number(.roundness, 1, 0.01...1)
        hardness = c.fraction(.hardness, 1)
        spacing = ((try? c.decodeIfPresent(Double.self, forKey: .spacing)) ?? nil).map { $0.isFinite ? min(max($0, 0.01), 10) : 0.25 }
        flipX = c.or(.flipX, false); flipY = c.or(.flipY, false)
        sample = try? c.decodeIfPresent(String.self, forKey: .sample)
    }
    /// A plain round tip, which strokes without a `BrushMark` draw.
    public var isPlain: Bool { sample == nil && roundness >= 0.995 }
}

/// Shape Dynamics.
public struct ShapeDynamics: Codable, Equatable, Hashable, Sendable {
    public var size = BrushDynamic(control: .penPressure)
    /// Tilt Scale (with Pen Tilt on the size): how much longer the tip gets with the pen lying flat, 1…2.
    public var tiltScale = 1.0
    public var angle = BrushDynamic()
    public var roundness = BrushDynamic(minimum: 0.25)
    public var flipXJitter = false
    public var flipYJitter = false
    public var projection = false
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        size = c.or(.size, BrushDynamic()); angle = c.or(.angle, BrushDynamic()); roundness = c.or(.roundness, BrushDynamic(minimum: 0.25))
        tiltScale = c.number(.tiltScale, 1, 1...2)
        flipXJitter = c.or(.flipXJitter, false); flipYJitter = c.or(.flipYJitter, false); projection = c.or(.projection, false)
    }
}

/// Scattering.
public struct BrushScatter: Codable, Equatable, Hashable, Sendable {
    /// `jitter` is the Scatter slider, 0…10.
    public var scatter = BrushDynamic()
    public var bothAxes = false
    /// 1…16.
    public var count = 1
    public var countJitter = BrushDynamic()
    public init(_ amount: Double = 0, bothAxes: Bool = false, count: Int = 1) { scatter.jitter = amount; self.bothAxes = bothAxes; self.count = count }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        scatter = c.or(.scatter, BrushDynamic())
        if let raw = try? c.nestedContainer(keyedBy: AmountKey.self, forKey: .scatter), let j = try? raw.decode(Double.self, forKey: .jitter), j.isFinite {
            scatter.jitter = min(max(j, 0), 10)              // past 100%
        }
        bothAxes = c.or(.bothAxes, false)
        count = min(max(c.or(.count, 1), 1), 16)
        countJitter = c.or(.countJitter, BrushDynamic())
    }
    private enum AmountKey: String, CodingKey { case jitter }
}

/// How a texture or a second tip meets the paint.
public enum BrushMix: String, Codable, CaseIterable, Sendable {
    case multiply, subtract, darken, overlay, colorDodge, colorBurn, linearBurn, hardMix, linearHeight, height
    public var label: String {
        switch self {
        case .multiply: "Multiply"
        case .subtract: "Subtract"
        case .darken: "Darken"
        case .overlay: "Overlay"
        case .colorDodge: "Color Dodge"
        case .colorBurn: "Color Burn"
        case .linearBurn: "Linear Burn"
        case .hardMix: "Hard Mix"
        case .linearHeight: "Linear Height"
        case .height: "Height"
        }
    }
    /// The ones Dual Brush lists.
    public static let dual: [BrushMix] = [.multiply, .darken, .overlay, .colorDodge, .colorBurn, .linearBurn, .hardMix, .linearHeight]

    /// The paint `a` met by `t` (a texture's height, the second tip's paint), as deep as `d`. All 0…1.
    @inline(__always) func mix(_ a: Float, _ t: Float, _ d: Float) -> Float {
        guard a > 0 else { return 0 }
        let l = 1 - d + d * t
        switch self {
        case .multiply: return a * l
        case .subtract: return max(a - d * t, 0)
        case .darken: return min(a, l)
        case .overlay: return a + d * ((a < 0.5 ? 2 * a * t : 1 - 2 * (1 - a) * (1 - t)) - a)
        case .colorDodge: let q = 1 - d * t; return q <= 0 ? 1 : min(a / q, 1)
        case .colorBurn: return l <= 0 ? (a >= 1 ? 1 : 0) : max(1 - (1 - a) / l, 0)
        case .linearBurn: return max(a + l - 1, 0)
        case .hardMix: return min(max((a + l - 1) * 8 + 0.5 * a, 0), 1)
        case .linearHeight: return min(max(a * (1 + d) - d * (1 - t), 0), 1)
        case .height: return min(max(a * (1 + 9 * d) - 9 * d * (1 - t), 0), 1)
        }
    }
}

/// Texture.
public struct BrushTexture: Codable, Equatable, Hashable, Sendable {
    /// The pattern and its Scale.
    public var pattern: PatternFill
    public var invert = false
    /// −150…150 and −50…100, as Photoshop's sliders.
    public var brightness = 0.0
    public var contrast = 0.0
    public var eachTip = false
    public var mode = BrushMix.multiply
    public var depth = 1.0
    /// With Texture Each Tip: Minimum Depth, Depth Jitter and its Control.
    public var depthJitter = BrushDynamic()
    public init(_ p: PatternFill) { pattern = p }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        pattern = try c.decode(PatternFill.self, forKey: .pattern)
        invert = c.or(.invert, false)
        brightness = c.number(.brightness, 0, -150...150); contrast = c.number(.contrast, 0, -50...100)
        eachTip = c.or(.eachTip, false); mode = c.or(.mode, .multiply)
        depth = c.fraction(.depth, 1); depthJitter = c.or(.depthJitter, BrushDynamic())
    }
}

/// Dual Brush: a second tip laid along the same stroke; paint shows where the two meet.
public struct DualBrush: Codable, Equatable, Hashable, Sendable {
    public var tip: BrushTip
    public var mode = BrushMix.multiply
    /// Flip: turned about at random.
    public var flip = false
    public var scatter = 0.0
    public var bothAxes = false
    public var count = 1
    public init(_ tip: BrushTip) { self.tip = tip }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        tip = try c.decode(BrushTip.self, forKey: .tip)
        mode = c.or(.mode, .multiply); flip = c.or(.flip, false)
        scatter = c.number(.scatter, 0, 0...10); bothAxes = c.or(.bothAxes, false)
        count = min(max(c.or(.count, 1), 1), 16)
    }
}

/// Color Dynamics.
public struct ColorDynamics: Codable, Equatable, Hashable, Sendable {
    /// Apply Per Tip.
    public var perTip = true
    public var foregroundBackground = BrushDynamic()
    public var hue = 0.0
    public var saturation = 0.0
    public var brightness = 0.0
    /// −1…1.
    public var purity = 0.0
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        perTip = c.or(.perTip, true); foregroundBackground = c.or(.foregroundBackground, BrushDynamic())
        hue = c.fraction(.hue, 0); saturation = c.fraction(.saturation, 0); brightness = c.fraction(.brightness, 0)
        purity = c.number(.purity, 0, -1...1)
    }
}

/// Transfer.
public struct BrushTransfer: Codable, Equatable, Hashable, Sendable {
    public var opacity = BrushDynamic()
    public var flow = BrushDynamic()
    /// The Mixer Brush's two.
    public var wetness = BrushDynamic()
    public var mix = BrushDynamic()
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        opacity = c.or(.opacity, BrushDynamic()); flow = c.or(.flow, BrushDynamic())
        wetness = c.or(.wetness, BrushDynamic()); mix = c.or(.mix, BrushDynamic())
    }
}

/// Brush Pose: how the pen is held, for a mouse (or in place of the pen's own, with Override).
public struct BrushPose: Codable, Equatable, Hashable, Sendable {
    /// −1…1, how far it leans left/right and up/down.
    public var tiltX = 0.0, tiltY = 0.0
    /// Degrees.
    public var rotation = 0.0
    public var pressure = 1.0
    public var overrideTiltX = false, overrideTiltY = false, overrideRotation = false, overridePressure = false
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        tiltX = c.number(.tiltX, 0, -1...1); tiltY = c.number(.tiltY, 0, -1...1)
        rotation = c.number(.rotation, 0, -360...360); pressure = c.fraction(.pressure, 1)
        overrideTiltX = c.or(.overrideTiltX, false); overrideTiltY = c.or(.overrideTiltY, false)
        overrideRotation = c.or(.overrideRotation, false); overridePressure = c.or(.overridePressure, false)
    }
}

/// Everything in Window ▸ Brush Settings. A section that's nil is unticked.
public struct BrushSettings: Codable, Equatable, Hashable, Sendable {
    public var tip = BrushTip()
    public var shape: ShapeDynamics?
    public var scatter: BrushScatter?
    public var texture: BrushTexture?
    public var dual: DualBrush?
    public var color: ColorDynamics?
    public var transfer: BrushTransfer?
    public var pose: BrushPose?
    public var noise = false
    public var wetEdges = false
    /// Build-up: paint keeps coming while the pointer rests.
    public var buildUp = false
    public var smoothing = true
    /// Protect Texture: other presets with a texture take this one's pattern.
    public var protectTexture = false

    public init(tip: BrushTip = BrushTip()) { self.tip = tip }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        tip = c.or(.tip, BrushTip())
        shape = try? c.decodeIfPresent(ShapeDynamics.self, forKey: .shape)
        scatter = try? c.decodeIfPresent(BrushScatter.self, forKey: .scatter)
        texture = try? c.decodeIfPresent(BrushTexture.self, forKey: .texture)
        dual = try? c.decodeIfPresent(DualBrush.self, forKey: .dual)
        color = try? c.decodeIfPresent(ColorDynamics.self, forKey: .color)
        transfer = try? c.decodeIfPresent(BrushTransfer.self, forKey: .transfer)
        pose = try? c.decodeIfPresent(BrushPose.self, forKey: .pose)
        noise = c.or(.noise, false); wetEdges = c.or(.wetEdges, false); buildUp = c.or(.buildUp, false)
        smoothing = c.or(.smoothing, true); protectTexture = c.or(.protectTexture, false)
    }

    /// Nothing a plain round brush (size, hardness, spacing) doesn't do.
    public var isPlain: Bool {
        tip.isPlain && shape == nil && scatter == nil && texture == nil && dual == nil && color == nil && transfer == nil && !noise && !wetEdges && !buildUp
    }

    /// The tip pictures it uses.
    public var samples: [String] { [tip.sample, dual?.tip.sample].compactMap { $0 } }

    /// The document's files a stroke with it needs.
    var files: [String] { samples + [texture?.pattern.assetID].compactMap { $0 } }

    /// The tip at another size; a second tip and nothing else keeps its proportion to it.
    public func sized(_ diameter: Double) -> BrushSettings {
        var s = self
        let k = diameter / max(tip.diameter, 0.01)
        s.tip.diameter = diameter
        if let d = s.dual { s.dual?.tip.diameter = max(d.tip.diameter * k, 1) }
        return s
    }

    /// How far from the pointer a dab can reach, in tip radii.
    var reach: Double {
        var r = tip.sample == nil ? 1 : 1.4143
        if let s = shape, s.size.control == .penTilt { r *= s.tiltScale }
        if let s = scatter { r += s.scatter.jitter * (s.bothAxes ? 1.4143 : 1) }
        return r
    }
}

/// What the pen did beside pressing, point by point with a stroke's points. nil: it wasn't told.
public struct PenTrack: Codable, Equatable, Hashable, Sendable {
    public var pressure: [Double]?
    /// How far the pen leans, −1…1 across and down (0 = upright), as macOS tells it.
    public var tiltX: [Double]?
    public var tiltY: [Double]?
    /// Degrees round its own axis.
    public var rotation: [Double]?
    /// The airbrush's wheel, 0…1.
    public var wheel: [Double]?
    public init(pressure: [Double]? = nil, tiltX: [Double]? = nil, tiltY: [Double]? = nil, rotation: [Double]? = nil, wheel: [Double]? = nil) {
        self.pressure = pressure; self.tiltX = tiltX; self.tiltY = tiltY; self.rotation = rotation; self.wheel = wheel
    }
    public var isEmpty: Bool { pressure == nil && tiltX == nil && tiltY == nil && rotation == nil && wheel == nil }

    func starts(with o: PenTrack) -> Bool {
        func ok(_ a: [Double]?, _ b: [Double]?) -> Bool { (a == nil) == (b == nil) && (a ?? []).starts(with: b ?? []) }
        return ok(pressure, o.pressure) && ok(tiltX, o.tiltX) && ok(tiltY, o.tiltY) && ok(rotation, o.rotation) && ok(wheel, o.wheel)
    }

    /// The pen at point `i`.
    public func at(_ i: Int) -> PenPoint {
        func v(_ a: [Double]?, _ or: Double) -> Double { a.flatMap { i < $0.count && $0[i].isFinite ? $0[i] : nil } ?? or }
        return PenPoint(pressure: min(max(v(pressure, 1), 0), 1), tiltX: min(max(v(tiltX, 0), -1), 1), tiltY: min(max(v(tiltY, 0), -1), 1),
                        rotation: v(rotation, 0).truncatingRemainder(dividingBy: 360), wheel: min(max(v(wheel, 1), 0), 1))
    }
}

/// The pen at one moment.
public struct PenPoint: Equatable, Hashable, Sendable {
    public var pressure = 1.0, tiltX = 0.0, tiltY = 0.0, rotation = 0.0, wheel = 1.0
    public init(pressure: Double = 1, tiltX: Double = 0, tiltY: Double = 0, rotation: Double = 0, wheel: Double = 1) {
        self.pressure = pressure; self.tiltX = tiltX; self.tiltY = tiltY; self.rotation = rotation; self.wheel = wheel
    }
    /// 0 = upright, 1 = lying flat.
    var tilt: Double { min((tiltX * tiltX + tiltY * tiltY).squareRoot(), 1) }
    /// Degrees, counter-clockwise, the way it leans (y down).
    var azimuth: Double { tiltX == 0 && tiltY == 0 ? 0 : atan2(-tiltY, tiltX) * 180 / .pi }

    /// Part way to another.
    public func to(_ o: PenPoint, _ u: Double) -> PenPoint {
        func l(_ a: Double, _ b: Double) -> Double { a + (b - a) * u }
        let turn = (o.rotation - rotation + 540).truncatingRemainder(dividingBy: 360) - 180
        return PenPoint(pressure: l(pressure, o.pressure), tiltX: l(tiltX, o.tiltX), tiltY: l(tiltY, o.tiltY),
                        rotation: rotation + turn * u, wheel: l(wheel, o.wheel))
    }

    /// What a control reads off it, 0…1 (the fades and directions are the stroke's to say).
    func amount(_ c: BrushControl) -> Double? {
        switch c {
        case .penPressure: pressure
        case .penTilt: 1 - tilt
        case .stylusWheel: wheel
        case .rotation: ((rotation.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 360
        default: nil
        }
    }
}

/// The brush a stroke was painted with. Kept in one place however many copies of the stroke there are.
public final class BrushMark: Codable, Hashable, Sendable {
    public let settings: BrushSettings
    /// What its jitters are drawn from: the same stroke always comes out the same.
    public let seed: UInt32
    /// Color Dynamics' other colour.
    public let background: RGB?
    /// Set while a CMYK or Lab document's plane is drawn: Color Dynamics changes the stroke's own
    /// colour, and what comes out is given in the plane's numbers. Never written.
    struct Numbers: Hashable, Sendable { var own: RGB, space: DocColorSpace, plane: InkPlane }
    let numbers: Numbers?

    public convenience init(_ settings: BrushSettings, seed: UInt32 = .random(in: 1...UInt32.max), background: RGB? = nil) {
        self.init(settings, seed: seed, background: background, numbers: nil)
    }
    init(_ settings: BrushSettings, seed: UInt32, background: RGB?, numbers: Numbers?) {
        self.settings = settings; self.seed = seed; self.background = background; self.numbers = numbers
    }
    /// This brush for a stroke of colour `own` on one plane; itself when it has no colours to change.
    func on(_ plane: InkPlane, _ space: DocColorSpace, own: RGB) -> BrushMark {
        settings.color == nil ? self : BrushMark(settings, seed: seed, background: background, numbers: Numbers(own: own, space: space, plane: plane))
    }
    /// Color Dynamics on the stroke's colour `c`, in the numbers `c` is in.
    func dynamic(_ d: ColorDynamics, _ c: RGB, amount: Double, _ r: inout PatternRNG) -> RGB {
        guard let n = numbers else { return d.color(c, background ?? .white, amount: amount, &r) }
        return DocNumberCache.shared.numbers(d.color(n.own, background ?? .white, amount: amount, &r), n.space, n.plane)
    }
    private enum CodingKeys: String, CodingKey { case settings, seed, background }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        settings = try c.decode(BrushSettings.self, forKey: .settings)
        seed = c.or(.seed, 1)
        background = try? c.decodeIfPresent(RGB.self, forKey: .background)
        numbers = nil
    }
    public static func == (a: BrushMark, b: BrushMark) -> Bool {
        a === b || a.seed == b.seed && a.settings == b.settings && a.background == b.background && a.numbers == b.numbers
    }
    public func hash(into h: inout Hasher) { h.combine(seed); h.combine(settings.tip) }

    /// Each dab has a colour of its own.
    var coloursDabs: Bool { settings.color?.perTip == true }
    /// The stroke's one colour, when Color Dynamics changes it as a whole (Apply Per Tip off).
    public func strokeColor(_ c: RGB) -> RGB {
        guard let d = settings.color, !d.perTip else { return c }
        var r = PatternRNG(seed: UInt64(seed) &* 0x9E37_79B9)
        return dynamic(d, c, amount: 1, &r)
    }
}

extension ColorDynamics {
    /// One dab's colour. `amount`: what Foreground/Background's control says, 1 = the foreground's.
    func color(_ fg: RGB, _ bg: RGB, amount: Double, _ r: inout PatternRNG) -> RGB {
        let mix = min(max(1 - amount + r.unit() * foregroundBackground.jitter, 0), 1)
        let h0 = r.unit() - 0.5, s0 = r.unit() * 2 - 1, b0 = r.unit() * 2 - 1
        if mix == 0, hue == 0, saturation == 0, brightness == 0, purity == 0 { return fg }        // with the inks it was given in
        var c = RGB(fg.r + (bg.r - fg.r) * mix, fg.g + (bg.g - fg.g) * mix, fg.b + (bg.b - fg.b) * mix)
        guard hue != 0 || saturation != 0 || brightness != 0 || purity != 0 else { return c }
        var (h, s, b) = PSColorMath.hsb(c)
        h = (h + h0 * hue + 1).truncatingRemainder(dividingBy: 1)
        s = min(max(s + s0 * saturation, 0), 1)
        s = purity < 0 ? s * (1 + purity) : s + (1 - s) * purity * (s > 0 ? 1 : 0)
        b = min(max(b + b0 * brightness, 0), 1)
        c = PSColorMath.rgb(h: h, s: s, b: b)
        return c
    }
}

// MARK: - Reading what may be missing or damaged

extension KeyedDecodingContainer {
    func or<T: Decodable>(_ k: Key, _ v: T) -> T { ((try? decodeIfPresent(T.self, forKey: k)) ?? nil) ?? v }
    func number(_ k: Key, _ v: Double, _ range: ClosedRange<Double>) -> Double {
        let x = or(k, v)
        return x.isFinite ? min(max(x, range.lowerBound), range.upperBound) : v
    }
    func fraction(_ k: Key, _ v: Double) -> Double { number(k, v, 0...1) }
}
