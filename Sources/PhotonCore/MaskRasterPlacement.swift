import CoreGraphics
import CoreImage
import Foundation

// Frozen masks (`MaskShape.raster`) that moved with the canvas or between spaces.
//
// A raster fills the space its mask lives in (the canvas, or a layer's content). When that space
// changes under it (Crop, Canvas Size, Image Rotation, link/unlink), its pixels stay as they are and
// its id says where they sit now: "<file>?at=a,b,c,d,tx,ty", the map from the file's own unit
// square to the new space's (0…1, top-left origin). So nothing is resampled or cut off (Reveal All
// and undo bring every pixel back), and every loader puts the pixels in place: `package.maskImage`,
// `DocumentSelection.rasters` and the compositor's `maskLoader`.

public enum MaskRasterPlacement {
    static let mark = "?at="

    /// The file in `masks/` an id refers to.
    public static func file(_ id: String) -> String {
        id.range(of: mark).map { String(id[..<$0.lowerBound]) } ?? id
    }

    /// Where the file's unit square sits in the mask's space; nil = it fills it.
    public static func map(_ id: String) -> CGAffineTransform? {
        guard let r = id.range(of: mark) else { return nil }
        let n = id[r.upperBound...].split(separator: ",").compactMap { Double($0) }
        guard n.count == 6, n.allSatisfy(\.isFinite), abs(n[0] * n[3] - n[1] * n[2]) > 1e-12 else { return nil }
        return CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
    }

    /// The id after its space is mapped by `m` (normalised old → normalised new).
    public static func moved(_ id: String, by m: CGAffineTransform) -> String {
        let t = (map(id) ?? .identity).concatenating(m)
        func snap(_ v: CGFloat) -> Double {
            let d = Double(v), r = (d * 1e9).rounded() / 1e9
            return abs(d - r) < 1e-11 ? (r == 0 ? 0 : r) : d
        }
        let n = [t.a, t.b, t.c, t.d, t.tx, t.ty].map(snap)
        if zip(n, [1, 0, 0, 1, 0, 0]).allSatisfy({ abs($0 - $1) < 1e-9 }) { return file(id) }
        return file(id) + mark + n.map { "\($0)" }.joined(separator: ",")
    }

    /// `r` to whole pixels: the pixels whose centres are in it.
    private static func whole(_ r: CGRect) -> CGRect {
        let x0 = r.minX.rounded(), y0 = r.minY.rounded()
        return CGRect(x: x0, y: y0, width: r.maxX.rounded() - x0, height: r.maxY.rounded() - y0)
    }

    /// The file's image as the mask's whole space sees it: moved by the id's map, black where the
    /// file doesn't reach, at the file's own density (up to `maxEdge`).
    static func place(_ img: CIImage, _ id: String, maxEdge: CGFloat = 8192) -> CIImage {
        guard let t = map(id), img.extent.width > 0, img.extent.height > 0, !img.extent.isInfinite else { return img }
        let ow = img.extent.width, oh = img.extent.height
        // file px along the space's own x and y axes
        let inv = t.inverted()
        var w = hypot(inv.a * ow, inv.b * oh), h = hypot(inv.c * ow, inv.d * oh)
        let k = min(1, maxEdge / max(w, h, 1))
        w = max(1, (w * k).rounded()); h = max(1, (h * k).rounded())
        let toUnit = CGAffineTransform(a: 1 / ow, b: 0, c: 0, d: -1 / oh, tx: -img.extent.minX / ow, ty: 1 + img.extent.minY / oh)
        let toCI = CGAffineTransform(a: w, b: 0, c: 0, d: -h, tx: 0, ty: h)
        let m = toUnit.concatenating(t).concatenating(toCI)
        // straight: the file's own edge pixels reach its edge (they don't fade into the black past it)
        let straight = (abs(m.b) < 1e-9 && abs(m.c) < 1e-9) || (abs(m.a) < 1e-9 && abs(m.d) < 1e-9)
        let moved = straight ? img.clampedToExtent().transformed(by: m).cropped(to: whole(img.extent.applying(m))) : TurnedPicture.place(img, m, extent: CGRect(x: 0, y: 0, width: w, height: h))
        return moved
            .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0)))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }
}

// MARK: - Bent spaces (distorted and warped layers)

extension DocumentMaskSpace {
    /// The space isn't an affine part of the canvas: a distorted or warped layer's content.
    public var isBent: Bool { projective != nil || warp != nil }

    /// A canvas-px path in this space's px. Through a warp the curves are followed closely, not exactly.
    public func path(fromCanvas p: VectorPath) -> VectorPath {
        if warp != nil { return p.mapped { let n = normalised($0); return CGPoint(x: n.x * size.width, y: n.y * size.height) } }
        if let H = projective { return p.applying(H.inverse()) }
        return isCanvas ? p : p.applying(fromCanvas)
    }

    /// Whether all of a path (normalised to this space) is on the near side of the horizon.
    func reaches(_ v: VectorPath) -> Bool {
        guard let H = projective else { return true }
        return v.subpaths.allSatisfy { $0.nodes.allSatisfy { n in
            [n.anchor, n.inHandle, n.outHandle].allSatisfy { H.map(CGPoint(x: $0.x * size.width, y: $0.y * size.height)) != nil }
        } }
    }

    /// A path in this space's px on the canvas, as the compositor draws it.
    public func path(toCanvas p: VectorPath) -> VectorPath {
        if warp != nil { return p.mapped { canvasPoint(CGPoint(x: $0.x / max(size.width, 1e-9), y: $0.y / max(size.height, 1e-9))) } }
        if let H = projective { return p.applying(H) }
        return isCanvas ? p : p.applying(toCanvas)
    }

    /// A grey canvas image (y up, canvas × `scale`) seen in this space, at `rect` = size × `k`; black off the image.
    func pull(_ img: CIImage, canvasHeight H: CGFloat, scale: CGFloat, k: CGFloat, rect: CGRect) -> CIImage {
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0))
        if let W = warp, let Hc = projective {
            let P = Matrix3(CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: H * scale)) * Hc
            let uvToMask = CGAffineTransform(a: size.width * k, b: 0, c: 0, d: -size.height * k, tx: 0, ty: size.height * k)
            return DocPatchWarp.pull(img, mesh: W.scaled(to: size), destToUV: uvToMask.inverted(), contentToSource: P, extent: rect)
                .composited(over: black).cropped(to: rect)
        }
        if let P = ciProjective(maskScale: k, canvasHeight: H, scale: scale) {
            return DocWarp.apply(img, P.inverse(), extent: rect).composited(over: black).cropped(to: rect)
        }
        return img.composited(over: black).transformed(by: ciTransform(maskScale: k, canvasHeight: H, scale: scale).inverted()).cropped(to: rect)
    }

    /// The other way: a grey image of this space (y up, size × `k`) on the canvas at `scale`; black
    /// outside the space.
    func push(_ img: CIImage, canvasHeight H: CGFloat, scale: CGFloat, k: CGFloat, extent: CGRect) -> CIImage {
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0))
        let rect = img.extent
        if let W = warp, let Hc = projective {
            let P = Matrix3(CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: H * scale)) * Hc
            let uvToMask = CGAffineTransform(a: size.width * k, b: 0, c: 0, d: -size.height * k, tx: 0, ty: size.height * k)
            return DocPatchWarp.apply(img.clampedToExtent(), mesh: W.scaled(to: size), uvToSource: uvToMask, contentToOutput: P,
                                      domain: CGRect(x: 0, y: 0, width: 1, height: 1), extent: extent, sourceRect: rect)
                .composited(over: black).cropped(to: extent)
        }
        if let P = ciProjective(maskScale: k, canvasHeight: H, scale: scale) {
            return DocWarp.apply(img.clampedToExtent(), P, extent: extent, sourceRect: rect).composited(over: black).cropped(to: extent)
        }
        return img.transformed(by: ciTransform(maskScale: k, canvasHeight: H, scale: scale)).composited(over: black).cropped(to: extent)
    }
}

extension DocumentMaskOps {
    /// `convert` when a space is bent (a distorted or warped layer): paths go through the bend,
    /// other drawn items and frozen rasters are redrawn in the new space, one by one so each
    /// stays its own item. Items that read the image stay as they are.
    static func convertBent(_ mask: LayerMask, from: DocumentMaskSpace, to: DocumentMaskSpace, canvas: CGSize,
                            package: DocumentPackage) throws -> LayerMask {
        var out = mask
        out.recipes = [:]
        let rasters = DocumentSelection.rasters(package)
        // each space at the canvas's resolution, within the frozen masks' limit
        func rect(_ s: DocumentMaskSpace) -> (CGRect, CGFloat) {
            let k = min(max(s.scale, 1), DocumentMasks.frozenMaxEdge / max(s.size.width, s.size.height, 1))
            return (CGRect(x: 0, y: 0, width: max(1, (s.size.width * k).rounded()), height: max(1, (s.size.height * k).rounded())), k)
        }
        let c = min(1, DocumentMasks.frozenMaxEdge / max(canvas.width, canvas.height, 1))
        let canvasRect = CGRect(x: 0, y: 0, width: max(1, (canvas.width * c).rounded()), height: max(1, (canvas.height * c).rounded()))
        let items = mask.mask.items
        out.mask.items = []
        var next = 0
        while next < items.count {
            let item = items[next], start = next
            next += 1
            while next < items.count, items[next].continuesBrush(of: items[next - 1]) { next += 1 }
            switch item.shape {
            case .subject, .luminance, .colorRange, .sky, .background, .people, .object:
                out.mask.items.append(item)
            case .path(let v) where to.warp == nil && from.warp == nil && from.reaches(v):
                let px = v.applying(CGAffineTransform(scaleX: from.size.width, y: from.size.height))
                let there = to.path(fromCanvas: from.path(toCanvas: px))
                out.mask.items.append(item.with(.path(there.applying(CGAffineTransform(scaleX: 1 / max(to.size.width, 1e-9), y: 1 / max(to.size.height, 1e-9))))))
            default:
                let (fr, fk) = rect(from), (tr, tk) = rect(to)
                // an inverted brush is all of its strokes at once
                let brush = next - start > 1 || item.erases
                guard let one = brush ? MaskRenderer.brush(Array(items[start..<next]), extent: fr)
                    : MaskRenderer.render(Mask(base: 0, items: [MaskItem(.add, item.shape)]), base: CIImage(color: .black).cropped(to: fr),
                                          subject: nil, rasters: rasters) else { continue }
                let onCanvas = from.push(one, canvasHeight: canvas.height, scale: c, k: fk, extent: canvasRect)
                let id = try package.freezeMask(to.pull(onCanvas, canvasHeight: canvas.height, scale: c, k: tk, rect: tr))
                out.mask.items.append(MaskItem(item.op, .raster(id: id), inverted: item.inverted))
                if case .raster(let old) = item.shape, let r = mask.recipes[old] { out.recipes[id] = r }
            }
        }
        return out
    }
}
