import CoreGraphics
import CoreImage
import Foundation

// What the canvas and the Channels panel draw of a document's channels, and an edit to an alpha
// channel shown before it's made (a stroke under way, an open filter dialog).

/// An edit to alpha channels that isn't in the document yet.
public enum ChannelLive: Sendable {
    /// Strokes, a gradient, on the channel.
    case items([PaintItem])
    /// A History Brush stroke, and what it paints back on each channel (at any size).
    case earlier(PaintStroke, [UUID: SelectionBitmap])
    /// The channels as they are now, at any size.
    case values([UUID: SelectionBitmap])
    /// A piece of each being moved or transformed (a map in the unit canvas).
    case pieces([UUID: ChannelPiece], Matrix3)
    /// The channel's own document (`DocumentChannels.document`) with a filter or an adjustment, taken
    /// through the selection.
    case document(PhotonDocument, DocumentRenderer, selection: Mask?)
}

extension DocumentChannels {
    /// Alpha channels as the canvas shows them, `width` × `height`: one on its own in grey (opaque),
    /// or the coloured overlays. nil when `v` has none. `live` is an edit to the channels `on`.
    public static func canvasPicture(_ v: ChannelsView, width w: Int, height h: Int, package: DocumentPackage,
                                     live: ChannelLive? = nil, on ids: Set<UUID> = []) -> CGImage? {
        func shown(_ s: NamedSelection) -> CIImage {
            let i = picture(s, width: w, height: h, package: package)
            guard let live, ids.contains(s.id) else { return i }
            return edited(i, live, of: s.id, width: w, height: h, package: package) ?? i
        }
        let ext = CGRect(x: 0, y: 0, width: w, height: h)
        var out: CIImage
        if let g = v.grey { out = shown(g) } else {
            guard !v.overlays.isEmpty else { return nil }
            out = CIImage(color: .clear)
            for s in v.overlays { out = overlay(shown(s), s.shown).composited(over: out) }
        }
        out = out.cropped(to: ext)
        return bitmap(out, w, h)
    }

    /// `i` (a channel as shown) with an edit on it.
    static func edited(_ i: CIImage, _ live: ChannelLive, of id: UUID, width w: Int, height h: Int, package: DocumentPackage) -> CIImage? {
        switch live {
        case .items(let items):
            return try? painted(items, on: SelectionBitmap(i, width: w, height: h), package: package).ciImage
        case .earlier(let s, let from):
            guard let f = from[id] else { return i }
            return try? painted(s, from: SelectionBitmap(sized(f.ciImage, w, h), width: w, height: h), on: SelectionBitmap(i, width: w, height: h), package: package).ciImage
        case .values(let v):
            return v[id].map { sized($0.ciImage, w, h) }
        case .pieces(let p, let map):
            return p[id].map { sized($0.image(map), w, h) }
        case .document(let d, let renderer, let selection):
            let k = CGFloat(w) / CGFloat(max(d.canvas.width, 1)), ext = CGRect(x: 0, y: 0, width: w, height: h)
            // whole pixels first: a rounded edge would let the channel under it through
            let new = ApplyImage.pick(DocumentNumbers(d).encode(renderer.render(d, scale: k)), CIVector(x: 1, y: 0, z: 0, w: 0)).clampedToExtent().cropped(to: ext)
            guard let selection else { return new }
            let m = DocumentSelection.image(selection, width: w, height: h, rasters: DocumentSelection.rasters(package))
            return new.applyingFilter("CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: i, kCIInputMaskImageKey: m]).cropped(to: ext)
        }
    }

    private static func sized(_ i: CIImage, _ w: Int, _ h: Int) -> CIImage {
        guard Int(i.extent.width) != w || Int(i.extent.height) != h else { return i }
        return i.clampedToExtent().transformed(by: CGAffineTransform(scaleX: CGFloat(w) / i.extent.width, y: CGFloat(h) / i.extent.height)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    /// Numbers as they are, as an sRGB picture.
    private static func bitmap(_ i: CIImage, _ w: Int, _ h: Int) -> CGImage? {
        guard w > 0, h > 0 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        MaskRaster.ctx.render(i, toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
        guard let p = CGDataProvider(data: Data(px) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Thumbnails

    /// The panel's little pictures.
    public struct Thumbnails: Sendable {
        /// The composite, then Red, Green and Blue (only the composite in a Grayscale document).
        public var composite: CGImage?
        public var colors: [CGImage?] = []
        public var alphas: [UUID: CGImage] = [:]
        public init() {}
    }

    public static func thumbnails(_ doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: Int = 64) -> Thumbnails {
        let r = DocumentSelection.rasterSize(canvas: doc.size, maxEdge: CGFloat(maxEdge))
        let k = CGFloat(r.width) / max(doc.size.width, 1), ext = CGRect(x: 0, y: 0, width: r.width, height: r.height)
        var out = Thumbnails()
        let linear = renderer.render(doc, scale: k)
        func picture(_ c: ColorChannels) -> CGImage? {
            let i = shown(c, of: linear, in: doc).cropped(to: ext)
            return renderer.cgImage(i.composited(over: CIImage(color: .white).cropped(to: ext)), colorSpace: .sRGB)
        }
        out.composite = picture(.all)
        out.colors = ColorChannels.each(in: doc.canvas.colorSpace).map(picture)
        for s in doc.savedSelections {
            out.alphas[s.id] = bitmap(DocumentChannels.picture(s, width: r.width, height: r.height, package: renderer.package), r.width, r.height)
        }
        return out
    }

    // MARK: Clipboard

    /// Edit ▸ Copy on an alpha channel: its greys inside the selection's bounds, and where they were
    /// (canvas px, top-left origin).
    public static func copied(_ id: UUID, selection: Mask?, in doc: PhotonDocument, package: DocumentPackage) -> (image: CGImage, rect: CGRect)? {
        guard let s = doc.alpha(id) else { return nil }
        let v = values(s, in: doc, package: package)
        let all = CGRect(x: 0, y: 0, width: v.width, height: v.height)
        let r = selection.flatMap { DocumentSelection.bounds($0, canvas: doc.size, rasters: DocumentSelection.rasters(package)) }.map { $0.integral.intersection(all) } ?? all
        guard !r.isEmpty, let cg = v.cgImage?.cropping(to: r) else { return nil }
        return (cg, r)
    }

    /// Edit ▸ Paste into an alpha channel: the picture's greys, its top-left corner at `at` (canvas
    /// px), inside `selection` when there is one.
    public static func paste(_ cg: CGImage, at p: CGPoint, into id: UUID, selection: Mask? = nil, in doc: inout PhotonDocument, package: DocumentPackage) throws {
        guard let s = doc.alpha(id) else { throw ChannelError.missing }
        var v = values(s, in: doc, package: package)
        let r = CGRect(x: p.x.rounded(), y: CGFloat(v.height) - p.y.rounded() - CGFloat(cg.height), width: CGFloat(cg.width), height: CGFloat(cg.height))
        if let deep = v.deep {
            guard let ctx = LayerRaster.rgbaContext(v.width, v.height, wide: true), let data = ctx.data else { throw ChannelError.failed("Couldn't paste into the channel.") }
            ctx.draw(cg, in: r)
            var out = deep
            for y in 0..<v.height {
                let q = (data + y * ctx.bytesPerRow).assumingMemoryBound(to: Float16.self)
                for x in 0..<v.width {
                    let a = Double(q[x * 4 + 3])
                    guard a > 0 else { continue }
                    let c = RGB(Double(q[x * 4]), Double(q[x * 4 + 1]), Double(q[x * 4 + 2])), i = y * v.width + x      // premultiplied
                    let g = c.r == c.g && c.g == c.b ? c.r : DocumentMasks.grey(c), under = Double(deep[i]) / 65535 * (1 - a)
                    out[i] = UInt16((min(max(g + under, 0), 1) * 65535).rounded())
                }
            }
            try set(id, to: SelectionBitmap(width: v.width, height: v.height, deep: out), selection: selection, in: &doc, package: package)
            return
        }
        guard let ctx = LayerRaster.rgbaContext(v.width, v.height), let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw ChannelError.failed("Couldn't paste into the channel.") }
        ctx.draw(cg, in: r)
        let row = ctx.bytesPerRow
        for y in 0..<v.height {
            for x in 0..<v.width {
                let q = data + y * row + x * 4, a = Int(q[3])
                guard a > 0 else { continue }
                let g = q[0] == q[1] && q[1] == q[2] ? Double(q[0]) : DocumentMasks.grey(RGB(Double(q[0]), Double(q[1]), Double(q[2])))     // premultiplied
                v.pixels[y * v.width + x] = UInt8(min(max((g + Double(Int(v.pixels[y * v.width + x]) * (255 - a)) / 255).rounded(), 0), 255))
            }
        }
        try set(id, to: v, selection: selection, in: &doc, package: package)
    }

    /// Edit ▸ Copy with some colour channels selected: one as grey, two in their colours.
    public static func only(_ c: ColorChannels, of cg: CGImage) -> CGImage? {
        guard c != .all, !c.isEmpty else { return cg }
        if let ink = cg.carriedInk {
            let on = c.inks, ext = CGRect(x: 0, y: 0, width: cg.width, height: cg.height), p = ink.picture(ink.profile ?? .working)
            func made(_ q: InkPicture) -> CGImage? { q.bitmap(bits: ink.cmy.bitsPerComponent)?.look(q.profile) }
            if c.count == 1, c != .withoutBlack {                                       // its grey, on every channel
                let v = c == .black ? CIVector(x: 1, y: 0, z: 0, w: 0) : CIVector(x: c.vector.x, y: c.vector.y, z: c.vector.z, w: 0)
                let one = ApplyImage.pick(c == .black ? p.k : p.cmy, v)
                return made(InkPicture(cmy: one, k: one, profile: p.profile))
            }
            if p.profile.isLab {
                let k = LabKernels.color("labKeep").apply(extent: ext, arguments: [p.cmy, c.vector]) ?? p.cmy
                return made(InkPicture(cmy: k, k: k, profile: p.profile))
            }
            func kept(_ j: CIImage, _ a: Bool, _ b: Bool, _ c: Bool) -> CIImage {
                InkMixKernels.color("inkKeep").apply(extent: ext, arguments: [j, CIVector(x: a ? 1 : 0, y: b ? 1 : 0, z: c ? 1 : 0)]) ?? j
            }
            return made(InkPicture(cmy: kept(p.cmy, on.c, on.m, on.y), k: kept(p.k, on.k, on.k, on.k), profile: p.profile))
        }
        let i = CIImage(cgImage: cg, options: [.colorSpace: NSNull()]), v = c.vector
        let one = CIVector(x: v.x, y: v.y, z: v.z, w: 0), none = CIVector(x: 0, y: 0, z: 0, w: 0)
        let out = i.applyingFilter("CIColorMatrix", parameters: c.count == 1 ? ["inputRVector": one, "inputGVector": one, "inputBVector": one] : [
            "inputRVector": c.contains(.red) ? CIVector(x: 1, y: 0, z: 0, w: 0) : none, "inputGVector": c.contains(.green) ? CIVector(x: 0, y: 1, z: 0, w: 0) : none,
            "inputBVector": c.contains(.blue) ? CIVector(x: 0, y: 0, z: 1, w: 0) : none,
        ])
        let deep = cg.bitsPerComponent > 8
        return MaskRaster.ctx.createCGImage(out, from: i.extent, format: deep ? .RGBA16 : .RGBA8, colorSpace: nil)?.copy(colorSpace: cg.colorSpace ?? CGColorSpaceCreateDeviceRGB())
    }
}
