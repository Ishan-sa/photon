import CoreGraphics
import CoreImage
import Foundation

public enum SelectionModify: Equatable, Sendable {
    case expand(Double), contract(Double), feather(Double), smooth(Double), border(Double)

    /// From the sheet's kind ("expand", "contract", "feather", "smooth", "border").
    public init?(kind: String, amount: Double) {
        switch kind {
        case "expand": self = .expand(amount)
        case "contract": self = .contract(amount)
        case "feather": self = .feather(amount)
        case "smooth": self = .smooth(amount)
        case "border": self = .border(amount)
        default: return nil
        }
    }

    public var amount: Double {
        switch self { case .expand(let a), .contract(let a), .feather(let a), .smooth(let a), .border(let a): a }
    }

    /// The History step's name, as Photoshop has it.
    public var label: String {
        switch self {
        case .expand: "Expand"
        case .contract: "Contract"
        case .feather: "Feather"
        case .smooth: "Smooth"
        case .border: "Border"
        }
    }

    /// Applies to a bitmap whose pixels are `k` canvas px each.
    public func apply(_ s: SelectionMatte, k: Double) -> SelectionMatte {
        let a = amount * k
        switch self {
        case .expand: return SelectionMorphology.expand(s, by: a)
        case .contract: return SelectionMorphology.contract(s, by: a)
        case .feather: return SelectionMorphology.feather(s, radius: a)
        case .smooth: return SelectionMorphology.smooth(s, radius: max(1, Int(a.rounded())))
        case .border: return SelectionMorphology.border(s, width: a)
        }
    }
}

/// Pixel jobs for the smart selections: plain functions on values, so they run off the main thread.
/// The app's tools and `doc selection` (photon-cli, MCP) run the same ones.
public enum SmartSelectionEngine {
    /// Long edge Magic Wand and Color Range work at.
    public static let wandEdge: CGFloat = 2048
    /// Long edge Quick Selection works at (it runs while you drag).
    public static let quickEdge: CGFloat = 1024
    /// Long edge Select ▸ Modify works at (like frozen AI masks).
    public static let modifyEdge: CGFloat = 2048

    public static func size(_ c: DocCanvas, maxEdge: CGFloat) -> (w: Int, h: Int, k: CGFloat) {
        let W = CGFloat(c.width), H = CGFloat(c.height)
        let k = min(1, maxEdge / max(W, H, 1))
        return (max(1, Int((W * k).rounded())), max(1, Int((H * k).rounded())), k)
    }

    /// What the tools sample: the composite, or one layer (on transparency), in sRGB at ≤ `maxEdge`.
    public static func source(doc: PhotonDocument, renderer: DocumentRenderer, layer: UUID?, maxEdge: CGFloat) -> RGBABitmap {
        let s = size(doc.canvas, maxEdge: maxEdge)
        let img = layer.map { renderer.render(doc, layers: [$0], scale: s.k) } ?? renderer.render(doc, scale: s.k)
        return RGBABitmap(ciImage: img.cropped(to: CGRect(x: 0, y: 0, width: s.w, height: s.h)))
    }

    /// The selection `sel` (canvas-normalised) as a `w × h` matte (via `DocumentSelection`).
    public static func bitmap(_ sel: Mask, doc: PhotonDocument, renderer: DocumentRenderer, width w: Int, height h: Int) -> SelectionMatte {
        SelectionMatte(DocumentSelection.bitmap(sel, width: w, height: h, rasters: DocumentSelection.rasters(renderer.package), deep: doc.canvas.deepMasks))
    }

    /// Freezes the matte as a selection raster (in the package's masks/ and in memory, so the live
    /// selection survives garbage collection) and returns its id.
    public static func freeze(_ s: SelectionMatte, into package: DocumentPackage) throws -> String {
        try DocumentSelection.freeze(s.bitmap(deep: package.deepMasks), into: package)
    }

    /// A selection made of one frozen raster.
    public static func mask(_ id: String) -> Mask { Mask(base: 0, items: [MaskItem(.add, .raster(id: id))]) }

    /// A grey picture of a selection (white = selected), for previews.
    public static func greyImage(_ s: SelectionMatte) -> CGImage? { s.cgImage() }

    /// The selection as a translucent tint (blue, or red for subtracting), for live previews.
    public static func tint(_ s: SelectionMatte, subtract: Bool) -> CGImage? {
        let n = s.width * s.height
        guard n > 0 else { return nil }
        var px = [UInt8](repeating: 0, count: n * 4)
        let (r, g, b): (Float, Float, Float) = subtract ? (235, 60, 60) : (40, 140, 255)
        s.values.withUnsafeBufferPointer { v in
            px.withUnsafeMutableBufferPointer { p in
                for i in 0..<n where v[i] > 0 {
                    let a = v[i] * 0.45
                    p[i * 4] = UInt8(r * a); p[i * 4 + 1] = UInt8(g * a); p[i * 4 + 2] = UInt8(b * a); p[i * 4 + 3] = UInt8(255 * a)
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: s.width, height: s.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: s.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: The selections

    /// Magic Wand at canvas px `p` on `src` (the canvas at any scale). Nil off the canvas.
    public static func wand(_ src: RGBABitmap, at p: CGPoint, canvas c: DocCanvas, tolerance: Double, contiguous: Bool, antiAlias: Bool) -> SelectionMatte? {
        let x = Int((p.x * CGFloat(src.width) / CGFloat(c.width)).rounded(.down))
        let y = Int((p.y * CGFloat(src.height) / CGFloat(c.height)).rounded(.down))
        guard x >= 0, y >= 0, x < src.width, y < src.height else { return nil }
        let s = MagicWand.select(src, x: x, y: y, tolerance: Int(tolerance.rounded()), contiguous: contiguous)
        return antiAlias ? s.antialiased() : s
    }

    /// Select ▸ Modify on a canvas-normalised selection (amounts are canvas px).
    public static func modified(_ sel: Mask, _ m: SelectionModify, doc: PhotonDocument, renderer: DocumentRenderer) -> SelectionMatte {
        let s = size(doc.canvas, maxEdge: modifyEdge)
        return m.apply(bitmap(sel, doc: doc, renderer: renderer, width: s.w, height: s.h), k: Double(s.k))
    }

    /// Select ▸ Color Range on `src`.
    public static func colorRange(_ src: RGBABitmap, mode: ColorRangeSelect.Mode, add: [RGB], subtract: [RGB], fuzziness: Double, invert: Bool) -> SelectionMatte {
        ColorRangeSelect.select(LabImage(src), mode: mode, add: add.map(LabImage.lab), subtract: subtract.map(LabImage.lab),
                                fuzziness: fuzziness, invert: invert)
    }

    /// Select ▸ Focus Area on the composite (or one layer): what's sharp.
    public static func focusArea(doc: PhotonDocument, renderer: DocumentRenderer, layer: UUID?, settings: FocusAreaSettings, strokes: [FocusAreaStroke] = []) -> SelectionMatte {
        FocusArea(source(doc: doc, renderer: renderer, layer: layer, maxEdge: FocusArea.workEdge))
            .select(settings, picture: source(doc: doc, renderer: renderer, layer: layer, maxEdge: DocumentSelection.rasterMaxEdge), canvasWidth: doc.canvas.width, strokes: strokes)
    }

    /// An AI selection (subject, sky, an object…) of the composite, and a note when Select
    /// Subject's engine fell back to another.
    public static func ai(_ shape: MaskShape, doc: PhotonDocument, renderer: DocumentRenderer, subject: SubjectEngineChoice) async -> (SelectionMatte, String?) {
        let s = size(doc.canvas, maxEdge: DocumentMasks.frozenMaxEdge)
        let base = renderer.render(doc, scale: s.k).cropped(to: CGRect(x: 0, y: 0, width: s.w, height: s.h))
        let (grey, notice) = await DocumentMasks.compute(shape, base: base, key: UUID().uuidString, subject: subject)
        return (SelectionMatte(ciImage: grey.cropped(to: base.extent)), notice)
    }

    /// One Quick Selection stroke through canvas px `points` with a brush of `radius` canvas px.
    public static func quick(_ src: RGBABitmap, points: [CGPoint], radius: Double, canvas c: DocCanvas) -> SelectionMatte? {
        let engine = QuickSelection(src)
        var last: CGPoint?
        engine.brush(points, radius: radius, k: Double(src.width) / Double(max(1, c.width)), from: &last)
        return engine.hasSeeds ? QuickSelection.cleanUp(engine.regrow()) : nil
    }

    /// What ⌘-clicking a layer's thumbnails loads.
    public enum LayerPart: String, CaseIterable, Sendable { case pixels, mask, vectorMask }

    /// A layer's transparency, layer mask or vector mask as a selection (white = selected) at
    /// `DocumentSelection.rasterSize`; nil when the layer has no such mask.
    public static func layer(_ id: UUID, part: LayerPart, doc d: PhotonDocument, renderer: DocumentRenderer) -> CIImage? {
        guard let layer = d.layer(id) else { return nil }
        let r = DocumentSelection.rasterSize(canvas: d.size)
        let k = CGFloat(r.width) / d.size.width
        var grey: CIImage?
        if part == .vectorMask {
            grey = renderer.vectorMaskImage(id, in: d, scale: k)
        } else if part == .mask || layer.content.transform == nil {
            if let m = renderer.maskImage(id, in: d, scale: k) { grey = m }
            else if part == .pixels { grey = DocumentSelection.image(DocumentSelection.all, width: r.width, height: r.height, rasters: nil) }
        } else {
            grey = DocumentSelection.alphaAsGrey(renderer.render(d, layers: [id], scale: k))
        }
        return grey?.composited(over: CIImage(color: .black)).cropped(to: CGRect(x: 0, y: 0, width: r.width, height: r.height))
    }
}

extension QuickSelection {
    /// Brushes along `points` (canvas px; `k` bitmap px each) with dabs a third of the radius
    /// apart, going on from `last` (the stroke so far).
    public func brush(_ points: [CGPoint], radius: Double, k: Double, from last: inout CGPoint?) {
        let r = radius * k, step = max(1, radius * 0.35)
        for p in points {
            guard let l = last else { addDab(x: p.x * k, y: p.y * k, radius: r); last = p; continue }
            let d = hypot(p.x - l.x, p.y - l.y)
            guard d >= step else { continue }
            let n = Int((d / step).rounded(.up))
            for i in 1...n {
                let t = Double(i) / Double(n)
                addDab(x: (l.x + (p.x - l.x) * t) * k, y: (l.y + (p.y - l.y) * t) * k, radius: r)
            }
            last = p
        }
    }
}
