import Foundation

// Smart Filters (Photoshop's non-destructive filters on a layer).
//
// A layer with pixels (image, paint, text, shape) keeps a list of filters, applied in order
// (first = bottom row of the panel's list) to its content after it is rendered and placed on the
// canvas and before its masks and styles. Each filter has its own eye and its own blending
// options (mode + opacity, like Edit ▸ Fade). One filter mask per layer limits where the whole
// stack shows. Adjustment, fill and group layers take no filters, as in Photoshop (until a group
// is converted to a smart object).
//
// Values are kept by key (see `SmartFilterKind.params`), so files stay readable and new keys
// decode leniently. Radii and distances are px at 100% and scale with the render scale.

public enum SmartFilterKind: String, Codable, CaseIterable, Sendable {
    // Blur
    case gaussianBlur, boxBlur, motionBlur, radialBlur, surfaceBlur, lensBlur
    // Sharpen
    case unsharpMask, smartSharpen
    // Noise
    case addNoise, median, reduceNoise, dustAndScratches
    // Other
    case highPass, minimum, maximum, offset
    // Stylize
    case emboss, findEdges
    // Distort
    case pinch, twirl, spherize, ripple, wave
    // Pixelate
    case mosaic, colorHalftone
    // The rest of the menu (SmartFilterMore.swift). Blur ▸ Blur and Sharpen ▸ Sharpen are `…Once`
    case average, blurOnce, blurMore, sharpenOnce, sharpenEdges, sharpenMore, despeckle
    case polarCoordinates, zigZag
    case crystallize, facet, fragment, mezzotint, pointillize
    case clouds, differenceClouds, fibers, lensFlare
    case diffuse, oilPaint, solarize, tiles, traceContour, wind
    // The ones with a table, a picture or a curve of their own (SmartFilterShapes.swift)
    case custom, displace, shear, extrude
    // Filter ▸ Liquify (its own workspace; the mesh is in `SmartFilter.liquify`)
    case liquify
    // Edit ▸ Puppet Warp on a smart object (track 3; the pins are in `SmartFilter.puppet`)
    case puppetWarp
    // Edit ▸ Perspective Warp on a smart object (the planes are in `SmartFilter.perspectiveWarp`; PerspectiveWarp.swift)
    case perspectiveWarp
    // Filter ▸ Lens Correction (Custom tab in `values`, Auto Correction's profile in `SmartFilter.lensProfile`)
    case lensCorrection
    // Image ▸ Adjustments ▸ Shadows/Highlights (ShadowsHighlights.swift)
    case shadowsHighlights
    // Filter ▸ Blur Gallery (the pins are in `SmartFilter.blurGallery`; BlurGallery.swift)
    case blurGallery
    // Filter ▸ Adaptive Wide Angle (its own window; the constraints are in `SmartFilter.wideAngle`, WideAngle.swift)
    case adaptiveWideAngle
    // Filter ▸ <a plug-in's name> (which one, and its settings, are in `SmartFilter.plugIn`; Plugins/)
    case plugIn
    // Filter ▸ Neural Filters… (its filters and their result are in `SmartFilter.neural`; Neural/)
    case neural

    public var label: String {
        switch self {
        case .gaussianBlur: "Gaussian Blur"
        case .boxBlur: "Box Blur"
        case .motionBlur: "Motion Blur"
        case .radialBlur: "Radial Blur"
        case .surfaceBlur: "Surface Blur"
        case .lensBlur: "Lens Blur"
        case .unsharpMask: "Unsharp Mask"
        case .smartSharpen: "Smart Sharpen"
        case .addNoise: "Add Noise"
        case .median: "Median"
        case .reduceNoise: "Reduce Noise"
        case .dustAndScratches: "Dust & Scratches"
        case .highPass: "High Pass"
        case .minimum: "Minimum"
        case .maximum: "Maximum"
        case .offset: "Offset"
        case .emboss: "Emboss"
        case .findEdges: "Find Edges"
        case .pinch: "Pinch"
        case .twirl: "Twirl"
        case .spherize: "Spherize"
        case .ripple: "Ripple"
        case .wave: "Wave"
        case .mosaic: "Mosaic"
        case .colorHalftone: "Color Halftone"
        case .average: "Average"
        case .blurOnce: "Blur"
        case .blurMore: "Blur More"
        case .sharpenOnce: "Sharpen"
        case .sharpenEdges: "Sharpen Edges"
        case .sharpenMore: "Sharpen More"
        case .despeckle: "Despeckle"
        case .polarCoordinates: "Polar Coordinates"
        case .zigZag: "ZigZag"
        case .crystallize: "Crystallize"
        case .facet: "Facet"
        case .fragment: "Fragment"
        case .mezzotint: "Mezzotint"
        case .pointillize: "Pointillize"
        case .clouds: "Clouds"
        case .differenceClouds: "Difference Clouds"
        case .fibers: "Fibers"
        case .lensFlare: "Lens Flare"
        case .diffuse: "Diffuse"
        case .oilPaint: "Oil Paint"
        case .solarize: "Solarize"
        case .tiles: "Tiles"
        case .traceContour: "Trace Contour"
        case .wind: "Wind"
        case .custom: "Custom"
        case .displace: "Displace"
        case .shear: "Shear"
        case .extrude: "Extrude"
        case .liquify: "Liquify"
        case .puppetWarp: "Puppet Warp"
        case .perspectiveWarp: "Perspective Warp"
        case .lensCorrection: "Lens Correction"
        case .shadowsHighlights: "Shadows/Highlights"
        case .blurGallery: "Blur Gallery"
        case .adaptiveWideAngle: "Adaptive Wide Angle"
        case .plugIn: "Plug-in"
        case .neural: "Neural Filters"
        }
    }

    /// The Filter menu's submenu.
    public var menu: String {
        switch self {
        case .gaussianBlur, .boxBlur, .motionBlur, .radialBlur, .surfaceBlur, .lensBlur, .average, .blurOnce, .blurMore: "Blur"
        case .unsharpMask, .smartSharpen, .sharpenOnce, .sharpenEdges, .sharpenMore: "Sharpen"
        case .addNoise, .median, .reduceNoise, .dustAndScratches, .despeckle: "Noise"
        case .clouds, .differenceClouds, .fibers, .lensFlare: "Render"
        case .highPass, .minimum, .maximum, .offset, .custom: "Other"
        case .emboss, .findEdges, .diffuse, .oilPaint, .solarize, .tiles, .traceContour, .wind, .extrude: "Stylize"
        case .pinch, .twirl, .spherize, .ripple, .wave, .polarCoordinates, .zigZag, .displace, .shear: "Distort"
        case .mosaic, .colorHalftone, .crystallize, .facet, .fragment, .mezzotint, .pointillize: "Pixelate"
        case .liquify: "Liquify"
        case .puppetWarp: "Puppet Warp"
        case .perspectiveWarp: "Perspective Warp"
        case .lensCorrection: "Lens Correction"
        case .shadowsHighlights: "Adjustments"
        case .blurGallery: "Blur Gallery"
        case .adaptiveWideAngle: "Adaptive Wide Angle"
        case .plugIn: "Plug-ins"
        case .neural: "Neural Filters"
        }
    }

    /// Submenus in the Filter menu's order (Photoshop's), each with its kinds in menu order.
    public static let menus: [(String, [SmartFilterKind])] = [
        ("Blur", [.average, .blurOnce, .blurMore, .boxBlur, .gaussianBlur, .lensBlur, .motionBlur, .radialBlur, .surfaceBlur]),
        ("Distort", [.displace, .pinch, .polarCoordinates, .ripple, .shear, .spherize, .twirl, .wave, .zigZag]),
        ("Noise", [.addNoise, .despeckle, .dustAndScratches, .median, .reduceNoise]),
        ("Pixelate", [.colorHalftone, .crystallize, .facet, .fragment, .mezzotint, .mosaic, .pointillize]),
        ("Render", [.clouds, .differenceClouds, .fibers, .lensFlare]),
        ("Sharpen", [.sharpenOnce, .sharpenEdges, .sharpenMore, .smartSharpen, .unsharpMask]),
        ("Stylize", [.diffuse, .emboss, .extrude, .findEdges, .oilPaint, .solarize, .tiles, .traceContour, .wind]),
        ("Other", [.custom, .highPass, .maximum, .minimum, .offset]),
    ]

    /// The command-line name (gaussian-blur, unsharp-mask…).
    public var cliName: String {
        rawValue.reduce(into: "") { s, c in
            if c.isUppercase { s += "-" + c.lowercased() } else { s.append(c) }
        }.replacingOccurrences(of: "-and-", with: "-")
    }

    /// By CLI name, raw value, label or a short alias ("gaussian", "unsharp", "usm", "noise").
    public static func named(_ s: String) -> SmartFilterKind? {
        let k = s.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "&", with: "").replacingOccurrences(of: "--", with: "-")
        let aliases: [String: SmartFilterKind] = [
            "gaussian": .gaussianBlur, "blur": .gaussianBlur, "box": .boxBlur, "motion": .motionBlur, "radial": .radialBlur,
            "surface": .surfaceBlur, "lens": .lensBlur, "unsharp": .unsharpMask, "usm": .unsharpMask, "sharpen": .smartSharpen,
            "smart": .smartSharpen, "noise": .addNoise, "dust": .dustAndScratches, "dust-scratches": .dustAndScratches,
            "high-pass": .highPass, "highpass": .highPass, "min": .minimum, "max": .maximum, "edges": .findEdges,
            "halftone": .colorHalftone, "pixelate": .mosaic, "denoise": .reduceNoise,
            "field-blur": .blurGallery, "iris-blur": .blurGallery, "tilt-shift": .blurGallery, "tilt-shift-blur": .blurGallery,
            "spin-blur": .blurGallery, "path-blur": .blurGallery,
            "flare": .lensFlare, "oil": .oilPaint, "polar": .polarCoordinates, "zigzag": .zigZag,
            "wide-angle": .adaptiveWideAngle, "shadows/highlights": .shadowsHighlights, "shadow-highlight": .shadowsHighlights,
        ]
        if let a = aliases[k] { return a }
        return allCases.first {
            $0.cliName == k || $0.rawValue.lowercased() == k.replacingOccurrences(of: "-", with: "")
                || $0.label.lowercased().replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: " ", with: "-") == k
        }
    }

    /// Whether choosing it opens a dialog (Find Edges applies at once, as in Photoshop; Liquify
    /// opens its workspace).
    public var hasDialog: Bool { !params.isEmpty || self == .liquify || self == .puppetWarp || self == .perspectiveWarp }

    /// The settings, in the dialog's order, with Photoshop's defaults.
    public var params: [SmartFilterParam] {
        typealias P = SmartFilterParam
        switch self {
        case .gaussianBlur:
            return [P("radius", "Radius", 0.1, 1000, 1, unit: "Pixels", decimals: 1, px: true)]
        case .boxBlur:
            return [P("radius", "Radius", 1, 2000, 10, unit: "Pixels", px: true)]
        case .motionBlur:
            return [P("angle", "Angle", -360, 360, 0, unit: "°"),
                    P("distance", "Distance", 1, 2000, 10, unit: "Pixels", px: true)]
        case .radialBlur:
            return [P("amount", "Amount", 1, 100, 10),
                    P("method", "Blur Method", 0, 1, 0, choices: ["Spin", "Zoom"]),
                    P("centerx", "Center X", 0, 100, 50, unit: "%"),
                    P("centery", "Center Y", 0, 100, 50, unit: "%")]
        case .surfaceBlur:
            return [P("radius", "Radius", 1, 100, 5, unit: "Pixels", px: true),
                    P("threshold", "Threshold", 2, 255, 15, unit: "levels")]
        case .lensBlur:
            return [P("radius", "Radius", 0, 100, 15, unit: "Pixels", px: true),
                    P("brightness", "Specular Brightness", 0, 100, 0),
                    P("threshold", "Specular Threshold", 0, 255, 255, unit: "levels")]
        case .unsharpMask:
            return [P("amount", "Amount", 1, 500, 50, unit: "%"),
                    P("radius", "Radius", 0.1, 1000, 1, unit: "Pixels", decimals: 1, px: true),
                    P("threshold", "Threshold", 0, 255, 0, unit: "levels")]
        case .smartSharpen:
            return [P("amount", "Amount", 1, 500, 200, unit: "%"),
                    P("radius", "Radius", 0.1, 64, 1, unit: "Pixels", decimals: 1, px: true),
                    P("noise", "Reduce Noise", 0, 100, 10, unit: "%")]
        case .addNoise:
            return [P("amount", "Amount", 0.1, 400, 12.5, unit: "%", decimals: 1),
                    P("distribution", "Distribution", 0, 1, 0, choices: ["Uniform", "Gaussian"]),
                    P("mono", "Monochromatic", 0, 1, 0, toggle: true)]
        case .median:
            return [P("radius", "Radius", 1, 500, 1, unit: "Pixels", px: true)]
        case .reduceNoise:
            return [P("strength", "Strength", 0, 10, 6),
                    P("details", "Preserve Details", 0, 100, 60, unit: "%"),
                    P("color", "Reduce Color Noise", 0, 100, 45, unit: "%"),
                    P("sharpen", "Sharpen Details", 0, 100, 25, unit: "%")]
        case .dustAndScratches:
            return [P("radius", "Radius", 1, 500, 1, unit: "Pixels", px: true),
                    P("threshold", "Threshold", 0, 255, 0, unit: "levels")]
        case .highPass:
            return [P("radius", "Radius", 0.1, 1000, 10, unit: "Pixels", decimals: 1, px: true)]
        case .minimum, .maximum:
            return [P("radius", "Radius", 1, 500, 1, unit: "Pixels", px: true),
                    P("preserve", "Preserve", 0, 1, 0, choices: ["Squareness", "Roundness"])]
        case .offset:
            return [P("horizontal", "Horizontal", -30000, 30000, 0, unit: "pixels right", px: true),
                    P("vertical", "Vertical", -30000, 30000, 0, unit: "pixels down", px: true),
                    P("undefined", "Undefined Areas", 0, 2, 2, choices: ["Set to Transparent", "Repeat Edge Pixels", "Wrap Around"])]
        case .emboss:
            return [P("angle", "Angle", -360, 360, 135, unit: "°"),
                    P("height", "Height", 1, 100, 3, unit: "Pixels", px: true),
                    P("amount", "Amount", 1, 500, 100, unit: "%")]
        case .findEdges, .liquify, .puppetWarp, .perspectiveWarp, .plugIn, .neural:
            return []
        case .shadowsHighlights:
            return ShadowsHighlights.params
        case .adaptiveWideAngle:
            return [P("correction", "Correction", 0, 3, 1, choices: WideAngle.Correction.allCases.map(\.label)),
                    P("scale", "Scale", 50, 150, 100, unit: "%"),
                    P("focal", "Focal Length", 1, 1200, 16, unit: "mm", decimals: 2),
                    P("crop", "Crop Factor", 0.1, 10, 1, decimals: 2)]
        case .blurGallery:
            // the Effects panel's Bokeh tab
            return [P("bokeh", "Light Bokeh", 0, 100, 0, unit: "%", section: "Bokeh"),
                    P("bokehcolor", "Bokeh Color", 0, 100, 0, unit: "%", section: "Bokeh"),
                    P("lightlow", "Light Range From", 0, 255, 191, section: "Bokeh"),
                    P("lighthigh", "Light Range To", 0, 255, 255, section: "Bokeh"),
                    // Path Blur's own, and the Motion Effects tab (Spin Blur and Path Blur)
                    P("flash", "Path Blur", 0, 1, 0, choices: ["Basic Blur", "Rear Sync Flash"], section: "Path Blur"),
                    P("speed", "Speed", 0, 500, 50, unit: "%", section: "Path Blur"),
                    P("taper", "Taper", 0, 100, 0, unit: "%", section: "Path Blur"),
                    P("centered", "Centered Blur", 0, 1, 1, toggle: true, section: "Path Blur"),
                    P("strobe", "Strobe Strength", 0, 100, 0, unit: "%", section: "Motion Effects"),
                    P("flashes", "Strobe Flashes", 1, 100, 1, section: "Motion Effects"),
                    P("flashduration", "Strobe Flash Duration", 0, 360, 0, unit: "°", section: "Motion Effects")]
        case .lensCorrection:
            // Photoshop's Custom tab, in its order; Edge is the Auto Correction tab's
            return [P("distortion", "Remove Distortion", -100, 100, 0, decimals: 2, section: "Geometric Distortion"),
                    P("redcyan", "Fix Red/Cyan Fringe", -100, 100, 0, section: "Chromatic Aberration"),
                    P("greenmagenta", "Fix Green/Magenta Fringe", -100, 100, 0, section: "Chromatic Aberration"),
                    P("blueyellow", "Fix Blue/Yellow Fringe", -100, 100, 0, section: "Chromatic Aberration"),
                    P("vignette", "Amount", -100, 100, 0, section: "Vignette"),
                    P("midpoint", "Midpoint", 0, 100, 50, section: "Vignette"),
                    P("vertical", "Vertical Perspective", -100, 100, 0, section: "Transform"),
                    P("horizontal", "Horizontal Perspective", -100, 100, 0, section: "Transform"),
                    P("angle", "Angle", 0, 360, 0, unit: "°", decimals: 2, section: "Transform"),
                    P("scale", "Scale", 50, 150, 100, unit: "%", section: "Transform"),
                    P("edge", "Edge", 0, 3, 1, choices: ["Edge Extension", "Transparency", "Black Color", "White Color"], section: "Edge")]
        case .pinch:
            return [P("amount", "Amount", -100, 100, 50, unit: "%")]
        case .twirl:
            return [P("angle", "Angle", -999, 999, 50, unit: "°")]
        case .spherize:
            return [P("amount", "Amount", -100, 100, 100, unit: "%")]
        case .ripple:
            return [P("amount", "Amount", -999, 999, 100, unit: "%"),
                    P("size", "Size", 0, 2, 1, choices: ["Small", "Medium", "Large"])]
        case .wave:
            return [P("wavelength", "Wavelength", 1, 999, 120, unit: "Pixels", px: true),
                    P("amplitude", "Amplitude", 1, 999, 35, unit: "Pixels", px: true),
                    P("type", "Type", 0, 2, 0, choices: ["Sine", "Triangle", "Square"])]
        case .mosaic:
            return [P("cell", "Cell Size", 2, 200, 8, unit: "square", px: true)]
        case .colorHalftone:
            return [P("radius", "Max. Radius", 4, 127, 8, unit: "Pixels", px: true),
                    P("angle", "Screen Angle", -360, 360, 45, unit: "°")]
        default:
            return moreParams
        }
    }

    public func param(_ key: String) -> SmartFilterParam? { params.first { $0.key == key } }

    /// Photoshop's defaults.
    public var defaults: [String: Double] { Dictionary(uniqueKeysWithValues: params.map { ($0.key, $0.defaultValue) }) }
}

/// One setting of a filter: a number in a range, a choice (stored as its index) or a switch (0/1).
public struct SmartFilterParam: Sendable, Equatable {
    public let key: String
    public let label: String
    public let min: Double
    public let max: Double
    public let defaultValue: Double
    public let unit: String
    public let decimals: Int
    public let choices: [String]
    public let isToggle: Bool
    /// A size in px at 100% (scales with the render scale).
    public let isPixels: Bool
    /// The dialog's group heading ("" for none).
    public let section: String

    public init(_ key: String, _ label: String, _ min: Double, _ max: Double, _ def: Double, unit: String = "",
                decimals: Int = 0, choices: [String] = [], toggle: Bool = false, px: Bool = false, section: String = "") {
        self.key = key; self.label = label; self.min = min; self.max = max; self.defaultValue = def
        self.unit = unit; self.decimals = decimals; self.choices = choices; self.isToggle = toggle; self.isPixels = px
        self.section = section
    }

    public func clamp(_ v: Double) -> Double {
        guard v.isFinite else { return defaultValue }
        let c = Swift.min(Swift.max(v, min), max)
        return choices.isEmpty && !isToggle ? c : c.rounded()
    }

    /// The value as the CLI and the list show it ("4.0", "Gaussian", "on").
    public func format(_ v: Double) -> String {
        if isToggle { return v >= 0.5 ? "on" : "off" }
        if !choices.isEmpty { return choices[Int(clamp(v))] }
        return decimals > 0 ? String(format: "%.\(decimals)f", v) : (v == v.rounded() ? String(Int(v)) : String(format: "%.2f", v))
    }
}

public struct SmartFilter: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var kind: SmartFilterKind
    /// The eye on its row.
    public var enabled = true
    /// Settings by key (missing keys use the kind's default).
    public var values: [String: Double] = [:]
    /// Blending options (double-click the row's icon): how the result mixes with what the filter
    /// received, as Photoshop's per-filter Mode and Opacity.
    public var blend: BlendMode = .normal
    public var opacity: Double = 1
    /// Liquify's mesh (nil for other kinds, and for a Liquify that moved nothing yet).
    public var liquify: LiquifyMesh?
    /// Puppet Warp's mesh settings and pins (nil for other kinds). See PuppetWarp.swift.
    public var puppet: PuppetWarp?
    /// Perspective Warp's planes and pins (nil for other kinds). See PerspectiveWarp.swift.
    public var perspectiveWarp: PerspectiveWarp?
    /// Lens Correction's lens profile (Auto Correction tab): its identity and resolved
    /// coefficients (nil for other kinds and for no profile). See LensProfileCorrection.swift.
    public var lensProfile: LensProfileCorrection?
    /// The Blur Gallery's pins (nil for other kinds). See BlurGallery.swift.
    public var blurGallery: BlurGallery?
    /// Adaptive Wide Angle's constraints (nil for other kinds). See WideAngle.swift.
    public var wideAngle: WideAngle?
    /// Displace's map and Shear's curve (nil for other kinds). See SmartFilterShapes.swift.
    public var displaceMap: DisplaceMap?
    public var shear: ShearCurve?
    /// The colour channels it was run on; nil = all. See ColorChannels.swift.
    public var channels: ColorChannels?
    /// The plug-in it runs (nil for Photon's own filters). See Plugins/PlugInLibrary.swift.
    public var plugIn: PlugInUse?
    /// Neural Filters' settings and what they made (nil for other kinds). See Neural/NeuralOutput.swift.
    public var neural: NeuralUse?
    /// Which way of working the filter was made with. Box Blur, Motion Blur and Mosaic measured
    /// their settings wrongly in version 1 (see ExactBlurs.swift); one saved then says nothing, and
    /// keeps looking as it did until it's updated.
    public var version = Self.currentVersion
    public static let currentVersion = 2

    /// It keeps the look it was saved with, which today's filter at the same settings doesn't have.
    public var hasOldLook: Bool { version < 2 && [.boxBlur, .motionBlur, .mosaic].contains(kind) }

    public init(_ kind: SmartFilterKind, _ values: [String: Double] = [:]) {
        self.kind = kind
        self.values = kind.defaults.merging(values) { $1 }
        for p in kind.params { self.values[p.key] = p.clamp(self.values[p.key] ?? p.defaultValue) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        kind = try c.decode(SmartFilterKind.self, forKey: .kind)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        values = (try? c.decodeIfPresent([String: Double].self, forKey: .values)) ?? [:]
        blend = (try? c.decodeIfPresent(BlendMode.self, forKey: .blend)) ?? .normal
        opacity = min(max((try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? 1, 0), 1)
        liquify = kind == .liquify ? (try? c.decodeIfPresent(LiquifyMesh.self, forKey: .liquify)) ?? nil : nil
        puppet = kind == .puppetWarp ? (try? c.decodeIfPresent(PuppetWarp.self, forKey: .puppet)) ?? nil : nil
        perspectiveWarp = kind == .perspectiveWarp ? (try? c.decodeIfPresent(PerspectiveWarp.self, forKey: .perspectiveWarp)) ?? nil : nil
        blurGallery = kind == .blurGallery ? (try? c.decodeIfPresent(BlurGallery.self, forKey: .blurGallery)) ?? nil : nil
        wideAngle = kind == .adaptiveWideAngle ? (try? c.decodeIfPresent(WideAngle.self, forKey: .wideAngle)) ?? nil : nil
        displaceMap = kind == .displace ? ((try? c.decodeIfPresent(DisplaceMap.self, forKey: .displaceMap)) ?? nil).flatMap { DisplaceMap.validAsset($0.assetID) ? $0 : nil } : nil
        shear = kind == .shear ? (try? c.decodeIfPresent(ShearCurve.self, forKey: .shear)) ?? nil : nil
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        channels = try? c.decodeIfPresent(ColorChannels.self, forKey: .channels)
        plugIn = kind == .plugIn ? (try? c.decodeIfPresent(PlugInUse.self, forKey: .plugIn)) ?? nil : nil
        neural = kind == .neural ? (try? c.decodeIfPresent(NeuralUse.self, forKey: .neural)) ?? nil : nil
        lensProfile = kind == .lensCorrection ? (try? c.decodeIfPresent(LensProfileCorrection.self, forKey: .lensProfile)) ?? nil : nil
    }

    /// A setting (the kind's default when absent), clamped to its range.
    public func value(_ key: String) -> Double {
        guard let p = param(key) else { return values[key] ?? 0 }
        return p.clamp(values[key] ?? p.defaultValue)
    }

    public subscript(_ key: String) -> Double {
        get { value(key) }
        set { values[key] = param(key)?.clamp(newValue) ?? newValue }
    }

    /// "Radius: 4.0 Pixels" style summary for lists and the CLI.
    public var summary: String {
        if kind == .liquify { return liquify?.summary ?? "no distortion" }
        if kind == .puppetWarp { return puppet?.summary ?? "no pins" }
        if kind == .perspectiveWarp { return perspectiveWarp?.summary ?? "no planes" }
        if kind == .neural { return neural?.summary ?? "no filters" }
        let s = params.map { "\($0.label): \($0.format(value($0.key)))" }.joined(separator: ", ")
        if kind == .blurGallery { return (blurGallery?.summary ?? "no pins") + ", " + s }
        if kind == .adaptiveWideAngle { return (wideAngle ?? WideAngle()).summary + ", " + s }
        if let p = lensProfile { return "Profile: \(p.displayName), " + s }
        if let e = extraSummary { return e + ", " + s }
        return s
    }
}

extension DocLayer {
    /// Photoshop takes smart filters on layers with pixels: image, paint, text and shape layers
    /// (adjustment, fill and group layers have the Filter menu disabled). A new document's
    /// Background is pixels too, though it is kept as its colour; made a layer, it keeps its filters.
    public var canHaveSmartFilters: Bool {
        switch content {
        case .image, .paint, .text, .shape: true
        case .fill(let f): !f.kind.isGradient && !f.kind.isPattern && (isBackground || !filters.isEmpty)
        default: false
        }
    }

    /// Filters that render (eye on), on a layer that takes them.
    public var hasActiveSmartFilters: Bool { canHaveSmartFilters && filters.contains { $0.enabled } }
}

// MARK: - key=value (CLI, MCP, harness)

public enum SmartFilterParams {
    public struct BadValue: Error, CustomStringConvertible {
        public let description: String
        public init(_ s: String) { description = s }
    }

    public static var kindsHelp: String { SmartFilterKind.allCases.map(\.cliName).joined(separator: ", ") }

    /// "radius=4,amount=50%", "radius=4 amount=50%" or ["radius=4", "amount=50"] → pairs.
    public static func pairs(_ words: [String]) throws -> [(String, String)] {
        try words.flatMap { $0.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init) }.map { w in
            guard let eq = w.firstIndex(of: "=") else { throw BadValue("“\(w)”: expected key=value") }
            return (String(w[..<eq]).trimmingCharacters(in: .whitespaces).lowercased(),
                    String(w[w.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
        }
    }

    /// Applies pairs to a filter: its own keys (by key or label), plus enabled, blend, opacity.
    public static func apply(_ pairs: [(String, String)], to filter: SmartFilter) throws -> SmartFilter {
        var f = filter
        for (k, v) in pairs {
            let key = k.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
            switch key {
            case "enabled", "visible", "on":
                f.enabled = try bool(v)
                continue
            case "blend", "mode":
                if key == "mode", f.param("mode") != nil { break }     // Diffuse's and Extrude's own; blend= is the blend mode
                guard let m = BlendMode.parse(v)
                else { throw BadValue("“\(v)”: blend is one of \(BlendMode.allCases.map(\.rawValue).joined(separator: ", "))") }
                f.blend = m
                continue
            case "exact" where f.kind != .plugIn:                                     // off: the look of a filter saved before the sizes were right
                f.version = try bool(v) ? SmartFilter.currentVersion : 1
                continue
            case "opacity":
                let d = try number(v)
                f.opacity = min(max(v.hasSuffix("%") || d > 1 ? d / 100 : d, 0), 1)
                continue
            case "foreground", "background":
                guard f.kind.usesColors else { break }
                let own: RGB?
                do { own = try InkProfile.color(text: v) } catch { throw BadValue(error.localizedDescription) }
                guard let c = own ?? SmartFilter.color(hex: v) else { throw BadValue("“\(v)”: \(key) is a colour, #rrggbb (or cmyk(c/m/y/k), lab(L/a/b))") }
                if key == "foreground" { f.foreground = c } else { f.background = c }
                continue
            case "seed":
                guard f.kind.isRandom, f.kind != .addNoise else { break }
                f.seed = Int(min(max(try number(v), 0), 65535))
                continue
            case "stark":
                guard f.kind == .clouds else { break }
                f.values["stark"] = try bool(v) ? 1 : 0
                continue
            case "matrix", "weights":
                guard f.kind == .custom else { break }
                f.weights = try SmartFilter.weights(text: v)
                continue
            case "points", "curve":
                guard f.kind == .shear else { break }
                f.shear = try ShearCurve(text: v)
                continue
            case "field", "iris", "tilt", "spin", "path", "pins":
                guard f.kind == .blurGallery else { break }
                var g = f.blurGallery ?? BlurGallery()
                try g.add(key, v)
                f.blurGallery = g
                continue
            case _ where f.kind == .adaptiveWideAngle && WideAngle.words.contains(key):
                var g = f.wideAngle ?? WideAngle()
                try g.add(key, v)
                f.wideAngle = g
                continue
            default: break
            }
            guard let p = f.params.first(where: {
                $0.key == key || $0.label.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "") == key
            }) ?? (f.kind == .plugIn ? nil : alias(key, f.kind)) else {
                let keys = f.params.map(\.key).joined(separator: ", ")
                throw BadValue("\(f.label) has no “\(k)” (keys: \(keys.isEmpty ? "none" : keys), enabled, blend, opacity)")
            }
            if p.isToggle { f[p.key] = try bool(v) ? 1 : 0; continue }
            if !p.choices.isEmpty {
                if let n = Int(v), p.choices.indices.contains(n) {            // before the names: "1" isn't "105mm Prime"
                    f[p.key] = Double(n)
                } else if let i = p.choices.firstIndex(where: { $0.lowercased().hasPrefix(v.lowercased()) || $0.lowercased().replacingOccurrences(of: " ", with: "-") == v.lowercased() }) {
                    f[p.key] = Double(i)
                } else {
                    throw BadValue("“\(v)”: \(p.label) is one of \(p.choices.joined(separator: ", "))")
                }
                continue
            }
            f[p.key] = try number(v)
        }
        return f
    }

    static func alias(_ key: String, _ kind: SmartFilterKind) -> SmartFilterParam? {
        let map = ["r": "radius", "size": "radius", "dist": "distance", "length": "distance", "x": "horizontal", "y": "vertical",
                   "dx": "horizontal", "dy": "vertical", "monochromatic": "mono", "gaussian": "distribution", "uniform": "distribution",
                   "preservedetails": "details", "reducecolornoise": "color", "sharpendetails": "sharpen", "reducenoise": "noise",
                   "cellsize": "cell", "amplitude": "amplitude", "spin": "method", "zoom": "method"]
        return map[key].flatMap { kind.param($0) }
    }

    public static func number(_ v: String) throws -> Double {
        let t = v.trimmingCharacters(in: CharacterSet(charactersIn: "%°px "))
        guard let d = Double(t), d.isFinite else { throw BadValue("“\(v)” isn't a number") }
        return d
    }

    public static func bool(_ v: String) throws -> Bool {
        switch v.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: throw BadValue("“\(v)”: say on or off")
        }
    }

    /// Key → shown value, for lists.
    public static func describe(_ f: SmartFilter) -> [String: String] {
        var o: [String: String] = [:]
        for p in f.params { o[p.key] = p.format(f.value(p.key)) }
        if f.kind.usesColors { o["foreground"] = SmartFilter.hex(f.foreground); o["background"] = SmartFilter.hex(f.background) }
        if f.kind.isRandom, f.kind != .addNoise { o["seed"] = String(f.seed) }
        if f.kind == .clouds { o["stark"] = (f.values["stark"] ?? 0) >= 0.5 ? "on" : "off" }
        if f.kind == .custom { o["matrix"] = f.weightsText }
        if f.kind == .shear { o["points"] = (f.shear ?? .straight).text }
        if f.kind == .neural { o["neural"] = f.summary }
        if f.kind == .displace { o["map"] = f.displaceMap?.name ?? "none" }
        if f.kind == .blurGallery { for (k, v) in f.blurGallery?.words ?? [:] { o[k] = v } }
        if f.kind == .adaptiveWideAngle { for (k, v) in f.wideAngle?.words ?? [:] { o[k] = v } }
        if f.hasOldLook { o["exact"] = "off (keeps the look it was saved with; exact=on updates it)" }
        return o
    }
}
