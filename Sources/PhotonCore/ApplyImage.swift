import CoreGraphics
import CoreImage
import Foundation

/// Image ▸ Apply Image…: blends a layer or a channel (of this document, or another one the same
/// size) into the active layer's pixels or its mask. The blending is the compositor's own, so Apply
/// Image in a mode gives what a layer in that mode would, and a layer made with Subtract or Add goes
/// back together with Linear Light (frequency separation).
public struct ApplyImage: Equatable, Sendable {
    public enum Channel: Hashable, Sendable {
        case rgb, red, green, blue
        /// A CMYK document's; there red, green and blue are Cyan, Magenta and Yellow.
        case black
        /// The layer's transparency.
        case transparency
        case layerMask
        /// A saved selection (alpha channel).
        case saved(UUID)

        public var label: String {
            switch self {
            case .rgb: "RGB"
            case .red: "Red"
            case .green: "Green"
            case .blue: "Blue"
            case .black: "Black"
            case .transparency: "Transparency"
            case .layerMask: "Layer Mask"
            case .saved: "Alpha"
            }
        }
    }

    /// A picture to read: a layer (nil = Merged) and one of its channels.
    public struct Picture: Hashable, Sendable {
        public var layer: UUID?
        public var channel: Channel
        public var invert: Bool
        public init(layer: UUID? = nil, channel: Channel = .rgb, invert: Bool = false) { self.layer = layer; self.channel = channel; self.invert = invert }
    }

    /// The dialog's Blending list: the layer modes that work channel by channel, and Add and
    /// Subtract with their Scale and Offset.
    public enum Blending: Hashable, Sendable {
        case mode(BlendMode)
        case add, subtract

        public static let groups: [[Blending]] = [
            [.mode(.normal)],
            [.mode(.darken), .mode(.multiply), .mode(.colorBurn), .mode(.linearBurn), .mode(.darkerColor)],
            [.mode(.lighten), .mode(.screen), .mode(.colorDodge), .mode(.linearDodge), .mode(.lighterColor)],
            [.mode(.overlay), .mode(.softLight), .mode(.hardLight), .mode(.vividLight), .mode(.linearLight), .mode(.pinLight), .mode(.hardMix)],
            [.mode(.difference), .mode(.exclusion), .add, .subtract, .mode(.divide)],
        ]
        public static var all: [Blending] { groups.flatMap { $0 } }

        public var label: String {
            switch self {
            case .mode(let m): m.label
            case .add: "Add"
            case .subtract: "Subtract"
            }
        }
        /// Only Add and Subtract have Scale and Offset.
        public var hasScale: Bool { self == .add || self == .subtract }
    }

    public enum Target: String, Hashable, Sendable { case pixels, mask }

    public var source = Picture()
    public var blending = Blending.mode(.multiply)
    /// 0…100.
    public var opacity: Double = 100
    /// 1…2 and −255…255, for Add and Subtract.
    public var scale: Double = 1
    public var offset: Double = 0
    public var preserveTransparency = false
    /// Limits where it applies: white fully, black not at all.
    public var mask: Picture?

    public init() {}

    /// A document pictures are read from.
    public struct Origin: Sendable {
        public var doc: PhotonDocument
        public var renderer: DocumentRenderer
        public init(_ doc: PhotonDocument, _ renderer: DocumentRenderer) { self.doc = doc; self.renderer = renderer }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case size(String), noMask(String), missing(String)
        public var errorDescription: String? {
            switch self {
            case .size(let s): s
            case .noMask(let n): "“\(n)” has no layer mask."
            case .missing(let s): s
            }
        }
    }

    /// Only documents with the same pixel dimensions can be blended, as in Photoshop.
    public static func fits(_ a: PhotonDocument, _ b: PhotonDocument) -> Bool { a.canvas.width == b.canvas.width && a.canvas.height == b.canvas.height }

    /// The channels a picture of `layer` has (a Grayscale document's one is `.rgb`, called Gray).
    public static func channels(of layer: UUID?, in doc: PhotonDocument) -> [Channel] {
        var out: [Channel] = doc.canvas.isGray ? [.rgb] : [.rgb, .red, .green, .blue] + (doc.canvas.isCMYK ? [.black] : [])
        if let l = layer.flatMap({ doc.layer($0) }) {
            if !l.isBackground { out.append(.transparency) }
            if l.mask != nil { out.append(.layerMask) }
        }
        return out + doc.savedSelections.map { .saved($0.id) }
    }

    public static func label(_ c: Channel, in doc: PhotonDocument) -> String {
        if case .saved(let id) = c { return doc.savedSelections.first { $0.id == id }?.name ?? c.label }
        if doc.canvas.isLab {
            switch c {
            case .rgb: return "Lab"
            case .red: return "Lightness"
            case .green: return "a"
            case .blue: return "b"
            default: break
            }
        }
        if doc.canvas.isCMYK {
            switch c {
            case .rgb: return "CMYK"
            case .red: return "Cyan"
            case .green: return "Magenta"
            case .blue: return "Yellow"
            default: break
            }
        }
        return c == .rgb && doc.canvas.isGray ? "Gray" : c.label
    }

    /// The layers with something to read, top first.
    public static func layers(in doc: PhotonDocument) -> [DocLayer] {
        doc.allLayers.reversed().filter { l in if case .adjustment = l.content { return false }; return !l.isGroup }
    }

    // MARK: Pictures

    /// What a picture is made of: grey numbers for a channel, colours for RGB.
    private enum Raw { case colour(CIImage), grey(CIImage) }

    /// `p` on `frame` (canvas px), y-up, origin 0. Colours are linear, grey values are numbers.
    private static func raw(_ p: Picture, _ o: Origin, frame: CGRect) throws -> Raw {
        let ext = CGRect(origin: .zero, size: frame.size), H = CGFloat(o.doc.canvas.height)
        let onto = CGAffineTransform(translationX: -frame.minX, y: frame.height - H + frame.minY)
        switch p.channel {
        case .saved(let id):
            guard let s = o.doc.savedSelections.first(where: { $0.id == id }) else { throw Failure.missing("That channel isn't in the document any more.") }
            let m = DocumentPixelMove.selectionImage(s.mask, frame: frame, in: o.doc, package: o.renderer.package)
            return .grey(s.shown.showsHeldBlack ? inverted(m) : m)
        case .layerMask:
            guard let id = p.layer, let l = o.doc.layer(id) else { throw Failure.missing("A layer mask needs a layer.") }
            guard let m = o.renderer.maskImage(id, in: o.doc, scale: 1) else { throw Failure.noMask(l.name) }
            return .grey(m.transformed(by: onto).composited(over: CIImage(color: .black)).cropped(to: ext))
        default: break
        }
        let img: CIImage
        if let id = p.layer {
            guard let l = o.doc.layer(id) else { throw Failure.missing("That layer isn't in the document any more.") }
            // the layer's pixels with its smart filters, without its mask, styles, opacity or mode
            var x = l.ownPixels(filters: true)
            if case .group = x.content { throw Failure.missing("“\(l.name)” is a group: name one of its layers.") }
            if case .adjustment = x.content { throw Failure.missing("“\(l.name)” is an adjustment layer: it has no pixels.") }
            if x.filterMask != nil, l.filters.isEmpty { x.filterMask = nil }
            img = o.renderer.render(o.doc.holding([x]), layers: [x.id], scale: 1)
        } else {
            img = o.renderer.render(o.doc, scale: 1)
        }
        let placed = img.keepingInk { $0.transformed(by: onto).cropped(to: ext) }
        switch p.channel {
        case .black:
            guard let i = placed.carriedInk, !i.profile.isLab else { throw Failure.missing("Only a CMYK document has a Black channel.") }
            return .grey(pick(i.k, CIVector(x: 1, y: 0, z: 0, w: 0)))
        case .red, .green, .blue:
            // the document's own numbers, as its Channels show them (nothing where the layer is empty)
            let n = placed.carriedInk?.cmy ?? DocumentNumbers(o.doc).encode(placed)
            let k = CIVector(x: p.channel == .red ? 1 : 0, y: p.channel == .green ? 1 : 0, z: p.channel == .blue ? 1 : 0, w: 0)
            return .grey(pick(n, k))
        case .transparency:
            return .grey(pick(placed, CIVector(x: 0, y: 0, z: 0, w: 1)))
        default:
            return .colour(placed)
        }
    }

    static func pick(_ i: CIImage, _ k: CIVector) -> CIImage { DocKernels.color("docPick").apply(extent: i.extent, arguments: [i, k]) ?? i }
    static func inverted(_ i: CIImage) -> CIImage { DocKernels.color("docInvert").apply(extent: i.extent, arguments: [i]) ?? i }

    /// For a layer: the target document's numbers, premultiplied (what its layers blend in).
    static func colour(_ p: Picture, _ o: Origin, frame: CGRect, into numbers: DocumentNumbers) throws -> CIImage {
        let out: CIImage
        switch try raw(p, o, frame: frame) {
        case .colour(let i): out = numbers.encode(i)
        case .grey(let g): out = g
        }
        return p.invert ? inverted(out) : out
    }

    /// For a layer of a CMYK document: both planes' numbers.
    static func inks(_ p: Picture, _ o: Origin, frame: CGRect, profile: InkProfile) throws -> InkPicture {
        let out: InkPicture
        switch try raw(p, o, frame: frame) {
        case .colour(let i): out = i.carriedInk.flatMap { $0.profile.id == profile.id ? $0 : nil } ?? InkPicture(light: i, profile: profile)
        case .grey(let g): out = InkPicture(cmy: g, k: g, profile: profile)
        }
        return p.invert ? out.map(inverted) : out
    }

    /// For a mask: grey numbers 0…1 (colours as their brightness, in the document's numbers).
    static func grey(_ p: Picture, _ o: Origin, frame: CGRect) throws -> CIImage {
        let g: CIImage
        switch try raw(p, o, frame: frame) {
        case .grey(let i): g = i
        case .colour(let i):
            let y = pick(i, CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0))
            g = DocumentNumbers(o.doc).encode(y)
        }
        return p.invert ? inverted(g) : g
    }

    // MARK: Blending

    /// Everything a blend needs, read once: a dialog keeps it while Opacity, Blending, Scale and Offset change.
    public struct Inputs: @unchecked Sendable {
        let base: CIImage, source: CIImage, limit: CIImage?
        /// A CMYK layer's K plane; `base` and `source` are C, M and Y then.
        var black: (base: CIImage, source: CIImage, profile: InkProfile)?
        /// px per canvas px.
        let scale: CGFloat
        let frame: CGRect
        let target: Target
    }

    /// Reads the target, the source and the masks. `maxEdge` makes them smaller (a preview).
    public func inputs(for id: UUID, target: Target, in o: Origin, source from: Origin, mask maskFrom: Origin? = nil,
                       selection: Mask? = nil, maxEdge: CGFloat = .infinity) throws -> Inputs {
        guard let l = o.doc.layer(id) else { throw Failure.missing("No such layer.") }
        let own = mask == nil ? nil : (maskFrom ?? from)
        for d in [from, own].compactMap({ $0 }) where !Self.fits(d.doc, o.doc) {
            throw Failure.size("Apply Image needs a source with the same pixel dimensions: this document is \(o.doc.canvas.width) × \(o.doc.canvas.height), the source \(d.doc.canvas.width) × \(d.doc.canvas.height).")
        }
        let frame = target == .mask ? o.doc.canvasRect : PixelAdjust.frame(l, in: o.doc)
        let k = min(1, maxEdge / max(frame.width, frame.height, 1))
        func small(_ i: CIImage) -> CIImage { Self.kept(i, frame: frame, scale: k) }
        var limit = try mask.map { try Self.grey($0, own!, frame: frame) }
        if let selection {
            let s = DocumentPixelMove.selectionImage(selection, frame: frame, in: o.doc, package: o.renderer.package)
            limit = limit.map { DocKernels.maskMul($0, s) } ?? s
        }
        let base: CIImage, src: CIImage
        if target == .mask {
            guard l.mask != nil else { throw Failure.noMask(l.name) }
            base = try Self.grey(Picture(layer: id, channel: .layerMask), Origin(DocumentMasks.bare(id, in: o.doc), o.renderer), frame: frame)
            // where the source has nothing the mask stays as it was
            src = try Self.grey(source, from, frame: frame)
        } else if let profile = o.doc.canvas.colorSpace.ink, let own = DocumentPixelMove.layerPixels([l], frame: frame, in: o.doc, renderer: o.renderer).carriedInk {
            let from = try Self.inks(source, from, frame: frame, profile: profile)
            var out = Inputs(base: small(own.cmy), source: small(from.cmy), limit: limit.map(small), scale: k, frame: frame, target: target)
            out.black = (small(own.k), small(from.k), profile)
            return out
        } else {
            base = DocumentNumbers(o.doc).encode(DocumentPixelMove.layerPixels([l], frame: frame, in: o.doc, renderer: o.renderer))
            src = try Self.colour(source, from, frame: frame, into: DocumentNumbers(o.doc))
        }
        return Inputs(base: small(base), source: small(src), limit: limit.map(small), scale: k, frame: frame, target: target)
    }

    /// `i` in memory at `k` px per canvas px (below 1, a preview).
    static func kept(_ i: CIImage, frame: CGRect, scale k: CGFloat) -> CIImage {
        var i = i
        if k < 1 {
            let w = (frame.width * k).rounded(.down), h = (frame.height * k).rounded(.down)
            i = i.clampedToExtent().applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: 1 / k]).cropped(to: i.extent)
                .transformed(by: CGAffineTransform(scaleX: k, y: k)).cropped(to: CGRect(x: 0, y: 0, width: max(1, w), height: max(1, h)))
        }
        return DocumentRenderCache.materialize(i, context: DocumentRenderer.context).0
    }

    /// Grey numbers as a mask's 8-bit values, rounded.
    static func bits(_ g: CIImage, deep: Bool = false) -> SelectionBitmap {
        let w = Int(g.extent.width), h = Int(g.extent.height)
        var v = [Float](repeating: 0, count: w * h)
        (deep ? MaskRaster.deepContext : DocumentRenderer.context).render(g, toBitmap: &v, rowBytes: w * 4, bounds: g.extent, format: .Rf, colorSpace: nil)
        if deep { return SelectionBitmap(width: w, height: h, floats: v) }
        return SelectionBitmap(width: w, height: h, pixels: v.map { UInt8(min(max($0, 0), 1) * 255 + 0.5) })
    }

    /// The blended picture: the document's numbers for pixels, grey for a mask.
    func blend(_ i: Inputs, preserve: Bool, picked: CIImage? = nil) -> CIImage {
        let ext = i.base.extent
        let base = preserve ? DocKernels.clipBackdrop(i.base, fill: 1) : i.base
        let k = min(max(opacity, 0), 100) / 100
        let out: CIImage
        switch blending {
        case .mode(let m):
            out = DocKernels.blend(i.source, onto: base, mode: m, opacity: k, mask: i.limit, picked: picked, lab: i.black?.profile.isLab == true, extent: ext)
        case .add, .subtract:
            out = DocKernels.color("docApplyAdd").apply(extent: ext, arguments: [
                base, i.source, i.limit ?? DocKernels.white(ext), k, blending == .add ? 1.0 : -1.0, min(max(scale, 1), 2), min(max(offset, -255), 255) / 255,
            ]) ?? base
        }
        return (preserve ? DocKernels.alphaMul(out, i.base) : out).cropped(to: ext)
    }

    /// The blended picture as light, a CMYK one with its inks.
    func light(_ i: Inputs, preserve: Bool, in doc: PhotonDocument) -> CIImage {
        guard let k = i.black else { return DocumentNumbers(doc).decode(blend(i, preserve: preserve)) }
        if k.profile.isLab { let one = blend(i, preserve: preserve); return InkPicture(cmy: one, k: one, profile: k.profile).look }
        var picked: CIImage?
        if case .mode(let m) = blending, m == .darkerColor || m == .lighterColor {
            picked = InkMixKernels.color("inkPick").apply(extent: i.base.extent, arguments: [i.source, k.source, i.base, k.base, m == .darkerColor ? 1.0 : 0.0])
        }
        let black = Inputs(base: k.base, source: k.source, limit: i.limit, scale: i.scale, frame: i.frame, target: i.target)
        return InkPicture(cmy: blend(i, preserve: preserve, picked: picked), k: blend(black, preserve: preserve, picked: picked), profile: k.profile).look
    }

    /// `l` with the blend in place of its pixels or its mask (at the inputs' size: a preview is scaled up).
    public func applied(_ i: Inputs, to id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer) throws -> DocLayer {
        guard let l = doc.layer(id) else { throw Failure.missing("No such layer.") }
        let package = renderer.package
        if i.target == .mask {
            var d = doc
            let raster = try DocumentSelection.freeze(Self.bits(blend(i, preserve: false), deep: doc.canvas.deepMasks), into: package)
            let new = try DocumentMasks.replacing(l, with: raster, in: doc, package: package)
            d.update(id) { $0.mask = new }
            return d.layer(id) ?? l
        }
        let f = doc.canvas.pixelFormat
        let out = light(i, preserve: preserveTransparency || l.locks.transparency || l.isBackground, in: doc)
        guard let cg = DocumentPixels.cgImage(out, f) else { throw PixelAdjustError.failed("Couldn't render the layer's pixels.") }
        let asset = try package.addAsset(image: cg, format: f)
        var t = LayerTransform(x: Double(i.frame.midX), y: Double(i.frame.midY))
        t.scaleX = Double(i.frame.width) / Double(cg.width); t.scaleY = Double(i.frame.height) / Double(cg.height)
        return try DocumentPixelMove.replacingContent(l, with: .paint(PaintContent(width: cg.width, height: cg.height, transform: t, bitmapAssetID: asset)),
                                                      in: doc, package: package)
    }

    /// The whole command on layer `id` at full size.
    public func apply(to id: UUID, target: Target = .pixels, in doc: inout PhotonDocument, renderer: DocumentRenderer, source from: Origin? = nil,
                      mask maskFrom: Origin? = nil, selection: Mask? = nil, rasterize: Bool = false) throws {
        guard let l = doc.layer(id) else { throw Failure.missing("No such layer.") }
        // Merged and the layers are read as they were before anything is rasterized
        let before = Origin(doc, renderer)
        if target == .pixels, let b = PixelAdjust.blocker(l) {
            switch b {
            case .smartObject, .mustRasterize:
                guard rasterize else { throw b }
                try LayerRasterize.content(id, in: &doc, renderer: renderer)
            default: throw b
            }
        }
        if target == .mask, l.locks.all { throw PixelAdjustError.locked(l.name) }
        let i = try inputs(for: id, target: target, in: Origin(doc, renderer), source: from ?? before, mask: maskFrom, selection: selection)
        let new = try applied(i, to: id, in: doc, renderer: renderer)
        doc.update(id) { $0 = new }
    }
}
