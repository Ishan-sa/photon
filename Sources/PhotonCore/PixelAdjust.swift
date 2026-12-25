import CoreGraphics
import CoreImage
import Foundation

// Image ▸ Adjustments ▸ Replace Color…, Match Color… and Equalize. Unlike the other adjustments
// these change a layer's pixels, as they do in Photoshop (none of them can be an adjustment layer
// or a smart filter there), so each writes a new bitmap for the layer, in the document's profile
// at its depth. A selection limits them, soft edges included; masks, styles, opacity and smart
// filters stay as they were.

public enum PixelAdjustError: Error, LocalizedError, Equatable {
    case smartObject(String)
    case mustRasterize(String, String)
    case locked(String)
    case noPixels(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .smartObject: "This smart object must be rasterized before proceeding. Edit contents will no longer be available."
        case .mustRasterize(let n, let kind): "Could not complete your request because the \(kind) layer “\(n)” must be rasterized first."
        case .locked(let n): "Could not complete your request because the layer “\(n)” is locked."
        case .noPixels(let n): "Could not complete your request because “\(n)” has no pixels to change."
        case .failed(let s): s
        }
    }
}

public enum PixelAdjust {
    /// What stops the commands on `l`; nil = they can run.
    public static func blocker(_ l: DocLayer) -> PixelAdjustError? {
        if l.locks.all || l.locks.pixels, !l.isBackground { return .locked(l.name) }
        switch l.content {
        case .paint: return nil
        case .image: return .smartObject(l.name)
        case .text: return .mustRasterize(l.name, "type")
        case .shape: return .mustRasterize(l.name, "shape")
        case .fill: return .mustRasterize(l.name, "fill")
        case .adjustment, .group: return .noPixels(l.name)
        }
    }

    /// A layer's own pixels as linear light (extended sRGB, unpremultiplied RGBA floats, rows top
    /// first): every profile and depth goes through one form, with colours outside sRGB kept.
    public struct Pixels: Sendable {
        public var width: Int, height: Int
        public var px: [Float]
        /// Where they sit on the canvas (canvas px, top-left origin) and px per canvas px.
        public var frame: CGRect
        public var scale: CGFloat
        public var count: Int { width * height }
        @inline(__always) public func rgb(_ i: Int) -> SIMD3<Float> { SIMD3(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) }

        /// The colour at a pixel (the mean of the 3 × 3 around it) in the compositor's numbers: what
        /// an eyedropper picks up.
        public func sample(_ x: Int, _ y: Int) -> RGB {
            var c = SIMD3<Float>(), n: Float = 0
            for yy in max(0, y - 1)...min(height - 1, y + 1) { for xx in max(0, x - 1)...min(width - 1, x + 1) where px[(yy * width + xx) * 4 + 3] > 0 {
                c += rgb(yy * width + xx); n += 1
            } }
            c /= max(n, 1)
            return RGB(Double(encode(c.x)), Double(encode(c.y)), Double(encode(c.z)))
        }
    }

    /// An image file's pixels (Match Color's source for agents).
    public static func read(file: URL, maxEdge: CGFloat) throws -> Pixels {
        let img = Pipeline.render(try DocumentFactory.loadSource(file), EditSettings(), maxDimension: maxEdge)
        guard !img.extent.isInfinite, img.extent.width >= 1 else { throw PixelAdjustError.failed("“\(file.lastPathComponent)” couldn't be read.") }
        let i = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        return read(i, frame: i.extent, maxEdge: maxEdge)
    }

    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    /// The area a layer's new bitmap covers: the canvas and whatever the layer has past it.
    static func frame(_ l: DocLayer, in doc: PhotonDocument) -> CGRect {
        var f = doc.canvasRect
        if let b = DocumentRenderer.bounds(of: l, in: doc) { f = f.union(b.integral) }
        return f
    }

    /// Reads `l`'s pixels (its masks, styles and filters aside) at full size, or with the long
    /// edge at most `maxEdge` (dialog previews and statistics).
    public static func read(_ l: DocLayer, in doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat = .infinity) -> Pixels {
        let f = frame(l, in: doc)
        let img = DocumentPixelMove.layerPixels([l], frame: f, in: doc, renderer: renderer)
        return read(img, frame: f, maxEdge: maxEdge)
    }

    /// The merged document's pixels (Match Color's Merged source).
    public static func readMerged(_ doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat = .infinity) -> Pixels {
        let k = min(1, maxEdge / max(doc.size.width, doc.size.height, 1))
        return read(renderer.render(doc, scale: k), frame: doc.canvasRect, maxEdge: .infinity, scale: k)
    }

    static func read(_ img: CIImage, frame f: CGRect, maxEdge: CGFloat, scale: CGFloat = 1) -> Pixels {
        let k = min(1, maxEdge / max(img.extent.width, img.extent.height, 1))
        var img = img
        if k < 1 {
            img = img.clampedToExtent().applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: 1 / k]).cropped(to: img.extent)
                .transformed(by: CGAffineTransform(scaleX: k, y: k))
        }
        let w = max(1, Int(img.extent.width.rounded(.down))), h = max(1, Int(img.extent.height.rounded(.down)))
        var px = [Float](repeating: 0, count: w * h * 4)
        DocumentRenderer.context.render(img, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                                        format: .RGBAf, colorSpace: linear)
        for i in 0..<(w * h) {
            let a = px[i * 4 + 3]
            guard a > 0, a < 1 else { continue }
            px[i * 4] /= a; px[i * 4 + 1] /= a; px[i * 4 + 2] /= a
        }
        return Pixels(width: w, height: h, px: px, frame: f, scale: k * scale)
    }

    /// The selection over `p`'s pixels, 0…1; nil = everything.
    public static func selection(_ sel: Mask?, over p: Pixels, in doc: PhotonDocument, package: DocumentPackage) -> [Float]? {
        guard let sel else { return nil }
        let grey = DocumentPixelMove.selectionImage(sel, frame: p.frame, in: doc, package: package)
        let small = p.scale < 1 ? grey.transformed(by: CGAffineTransform(scaleX: p.scale, y: p.scale)) : grey
        var out = [Float](repeating: 0, count: p.count)
        DocumentRenderer.context.render(small, toBitmap: &out, rowBytes: p.width * 4, bounds: CGRect(x: 0, y: 0, width: p.width, height: p.height),
                                        format: .Rf, colorSpace: nil)
        return out
    }

    /// `new` where the selection is, `old` elsewhere.
    static func mix(_ old: Pixels, _ new: Pixels, _ sel: [Float]?) -> Pixels {
        guard let sel else { return new }
        var out = new
        // between the two in the encoded numbers, where Photoshop mixes a feathered edge
        for i in 0..<old.count where sel[i] < 1 {
            let k = min(max(sel[i], 0), 1)
            for c in 0..<3 {
                let j = i * 4 + c
                out.px[j] = k <= 0 ? old.px[j] : decode(encode(old.px[j]) + (encode(new.px[j]) - encode(old.px[j])) * k)
            }
        }
        return out
    }

    @inline(__always) static func encode(_ v: Float) -> Float {
        let a = abs(v), e = a <= 0.0031308 ? a * 12.92 : 1.055 * powf(a, 1 / 2.4) - 0.055
        return v < 0 ? -e : e
    }
    @inline(__always) static func decode(_ v: Float) -> Float {
        let a = abs(v), d = a <= 0.04045 ? a / 12.92 : powf((a + 0.055) / 1.055, 2.4)
        return v < 0 ? -d : d
    }

    /// As an image over (0, 0, width, height), Core Image's way up.
    public static func image(_ p: Pixels) -> CIImage {
        var px = p.px
        for i in 0..<p.count where px[i * 4 + 3] < 1 { let a = px[i * 4 + 3]; px[i * 4] *= a; px[i * 4 + 1] *= a; px[i * 4 + 2] *= a }
        return CIImage(bitmapData: px.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: p.width * 16,
                       size: CGSize(width: p.width, height: p.height), format: .RGBAf, colorSpace: linear)
    }

    /// Puts full-size pixels back as the layer's bitmap, at the document's profile and depth.
    static func write(_ p: Pixels, to id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { return }
        let f = doc.canvas.pixelFormat
        var img = image(p)
        if doc.canvas.hasPlanes {
            // what the command left alone keeps its inks; the rest is separated
            let was = read(l, in: doc, renderer: renderer)
            if was.count == p.count {
                var changed = [Float](repeating: 0, count: p.count)
                for i in 0..<p.count {
                    let j = i * 4
                    if p.px[j] != was.px[j] || p.px[j + 1] != was.px[j + 1] || p.px[j + 2] != was.px[j + 2] || p.px[j + 3] != was.px[j + 3] { changed[i] = 1 }
                }
                img = DocumentPixelMove.layerPixels([l], frame: p.frame, in: doc, renderer: renderer).keepingInk(with: img) {
                    DocKernels.mix($0, $1, mask: grey(changed, p), opacity: 1, extent: CGRect(x: 0, y: 0, width: p.width, height: p.height))
                }
            }
        }
        guard let cg = DocumentPixels.cgImage(img, f) else { throw PixelAdjustError.failed("Couldn't render the layer's pixels.") }
        let asset = try renderer.package.addAsset(image: cg, format: f)
        try place(asset, p, on: l, in: &doc, renderer: renderer)
    }

    /// One value a pixel, as a grey picture's red.
    static func grey(_ v: [Float], _ p: Pixels) -> CIImage {
        CIImage(bitmapData: v.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: p.width * 4, size: CGSize(width: p.width, height: p.height), format: .Rf, colorSpace: nil)
    }

    static func place(_ asset: String, _ p: Pixels, on l: DocLayer, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        let id = l.id
        let content = LayerContent.paint(PaintContent(width: p.width, height: p.height,
                                                      transform: LayerTransform(x: Double(p.frame.midX), y: Double(p.frame.midY)), bitmapAssetID: asset))
        let out = try DocumentPixelMove.replacingContent(l, with: content, in: doc, package: renderer.package)
        doc.update(id) { $0 = out }
    }

    /// One command on a layer's pixels.
    public enum Operation: Equatable, Sendable {
        case replaceColor(ReplaceColor)
        case matchColor(MatchColor)
        case equalize(EqualizeArea)
        case matting(Matting)

        /// The History step, as Photoshop names it.
        public var label: String {
            switch self {
            case .replaceColor: "Replace Color"
            case .matchColor: "Match Color"
            case .equalize: "Equalize"
            case .matting(let m): m.label
            }
        }
        /// Not in a Grayscale document (Equalize and Matting are).
        public var needsColor: Bool { switch self { case .equalize, .matting: false; default: true } }
    }

    /// The new pixels for `p` (any size), before the selection limits them.
    static func result(_ op: Operation, _ p: Pixels, selection sel: [Float]?, in doc: PhotonDocument) -> Pixels {
        switch op {
        case .replaceColor(let r): return mix(p, r.apply(to: p, space: doc.canvas.colorSpace), sel)
        case .matchColor(let m): return mix(p, m.apply(to: p, selection: sel), m.ignoreSelection ? nil : sel)
        case .equalize(let area):
            let new = Equalize.apply(p, measured: sel, space: doc.canvas.colorSpace, bits: doc.canvas.bitDepth)
            return mix(p, new, area == .selectedAreaOnly ? sel : nil)
        case .matting(let m): return mix(p, m.apply(to: p), sel)
        }
    }

    /// Runs a command on layer `id` at full size. Smart objects are refused, as Photoshop refuses
    /// them; `rasterize` turns one into pixels first (what its alert offers).
    public static func apply(_ op: Operation, to id: UUID, selection: Mask? = nil, rasterize: Bool = false,
                             in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { throw PixelAdjustError.failed("No such layer.") }
        if doc.canvas.isFloat { throw FloatDocumentError.command(op.label) }
        if doc.canvas.isGray, op.needsColor { throw NeedsColor(op.label) }
        if doc.canvas.hasPlanes, op.label == "Match Color" { throw NeedsColor(op.label, in: doc.canvas.colorSpace) }
        if let b = blocker(l) {
            switch b {
            case .smartObject, .mustRasterize:
                guard rasterize else { throw b }
                try LayerRasterize.content(id, in: &doc, renderer: renderer)
            default: throw b
            }
        }
        guard let cur = doc.layer(id) else { return }
        if doc.canvas.hasPlanes, case .equalize(let area) = op { return try equalizeInks(cur, area, selection, in: &doc, renderer: renderer) }
        let p = read(cur, in: doc, renderer: renderer)
        let sel = self.selection(selection, over: p, in: doc, package: renderer.package)
        if doc.canvas.hasPlanes, case .replaceColor(let r) = op { return try replaceInks(cur, r, p, sel, in: &doc, renderer: renderer) }
        try write(result(op, p, selection: sel, in: doc), to: id, in: &doc, renderer: renderer)
    }

    /// Equalize on a CMYK layer: one curve for its four inks. On a Lab one: Lightness.
    private static func equalizeInks(_ l: DocLayer, _ area: EqualizeArea, _ selection: Mask?, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        let f = frame(l, in: doc), b = renderer.package, bits = doc.canvas.bitDepth
        guard let profile = doc.canvas.colorSpace.ink, let own = DocumentPixelMove.layerPixels([l], frame: f, in: doc, renderer: renderer).carriedInk else { return }
        let p = (profile.isLab ? [own.cmy] : [own.cmy, own.k]).map { read($0, frame: f, maxEdge: .infinity) }
        let sel = self.selection(selection, over: p[0], in: doc, package: b)
        guard let lut = Equalize.curve(p, channels: profile.isLab ? [1] : [3, 1], measured: sel, bits: bits) else { return }
        let done = p.map { half -> CIImage in
            var out = half
            for i in 0..<half.count {
                let k = area == .selectedAreaOnly ? (sel?[i] ?? 1) : 1
                for c in 0..<(profile.isLab ? 1 : 3) { let v = half.px[i * 4 + c]; out.px[i * 4 + c] = v + (Equalize.at(lut, v) - v) * k }
            }
            return image(out)
        }
        guard let cg = DocumentPixels.cgImage(InkPicture(cmy: done[0], k: done[done.count - 1], profile: profile).look, doc.canvas.pixelFormat) else {
            throw PixelAdjustError.failed("Couldn't render the layer's pixels.")
        }
        try place(try b.addAsset(image: cg, format: doc.canvas.pixelFormat), p[0], on: l, in: &doc, renderer: renderer)
    }

    /// Replace Color on a CMYK or Lab layer: the colours are found by how they look, and the numbers
    /// moved as Hue/Saturation moves them there. Black ink takes Lightness alone.
    private static func replaceInks(_ l: DocLayer, _ r: ReplaceColor, _ look: Pixels, _ sel: [Float]?, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let profile = doc.canvas.colorSpace.ink, let own = DocumentPixelMove.layerPixels([l], frame: look.frame, in: doc, renderer: renderer).carriedInk else { return }
        var amount = r.selection(look)
        if let sel { for i in amount.indices { amount[i] *= min(max(sel[i], 0), 1) } }
        var light = ReplaceColor()
        light.lightness = r.lightness
        func moved(_ plane: CIImage, _ f: (SIMD3<Float>) -> SIMD3<Float>) -> CIImage {
            var p = read(plane, frame: look.frame, maxEdge: .infinity)
            for i in 0..<min(p.count, amount.count) where amount[i] > 0 {
                let c = p.rgb(i), q = c + (f(c) - c) * amount[i]
                p.px[i * 4] = q.x; p.px[i * 4 + 1] = q.y; p.px[i * 4 + 2] = q.z
            }
            return image(p)
        }
        let cmy = moved(own.cmy) { profile.isLab ? r.shiftLab($0) : r.shift($0) }
        let k = own.k === own.cmy ? cmy : r.lightness == 0 ? own.k : moved(own.k) { light.shift($0) }
        guard let cg = DocumentPixels.cgImage(InkPicture(cmy: cmy, k: k, profile: profile).look, doc.canvas.pixelFormat) else {
            throw PixelAdjustError.failed("Couldn't render the layer's pixels.")
        }
        try place(try renderer.package.addAsset(image: cg, format: doc.canvas.pixelFormat), look, on: l, in: &doc, renderer: renderer)
    }

    /// A dialog's preview: the layer's pixels at ≤ `maxEdge` with the command, over their frame.
    public static func preview(_ op: Operation, _ p: Pixels, selection sel: [Float]?, in doc: PhotonDocument) -> Pixels {
        result(op, p, selection: sel, in: doc)
    }
}

// MARK: - Equalize

/// Equalize's dialog, shown when there is a selection.
public enum EqualizeArea: String, Codable, CaseIterable, Sendable {
    case selectedAreaOnly, entireImage
    public var label: String {
        switch self {
        case .selectedAreaOnly: "Equalize selected area only"
        case .entireImage: "Equalize entire image based on selected area"
        }
    }
}

/// Spreads the tones evenly: the darkest value becomes black, the lightest white and the ones
/// between are placed by how many pixels are below them. One curve for all three channels, made
/// from their histograms together, so colours keep their balance.
enum Equalize {
    /// The curve for some pictures' numbers counted together, the first `channels` of each.
    static func curve(_ all: [PixelAdjust.Pixels], channels: [Int], measured sel: [Float]?, bits: Int) -> [Float]? {
        let levels = bits == 16 ? 65_536 : 256, top = Float(levels - 1)
        var hist = [Double](repeating: 0, count: levels)
        for (p, n) in zip(all, channels) {
            for i in 0..<p.count where p.px[i * 4 + 3] > 0 && (sel == nil || sel![i] >= 0.5) {
                for c in 0..<n { hist[Int((min(max(p.px[i * 4 + c], 0), 1) * top).rounded())] += 1 }
            }
        }
        guard let first = hist.firstIndex(where: { $0 > 0 }), let last = hist.lastIndex(where: { $0 > 0 }), last > first else { return nil }
        let base = hist[first], span = hist.reduce(0, +) - base
        var below = 0.0
        return hist.indices.map { i in below += hist[i]; return i < first ? 0 : Float((below - base) / span) }
    }
    static func at(_ lut: [Float], _ v: Float) -> Float {
        let x = min(max(v, 0), 1) * Float(lut.count - 1), a = min(Int(x), lut.count - 2)
        return lut[a] + (lut[a + 1] - lut[a]) * (x - Float(a))
    }

    static func apply(_ p: PixelAdjust.Pixels, measured sel: [Float]?, space: DocColorSpace, bits: Int) -> PixelAdjust.Pixels {
        // the document's own numbers: what its histogram counts
        var n = Numbers(p, space: space)
        let levels = bits == 16 ? 65_536 : 256
        var hist = [Double](repeating: 0, count: levels)
        let top = Float(levels - 1)
        for i in 0..<p.count where p.px[i * 4 + 3] > 0 && (sel == nil || sel![i] >= 0.5) {
            for c in 0..<3 { hist[Int((min(max(n.v[i * 3 + c], 0), 1) * top).rounded())] += 1 }
        }
        let total = hist.reduce(0, +)
        guard total > 0, let first = hist.firstIndex(where: { $0 > 0 }), let last = hist.lastIndex(where: { $0 > 0 }), last > first else { return p }
        // the curve: 0 at the darkest level there is, 1 at the lightest
        var lut = [Float](repeating: 0, count: levels), below = 0.0
        let base = hist[first], span = total - base
        for i in 0..<levels {
            below += hist[i]
            lut[i] = i < first ? 0 : Float((below - base) / span)
        }
        for i in 0..<p.count {
            for c in 0..<3 {
                let x = min(max(n.v[i * 3 + c], 0), 1) * top
                let a = min(Int(x), levels - 2)
                n.v[i * 3 + c] = lut[a] + (lut[a + 1] - lut[a]) * (x - Float(a))
            }
        }
        return n.pixels(like: p)
    }
}

/// A picture's numbers in a document profile (gamma-encoded, 3 per pixel), and back.
struct Numbers {
    var v: [Float]
    let space: DocColorSpace

    init(_ p: PixelAdjust.Pixels, space: DocColorSpace) {
        self.space = space
        v = [Float](repeating: 0, count: p.count * 3)
        let buf = Self.convert(p.px, p.width, p.height, from: PixelAdjust.linear, to: space.cgSpace)
        for i in 0..<p.count { v[i * 3] = buf[i * 4]; v[i * 3 + 1] = buf[i * 4 + 1]; v[i * 3 + 2] = buf[i * 4 + 2] }
    }

    func pixels(like p: PixelAdjust.Pixels) -> PixelAdjust.Pixels {
        var buf = [Float](repeating: 1, count: p.count * 4)
        for i in 0..<p.count { buf[i * 4] = v[i * 3]; buf[i * 4 + 1] = v[i * 3 + 1]; buf[i * 4 + 2] = v[i * 3 + 2] }
        var out = p
        out.px = Self.convert(buf, p.width, p.height, from: space.cgSpace, to: PixelAdjust.linear)
        for i in 0..<p.count { out.px[i * 4 + 3] = p.px[i * 4 + 3] }
        return out
    }

    /// Opaque RGBA floats from one profile to another.
    static func convert(_ px: [Float], _ w: Int, _ h: Int, from a: CGColorSpace, to b: CGColorSpace) -> [Float] {
        var src = px
        for i in 0..<(w * h) { src[i * 4 + 3] = 1 }
        let img = CIImage(bitmapData: src.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: w * 16,
                          size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: a)
        var out = [Float](repeating: 0, count: w * h * 4)
        PixelAdjust.floatContext.render(img, toBitmap: &out, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: b)
        return out
    }
}

extension PixelAdjust {
    /// 32-bit float all the way: the numbers a histogram counts mustn't be rounded on the way.
    static let floatContext = CIContext(options: [.cacheIntermediates: false, .workingFormat: CIFormat.RGBAf.rawValue,
                                                  .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
}

// MARK: - Replace Color

/// Image ▸ Adjustments ▸ Replace Color…: colours near the samples (Color Range's selection) moved
/// by Hue, Saturation and Lightness.
public struct ReplaceColor: Codable, Equatable, Hashable, Sendable {
    /// Colours to replace, and to leave out, in the compositor's numbers (encoded extended sRGB).
    public var samples: [RGB] = []
    public var subtract: [RGB] = []
    /// 0…200.
    public var fuzziness: Double = 40
    /// Localized Color Clusters: only near where the samples were clicked (`points`, 0…1 of the
    /// layer's pixels' frame), within `range` (1…100 %).
    public var localized = false
    public var points: [CurvePoint] = []
    public var range: Double = 100
    /// −180…180, −100…100, −100…100.
    public var hue: Double = 0
    public var saturation: Double = 0
    public var lightness: Double = 0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d }
        samples = v(.samples, []); subtract = v(.subtract, []); fuzziness = v(.fuzziness, 40); localized = v(.localized, false)
        points = v(.points, []); range = v(.range, 100); hue = v(.hue, 0); saturation = v(.saturation, 0); lightness = v(.lightness, 0)
    }

    /// How much each pixel is replaced (the dialog's Selection view), 0…1.
    public func selection(_ p: PixelAdjust.Pixels) -> [Float] {
        let add = samples.map(Self.lab), sub = subtract.map(Self.lab)
        var out = [Float](repeating: 0, count: p.count)
        guard !add.isEmpty else { return out }
        let f = Float(min(max(fuzziness, 0), 200))
        let near = localized && !points.isEmpty
        let reach = Float(min(max(range, 1), 100) / 100) * Float(max(p.width, p.height))
        let pts = points.map { SIMD2(Float($0.x) * Float(p.width), Float($0.y) * Float(p.height)) }
        for i in 0..<p.count where p.px[i * 4 + 3] > 0 {
            let c = p.rgb(i)
            var v = ColorRangeSelect.value(LabImage.labLinear(max(c.x, 0), max(c.y, 0), max(c.z, 0)), mode: .sampled, add: add, subtract: sub, fuzziness: f)
            if near, v > 0 {
                let q = SIMD2(Float(i % p.width) + 0.5, Float(i / p.width) + 0.5)
                var d = Float.infinity
                for s in pts { let e = q - s; d = min(d, (e * e).sum().squareRoot()) }
                v *= 1 - min(max((d - reach * 0.7) / (reach * 0.3 + 1e-3), 0), 1)
            }
            out[i] = v
        }
        return out
    }

    static func lab(_ c: RGB) -> SIMD3<Float> {
        func l(_ v: Double) -> Float { max(PixelAdjust.decode(Float(v)), 0) }
        return LabImage.labLinear(l(c.r), l(c.g), l(c.b))
    }

    /// What a colour (compositor numbers) becomes where it's fully selected: the Result swatch.
    public func replaced(_ c: RGB, space: DocColorSpace) -> RGB {
        let n = DocumentPixels.documentNumbers(c, in: space)
        let v = shift(SIMD3(Float(n.r), Float(n.g), Float(n.b)))
        return DocumentPixels.compositorColor(RGB(Double(v.x), Double(v.y), Double(v.z)), from: space)
    }

    /// Hue, Saturation and Lightness on document numbers (0…1).
    func shift(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let c = SIMD3(min(max(c.x, 0), 1), min(max(c.y, 0), 1), min(max(c.z, 0), 1))
        let mx = c.max(), mn = c.min(), l = (mx + mn) / 2, d = mx - mn
        var q = c
        if d > 1e-6 {
            var h: Float = mx == c.x ? (c.y - c.z) / d : mx == c.y ? (c.z - c.x) / d + 2 : (c.x - c.y) / d + 4
            h = h / 6 + Float(hue) / 360
            h -= h.rounded(.down)
            let s0 = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
            let k = Float(min(max(saturation, -100), 100) / 100)
            let s = min(max(k >= 0 ? s0 / max(1 - k, 0.004) : s0 * (1 + k), 0), 1)
            let b = l < 0.5 ? l * (1 + s) : l + s - l * s, a = 2 * l - b
            func ch(_ t: Float) -> Float {
                var t = t; if t < 0 { t += 1 }; if t > 1 { t -= 1 }
                if t < 1 / 6 { return a + (b - a) * 6 * t }
                if t < 0.5 { return b }
                if t < 2 / 3 { return a + (b - a) * (2 / 3 - t) * 6 }
                return a
            }
            q = SIMD3(ch(h + 1 / 3), ch(h), ch(h - 1 / 3))
        }
        let v = Float(min(max(lightness, -100), 100) / 100)
        return v >= 0 ? q + (SIMD3(repeating: 1) - q) * v : q * (1 + v)
    }

    /// The same on L, a and b (0…1): Hue turns a and b, Saturation scales them, Lightness moves L.
    func shiftLab(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let zero = Float(128.0 / 255), h = Float(hue) * .pi / 180, k = Float(min(max(saturation, -100), 100) / 100), v = Float(min(max(lightness, -100), 100) / 100)
        let s = k >= 0 ? 1 / max(1 - k, 0.004) : 1 + k, a = (c.y - zero) * s, b = (c.z - zero) * s
        func clip(_ v: Float) -> Float { min(max(v, 0), 1) }
        return SIMD3(clip(v >= 0 ? c.x + (1 - c.x) * v : c.x * (1 + v)), clip(a * cos(h) - b * sin(h) + zero), clip(a * sin(h) + b * cos(h) + zero))
    }

    func apply(to p: PixelAdjust.Pixels, space: DocColorSpace) -> PixelAdjust.Pixels {
        let k = selection(p)
        var n = Numbers(p, space: space)
        for i in 0..<p.count where k[i] > 0 {
            let c = SIMD3(n.v[i * 3], n.v[i * 3 + 1], n.v[i * 3 + 2])
            let q = c + (shift(c) - c) * k[i]
            n.v[i * 3] = q.x; n.v[i * 3 + 1] = q.y; n.v[i * 3 + 2] = q.z
        }
        var out = n.pixels(like: p)
        // untouched pixels keep their exact values
        for i in 0..<p.count where k[i] <= 0 { for c in 0..<3 { out.px[i * 4 + c] = p.px[i * 4 + c] } }
        return out
    }
}

// MARK: - Match Color

/// A picture's colour statistics: mean and spread of L, a and b (what Save Statistics writes).
public struct ColorStatistics: Codable, Equatable, Hashable, Sendable {
    public var mean: [Double]
    public var deviation: [Double]

    public init(mean: [Double], deviation: [Double]) { self.mean = mean; self.deviation = deviation }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mean = try c.decode([Double].self, forKey: .mean)
        deviation = try c.decode([Double].self, forKey: .deviation)
        guard mean.count == 3, deviation.count == 3, (mean + deviation).allSatisfy({ $0.isFinite && abs($0) <= 1000 }), deviation.allSatisfy({ $0 >= 0 }) else {
            throw DecodingError.dataCorruptedError(forKey: .mean, in: c, debugDescription: "not colour statistics")
        }
    }

    /// Statistics are taken from a copy with this long edge, so a preview and the full-size
    /// result use the same numbers.
    public static let edge: CGFloat = 1024

    /// Weighted by the selection and the pixels' own alpha; nil when nothing counts.
    public init?(_ p: PixelAdjust.Pixels, selection sel: [Float]? = nil) {
        var w = 0.0, m = SIMD3<Double>(), s = SIMD3<Double>()
        for i in 0..<p.count {
            let k = Double(p.px[i * 4 + 3]) * Double(sel?[i] ?? 1)
            guard k > 0.001 else { continue }
            let c = p.rgb(i), l = SIMD3<Double>(Lab.from(c))
            w += k; m += l * k; s += l * l * k
        }
        guard w > 0 else { return nil }
        m /= w; s = s / w - m * m
        mean = [m.x, m.y, m.z]
        deviation = [max(s.x, 0).squareRoot(), max(s.y, 0).squareRoot(), max(s.z, 0).squareRoot()]
    }
}

/// Image ▸ Adjustments ▸ Match Color…: gives the layer another picture's colour statistics.
public struct MatchColor: Codable, Equatable, Hashable, Sendable {
    /// 1…200: brightness; 1…200: how strong the colours are; 0…100: back towards the original.
    public var luminance: Double = 100
    public var intensity: Double = 100
    public var fade: Double = 0
    /// Takes a colour cast out.
    public var neutralize = false
    /// Where the colours come from; nil = Source: None (only the options above act).
    public var source: ColorStatistics?
    /// The layer's own statistics, when they were taken before (a preview); nil = measured now.
    public var target: ColorStatistics?
    /// Ignore Selection when Applying Adjustment: the whole layer changes.
    public var ignoreSelection = false
    /// Use Selection in Target to Calculate Colors.
    public var selectionInTarget = true

    public init() {}

    func apply(to p: PixelAdjust.Pixels, selection sel: [Float]?) -> PixelAdjust.Pixels {
        guard let t = target ?? ColorStatistics(p, selection: selectionInTarget ? sel : nil) else { return p }
        let s = source ?? t
        let mt = SIMD3<Float>(SIMD3(t.mean[0], t.mean[1], t.mean[2])), ms = SIMD3<Float>(SIMD3(s.mean[0], s.mean[1], s.mean[2]))
        // a nearly flat target isn't stretched without end: its noise would become the picture
        var gain = SIMD3<Float>()
        for c in 0..<3 { gain[c] = Float(min(max(s.deviation[c] / max(t.deviation[c], 0.5), 0.1), 4)) }
        if source == nil { gain = SIMD3(repeating: 1) }
        let chroma = Float(min(max(intensity, 1), 200) / 100)
        let light = Float(min(max(luminance, 1), 200) / 100)
        let keep = Float(min(max(fade, 0), 100) / 100)
        var to = ms
        if neutralize { to.y = 0; to.z = 0 }
        var out = p
        for i in 0..<p.count where p.px[i * 4 + 3] > 0 {
            let l = Lab.from(p.rgb(i))
            var q = (l - mt) * gain + to
            // Luminance bends the tones between black and white rather than clipping them
            let x = min(max(q.x / 100, 0), 1)
            q.x = light == 1 ? q.x : 100 * powf(x, powf(2, (1 - light) * 1.2))
            q.y *= chroma; q.z *= chroma
            q += (l - q) * keep
            q.x = min(max(q.x, 0), 100)
            let c = Lab.linear(q)
            out.px[i * 4] = c.x; out.px[i * 4 + 1] = c.y; out.px[i * 4 + 2] = c.z
        }
        return out
    }
}

/// CIE Lab (D65) of linear extended sRGB, without clipping: wide-gamut colours go there and back.
enum Lab {
    @inline(__always) static func from(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let x = (0.4123908 * c.x + 0.3575843 * c.y + 0.1804808 * c.z) / 0.9504559
        let y = 0.2126390 * c.x + 0.7151687 * c.y + 0.0721923 * c.z
        let z = (0.0193308 * c.x + 0.1191948 * c.y + 0.9505322 * c.z) / 1.0890578
        @inline(__always) func f(_ t: Float) -> Float { t > 0.008856452 ? cbrtf(t) : 7.787037 * t + 16.0 / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    @inline(__always) static func linear(_ l: SIMD3<Float>) -> SIMD3<Float> {
        let fy = (l.x + 16) / 116, fx = fy + l.y / 500, fz = fy - l.z / 200
        @inline(__always) func g(_ t: Float) -> Float { t > 6.0 / 29 ? t * t * t : (t - 16.0 / 116) / 7.787037 }
        let x = g(fx) * 0.9504559, y = g(fy), z = g(fz) * 1.0890578
        return SIMD3(3.2409699 * x - 1.5373832 * y - 0.4986108 * z,
                     -0.9692436 * x + 1.8759675 * y + 0.0415551 * z,
                     0.0556301 * x - 0.2039770 * y + 1.0569715 * z)
    }
}
