import CoreGraphics
import CoreImage
import Foundation

// A whole layer mask moved, scaled, turned or distorted by itself (its layer stays). Shapes and
// painted masks are mapped, not redrawn, so what leaves the canvas comes back with the next move.
// What comes in from outside is what the mask holds there: white on a mask that started as Reveal
// All, black on one that started as Hide All.

extension DocumentMasks {
    /// What a mask holds far from everything painted on it.
    static func outside(_ m: Mask) -> Bool {
        var v = m.base >= 0.5
        for i in m.items {
            let there = i.inverted
            switch i.op {
            case .add: v = v || there
            case .subtract: v = v && !there
            }
        }
        return m.invert ? !v : v
    }

    /// The canvas-sized greys `v` as a mask that holds `outside` past the canvas's edges.
    static func mask(_ v: SelectionBitmap, outside: Bool, package: DocumentPackage) throws -> Mask {
        guard outside else { return Mask(base: 0, items: [MaskItem(.add, .raster(id: try DocumentSelection.freeze(v, into: package)))]) }
        // taken off white, so its edge has no seam wherever it lands
        var n = v
        for k in n.pixels.indices { n.pixels[k] = 255 - n.pixels[k] }
        return Mask(base: 1, items: [MaskItem(.subtract, .raster(id: try DocumentSelection.freeze(n, into: package)))])
    }

    /// Whether `m` can be mapped as it is, without drawing it.
    private static func maps(_ m: Mask, _ t: CGAffineTransform) -> Bool {
        let whole = t.a == 1 && t.b == 0 && t.c == 0 && t.d == 1 && abs(t.tx - t.tx.rounded()) < 1e-6 && abs(t.ty - t.ty.rounded()) < 1e-6
        let rasters = m.items.filter { if case .raster = $0.shape { true } else { false } }.count
        // greys laid in a hole would show its edge when they're turned
        if !whole, rasters > 0, m.items.count > 1 { return false }
        return m.items.allSatisfy { i in
            switch i.shape {
            case .path, .raster, .linear: true
            case .stroke, .radial: whole
            default: false                                  // read from the pixels
            }
        }
    }

    /// Maps layer `id`'s mask by `H` (canvas px, y down) and leaves the layer where it is. Its link,
    /// Feather and Density stay. The new mask on the canvas comes back.
    @discardableResult
    public static func transform(_ id: UUID, by H: Matrix3, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws -> Mask {
        guard let l = doc.layer(id), let lm = l.mask else { throw ChannelError.missing }
        if l.locks.all { throw PixelAdjustError.locked(l.name) }
        let own = DocumentMaskSpace(layer: l, in: doc, linked: lm.linked), canvas = DocumentMaskSpace(canvas: doc.canvas)
        var on = try DocumentMaskOps.convert(lm, from: own, to: canvas, canvas: doc.size, package: renderer.package)
        let n = H.normalized, density = on.mask.density
        let flat = abs(n.m[6]) < 1e-12 && abs(n.m[7]) < 1e-12
        let t = CGAffineTransform(a: n.m[0], b: n.m[3], c: n.m[1], d: n.m[4], tx: n.m[2], ty: n.m[5])
        if !flat || !maps(on.mask, t) {
            let out = outside(on.mask)
            guard var v = DocumentChannels.maskPicture(of: id, in: doc, width: doc.canvas.width, height: doc.canvas.height, renderer: renderer) else { throw ChannelError.missing }
            if !flat { v = ChannelPiece(v, cover: nil, fill: out ? 255 : 0).placed(ChannelPiece.unit(H, canvas: doc.size)) }
            on.mask = try mask(v, outside: out, package: renderer.package)
            on.mask.density = density
            on.recipes = [:]
        }
        if flat { on = CanvasRemap(map: t, oldSize: doc.size, newSize: doc.size).apply(to: on) }
        let new = try DocumentMaskOps.convert(on, from: canvas, to: own, canvas: doc.size, package: renderer.package)
        doc.update(id) { $0.mask = new }
        return on.mask
    }
}

extension DocumentChannels {
    /// The selected part of a layer's mask (`selection` nil: all of it), lifted out at `width` × `height`.
    /// Without a selection what is behind it is what the mask holds outside the canvas.
    public static func liftMask(of id: UUID, selection: Mask?, background: RGB, keep: Bool = false, in doc: PhotonDocument,
                                width: Int, height: Int, renderer: DocumentRenderer) throws -> ChannelPiece {
        guard let m = doc.layer(id)?.mask?.mask, let v = maskPicture(of: id, in: doc, width: width, height: height, renderer: renderer) else { throw ChannelError.missing }
        guard let selection else { return ChannelPiece(v, cover: nil, fill: DocumentMasks.outside(m) ? 255 : 0) }
        let cover = DocumentSelection.bitmap(selection, width: width, height: height, rasters: DocumentSelection.rasters(renderer.package))
        if cover.isEmpty(threshold: 1) { throw ChannelError.failed("Could not complete your request because the selected area is empty.") }
        return ChannelPiece(v, cover: cover, fill: UInt8((min(max(DocumentMasks.grey(background), 0), 1) * 255).rounded()), keep: keep)
    }

    /// Puts canvas-sized greys in place of a layer's mask.
    public static func setMask(of id: UUID, to v: SelectionBitmap, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { throw ChannelError.missing }
        if l.locks.all { throw PixelAdjustError.locked(l.name) }
        let new = try DocumentMasks.replacing(l, with: try DocumentSelection.freeze(v, into: renderer.package), in: doc, package: renderer.package)
        doc.update(id) { $0.mask = new }
    }

    /// The part of a layer's mask that isn't what it holds outside the canvas, in canvas px.
    public static func maskBounds(of id: UUID, in doc: PhotonDocument, renderer: DocumentRenderer, maxEdge: CGFloat = 2048) -> CGRect? {
        let s = DocumentSelection.rasterSize(canvas: doc.size, maxEdge: maxEdge)
        guard let m = doc.layer(id)?.mask?.mask, let v = maskPicture(of: id, in: doc, width: s.width, height: s.height, renderer: renderer) else { return nil }
        let out: UInt8 = DocumentMasks.outside(m) ? 255 : 0
        var x0 = v.width, x1 = -1, y0 = v.height, y1 = -1
        for y in 0..<v.height {
            for x in 0..<v.width where v.pixels[y * v.width + x] != out {
                if x < x0 { x0 = x }; if x > x1 { x1 = x }
                if y < y0 { y0 = y }
                y1 = y
            }
        }
        guard x1 >= x0, y1 >= y0 else { return nil }
        let kx = doc.size.width / CGFloat(v.width), ky = doc.size.height / CGFloat(v.height)
        return CGRect(x: CGFloat(x0) * kx, y: CGFloat(y0) * ky, width: CGFloat(x1 - x0 + 1) * kx, height: CGFloat(y1 - y0 + 1) * ky)
    }
}
