import Foundation

// MARK: - Colours and points

/// sRGB colour, 0…1 per channel.
public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var r, g, b: Double
    /// `ink` (InkProfile.swift), packed.
    var packedInk = UInt64.max
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    enum CodingKeys: String, CodingKey { case r, g, b, ink }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        r = try c.decode(Double.self, forKey: .r); g = try c.decode(Double.self, forKey: .g); b = try c.decode(Double.self, forKey: .b)
        if c.contains(.ink) { ink = try? c.decode(Ink.self, forKey: .ink) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(r, forKey: .r); try c.encode(g, forKey: .g); try c.encode(b, forKey: .b)
        if let ink { try c.encode(ink, forKey: .ink) }
    }
    public static let black = RGB(0, 0, 0)
    public static let white = RGB(1, 1, 1)
}

/// A curve point, both axes 0…255 like Photoshop.
public struct CurvePoint: Codable, Equatable, Hashable, Sendable {
    public var x, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct GradientStop: Codable, Equatable, Hashable, Sendable {
    public var location: Double
    public var color: RGB
    public init(_ location: Double, _ color: RGB) { self.location = location; self.color = color }
}

// MARK: - Blend modes

public enum BlendMode: String, Codable, CaseIterable, Sendable {
    // Photoshop's 27 modes in its menu order (Pass Through, for groups, is `GroupContent.passThrough`).
    case normal, dissolve
    case darken, multiply, colorBurn, linearBurn, darkerColor
    case lighten, screen, colorDodge, linearDodge, lighterColor
    case overlay, softLight, hardLight, vividLight, linearLight, pinLight, hardMix
    case difference, exclusion, subtract, divide
    case hue, saturation, color, luminosity

    /// Photoshop's blend menu: the modes in its groups (separators between them).
    public static let menuGroups: [[BlendMode]] = [
        [.normal, .dissolve],
        [.darken, .multiply, .colorBurn, .linearBurn, .darkerColor],
        [.lighten, .screen, .colorDodge, .linearDodge, .lighterColor],
        [.overlay, .softLight, .hardLight, .vividLight, .linearLight, .pinLight, .hardMix],
        [.difference, .exclusion, .subtract, .divide],
        [.hue, .saturation, .color, .luminosity],
    ]

    public var label: String {
        switch self {
        case .normal: "Normal"
        case .dissolve: "Dissolve"
        case .darken: "Darken"
        case .multiply: "Multiply"
        case .colorBurn: "Color Burn"
        case .linearBurn: "Linear Burn"
        case .darkerColor: "Darker Color"
        case .lighten: "Lighten"
        case .screen: "Screen"
        case .colorDodge: "Color Dodge"
        case .linearDodge: "Linear Dodge (Add)"
        case .lighterColor: "Lighter Color"
        case .overlay: "Overlay"
        case .softLight: "Soft Light"
        case .hardLight: "Hard Light"
        case .vividLight: "Vivid Light"
        case .linearLight: "Linear Light"
        case .pinLight: "Pin Light"
        case .hardMix: "Hard Mix"
        case .difference: "Difference"
        case .exclusion: "Exclusion"
        case .subtract: "Subtract"
        case .divide: "Divide"
        case .hue: "Hue"
        case .saturation: "Saturation"
        case .color: "Color"
        case .luminosity: "Luminosity"
        }
    }

    /// A blend name typed by a person or an agent: the raw value or the label, any case, spaces,
    /// hyphens and the "(Add)" ignored ("linear-dodge", "Linear Dodge (Add)", "add" all work).
    public static func parse(_ s: String) -> BlendMode? {
        func norm(_ x: String) -> String {
            x.lowercased().replacingOccurrences(of: "(add)", with: "")
                .filter { $0.isLetter }
        }
        let k = norm(s)
        guard !k.isEmpty else { return nil }
        if k == "add" { return .linearDodge }
        return allCases.first { norm($0.rawValue) == k || norm($0.label) == k }
    }
}

// MARK: - Adjustment parameters

public struct BrightnessContrast: Codable, Equatable, Hashable, Sendable {
    public var brightness: Double = 0   // −150…150
    public var contrast: Double = 0     // −50…100
    /// Use Legacy: Photoshop's old way, which shifts and stretches every level and clips (−100…100 both).
    /// Nil in documents from before it was here.
    public var useLegacy: Bool?
    public var legacy: Bool { get { useLegacy == true } set { useLegacy = newValue ? true : nil } }
    public init() {}
}

public struct LevelsChannel: Codable, Equatable, Hashable, Sendable {
    public var inBlack: Double = 0, inWhite: Double = 255, gamma: Double = 1, outBlack: Double = 0, outWhite: Double = 255
    public init() {}
    public var isIdentity: Bool { self == LevelsChannel() }
}

public struct Levels: Codable, Equatable, Hashable, Sendable {
    public var rgb = LevelsChannel(), red = LevelsChannel(), green = LevelsChannel(), blue = LevelsChannel()
    /// A CMYK document's fourth channel (red, green and blue are then Cyan, Magenta and Yellow).
    public var black: LevelsChannel?
    public init() {}
}

public struct Curves: Codable, Equatable, Hashable, Sendable {
    public static let identity = [CurvePoint(0, 0), CurvePoint(255, 255)]
    public var rgb = Curves.identity, red = Curves.identity, green = Curves.identity, blue = Curves.identity
    /// A CMYK document's fourth channel (red, green and blue are then Cyan, Magenta and Yellow).
    public var black: [CurvePoint]?
    public init() {}
}

public struct ExposureAdjust: Codable, Equatable, Hashable, Sendable {
    public var exposure: Double = 0  // EV −20…20
    public var offset: Double = 0    // −0.5…0.5
    public var gamma: Double = 1     // 0.01…9.99
    public init() {}
}

public struct VibranceAdjust: Codable, Equatable, Hashable, Sendable {
    public var vibrance: Double = 0, saturation: Double = 0  // −100…100
    public init() {}
}

/// Photoshop's colour ranges, in hue order.
public enum ColorRange: Int, Codable, CaseIterable, Sendable {
    case reds, yellows, greens, cyans, blues, magentas
    public var label: String { ["Reds", "Yellows", "Greens", "Cyans", "Blues", "Magentas"][rawValue] }
    /// Centre hue in degrees.
    public var hue: Double { Double(rawValue) * 60 }
    /// Where the range starts to fade in, is in full, stops being in full and has faded out, in degrees.
    public var stops: [Double] { [-45, -15, 15, 45].map { (hue + $0 + 360).truncatingRemainder(dividingBy: 360) } }
}

public struct HSLShift: Codable, Equatable, Hashable, Sendable {
    public var hue: Double = 0, saturation: Double = 0, lightness: Double = 0
    public init() {}
}

public struct HueSaturation: Codable, Equatable, Hashable, Sendable {
    public var master = HSLShift()
    /// One per `ColorRange`, in order.
    public var ranges = Array(repeating: HSLShift(), count: 6)
    public var colorize = false
    /// The ranges' four stops (`ColorRange.stops`), one set per range, when somebody has moved any. Nil: Photoshop's own.
    public var rangeStops: [[Double]]?
    public init() {}

    /// The four stops of a range, in degrees.
    public func stops(_ range: Int) -> [Double] {
        if let s = rangeStops, s.indices.contains(range), s[range].count == 4 { return s[range] }
        return ColorRange(rawValue: range)?.stops ?? [0, 0, 0, 0]
    }

    /// Moves a range's stops; back to nil when every range is where Photoshop has it.
    public mutating func setStops(_ range: Int, _ stops: [Double]) {
        guard ColorRange(rawValue: range) != nil, stops.count == 4 else { return }
        var all = ColorRange.allCases.map { self.stops($0.rawValue) }
        all[range] = stops.map { let d = $0.truncatingRemainder(dividingBy: 360); return d < 0 ? d + 360 : d }
        rangeStops = all == ColorRange.allCases.map(\.stops) ? nil : all
    }

    /// Whether a range has been moved away from Photoshop's own.
    public func isMoved(_ range: Int) -> Bool { stops(range) != ColorRange(rawValue: range)?.stops }

    /// How far a hue (degrees) belongs to a range: 1 between its inner stops, fading evenly to 0 at the outer ones.
    public func weight(of hue: Double, in range: Int) -> Double {
        let s = stops(range)
        func from(_ a: Double, _ b: Double) -> Double { let d = (b - a).truncatingRemainder(dividingBy: 360); return d < 0 ? d + 360 : d }
        let rise = from(s[0], s[1]), hold = rise + from(s[1], s[2]), fall = hold + from(s[2], s[3]), x = from(s[0], hue)
        if x < rise { return x / rise }
        if x <= hold { return 1 }
        return x < fall ? (fall - x) / (fall - hold) : 0
    }
}

public struct ColorBalance: Codable, Equatable, Hashable, Sendable {
    /// cyan–red, magenta–green, yellow–blue, each −100…100.
    public var shadows = [0.0, 0, 0], midtones = [0.0, 0, 0], highlights = [0.0, 0, 0]
    public var preserveLuminosity = true
    public init() {}
}

public struct BlackWhite: Codable, Equatable, Hashable, Sendable {
    /// Weights per `ColorRange` in percent (Photoshop defaults).
    public var weights: [Double] = [40, 60, 40, 60, 20, 80]
    public var tint = false
    public var tintColor = RGB(0.88, 0.76, 0.6)
    public init() {}
}

public struct PhotoFilter: Codable, Equatable, Hashable, Sendable {
    public var color = RGB(0.93, 0.54, 0.1)   // "Warming Filter (85)"
    public var density: Double = 25          // 0…100
    public var preserveLuminosity = true
    public init() {}
}

public struct ChannelMixer: Codable, Equatable, Hashable, Sendable {
    /// Each output row: red, green, blue source %, constant %.
    public var red = [100.0, 0, 0, 0], green = [0.0, 100, 0, 0], blue = [0.0, 0, 100, 0]
    public var monochrome = false
    /// In a CMYK document: C, M, Y and K output, each C, M, Y, K source % and constant % (`inkRows`).
    public var inks: [[Double]]?
    public init() {}
}

/// Selective Color: cyan, magenta, yellow, black (−100…100) per colour range, plus whites/neutrals/blacks.
public struct SelectiveColor: Codable, Equatable, Hashable, Sendable {
    public static let targets = ["Reds", "Yellows", "Greens", "Cyans", "Blues", "Magentas", "Whites", "Neutrals", "Blacks"]
    public var cmyk = Array(repeating: [0.0, 0, 0, 0], count: 9)
    public var absolute = false
    public init() {}
}

public struct GradientMap: Codable, Equatable, Hashable, Sendable {
    public var stops = [GradientStop(0, .black), GradientStop(1, .white)]
    public var reverse = false
    public init() {}
}

/// Develop's Basic sliders, usable as a (masked) layer.
public struct LocalDevelop: Codable, Equatable, Hashable, Sendable {
    public var light = LightParams()
    public init() {}
}

// MARK: - Adjustments

public enum Adjustment: Codable, Equatable, Hashable, Sendable {
    case brightnessContrast(BrightnessContrast)
    case levels(Levels)
    case curves(Curves)
    case exposure(ExposureAdjust)
    case vibrance(VibranceAdjust)
    case hueSaturation(HueSaturation)
    case colorBalance(ColorBalance)
    case blackWhite(BlackWhite)
    case photoFilter(PhotoFilter)
    case channelMixer(ChannelMixer)
    case selectiveColor(SelectiveColor)
    case invert
    case posterize(levels: Double)
    case threshold(level: Double)
    case gradientMap(GradientMap)
    case develop(LocalDevelop)
    case solidColor(RGB)
    /// Clone Stamp / Healing Brush strokes (and filled areas from Remove).
    case retouch(Retouch)
    /// Compose's Color Lookup: a 3D LUT kept in the document's package (ColorLookup.swift).
    case colorLookup(ColorLookup)

    public enum Kind: String, CaseIterable, Sendable {
        case brightnessContrast, levels, curves, exposure, vibrance, hueSaturation, colorBalance, blackWhite
        case photoFilter, channelMixer, selectiveColor, invert, posterize, threshold, gradientMap, develop, solidColor, retouch
        case colorLookup

        /// Kinds a photo's own layers can't have (Photos mode): Color Lookup keeps its LUT in a
        /// document's package.
        public static let documentOnly: Set<Kind> = [.colorLookup]

        public var label: String {
            switch self {
            case .brightnessContrast: "Brightness/Contrast"
            case .levels: "Levels"
            case .curves: "Curves"
            case .exposure: "Exposure"
            case .vibrance: "Vibrance"
            case .hueSaturation: "Hue/Saturation"
            case .colorBalance: "Color Balance"
            case .blackWhite: "Black & White"
            case .photoFilter: "Photo Filter"
            case .channelMixer: "Channel Mixer"
            case .selectiveColor: "Selective Color"
            case .invert: "Invert"
            case .posterize: "Posterize"
            case .threshold: "Threshold"
            case .gradientMap: "Gradient Map"
            case .develop: "Light & Color"
            case .solidColor: "Solid Color"
            case .retouch: "Retouch"
            case .colorLookup: "Color Lookup"
            }
        }

        public var symbol: String {
            switch self {
            case .brightnessContrast: "sun.max"
            case .levels: "chart.bar"
            case .curves: "point.topleft.down.to.point.bottomright.curvepath"
            case .exposure: "plusminus"
            case .vibrance: "triangle.lefthalf.filled"
            case .hueSaturation: "paintpalette"
            case .colorBalance: "scalemass"
            case .blackWhite: "circle.lefthalf.filled"
            case .photoFilter: "camera.filters"
            case .channelMixer: "slider.horizontal.3"
            case .selectiveColor: "eyedropper.halffull"
            case .invert: "circle.righthalf.filled.inverse"
            case .posterize: "square.stack.3d.up"
            case .threshold: "square.split.diagonal"
            case .gradientMap: "rectangle.righthalf.filled"
            case .develop: "camera.aperture"
            case .solidColor: "square.fill"
            case .retouch: "bandage"
            case .colorLookup: "square.grid.3x3"
            }
        }

        /// Menu groups, Photoshop order.
        public static let groups: [[Kind]] = [
            [.develop, .solidColor],
            [.brightnessContrast, .levels, .curves, .exposure],
            [.vibrance, .hueSaturation, .colorBalance, .blackWhite, .photoFilter, .channelMixer, .selectiveColor],
            [.invert, .posterize, .threshold, .gradientMap],
        ]

        /// `groups` for a document (Compose's New Adjustment Layer menu): Color Lookup after
        /// Channel Mixer, as in Photoshop.
        public static let documentGroups: [[Kind]] = groups.map { g in
            g.flatMap { $0 == .channelMixer ? [$0, .colorLookup] : [$0] }
        }

        public var defaultAdjustment: Adjustment {
            switch self {
            case .brightnessContrast: .brightnessContrast(.init())
            case .levels: .levels(.init())
            case .curves: .curves(.init())
            case .exposure: .exposure(.init())
            case .vibrance: .vibrance(.init())
            case .hueSaturation: .hueSaturation(.init())
            case .colorBalance: .colorBalance(.init())
            case .blackWhite: .blackWhite(.init())
            case .photoFilter: .photoFilter(.init())
            case .channelMixer: .channelMixer(.init())
            case .selectiveColor: .selectiveColor(.init())
            case .invert: .invert
            case .posterize: .posterize(levels: 4)
            case .threshold: .threshold(level: 128)
            case .gradientMap: .gradientMap(.init())
            case .develop: .develop(.init())
            case .solidColor: .solidColor(RGB(0.5, 0.5, 0.5))
            case .retouch: .retouch(Retouch())
            case .colorLookup: .colorLookup(ColorLookup())
            }
        }
    }

    public var kind: Kind {
        switch self {
        case .brightnessContrast: .brightnessContrast
        case .levels: .levels
        case .curves: .curves
        case .exposure: .exposure
        case .vibrance: .vibrance
        case .hueSaturation: .hueSaturation
        case .colorBalance: .colorBalance
        case .blackWhite: .blackWhite
        case .photoFilter: .photoFilter
        case .channelMixer: .channelMixer
        case .selectiveColor: .selectiveColor
        case .invert: .invert
        case .posterize: .posterize
        case .threshold: .threshold
        case .gradientMap: .gradientMap
        case .develop: .develop
        case .solidColor: .solidColor
        case .retouch: .retouch
        case .colorLookup: .colorLookup
        }
    }
}

// MARK: - Masks

public enum MaskOp: String, Codable, Sendable {
    /// Paint white: reveal the layer.
    case add
    /// Paint black: hide the layer.
    case subtract
}

/// A brush stroke. Points and size are in normalised image coordinates (x and size as a
/// fraction of width, y as a fraction of height).
public struct BrushStroke: Codable, Equatable, Hashable, Sendable {
    public var points: [CurvePoint]   // reused as a plain 2D point (0…1)
    public var size: Double            // diameter / image width
    public var hardness: Double = 0.5  // 0…1
    public var flow: Double = 1        // 0…1, per-dab alpha
    public var opacity: Double = 1     // 0…1, cap for the whole stroke
    /// The brush it was painted with, when that is more than a plain round tip (BrushModel.swift).
    public var brush: BrushMark?
    /// What the pen did beside pressing, for such a brush.
    public var pen: PenTrack?
    public init(points: [CurvePoint], size: Double, hardness: Double = 0.5, flow: Double = 1, opacity: Double = 1) {
        self.points = points; self.size = size; self.hardness = hardness; self.flow = flow; self.opacity = opacity
    }

    /// A damaged file can put a point at 1e308. The limits are far past any real stroke's: a small
    /// crop of a big picture leaves its strokes hundreds of pictures away, and hundreds wide.
    /// (Drawing skips the dabs that don't reach the picture.)
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decode([CurvePoint].self, forKey: .points).map { CurvePoint($0.x.within(1e7), $0.y.within(1e7)) }
        size = max(try c.decode(Double.self, forKey: .size).within(1e7), 0)
        hardness = try c.decode(Double.self, forKey: .hardness)
        flow = try c.decode(Double.self, forKey: .flow)
        opacity = try c.decode(Double.self, forKey: .opacity)
        brush = try? c.decodeIfPresent(BrushMark.self, forKey: .brush)
        pen = try? c.decodeIfPresent(PenTrack.self, forKey: .pen)
    }
}

public enum MaskShape: Codable, Equatable, Hashable, Sendable {
    case stroke(BrushStroke)
    /// Fully on at (x1,y1), fading to off at (x2,y2). Normalised coordinates.
    case linear(x1: Double, y1: Double, x2: Double, y2: Double)
    /// Ellipse centred at (cx,cy) with radii in normalised units of width/height; `feather` 0…1.
    case radial(cx: Double, cy: Double, rx: Double, ry: Double, feather: Double)
    /// Apple Vision's foreground (subject) mask.
    case subject
    /// Luminance between lo and hi (0…1), softened by `feather` (0…1).
    case luminance(lo: Double, hi: Double, feather: Double)
    /// Colours near `color` (hue/saturation distance), `range` 0…1.
    case colorRange(color: RGB, range: Double)
    /// AI: the sky.
    case sky
    /// AI: everything except the subject.
    case background
    /// AI: people and parts of them.
    case people(PeopleSelection)
    /// AI: the object inside a box (normalised, top-left origin).
    case object(x: Double, y: Double, w: Double, h: Double)
    /// A filled outline (lasso, marquee, path-made selections), normalised 0…1, top-left origin.
    case path(VectorPath)
    /// A frozen grey mask stored in a document package's `masks/` folder (white = reveal).
    case raster(id: String)
}

public struct MaskItem: Codable, Equatable, Hashable, Sendable {
    public var op: MaskOp
    public var shape: MaskShape
    /// Everything but the shape (Lightroom's Invert on one part of a mask). Subtracting what a shape
    /// isn't leaves what's in both: that's Intersect.
    ///
    /// Inverted brush strokes that follow each other are one brush: the inverse of all of them together.
    /// (One by one, a second stroke would only leave where the two cross.)
    public var inverted = false
    /// In a brush of inverted strokes: this one takes away from the brush (⌥, the eraser).
    public var erases = false

    public init(_ op: MaskOp, _ shape: MaskShape, inverted: Bool = false, erases: Bool = false) {
        self.op = op; self.shape = shape; self.inverted = inverted; self.erases = erases
    }

    private enum CodingKeys: String, CodingKey { case op, shape, inverted, erases }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        op = try c.decode(MaskOp.self, forKey: .op)
        shape = try c.decode(MaskShape.self, forKey: .shape)
        inverted = try c.decodeIfPresent(Bool.self, forKey: .inverted) ?? false
        erases = try c.decodeIfPresent(Bool.self, forKey: .erases) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(op, forKey: .op)
        try c.encode(shape, forKey: .shape)
        if inverted { try c.encode(true, forKey: .inverted) }
        if erases { try c.encode(true, forKey: .erases) }
    }

    /// The same part of the mask, drawn differently (moved, turned…).
    public func with(_ shape: MaskShape) -> MaskItem { var i = self; i.shape = shape; return i }

    /// What it does to the inverse of the mask.
    public var flipped: MaskItem { var i = self; i.op = op == .add ? .subtract : .add; return i }

    /// Keeps only what's in the shape too.
    public var intersects: Bool { op == .subtract && inverted }

    /// How it joins the parts before it.
    public var join: SelectionOp {
        get { op == .add ? .add : inverted ? .intersect : .subtract }
        set { op = newValue == .subtract || newValue == .intersect ? .subtract : .add; inverted = newValue == .intersect; erases = false }
    }

    var isStroke: Bool { if case .stroke = shape { return true }; return false }

    /// Whether this and the item before it are strokes of one inverted brush.
    func continuesBrush(of before: MaskItem) -> Bool {
        inverted && before.inverted && op == before.op && isStroke && before.isStroke
    }
}

public struct Mask: Codable, Equatable, Hashable, Sendable {
    /// Starting value before any item: 1 = reveal all (Photoshop's white mask), 0 = hide all.
    public var base: Double = 1
    public var items: [MaskItem] = []
    public var invert = false
    /// 0…1: how strongly the mask applies (Photoshop's mask density).
    public var density: Double = 1
    public init() {}
    public init(base: Double, items: [MaskItem] = []) { self.base = base; self.items = items }
    /// Parts in order: from nothing when one adds (Photoshop's Reveal Selection), from everything when
    /// they only take away, or when the first is what the mask is kept within.
    public init(_ items: [MaskItem]) {
        self.init(base: items.first?.intersects != true && items.contains { $0.op == .add } ? 0 : 1, items: items)
    }
    /// A mask that changes nothing.
    public var isTrivial: Bool { items.isEmpty && !invert && base >= 1 }

    /// The same mask with its Invert switch off: base and ops flipped instead (exact, as
    /// reveal and hide are each other's opposite: 1 − (m + a − ma) = (1 − m)(1 − a)).
    public var withoutInvert: Mask {
        guard invert else { return self }
        var m = self
        m.invert = false
        m.base = 1 - base
        m.items = items.map(\.flipped)
        return m
    }

    /// Paints on the mask as it shows: `.add` paints white (reveals), `.subtract` black (hides),
    /// after an Invert too.
    public mutating func paint(_ op: MaskOp, _ shape: MaskShape) {
        if invert { self = withoutInvert }
        items.append(MaskItem(op, shape))
    }

    /// Lightroom's Add, Subtract and Intersect Mask With (or a new mask of the shape alone), on the mask
    /// as it shows.
    public mutating func combine(_ join: SelectionOp, _ shape: MaskShape) {
        switch join {
        case .replace: self = Mask(base: 0, items: [MaskItem(.add, shape)])
        case .add: paint(.add, shape)
        case .subtract: paint(.subtract, shape)
        case .intersect:
            if invert { self = withoutInvert }
            items.append(MaskItem(.subtract, shape, inverted: true))
        }
    }

    /// A stroke of the brush the mask is being intersected with. The strokes of one brush belong
    /// together; `erase` takes away from what the brush has painted so far.
    public mutating func intersectBrush(_ stroke: BrushStroke, erase: Bool) {
        if invert { self = withoutInvert }
        guard let last = items.last, last.intersects, last.isStroke else {
            // nothing painted yet: there's only the mask itself to erase from
            if erase { paint(.subtract, .stroke(stroke)) } else { combine(.intersect, .stroke(stroke)) }
            return
        }
        items.append(MaskItem(.subtract, .stroke(stroke), inverted: true, erases: erase))
    }

    /// A range (luminance, colour) or a found area added to the mask as it shows. A mask that hides
    /// nothing yet starts from nothing: the range is then all it shows.
    public mutating func addRange(_ shape: MaskShape) {
        if items.isEmpty, (invert ? 1 - base : base) >= 1 { base = 0; invert = false }
        paint(.add, shape)
    }
}

// MARK: - Layers

public struct Layer: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var visible = true
    public var opacity: Double = 1
    public var blend: BlendMode = .normal
    public var adjustment: Adjustment
    public var mask: Mask?

    public init(_ adjustment: Adjustment, name: String? = nil) {
        self.adjustment = adjustment
        self.name = name ?? adjustment.kind.label
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        adjustment = try c.decode(Adjustment.self, forKey: .adjustment)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? adjustment.kind.label
        visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? true
        opacity = (try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? 1
        blend = (try? c.decodeIfPresent(BlendMode.self, forKey: .blend)) ?? .normal
        mask = try? c.decodeIfPresent(Mask.self, forKey: .mask)
    }
}

/// Decodes an array, skipping elements that don't decode (e.g. a layer type from a newer version).
struct LossyArray<T: Decodable>: Decodable {
    var values: [T] = []
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        while !c.isAtEnd {
            if let v = try? c.decode(T.self) { values.append(v) } else {
                _ = try? c.decode(Skip.self)
                (decoder.userInfo[DecodeLosses.key] as? DecodeLosses)?.n += 1       // told, so the file is kept before it's replaced
            }
        }
    }
}

// MARK: - Turning with the photo

/// Normalised point/size maths for a 90° turn of a W×H photo.
struct QuarterTurn {
    let clockwise: Bool
    let W: Double, H: Double
    func point(_ x: Double, _ y: Double) -> (Double, Double) { clockwise ? (1 - y, x) : (y, 1 - x) }
    /// A width fraction of the old photo as a width fraction of the turned one.
    func width(_ w: Double) -> Double { w * W / H }
    /// An offset (dx widths, dy heights) after the turn.
    func offset(_ dx: Double, _ dy: Double) -> (Double, Double) { clockwise ? (-dy, dx) : (dy, -dx) }
}

extension BrushStroke {
    func turned(_ q: QuarterTurn) -> BrushStroke {
        var s = self
        s.points = points.map { let p = q.point($0.x, $0.y); return CurvePoint(p.0, p.1) }
        s.size = q.width(size)
        return s
    }
}

extension MaskShape {
    func turned(_ q: QuarterTurn) -> MaskShape {
        switch self {
        case .stroke(let s): return .stroke(s.turned(q))
        case .linear(let x1, let y1, let x2, let y2):
            let a = q.point(x1, y1), b = q.point(x2, y2)
            return .linear(x1: a.0, y1: a.1, x2: b.0, y2: b.1)
        case .radial(let cx, let cy, let rx, let ry, let f):
            let c = q.point(cx, cy)
            return .radial(cx: c.0, cy: c.1, rx: ry, ry: rx, feather: f)   // radii are per-axis fractions
        case .object(let x, let y, let w, let h):
            let a = q.point(x, y), b = q.point(x + w, y + h)
            return .object(x: min(a.0, b.0), y: min(a.1, b.1), w: abs(b.0 - a.0), h: abs(b.1 - a.1))
        case .path(let v):
            return .path(VectorPath(subpaths: v.subpaths.map { sp in
                var sp = sp
                sp.nodes = sp.nodes.map { n in
                    var n = n
                    func t(_ p: CGPoint) -> CGPoint { let r = q.point(Double(p.x), Double(p.y)); return CGPoint(x: r.0, y: r.1) }
                    n.anchor = t(n.anchor); n.inHandle = t(n.inHandle); n.outHandle = t(n.outHandle)
                    return n
                }
                return sp
            }, evenOdd: v.evenOdd))
        default: return self                                            // subject, luminance, colour, AI, rasters: follow the pixels
        }
    }
}

extension Layer {
    /// The layer as it should be after the photo turns 90°.
    func turned(_ q: QuarterTurn) -> Layer {
        var l = self
        if var m = mask { m.items = m.items.map { $0.with($0.shape.turned(q)) }; l.mask = m }
        if case .retouch(var r) = adjustment {
            r.strokes = r.strokes.map { s in
                var t = s; t.stroke = s.stroke.turned(q)
                let o = q.offset(s.dx, s.dy); t.dx = o.0; t.dy = o.1
                return t
            }
            r.fills = r.fills.map { f in
                var g = f
                let a = q.point(f.x, f.y), b = q.point(f.x + f.w, f.y + f.h)
                g.x = min(a.0, b.0); g.y = min(a.1, b.1); g.w = abs(b.0 - a.0); g.h = abs(b.1 - a.1)
                g.turns = ((f.turns + (q.clockwise ? 1 : 3)) % 4)
                return g
            }
            l.adjustment = .retouch(r)
        }
        return l
    }
}
