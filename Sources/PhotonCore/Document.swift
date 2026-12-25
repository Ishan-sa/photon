import CoreGraphics
import Foundation

// Photoshop-mode documents: a canvas holding a tree of layers, saved as a `.photon` package.
// See docs/superpowers/specs/2026-12-16-photoshop-documents-design.md.
//
// Coordinates: canvas pixels, top-left origin. Layer transforms map a layer's own content
// (its pixels, top-left origin) onto the canvas. Linked masks are normalised (0…1) to the
// layer's own content; unlinked masks and selections are normalised to the canvas.

public struct PhotonDocument: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = PhotonDocument.currentVersion
    public var canvas: DocCanvas
    /// The photo this document was made from (absolute path), so it sits beside it in the filmstrip.
    public var source: String?
    /// Bottom to top, like `EditSettings.layers`.
    public var layers: [DocLayer]
    public var guides: [DocGuide] = []
    public var savedSelections: [NamedSelection] = []
    /// Paths panel: saved paths (canvas px) and the Work Path the Pen draws into.
    public var paths: [NamedPath] = []
    public var workPath: VectorPath?
    /// Global Light (Layer ▸ Layer Style ▸ Global Light…): the angle and altitude, degrees, that
    /// styles with "Use Global Light" share.
    public var globalLightAngle: Double = 120
    public var globalLightAltitude: Double = 30
    /// User slices (the Slice tool; Artboards.swift's neighbour Slices.swift). Auto slices aren't stored.
    public var slices: [DocSlice] = []
    /// The Note and Count tools' (DocumentNotes.swift), and the count group used last.
    public var notes: [DocNote] = []
    public var counts: [CountGroup] = []
    public var activeCount: UUID?
    /// Vanishing Point's planes (PerspectivePlanes.swift): they come back when it opens again.
    public var planes: [PerspectivePlane] = []
    /// Layer comps (LayerComps.swift), in the panel's order; the one applied last; and the layers as
    /// they were before it (Last Document State).
    public var comps: [LayerComp] = []
    public var appliedComp: UUID?
    public var lastState: LayerComp?
    /// Every layer as the comp applied last left it (what it doesn't cover too): when the layers are
    /// no longer so, applying another keeps them as Last Document State.
    var compLook: LayerComp?
    /// Paragraph Styles and Character Styles (TypeStyles.swift). nil = none.
    public var typeStyles: TypeStyles?
    /// The text engine data of the PSD it came from (an asset), for the type that is still as it came (PSDType.swift).
    public var psdText: String?
    /// The Timeline panel's frame animation (FrameAnimation.swift). nil = none.
    public var animation: FrameAnimation?
    /// Its video timeline (VideoTimeline.swift); a document has one or the other. nil = none.
    public var video: VideoTimeline?
    /// Image ▸ Variables' data sets, and the one applied last (ImageMenu/LayerVariables.swift).
    public var dataSets: [DataSet] = []
    public var appliedDataSet: UUID?
    /// Image ▸ Analysis ▸ Set Measurement Scale (ImageMenu/Measurement.swift); nil = Default.
    public var measurementScale: MeasurementScale?
    /// File ▸ File Info (Files/FileInfo.swift): title, author, copyright and the rest. nil = none.
    public var fileInfo: FileInfo?
    /// File ▸ Generate ▸ Image Assets is on (Exports/ImageAssets.swift); nil = off.
    public var imageAssets: Bool?

    public init(canvas: DocCanvas, layers: [DocLayer] = [], source: String? = nil) {
        self.canvas = canvas; self.layers = layers; self.source = source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        canvas = try c.decode(DocCanvas.self, forKey: .canvas)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        layers = (try? c.decodeIfPresent(LossyArray<DocLayer>.self, forKey: .layers))?.values ?? []
        guides = (try? c.decodeIfPresent(LossyArray<DocGuide>.self, forKey: .guides))?.values ?? []
        savedSelections = (try? c.decodeIfPresent(LossyArray<NamedSelection>.self, forKey: .savedSelections))?.values ?? []
        paths = (try? c.decodeIfPresent(LossyArray<NamedPath>.self, forKey: .paths))?.values ?? []
        workPath = try? c.decodeIfPresent(VectorPath.self, forKey: .workPath)
        globalLightAngle = (try? c.decodeIfPresent(Double.self, forKey: .globalLightAngle)) ?? 120
        globalLightAltitude = (try? c.decodeIfPresent(Double.self, forKey: .globalLightAltitude)) ?? 30
        slices = (try? c.decodeIfPresent(LossyArray<DocSlice>.self, forKey: .slices))?.values ?? []
        notes = (try? c.decodeIfPresent(LossyArray<DocNote>.self, forKey: .notes))?.values ?? []
        counts = (try? c.decodeIfPresent(LossyArray<CountGroup>.self, forKey: .counts))?.values ?? []
        activeCount = try? c.decodeIfPresent(UUID.self, forKey: .activeCount)
        planes = (try? c.decodeIfPresent(LossyArray<PerspectivePlane>.self, forKey: .planes))?.values ?? []
        comps = (try? c.decodeIfPresent(LossyArray<LayerComp>.self, forKey: .comps))?.values ?? []
        appliedComp = try? c.decodeIfPresent(UUID.self, forKey: .appliedComp)
        lastState = try? c.decodeIfPresent(LayerComp.self, forKey: .lastState)
        compLook = try? c.decodeIfPresent(LayerComp.self, forKey: .compLook)
        typeStyles = (try? c.decodeIfPresent(TypeStyles.self, forKey: .typeStyles)) ?? nil
        psdText = (try? c.decodeIfPresent(String.self, forKey: .psdText)) ?? nil
        animation = (try? c.decodeIfPresent(FrameAnimation.self, forKey: .animation)) ?? nil
        video = (try? c.decodeIfPresent(VideoTimeline.self, forKey: .video)) ?? nil
        dataSets = (try? c.decodeIfPresent(LossyArray<DataSet>.self, forKey: .dataSets))?.values ?? []
        appliedDataSet = (try? c.decodeIfPresent(UUID.self, forKey: .appliedDataSet)) ?? nil
        measurementScale = (try? c.decodeIfPresent(MeasurementScale.self, forKey: .measurementScale)) ?? nil
        fileInfo = (try? c.decodeIfPresent(FileInfo.self, forKey: .fileInfo)) ?? nil
        imageAssets = (try? c.decodeIfPresent(Bool.self, forKey: .imageAssets)) ?? nil
    }

    public var size: CGSize { CGSize(width: canvas.width, height: canvas.height) }
}

public struct DocCanvas: Codable, Equatable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var ppi: Double = 300
    public var colorSpace: DocColorSpace = .sRGB
    /// Image ▸ Mode's bits per channel: 8, 16 or 32 (floating point: Float32/). Pixel layers' bitmaps are stored at this depth in
    /// `colorSpace` (DocumentPixels.swift). Documents from before it are 8.
    public var bitDepth: Int = 8
    /// Bitmap, Indexed Color, Duotone or Multichannel (SpecialModes.swift); nil in every other document.
    public var special: SpecialMode?
    /// View ▸ 32-bit Preview Options…; nil is as it comes (Exposure and Gamma at 0 and 1).
    public var floatPreview: FloatPreview?
    /// The bitmap a Bitmap or Indexed document's pixels were last settled in (`SpecialModes.settle`).
    public var settled: String?
    public init(width: Int, height: Int, ppi: Double = 300, colorSpace: DocColorSpace = .sRGB, bitDepth: Int = 8) {
        self.width = max(1, width); self.height = max(1, height); self.ppi = ppi; self.colorSpace = colorSpace
        self.bitDepth = DocCanvas.validDepth(bitDepth)
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width).asPixelSize
        height = try c.decode(Int.self, forKey: .height).asPixelSize
        ppi = min(max((try? c.decodeIfPresent(Double.self, forKey: .ppi)) ?? 300, 1), 30_000)
        colorSpace = (try? c.decodeIfPresent(DocColorSpace.self, forKey: .colorSpace)) ?? .sRGB
        bitDepth = DocCanvas.validDepth((try? c.decodeIfPresent(Int.self, forKey: .bitDepth)) ?? 8)
        special = try? c.decodeIfPresent(SpecialMode.self, forKey: .special)
        settled = try? c.decodeIfPresent(String.self, forKey: .settled)
        floatPreview = try? c.decodeIfPresent(FloatPreview.self, forKey: .floatPreview)
    }
    /// The depth nearest below: 8, 16 or 32.
    public static func validDepth(_ b: Int) -> Int { b >= 32 ? 32 : b >= 16 ? 16 : 8 }
    /// 32 Bits/Channel: the document's numbers are light, 1 is white, and brighter is more.
    public var isFloat: Bool { bitDepth == 32 }
    /// Alpha channels, masks and selections have the document's depth, as in Photoshop.
    public var deepMasks: Bool { bitDepth >= 16 }          // (a 32-bit document's keep 16: they end at white)
    /// Image ▸ Mode ▸ Grayscale: the document has one Gray channel (DocumentGrayscale.swift).
    public var isGray: Bool { colorSpace.isGray }
    /// Photoshop's mode label for the tab title and status bar: "RGB/8", "Gray/16".
    /// "Index" and "Bitmap" have no depth to tell.
    public var modeLabel: String { isBitmap || isIndexed ? modeName : "\(modeName)/\(bitDepth)" }
    /// Image ▸ Mode ▸ CMYK Color: Cyan, Magenta, Yellow and Black (InkDocument.swift).
    public var isCMYK: Bool { colorSpace.isCMYK }
    public var isRGB: Bool { colorSpace.isRGB }
}

/// A document's profile (Photoshop's document profile): an RGB one, or a grey one, which makes it a
/// Grayscale document. Colours inside the compositor are
/// absolute (Core Image's working space), so the profile is what the document's numbers are
/// written in: export, PSD, the Info panel, the status bar. See DocumentColorProfile.swift for
/// Edit ▸ Convert to Profile / Assign Profile.
public enum DocColorSpace: RawRepresentable, Codable, Hashable, CaseIterable, Sendable {
    case sRGB, displayP3, adobeRGB, proPhotoRGB
    /// Grayscale documents' profiles (DocumentGrayscale.swift).
    case grayGamma22, grayGamma18
    /// A CMYK document's, by its profile's id (InkProfile.swift).
    case cmyk(String)
    /// Lab Color documents (LabDocument.swift).
    case lab

    public init?(rawValue: String) {
        if rawValue.hasPrefix(Self.cmykPrefix) { self = .cmyk(String(rawValue.dropFirst(Self.cmykPrefix.count))); return }
        guard let hit = (Self.allCases + Self.grays + [.lab]).first(where: { $0.rawValue == rawValue }) else { return nil }
        self = hit
    }
    private static let cmykPrefix = "cmyk:"
    public var rawValue: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "displayP3"
        case .adobeRGB: "adobeRGB"
        case .proPhotoRGB: "proPhotoRGB"
        case .grayGamma22: "grayGamma22"
        case .grayGamma18: "grayGamma18"
        case .cmyk(let id): Self.cmykPrefix + id
        case .lab: "lab"
        }
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer(), s = try c.decode(String.self)
        guard let v = DocColorSpace(rawValue: s) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "no profile \(s)") }
        self = v
    }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }

    /// The mode a document with this profile is in, as the title bar shows it.
    public var modeName: String { isCMYK ? "CMYK" : isLab ? "Lab" : isGray ? "Gray" : "RGB" }
    /// As sentences name it: "Grayscale", "CMYK", "RGB".
    public var modeTitle: String { isGray ? "Grayscale" : modeName }
    /// Its command in Image ▸ Mode, and the History step.
    public var modeCommand: String { isGray ? "Grayscale" : modeName + " Color" }
    /// The RGB profiles; `grays` are the others.
    public static let allCases: [DocColorSpace] = [.sRGB, .displayP3, .adobeRGB, .proPhotoRGB]
    public static let grays: [DocColorSpace] = [.grayGamma22, .grayGamma18]
    /// Short name (status bar "Display P3/8", New Document).
    public var label: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB (1998)"
        case .proPhotoRGB: "ProPhoto RGB"
        case .grayGamma22: "Gray Gamma 2.2"
        case .grayGamma18: "Gray Gamma 1.8"
        case .cmyk: ink?.name ?? "CMYK"
        case .lab: "Lab Color"
        }
    }
    /// The profile's name as Photoshop's profile menus show it.
    public var profileName: String {
        switch self {
        case .sRGB: "sRGB IEC61966-2.1"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB (1998)"
        case .proPhotoRGB: "ProPhoto RGB"
        case .grayGamma22, .grayGamma18, .cmyk, .lab: label
        }
    }
    /// What the document's numbers are in. A grey profile's is an RGB space with its tone curve, so
    /// equal numbers are that grey; files get `fileSpace`. A CMYK or Lab document's is sRGB: the numbers of
    /// how it looks (its inks are kept apart, InkDocument.swift).
    public var cgSpace: CGColorSpace {
        switch self {
        case .sRGB: CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: CGColorSpace(name: CGColorSpace.displayP3)!
        case .adobeRGB: CGColorSpace(name: CGColorSpace.adobeRGB1998)!
        case .proPhotoRGB: CGColorSpace(name: CGColorSpace.rommrgb)!     // ProPhoto RGB is ROMM RGB
        case .grayGamma22: GrayProfile.gamma22.rgb
        case .grayGamma18: GrayProfile.gamma18.rgb
        case .cmyk, .lab: CGColorSpace(name: CGColorSpace.sRGB)!
        }
    }
}

public struct DocGuide: Codable, Equatable, Hashable, Sendable {
    public var vertical: Bool
    /// Canvas px.
    public var position: Double
    public init(vertical: Bool, position: Double) { self.vertical = vertical; self.position = position }
}

public struct NamedSelection: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    /// Canvas space: white = selected.
    public var mask: Mask
    /// Channel Options (DocumentChannels.swift): nil = Photoshop's defaults.
    public var options: AlphaOptions?
    public init(name: String, mask: Mask, options: AlphaOptions? = nil) { self.name = name; self.mask = mask; self.options = options }
}

public struct NamedPath: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    /// Canvas px.
    public var path: VectorPath
    public init(name: String, path: VectorPath) { self.name = name; self.path = path }
}

// MARK: - Layers

public struct DocLayer: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var visible = true
    /// 0…1. Fades everything, layer styles included.
    public var opacity: Double = 1
    /// 0…1. Fades the content but not the layer styles (Photoshop's Fill).
    public var fill: Double = 1
    /// Groups use `GroupContent.passThrough` instead when it is on.
    public var blend: BlendMode = .normal
    public var locks = LayerLocks()
    public var colorLabel: LayerColorLabel = .none
    /// Clipped to the layer below (Photoshop's clipping mask).
    public var clipped = false
    /// Photoshop's locked Background layer: no transparency, no moving, always at the bottom.
    public var isBackground = false
    /// Colour over a Background that is a photo: holes cut in it, the canvas grown round it (canvas-normalised areas, in
    /// order; BackgroundPixels.swift). nil = none.
    public var backgroundFills: [PaintFill]?
    public var mask: LayerMask?
    public var vectorMask: VectorMask? { didSet { if vectorMask == nil { frame = nil } } }
    /// Set on a frame, whose outline is the vector mask (LayerFrames.swift).
    public var frame: LayerFrame?
    /// Set on a Generative Layer: its variations (GenerativeLayer.swift).
    public var generative: GenerativeLayer?
    public var styles: [LayerStyle] = []
    /// Blending Options ▸ Blend If; nil = everything blends.
    public var blendIf: BlendIf?
    /// Blending Options ▸ Advanced Blending (channels, knockout, the five checkboxes); nil =
    /// Photoshop's defaults. Read and write through `blending` (AdvancedBlending.swift).
    public var advancedBlending: AdvancedBlending?
    /// Smart Filters, applied in order (see SmartFilterModel.swift); empty = none.
    public var filters: [SmartFilter] = []
    /// The Smart Filters' mask (where the filters show); nil = everywhere.
    public var filterMask: LayerMask?
    /// Layer ▸ Link Layers: layers with the same id move and transform together (LayerLinks.swift).
    public var link: UUID?
    /// ⇧-click on the link icon: the link is off for this layer until ⇧-clicked again.
    public var linkDisabled = false
    /// Image ▸ Variables ▸ Define (ImageMenu/LayerVariables.swift); nil = none.
    public var variables: LayerVariables?
    public var content: LayerContent

    public init(_ content: LayerContent, name: String? = nil) {
        self.content = content
        self.name = name ?? content.defaultName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        content = try c.decode(LayerContent.self, forKey: .content)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? content.defaultName
        visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? true
        opacity = (try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? 1
        fill = (try? c.decodeIfPresent(Double.self, forKey: .fill)) ?? 1
        blend = (try? c.decodeIfPresent(BlendMode.self, forKey: .blend)) ?? .normal
        locks = (try? c.decodeIfPresent(LayerLocks.self, forKey: .locks)) ?? LayerLocks()
        colorLabel = (try? c.decodeIfPresent(LayerColorLabel.self, forKey: .colorLabel)) ?? .none
        clipped = (try? c.decodeIfPresent(Bool.self, forKey: .clipped)) ?? false
        isBackground = (try? c.decodeIfPresent(Bool.self, forKey: .isBackground)) ?? false
        backgroundFills = try? c.decodeIfPresent([PaintFill].self, forKey: .backgroundFills)
        mask = try? c.decodeIfPresent(LayerMask.self, forKey: .mask)
        vectorMask = try? c.decodeIfPresent(VectorMask.self, forKey: .vectorMask)
        frame = try? c.decodeIfPresent(LayerFrame.self, forKey: .frame)
        generative = try? c.decodeIfPresent(GenerativeLayer.self, forKey: .generative)
        styles = (try? c.decodeIfPresent(LossyArray<LayerStyle>.self, forKey: .styles))?.values ?? []
        blendIf = try? c.decodeIfPresent(BlendIf.self, forKey: .blendIf)
        advancedBlending = (try? c.decodeIfPresent(AdvancedBlending.self, forKey: .advancedBlending)).flatMap { $0.isDefault ? nil : $0 }
        filters = (try? c.decodeIfPresent(LossyArray<SmartFilter>.self, forKey: .filters))?.values ?? []
        filterMask = try? c.decodeIfPresent(LayerMask.self, forKey: .filterMask)
        link = try? c.decodeIfPresent(UUID.self, forKey: .link)
        linkDisabled = (try? c.decodeIfPresent(Bool.self, forKey: .linkDisabled)) ?? false
        variables = (try? c.decodeIfPresent(LayerVariables.self, forKey: .variables)) ?? nil
    }

    public var isGroup: Bool { if case .group = content { return true }; return false }
    public var children: [DocLayer] { if case .group(let g) = content { return g.children }; return [] }
    /// The kind shown in the UI (Photoshop's layer kinds).
    public var kindLabel: String { isFrame ? "Frame" : isGenerative ? "Generative Layer" : content.kindLabel }
}

public struct LayerLocks: Codable, Equatable, Hashable, Sendable {
    public var transparency = false
    public var pixels = false
    public var position = false
    public var all = false
    public init() {}
    public var any: Bool { transparency || pixels || position || all }
    public var canMove: Bool { !(position || all) }
    public var canPaint: Bool { !(pixels || all) }
}

public enum LayerColorLabel: String, Codable, CaseIterable, Sendable {
    case none, red, orange, yellow, green, blue, violet, gray
}

public enum LayerContent: Codable, Equatable, Sendable {
    /// A placed photo or image: a smart object with its own Camera Raw settings.
    case image(ImageContent)
    /// Brush/pencil/bucket strokes (Photoshop's empty pixel layer, ⇧⌘N).
    case paint(PaintContent)
    /// An adjustment layer: one of the existing adjustment kinds, Retouch included.
    case adjustment(Adjustment)
    /// Solid colour or gradient fill layer.
    case fill(FillContent)
    case text(TextContent)
    case shape(ShapeContent)
    case group(GroupContent)

    public var defaultName: String {
        switch self {
        case .image: "Image"
        case .paint: "Layer"
        case .adjustment(let a): a.kind.label
        case .fill(let f): f.kind.isGradient ? "Gradient Fill" : f.kind.isPattern ? "Pattern Fill" : "Color Fill"
        case .text(let t): String(t.plainText.prefix(24)).isEmpty ? "Text" : String(t.plainText.prefix(24))
        case .shape: "Shape"
        case .group: "Group"
        }
    }

    public var kindLabel: String {
        switch self {
        case .image: "Smart Object"
        case .paint: "Pixel Layer"
        case .adjustment: "Adjustment Layer"
        case .fill: "Fill Layer"
        case .text: "Text Layer"
        case .shape: "Shape Layer"
        case .group(let g): g.artboard != nil ? "Artboard" : "Group"
        }
    }

    /// The layer's placement on the canvas, for kinds that have one.
    public var transform: LayerTransform? {
        get {
            switch self {
            case .image(let i): i.transform
            case .paint(let p): p.transform
            case .text(let t): t.transform
            case .shape(let s): s.transform
            default: nil
            }
        }
        set {
            guard let t = newValue else { return }
            switch self {
            case .image(var i): i.transform = t; self = .image(i)
            case .paint(var p): p.transform = t; self = .paint(p)
            case .text(var x): x.transform = t; self = .text(x)
            case .shape(var s): s.transform = t; self = .shape(s)
            default: break
            }
        }
    }
}

/// Where a layer's content sits on the canvas: its centre (canvas px), scale, rotation and flips,
/// plus (phase 3) an optional distortion for Skew, Distort and Perspective.
/// The content's own size comes from the content (an image's pixel size, a shape's bounds…).
public struct LayerTransform: Codable, Equatable, Hashable, Sendable {
    /// Centre of the content on the canvas, px.
    public var x: Double
    public var y: Double
    /// 1 = one content pixel per canvas pixel. Negative = flipped.
    public var scaleX: Double = 1
    public var scaleY: Double = 1
    /// Degrees, clockwise on screen.
    public var rotation: Double = 0
    /// Free Transform's Skew / Distort / Perspective: how far each corner of the content (top-left,
    /// top-right, bottom-right, bottom-left) moves, as 8 numbers dx0, dy0 … dx3, dy3 in content px
    /// before scale and rotation. The content maps onto the canvas by the projective map that takes
    /// its rectangle to the moved corners. nil (or absent in the file) = no distortion.
    public var distortion: [Double]?
    /// Free Transform ▸ Warp (phase 4): a Bézier patch over the content box, applied to the
    /// content before the placement (see Warp.swift). nil (or absent in the file) = no warp.
    public var warp: LayerWarp?

    public init(x: Double, y: Double, scaleX: Double = 1, scaleY: Double = 1, rotation: Double = 0, distortion: [Double]? = nil,
                warp: LayerWarp? = nil) {
        self.x = x; self.y = y; self.scaleX = scaleX; self.scaleY = scaleY; self.rotation = rotation
        self.distortion = LayerTransform.validDistortion(distortion)
        self.warp = warp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = try c.decode(Double.self, forKey: .x).within(1e7)
        y = try c.decode(Double.self, forKey: .y).within(1e7)
        scaleX = ((try? c.decodeIfPresent(Double.self, forKey: .scaleX)) ?? 1).within(1e4)
        scaleY = ((try? c.decodeIfPresent(Double.self, forKey: .scaleY)) ?? 1).within(1e4)
        rotation = ((try? c.decodeIfPresent(Double.self, forKey: .rotation)) ?? 0).within(1e6)
        distortion = LayerTransform.validDistortion((try? c.decodeIfPresent([Double].self, forKey: .distortion)) ?? nil)
        warp = (try? c.decodeIfPresent(LayerWarp.self, forKey: .warp)) ?? nil
    }

    /// 8 finite numbers, not all ~0; anything else is no distortion.
    public static func validDistortion(_ d: [Double]?) -> [Double]? {
        guard let d, d.count == 8, d.allSatisfy({ abs($0) <= 1e7 }), d.contains(where: { abs($0) > 1e-6 }) else { return nil }
        return d
    }

    /// Centred on the canvas at 100%.
    public static func centred(in canvas: DocCanvas) -> LayerTransform {
        LayerTransform(x: Double(canvas.width) / 2, y: Double(canvas.height) / 2)
    }

    /// True when Skew / Distort / Perspective has moved the corners.
    public var isDistorted: Bool { distortion != nil }

    /// The placement without its distortion (centre, scale, rotation, flips): content px (top-left
    /// origin, size `content`) → canvas px (top-left origin). Exact for undistorted layers; for
    /// distorted ones use `homography(content:)` or `toCanvas(_:content:)`.
    public func affine(content: CGSize) -> CGAffineTransform {
        CGAffineTransform(translationX: x, y: y)
            .rotated(by: rotation * .pi / 180)
            .scaledBy(x: scaleX, y: scaleY)
            .translatedBy(x: -content.width / 2, y: -content.height / 2)
    }

    /// The content's four corners on the canvas (top-left, top-right, bottom-right, bottom-left),
    /// distortion included.
    public func corners(content: CGSize) -> [CGPoint] {
        let a = affine(content: content)
        let d = distortion ?? Array(repeating: 0, count: 8)
        return [CGPoint(x: 0, y: 0), CGPoint(x: content.width, y: 0),
                CGPoint(x: content.width, y: content.height), CGPoint(x: 0, y: content.height)]
            .enumerated().map { i, p in CGPoint(x: p.x + d[i * 2], y: p.y + d[i * 2 + 1]).applying(a) }
    }

    /// Axis-aligned bounds on the canvas (a warp's bent outline included).
    public func bounds(content: CGSize) -> CGRect {
        if isWarped { return Quad.bounds(warpedOutline(content: content, steps: 16)) }
        guard isDistorted else { return CGRect(origin: .zero, size: content).applying(affine(content: content)) }
        let c = corners(content: content)
        let xs = c.map(\.x), ys = c.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

public struct ImageContent: Codable, Equatable, Sendable {
    /// File name inside the package's `assets/` folder.
    public var assetID: String
    /// The original file's name, for the UI.
    public var originalName: String?
    /// Camera Raw settings for this layer (crop, local layers and retouching included).
    public var settings: EditSettings
    /// Rendered size of the layer at 100% (the developed, cropped photo), px.
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var transform: LayerTransform
    /// Eraser strokes, normalised to the layer's own content (non-destructive erasing).
    public var erase: [BrushStroke] = []
    /// What the Background and Magic Eraser took out (DocumentErasers.swift), in the same space; nil = nothing.
    public var eraseAreas: [EraseArea]?
    /// A linked smart object (File ▸ Place Linked…): the file on disk it shows instead of an
    /// embedded asset (absolute path). nil = embedded. See LinkedAssets.swift.
    public var linkedPath: String?
    /// The linked file's (or a nested document's) modification date when the layer last read it;
    /// a newer file on disk updates the layer.
    public var linkedModified: Date?
    /// Edit ▸ Assign Profile on the document: the photo's numbers re-read in another profile, in
    /// order (oldest first). nil = none. See DocumentColorProfile.swift.
    public var reinterpret: [ColorReinterpretation]?
    /// Layer ▸ Smart Objects ▸ Stack Mode, for a smart object made of layers: a statistic of them
    /// instead of the layers on top of each other. nil = None. See StackMode.swift.
    public var stackMode: StackMode?

    public init(assetID: String, originalName: String? = nil, settings: EditSettings = EditSettings(),
                pixelWidth: Int, pixelHeight: Int, transform: LayerTransform) {
        self.assetID = assetID; self.originalName = originalName; self.settings = settings
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.transform = transform
    }
    public var contentSize: CGSize { CGSize(width: pixelWidth.asPixelSize, height: pixelHeight.asPixelSize) }
}

public struct PaintStroke: Codable, Equatable, Hashable, Sendable {
    public var stroke: BrushStroke
    public var color: RGB
    /// Erases what was painted before it in the layer (the bitmap included) instead of painting.
    public var erase = false
    /// The Pencil: hard, aliased dabs.
    public var aliased = false
    /// Dab spacing as a fraction of the diameter (Photoshop's Spacing); nil = the soft-brush default.
    public var spacing: Double?
    /// Pen pressure per point (same count as `stroke.points`); nil = none. It scales the dab size
    /// unless `pressureSize` is false, and the opacity / flow when those are on.
    public var pressures: [Double]?
    /// Pressure controls the size (nil = yes, as strokes always did).
    public var pressureSize: Bool?
    /// Pressure controls the opacity (Photoshop's options-bar button next to Opacity): each dab's
    /// opacity cap is the stroke's opacity × its pressure.
    public var pressureOpacity: Bool?
    /// Pressure controls the flow (Brush Settings ▸ Transfer ▸ Flow Jitter: Pen Pressure).
    public var pressureFlow: Bool?
    /// The Eraser's Block mode: square, hard-edged dabs (`stroke.size` is the side).
    public var square: Bool?
    /// Lock Transparent Pixels: the stroke changes colours only, keeping the layer's alpha as it
    /// was (Photoshop's Preserve Transparency). nil = off.
    public var preserveAlpha: Bool?
    /// The selection the stroke was painted through, in the layer's content space; nil = none.
    public var clip: Mask?
    /// The brush's blend mode against what the layer already holds (Photoshop's options-bar Mode);
    /// nil = Normal.
    public var mode: BlendMode?
    /// The brush's Behind mode: paints only where the layer is transparent (under its pixels).
    public var behind: Bool?
    /// The History Brush: an embedded raster (asset id) of this layer as it was at an earlier
    /// History state, at the layer's content size. The dabs paint those pixels back (transparency
    /// included) instead of `color`. nil = an ordinary stroke. See DocHistoryBrush.swift.
    public var sourceAssetID: String?
    /// Where `sourceAssetID`'s raster sits in the layer, normalised (x, y, w, h; top-left origin):
    /// Blur / Sharpen / Smudge / Mixer Brush strokes keep only the patch they changed
    /// (PixelBrush.swift). nil = the whole layer (the History Brush).
    public var sourceRect: [Double]?
    /// Edit ▸ Fade on this stroke: it blends over what was there before it at this opacity and
    /// mode. nil = none. See DocumentFade.swift.
    public var fade: PaintFade?
    /// The colour channels it paints; nil = all. See ColorChannels.swift.
    public var channels: ColorChannels?

    public init(stroke: BrushStroke, color: RGB, erase: Bool = false, aliased: Bool = false, spacing: Double? = nil,
                pressures: [Double]? = nil, clip: Mask? = nil, mode: BlendMode? = nil, behind: Bool = false,
                sourceAssetID: String? = nil, preserveAlpha: Bool = false, square: Bool = false,
                pressure: PenPressure = .size) {
        self.stroke = stroke; self.color = color; self.erase = erase; self.aliased = aliased
        self.spacing = spacing; self.pressures = pressures; self.clip = clip
        self.mode = mode == .normal ? nil : mode
        self.behind = behind ? true : nil
        self.sourceAssetID = sourceAssetID
        self.preserveAlpha = preserveAlpha ? true : nil
        self.square = square ? true : nil
        self.pressureControls = pressure
    }

    /// What the pen's pressure controls on this stroke (nothing without `pressures`).
    public var pressureControls: PenPressure {
        get {
            guard pressures != nil else { return [] }
            var p: PenPressure = []
            if pressureSize != false { p.insert(.size) }
            if pressureOpacity == true { p.insert(.opacity) }
            if pressureFlow == true { p.insert(.flow) }
            return p
        }
        set {
            pressureSize = newValue.contains(.size) ? nil : false
            pressureOpacity = newValue.contains(.opacity) ? true : nil
            pressureFlow = newValue.contains(.flow) ? true : nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stroke = try c.decode(BrushStroke.self, forKey: .stroke)
        color = (try? c.decodeIfPresent(RGB.self, forKey: .color)) ?? .black
        erase = (try? c.decodeIfPresent(Bool.self, forKey: .erase)) ?? false
        aliased = (try? c.decodeIfPresent(Bool.self, forKey: .aliased)) ?? false
        spacing = try? c.decodeIfPresent(Double.self, forKey: .spacing)
        pressures = try? c.decodeIfPresent([Double].self, forKey: .pressures)
        clip = try? c.decodeIfPresent(Mask.self, forKey: .clip)
        mode = try? c.decodeIfPresent(BlendMode.self, forKey: .mode)
        behind = try? c.decodeIfPresent(Bool.self, forKey: .behind)
        sourceAssetID = try? c.decodeIfPresent(String.self, forKey: .sourceAssetID)
        sourceRect = try? c.decodeIfPresent([Double].self, forKey: .sourceRect)
        pressureSize = try? c.decodeIfPresent(Bool.self, forKey: .pressureSize)
        pressureOpacity = try? c.decodeIfPresent(Bool.self, forKey: .pressureOpacity)
        pressureFlow = try? c.decodeIfPresent(Bool.self, forKey: .pressureFlow)
        square = try? c.decodeIfPresent(Bool.self, forKey: .square)
        preserveAlpha = try? c.decodeIfPresent(Bool.self, forKey: .preserveAlpha)
        fade = try? c.decodeIfPresent(PaintFade.self, forKey: .fade)
        channels = try? c.decodeIfPresent(ColorChannels.self, forKey: .channels)
    }
}

/// What pen pressure controls on a stroke (Photoshop's options-bar pressure buttons for size and
/// opacity; flow from Brush Settings ▸ Transfer). A mouse is always full pressure.
public struct PenPressure: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let size = PenPressure(rawValue: 1)
    public static let opacity = PenPressure(rawValue: 2)
    public static let flow = PenPressure(rawValue: 4)

    /// "size,opacity,flow" (any of them; none, off or empty = nothing).
    public init?(parsing s: String) {
        var p: PenPressure = []
        for w in s.lowercased().split(whereSeparator: { $0 == "," || $0 == " " || $0 == "+" }) {
            switch w {
            case "size", "diameter": p.insert(.size)
            case "opacity": p.insert(.opacity)
            case "flow": p.insert(.flow)
            case "none", "off": break
            default: return nil
            }
        }
        self = p
    }

    public var names: [String] {
        [(PenPressure.size, "size"), (.opacity, "opacity"), (.flow, "flow")].filter { contains($0.0) }.map(\.1)
    }
}

/// A Paint Bucket / Fill (⇧F5) fill: a colour through a mask (a selection), in content space.
public struct PaintFill: Codable, Equatable, Hashable, Sendable {
    public var color: RGB
    public var area: Mask
    public var opacity: Double = 1
    /// Fill with a pattern instead of the colour (Edit ▸ Fill ▸ Pattern, the Paint Bucket's Pattern source).
    public var pattern: PatternFill?
    /// Preserve Transparency (Edit ▸ Fill's checkbox, or the layer's Lock Transparent Pixels):
    /// colours change only where the layer has pixels, its alpha stays. nil = off.
    public var preserveAlpha: Bool?
    /// Edit ▸ Fill's Mode (`how`, FillMode.swift): a blend mode, Behind or Clear. All nil = Normal.
    public var mode: BlendMode?
    public var behind: Bool?
    public var erase: Bool?
    /// Edit ▸ Fill ▸ History: the embedded picture it fills with, over the whole layer, in place of the colour.
    public var sourceAssetID: String?
    /// Edit ▸ Fade on this fill (DocumentFade.swift); nil = none.
    public var fade: PaintFade?
    /// The colour channels it fills; nil = all (ColorChannels.swift).
    public var channels: ColorChannels?
    public init(color: RGB, area: Mask, opacity: Double = 1, pattern: PatternFill? = nil, preserveAlpha: Bool = false,
                how: FillMode = .normal, sourceAssetID: String? = nil) {
        self.color = color; self.area = area; self.opacity = opacity; self.pattern = pattern
        self.preserveAlpha = preserveAlpha ? true : nil
        self.sourceAssetID = sourceAssetID
        self.how = how
    }
}

/// A Gradient tool drag on a paint layer: Photoshop's gradient from `start` to `end`
/// (content-normalised, top-left origin), through an optional area (the selection).
public struct PaintGradient: Codable, Equatable, Hashable, Sendable {
    /// Stops, per-stop opacities, style and reverse (its angle and scale aren't used: the drag sets both).
    public var gradient: GradientFill
    public var x1: Double, y1: Double, x2: Double, y2: Double
    public var opacity: Double = 1
    /// Content space; nil = the whole layer.
    public var area: Mask?
    /// Lock Transparent Pixels: only where the layer has pixels, keeping its alpha. nil = off.
    public var preserveAlpha: Bool?
    /// The Gradient tool's Mode (`how`, FillMode.swift): a blend mode or Behind. All nil = Normal.
    public var mode: BlendMode?
    public var behind: Bool?
    public var erase: Bool?
    /// Edit ▸ Fade on this gradient (DocumentFade.swift); nil = none.
    public var fade: PaintFade?
    /// The colour channels it paints; nil = all (ColorChannels.swift).
    public var channels: ColorChannels?

    public init(gradient: GradientFill, from a: CGPoint, to b: CGPoint, opacity: Double = 1, area: Mask? = nil,
                preserveAlpha: Bool = false) {
        self.gradient = gradient
        x1 = Double(a.x); y1 = Double(a.y); x2 = Double(b.x); y2 = Double(b.y)
        self.opacity = opacity; self.area = area
        self.preserveAlpha = preserveAlpha ? true : nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gradient = (try? c.decodeIfPresent(GradientFill.self, forKey: .gradient)) ?? GradientFill()
        x1 = (try? c.decodeIfPresent(Double.self, forKey: .x1)) ?? 0
        y1 = (try? c.decodeIfPresent(Double.self, forKey: .y1)) ?? 0
        x2 = (try? c.decodeIfPresent(Double.self, forKey: .x2)) ?? 1
        y2 = (try? c.decodeIfPresent(Double.self, forKey: .y2)) ?? 0
        opacity = (try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? 1
        area = try? c.decodeIfPresent(Mask.self, forKey: .area)
        preserveAlpha = try? c.decodeIfPresent(Bool.self, forKey: .preserveAlpha)
        mode = try? c.decodeIfPresent(BlendMode.self, forKey: .mode)
        behind = try? c.decodeIfPresent(Bool.self, forKey: .behind)
        erase = try? c.decodeIfPresent(Bool.self, forKey: .erase)
        fade = try? c.decodeIfPresent(PaintFade.self, forKey: .fade)
        channels = try? c.decodeIfPresent(ColorChannels.self, forKey: .channels)
    }
}

/// One thing painted on a paint layer. They render in order, so a fill made after a stroke covers
/// it, and an erase stroke takes away everything before it (the embedded bitmap included).
public enum PaintItem: Codable, Equatable, Hashable, Sendable {
    case stroke(PaintStroke)
    case fill(PaintFill)
    case gradient(PaintGradient)

    /// Every mask the item refers to (fill areas, stroke clips, gradient areas).
    public var masks: [Mask] {
        switch self {
        case .stroke(let s): s.clip.map { [$0] } ?? []
        case .fill(let f): [f.area]
        case .gradient(let g): g.area.map { [$0] } ?? []
        }
    }
}

public struct PaintContent: Codable, Equatable, Sendable {
    /// Strokes, fills and gradients in painting order, normalised to the content (canvas-sized by
    /// default). Older files kept `strokes` and `fills` in two lists; they load as fills then strokes
    /// (the order they used to render in).
    public var items: [PaintItem] = []
    /// Embedded pixels under the items (merge/stamp results, pasted bitmaps), if any.
    public var bitmapAssetID: String?
    /// Content size, px (the canvas size when created).
    public var width: Int
    public var height: Int
    public var transform: LayerTransform
    public init(width: Int, height: Int, transform: LayerTransform, bitmapAssetID: String? = nil) {
        self.width = width; self.height = height; self.transform = transform; self.bitmapAssetID = bitmapAssetID
    }
    public var contentSize: CGSize { CGSize(width: width, height: height) }

    /// The strokes among `items`, in order (read-only: add to `items`).
    public var strokes: [PaintStroke] { items.compactMap { if case .stroke(let s) = $0 { return s }; return nil } }
    /// The fills among `items`, in order (read-only: add to `items`).
    public var fills: [PaintFill] { items.compactMap { if case .fill(let f) = $0 { return f }; return nil } }
    /// Every mask the items refer to (for the package's garbage collection).
    public var masks: [Mask] { items.flatMap(\.masks) }

    enum CodingKeys: String, CodingKey { case items, strokes, fills, bitmapAssetID, width, height, transform }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = ((try? c.decodeIfPresent(Int.self, forKey: .width)) ?? 1).asPixelSize
        height = ((try? c.decodeIfPresent(Int.self, forKey: .height)) ?? 1).asPixelSize
        transform = try c.decode(LayerTransform.self, forKey: .transform)
        bitmapAssetID = try? c.decodeIfPresent(String.self, forKey: .bitmapAssetID)
        if c.contains(.items) {
            items = (try? c.decodeIfPresent(LossyArray<PaintItem>.self, forKey: .items))?.values ?? []
        } else {
            let fills = (try? c.decodeIfPresent(LossyArray<PaintFill>.self, forKey: .fills))?.values ?? []
            let strokes = (try? c.decodeIfPresent(LossyArray<PaintStroke>.self, forKey: .strokes))?.values ?? []
            items = fills.map(PaintItem.fill) + strokes.map(PaintItem.stroke)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encodeIfPresent(bitmapAssetID, forKey: .bitmapAssetID)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(transform, forKey: .transform)
    }
}

public enum GradientStyle: String, Codable, CaseIterable, Sendable { case linear, radial, angle, reflected, diamond }

public struct GradientFill: Codable, Equatable, Hashable, Sendable {
    public var stops: [GradientStop] = [GradientStop(0, .black), GradientStop(1, .white)]
    /// Per-stop opacity, same count as `stops` (missing = 1).
    public var opacities: [Double] = []
    public var style: GradientStyle = .linear
    /// Degrees; 90 = bottom to top, as in Photoshop.
    public var angle: Double = 90
    /// Percent, 100 = the gradient spans the canvas.
    public var scale: Double = 100
    public var reverse = false
    /// Gradient Editor (GradientEditing.swift): each colour segment's midpoint (0.05…0.95 of the
    /// way between its stops, in location order; missing = 0.5), and opacity stops with their own
    /// locations (when set they replace `opacities`).
    public var midpoints: [Double] = []
    public var opacityStops: [GradientOpacityStop] = []
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stops = (try? c.decodeIfPresent([GradientStop].self, forKey: .stops)) ?? [GradientStop(0, .black), GradientStop(1, .white)]
        opacities = (try? c.decodeIfPresent([Double].self, forKey: .opacities)) ?? []
        style = (try? c.decodeIfPresent(GradientStyle.self, forKey: .style)) ?? .linear
        angle = (try? c.decodeIfPresent(Double.self, forKey: .angle)) ?? 90
        scale = (try? c.decodeIfPresent(Double.self, forKey: .scale)) ?? 100
        reverse = (try? c.decodeIfPresent(Bool.self, forKey: .reverse)) ?? false
        midpoints = (try? c.decodeIfPresent([Double].self, forKey: .midpoints)) ?? []
        opacityStops = (try? c.decodeIfPresent([GradientOpacityStop].self, forKey: .opacityStops)) ?? []
    }
}

/// A Gradient Editor opacity stop: opacity 0…1 at a location 0…1, and the midpoint (0.05…0.95)
/// of the segment to its right.
public struct GradientOpacityStop: Codable, Equatable, Hashable, Sendable {
    public var location: Double
    public var opacity: Double
    public var midpoint: Double = 0.5
    public init(_ location: Double, _ opacity: Double, midpoint: Double = 0.5) {
        self.location = location; self.opacity = opacity; self.midpoint = midpoint
    }
}

public struct FillContent: Codable, Equatable, Hashable, Sendable {
    public enum Kind: Codable, Equatable, Hashable, Sendable {
        case solid(RGB)
        case gradient(GradientFill)
        /// A Pattern fill layer (Pattern.swift).
        case pattern(PatternFill)
        public var isGradient: Bool { if case .gradient = self { return true }; return false }
        public var isPattern: Bool { if case .pattern = self { return true }; return false }
    }
    public var kind: Kind
    public init(_ kind: Kind) { self.kind = kind }
}

/// Paragraph alignment, Photoshop's seven: `justify` justifies every line but the last of each
/// paragraph, which sits left (`justifyCenter` / `justifyRight`: centred / right; `justifyAll`: justified too).
public enum TextAlignment: String, Codable, CaseIterable, Sendable { case left, center, right, justify, justifyCenter, justifyRight, justifyAll }

/// Photoshop's kerning choices: the font's pair kerning, optical (approximated by the font's), or none.
public enum TextKerning: String, Codable, CaseIterable, Sendable { case metrics, optical, none }

public enum TextOrientation: String, Codable, CaseIterable, Sendable { case horizontal, vertical }

/// Type ▸ Anti-Alias. `none` draws aliased glyphs; the others are smoothed.
public enum TextAntiAlias: String, Codable, CaseIterable, Sendable { case none, sharp, crisp, strong, smooth }

public struct TextRun: Codable, Equatable, Hashable, Sendable {
    public var text: String
    /// PostScript font name, e.g. "HelveticaNeue-Bold".
    public var font: String = "HelveticaNeue"
    /// Points at the document's ppi (Photoshop's type size); px = size × ppi / 72.
    public var size: Double = 36
    public var color: RGB = .black
    /// 1/1000 em, like Photoshop.
    public var tracking: Double = 0
    /// Points; nil = auto (120%).
    public var leading: Double?
    public var baselineShift: Double = 0
    public var allCaps = false
    public var underline = false
    // Character panel (phase 3); all optional in the file.
    public var kerning: TextKerning = .metrics
    /// Percent.
    public var horizontalScale: Double = 100
    public var verticalScale: Double = 100
    public var fauxBold = false
    public var fauxItalic = false
    public var smallCaps = false
    public var strikethrough = false
    /// OpenType features other than a new run's, a glyph picked in the Glyphs panel, and a variable
    /// font's axes by tag ("wght"): OpenType.swift. nil = none, and not written.
    public var openType: OpenTypeSettings?
    public var alternate: AlternateGlyph?
    public var axes: [String: Double]?
    /// The character style it has (TypeStyles.swift). nil = None.
    public var characterStyle: UUID?
    public init(_ text: String) { self.text = text }

    enum CodingKeys: String, CodingKey {
        case text, font, size, color, tracking, leading, baselineShift, allCaps, underline
        case kerning, horizontalScale, verticalScale, fauxBold, fauxItalic, smallCaps, strikethrough
        case openType, alternate, axes, characterStyle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        font = v(.font, font); size = v(.size, size).within(1e4); color = v(.color, color); tracking = v(.tracking, tracking).within(1e5)
        leading = ((try? c.decodeIfPresent(Double.self, forKey: .leading)) ?? nil)?.within(1e5)
        baselineShift = v(.baselineShift, baselineShift).within(1e5); allCaps = v(.allCaps, allCaps); underline = v(.underline, underline)
        kerning = v(.kerning, kerning); horizontalScale = v(.horizontalScale, horizontalScale).within(1e4); verticalScale = v(.verticalScale, verticalScale).within(1e4)
        fauxBold = v(.fauxBold, fauxBold); fauxItalic = v(.fauxItalic, fauxItalic); smallCaps = v(.smallCaps, smallCaps)
        strikethrough = v(.strikethrough, strikethrough)
        openType = (try? c.decodeIfPresent(OpenTypeSettings.self, forKey: .openType)) ?? nil
        alternate = (try? c.decodeIfPresent(AlternateGlyph.self, forKey: .alternate)) ?? nil
        axes = ((try? c.decodeIfPresent([String: Double].self, forKey: .axes)) ?? nil)?.filter { $0.value.isFinite }
        characterStyle = (try? c.decodeIfPresent(UUID.self, forKey: .characterStyle)) ?? nil
    }

    /// The run's character attributes without its text (runs with equal styles merge).
    public var style: TextRun { var r = self; r.text = ""; return r }
    public func sameStyle(_ o: TextRun) -> Bool { style == o.style }
}

public struct TextContent: Codable, Equatable, Hashable, Sendable {
    public var runs: [TextRun]
    /// Paragraph text box size in content px; nil = point text.
    public var boxWidth: Double?
    public var boxHeight: Double?
    /// Centre of the text's bounds on the canvas, with scale/rotation.
    public var transform: LayerTransform
    // Type menu (phase 3); optional in the file.
    public var orientation: TextOrientation = .horizontal
    public var antiAlias: TextAntiAlias = .sharp
    /// Paragraph panel settings, one per paragraph (text up to a return), in order. Lenient: a
    /// missing entry repeats the last one (see TextParagraphs.swift, which also has the layer-wide
    /// `alignment`, `indentLeft`… that read the first paragraph and set them all).
    public var paragraphs: [ParagraphStyle] = [ParagraphStyle()]
    /// Type ▸ Warp Text (phase 4): a live warp; the text stays editable. nil = none.
    public var warp: LayerWarp?
    /// Type on a path, or inside a shape (TypePath.swift). nil = ordinary type.
    public var path: TextPath?
    /// How it came from a PSD: shown as Photoshop drew it until it's changed (PSDType.swift).
    public var psd: PSDTypeSource?
    public init(runs: [TextRun], transform: LayerTransform) { self.runs = runs; self.transform = transform }
    public var plainText: String { runs.map(\.text).joined() }
    public var isParagraph: Bool { boxWidth != nil && boxHeight != nil }

    enum CodingKeys: String, CodingKey {
        case runs, boxWidth, boxHeight, alignment, transform
        case orientation, antiAlias, indentLeft, indentRight, indentFirst, spaceBefore, spaceAfter, hyphenate
        case paragraphs, warp, path, psd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runs = (try? c.decodeIfPresent([TextRun].self, forKey: .runs)) ?? []
        transform = try c.decode(LayerTransform.self, forKey: .transform)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        boxWidth = ((try? c.decodeIfPresent(Double.self, forKey: .boxWidth)) ?? nil)?.within(1e6)
        boxHeight = ((try? c.decodeIfPresent(Double.self, forKey: .boxHeight)) ?? nil)?.within(1e6)
        orientation = v(.orientation, orientation); antiAlias = v(.antiAlias, antiAlias)
        if let ps = (try? c.decodeIfPresent(LossyArray<ParagraphStyle>.self, forKey: .paragraphs))?.values, !ps.isEmpty {
            paragraphs = ps
        } else {
            // before per-paragraph settings: the layer-wide values apply to every paragraph
            var p = ParagraphStyle()
            p.alignment = v(.alignment, p.alignment)
            p.indentLeft = v(.indentLeft, p.indentLeft); p.indentRight = v(.indentRight, p.indentRight); p.indentFirst = v(.indentFirst, p.indentFirst)
            p.spaceBefore = v(.spaceBefore, p.spaceBefore); p.spaceAfter = v(.spaceAfter, p.spaceAfter); p.hyphenate = v(.hyphenate, p.hyphenate)
            paragraphs = [p]
        }
        warp = (try? c.decodeIfPresent(LayerWarp.self, forKey: .warp)) ?? nil
        path = (try? c.decodeIfPresent(TextPath.self, forKey: .path)) ?? nil
        psd = (try? c.decodeIfPresent(PSDTypeSource.self, forKey: .psd)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(runs, forKey: .runs)
        try c.encodeIfPresent(boxWidth, forKey: .boxWidth); try c.encodeIfPresent(boxHeight, forKey: .boxHeight)
        try c.encode(transform, forKey: .transform)
        try c.encode(orientation, forKey: .orientation); try c.encode(antiAlias, forKey: .antiAlias)
        try c.encode(paragraphStyles, forKey: .paragraphs)
        // the first paragraph's settings layer-wide too, for builds before per-paragraph settings
        let p = paragraphStyle(0)
        try c.encode(p.alignment, forKey: .alignment)
        try c.encode(p.indentLeft, forKey: .indentLeft); try c.encode(p.indentRight, forKey: .indentRight); try c.encode(p.indentFirst, forKey: .indentFirst)
        try c.encode(p.spaceBefore, forKey: .spaceBefore); try c.encode(p.spaceAfter, forKey: .spaceAfter); try c.encode(p.hyphenate, forKey: .hyphenate)
        try c.encodeIfPresent(warp, forKey: .warp)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(psd, forKey: .psd)
    }
}

public enum StrokeAlignment: String, Codable, CaseIterable, Sendable { case inside, center, outside }

public struct ShapeStroke: Codable, Equatable, Hashable, Sendable {
    public var color: RGB = .black
    public var width: Double = 3
    public var alignment: StrokeAlignment = .inside
    /// Dash and gap lengths in multiples of the width; empty = solid.
    public var dash: [Double] = []
    /// Line caps and corner joins (nil = Photoshop's defaults, butt and miter). See ShapeGeometry.swift.
    public var cap: StrokeCap?
    public var join: StrokeJoin?
    public init() {}
}

/// A live shape's editable geometry (Photoshop's Live Shape Properties), in content px.
public enum LiveShape: Codable, Equatable, Hashable, Sendable {
    /// Corner radii: top-left, top-right, bottom-right, bottom-left.
    case rectangle(width: Double, height: Double, radii: [Double])
    case ellipse(width: Double, height: Double)
    case polygon(radius: Double, sides: Int, starRatio: Double, cornerRadius: Double)
    case line(length: Double, weight: Double)
    /// Photoshop 2021+'s Triangle: apex at the top centre, corners rounded by `cornerRadius`.
    case triangle(width: Double, height: Double, cornerRadius: Double)
}

public struct ShapeContent: Codable, Equatable, Hashable, Sendable {
    /// The outline in content px (top-left of the shape's bounds = 0,0).
    public var path: VectorPath
    /// Set while the shape is still a live rectangle/ellipse/polygon/line.
    public var live: LiveShape?
    public var fill: FillContent?
    public var stroke: ShapeStroke?
    public var transform: LayerTransform
    /// Line shapes: arrowheads (part of the live line; see ShapeGeometry.swift).
    public var arrows: LineArrows?
    /// From a PSD: Photoshop's own pixels, shown until the shape is changed (PSDShape.swift).
    public var psd: PSDShapeSource?
    public init(path: VectorPath, live: LiveShape? = nil, fill: FillContent? = FillContent(.solid(.black)),
                stroke: ShapeStroke? = nil, transform: LayerTransform) {
        self.path = path; self.live = live; self.fill = fill; self.stroke = stroke; self.transform = transform
    }
}

public struct GroupContent: Codable, Equatable, Sendable {
    /// Bottom to top.
    public var children: [DocLayer]
    /// Photoshop's Pass Through blend (the default for groups). When off, `DocLayer.blend` applies
    /// to the group's isolated composite.
    public var passThrough = true
    /// Folded in the Layers panel.
    public var collapsed = false
    /// Set on an artboard (a top-level group with its own rectangle; Artboards.swift).
    public var artboard: Artboard?
    public init(children: [DocLayer] = []) { self.children = children }
    /// Every property is here; a group's children can be groups, so there's room for them first.
    public static func == (a: GroupContent, b: GroupContent) -> Bool {
        a.passThrough == b.passThrough && a.collapsed == b.collapsed && a.artboard == b.artboard && StackRoom.with { a.children == b.children }
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        children = (try? c.decodeIfPresent(LossyArray<DocLayer>.self, forKey: .children))?.values ?? []
        passThrough = (try? c.decodeIfPresent(Bool.self, forKey: .passThrough)) ?? true
        collapsed = (try? c.decodeIfPresent(Bool.self, forKey: .collapsed)) ?? false
        artboard = try? c.decodeIfPresent(Artboard.self, forKey: .artboard)
    }
}

// MARK: - Masks on layers

/// A layer mask: today's `Mask`, plus Photoshop's enable/link switches and feather.
public struct LayerMask: Codable, Equatable, Hashable, Sendable {
    public var mask: Mask
    public var enabled = true
    /// Linked masks live in the layer's own space and move with it; unlinked masks in canvas space.
    public var linked = true
    /// Gaussian feather, px at 100%.
    public var feather: Double = 0
    /// How each frozen `.raster` item was made (keyed by raster id), so Recompute can re-run it.
    public var recipes: [String: MaskShape] = [:]
    public init(_ mask: Mask = Mask(), linked: Bool = true) { self.mask = mask; self.linked = linked }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mask = try c.decode(Mask.self, forKey: .mask)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        linked = (try? c.decodeIfPresent(Bool.self, forKey: .linked)) ?? true
        feather = (try? c.decodeIfPresent(Double.self, forKey: .feather)) ?? 0
        recipes = (try? c.decodeIfPresent([String: MaskShape].self, forKey: .recipes)) ?? [:]
    }
}

public struct VectorMask: Codable, Equatable, Hashable, Sendable {
    /// Canvas px when unlinked; the layer's content px when linked.
    public var path: VectorPath
    public var enabled = true
    public var linked = true
    public var density: Double = 1
    public var feather: Double = 0
    /// Reveal outside the path instead of inside.
    public var invert = false
    public init(path: VectorPath) { self.path = path }
}

// MARK: - Layer styles (Photoshop's fx)

// `LayerStyle`, its style structs and `BlendIf` live in LayerStyleModel.swift.

// MARK: - Tree helpers

extension PhotonDocument {
    /// Every layer, depth first, bottom to top (a group comes after its children).
    public var allLayers: [DocLayer] {
        func walk(_ ls: [DocLayer]) -> [DocLayer] { ls.flatMap { walk($0.children) + [$0] } }
        return walk(layers)
    }

    public func layer(_ id: UUID) -> DocLayer? { allLayers.first { $0.id == id } }

    /// The group holding `id` (nil = top level), and its index there.
    public func location(of id: UUID) -> (parent: UUID?, index: Int)? {
        func find(_ ls: [DocLayer], _ parent: UUID?) -> (UUID?, Int)? {
            if let i = ls.firstIndex(where: { $0.id == id }) { return (parent, i) }
            for l in ls where l.isGroup { if let r = find(l.children, l.id) { return r } }
            return nil
        }
        return find(layers, nil).map { (parent: $0.0, index: $0.1) }
    }

    /// The siblings list that holds `parent`'s children (top level for nil).
    public func children(of parent: UUID?) -> [DocLayer] {
        guard let parent else { return layers }
        return layer(parent)?.children ?? []
    }

    /// Changes one layer in place. Returns false if there's no such layer.
    @discardableResult
    public mutating func update(_ id: UUID, _ change: (inout DocLayer) -> Void) -> Bool {
        func walk(_ ls: inout [DocLayer]) -> Bool {
            for i in ls.indices {
                if ls[i].id == id { change(&ls[i]); return true }
                if case .group(var g) = ls[i].content, walk(&g.children) { ls[i].content = .group(g); return true }
            }
            return false
        }
        return walk(&layers)
    }

    /// Replaces the children list of `parent` (top level for nil).
    public mutating func setChildren(of parent: UUID?, _ children: [DocLayer]) {
        guard let parent else { layers = children; return }
        update(parent) { l in if case .group(var g) = l.content { g.children = children; l.content = .group(g) } }
    }

    /// Removes and returns a layer (and its children, for a group).
    @discardableResult
    public mutating func remove(_ id: UUID) -> DocLayer? {
        guard let loc = location(of: id) else { return nil }
        var sibs = children(of: loc.parent)
        let l = sibs.remove(at: loc.index)
        setChildren(of: loc.parent, sibs)
        return l
    }

    /// Inserts directly above `above` (in its group), or at the top of `parent`/the document.
    public mutating func insert(_ layer: DocLayer, above: UUID? = nil, inGroup parent: UUID? = nil) {
        if let above, let loc = location(of: above) {
            var sibs = children(of: loc.parent)
            sibs.insert(layer, at: loc.index + 1)
            setChildren(of: loc.parent, sibs)
        } else {
            var sibs = children(of: parent)
            sibs.append(layer)
            setChildren(of: parent, sibs)
        }
    }

    /// The layer below `id` among its siblings (what a clipped layer clips to is the nearest
    /// unclipped one below).
    public func clippingBase(of id: UUID) -> DocLayer? {
        guard let loc = location(of: id) else { return nil }
        let sibs = children(of: loc.parent)
        var i = loc.index - 1
        while i >= 0 { if !sibs[i].clipped { return sibs[i] }; i -= 1 }
        return nil
    }

    /// A name not yet used, like Photoshop's "Layer 3".
    public func uniqueName(_ base: String) -> String {
        let names = Set(allLayers.map(\.name))
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Photoshop's numbering for new pixel layers: "Layer 1", "Layer 2"…
    public func nextLayerName() -> String {
        let names = Set(allLayers.map(\.name))
        var n = 1
        while names.contains("Layer \(n)") { n += 1 }
        return "Layer \(n)"
    }
}

extension DocLayer {
    /// The content's own size (px), the space linked masks and erase strokes are normalised to.
    /// Full-canvas kinds (adjustment, fill, group) use the canvas.
    public func contentSize(canvas: DocCanvas) -> CGSize {
        switch content {
        case .image(let i): i.contentSize
        case .paint(let p): p.contentSize
        case .shape(let s): s.path.bounds.size == .zero ? CGSize(width: 1, height: 1) : s.path.bounds.size
        case .text(let t):
            CGSize(width: t.boxWidth ?? 1, height: t.boxHeight ?? 1)   // point text: measured by the renderer
        default: CGSize(width: canvas.width, height: canvas.height)
        }
    }
}
