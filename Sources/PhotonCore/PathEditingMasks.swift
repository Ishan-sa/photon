import CoreGraphics
import CoreImage
import Foundation

// Paths meeting masks: vector masks in a layer's own space, Rasterize ▸ Vector Mask, a path as a
// selection or fill area (`Mask`), and a selection's outline as a path (Make Work Path).

public extension PathEditing {

    // MARK: Vector mask space

    /// Vector-mask px → canvas px for `layer`: the layer's transform for a linked mask on a layer
    /// with its own placement (as the compositor draws it), else the identity.
    static func vectorMaskToCanvas(_ layer: DocLayer, linked: Bool, in doc: PhotonDocument) -> CGAffineTransform {
        guard linked, let t = layer.content.transform else { return .identity }
        return t.affine(content: DocumentRenderer.contentSize(of: layer, in: doc))
    }

    /// The layer's vector mask path in canvas px (nil when it has none).
    static func canvasPath(ofVectorMaskOf layer: DocLayer, in doc: PhotonDocument) -> VectorPath? {
        guard let vm = layer.vectorMask else { return nil }
        return vm.path.applying(vectorMaskToCanvas(layer, linked: vm.linked, in: doc))
    }

    /// `layer`'s vector mask with its path set from a canvas-px path, stored in the layer's own
    /// space when linked. Keeps the mask's other settings (or makes a linked one).
    static func vectorMask(canvasPath: VectorPath, for layer: DocLayer, in doc: PhotonDocument) -> VectorMask {
        var vm = layer.vectorMask ?? VectorMask(path: VectorPath())
        let t = vectorMaskToCanvas(layer, linked: vm.linked, in: doc)
        vm.path = t.isIdentity ? canvasPath : canvasPath.applying(t.inverted())
        return vm
    }

    // MARK: Paths as masks

    /// Mask items that fill `path` (units of `size`, top-left origin), normalised to `size`.
    /// Combine/Subtract components become add/subtract items; Intersect and Exclude need pixels,
    /// so such a path is drawn, traced and given as polygons instead.
    static func maskItems(for path: VectorPath, size: CGSize) -> [MaskItem] {
        guard size.width > 0, size.height > 0, !path.isEmpty else { return [] }
        let norm = CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height)
        let live = path.subpaths.filter { $0.nodes.count > 1 }
        let simple = live.enumerated().allSatisfy { i, s in i == 0 || s.operation == .combine || s.operation == .subtract }
        if simple {
            return live.enumerated().map { i, s in
                var c = s; c.closed = true; c.operation = .combine
                let op: MaskOp = i > 0 && s.operation == .subtract ? .subtract : .add
                return MaskItem(op, .path(VectorPath(subpaths: [c]).applying(norm)))
            }
        }
        // raster: draw with every operation, then trace the outline back as polygons
        let k = min(1, 2048 / max(size.width, size.height))
        let w = max(1, Int((size.width * k).rounded(.up))), h = max(1, Int((size.height * k).rounded(.up)))
        guard let cg = LayerRaster.pathMask(closedForFill(path), w: w, h: h, transform: CGAffineTransform(scaleX: k, y: k)),
              let grey = greyBytes(cg) else { return [] }
        let loops = CurveFitting.contours(grey, w: w, h: h).map { $0.map { CGPoint(x: $0.x / k, y: $0.y / k) } }
        let traced = CurveFitting.path(fromLoops: loops, fit: 0, simplify: 0.35 / k, minArea: 1 / (k * k))
        return maskItems(for: traced, size: size)
    }

    /// A canvas-px path as a selection: canvas-normalised, nothing outside it.
    static func selectionMask(_ path: VectorPath, canvas: CGSize) -> Mask {
        Mask(base: 0, items: maskItems(for: path, size: canvas))
    }

    /// Photoshop fills open subpaths as if closed.
    static func closedForFill(_ p: VectorPath) -> VectorPath {
        var q = p
        for i in q.subpaths.indices { q.subpaths[i].closed = true }
        return q
    }

    /// Fill Path onto a paint layer: the area in the layer's content space (normalised), for `PaintFill`.
    static func fillArea(_ canvasPath: VectorPath, layer: DocLayer, in doc: PhotonDocument) -> Mask {
        let sp = DocumentMaskSpace(layer: layer, in: doc, linked: true)
        return Mask(base: 0, items: maskItems(for: canvasPath.applying(sp.fromCanvas), size: sp.size))
    }

    /// Stroke Path with the brush: one brush stroke per subpath, points about `spacing` canvas px apart.
    static func strokePoints(_ canvasPath: VectorPath, spacing: CGFloat) -> [[CGPoint]] {
        canvasPath.subpaths.filter { $0.nodes.count > 1 }.map { flattened($0, spacing: max(spacing, 0.5)) }
    }

    // MARK: Rasterize

    /// Rasterize ▸ Vector Mask: draws the vector mask (feather, density and invert included) into
    /// `layer`'s layer mask as a frozen raster, multiplying with what the mask already hides,
    /// and returns the new layer mask. The vector mask itself is left for the caller to remove.
    static func rasterizedVectorMask(_ layer: DocLayer, in doc: PhotonDocument, package: DocumentPackage) throws -> LayerMask? {
        guard let vm = layer.vectorMask else { return layer.mask }
        var lm = layer.mask ?? LayerMask(Mask(base: 1))
        let space = DocumentMaskSpace(layer: layer, in: doc, linked: lm.linked)
        // at the layer's own resolution, or the canvas's where the layer is enlarged
        let k = min(max(1, space.scale), DocumentMasks.frozenMaxEdge / max(space.size.width, space.size.height, 1))
        let w = max(1, Int((space.size.width * k).rounded())), h = max(1, Int((space.size.height * k).rounded()))
        let toPx = vectorMaskToCanvas(layer, linked: vm.linked, in: doc)
            .concatenating(space.fromCanvas)
            .concatenating(CGAffineTransform(scaleX: CGFloat(w) / space.size.width, y: CGFloat(h) / space.size.height))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        var m: CIImage
        if let cg = LayerRaster.pathMask(vm.path, w: w, h: h, transform: toPx) {
            m = MaskRaster.ciImage(cg)
        } else {
            m = CIImage(color: .black).cropped(to: rect)
        }
        if vm.feather > 0 {
            // feather is canvas px; this raster has w / (size × scale) px per canvas px
            let perCanvas = CGFloat(w) / (space.size.width * space.scale)
            m = m.clampedToExtent().applyingGaussianBlur(sigma: vm.feather * Double(perCanvas)).cropped(to: rect)
        }
        m = DocKernels.maskFinish(m, invert: vm.invert, density: vm.density)
        // stored inverted and subtracted: mask × vector
        let hidden = DocKernels.maskFinish(m, invert: true, density: 1).cropped(to: rect)
        let id = try package.freezeMask(hidden)
        lm.mask.items.append(MaskItem(.subtract, .raster(id: id)))
        return lm
    }

    // MARK: Selection → path

    /// Make Work Path: the outline of a canvas-normalised selection as Béziers within `tolerance`
    /// canvas px (Photoshop's default is 2). `rasters` loads frozen mask items.
    static func path(fromSelection sel: Mask, canvas: CGSize, tolerance: CGFloat = 2,
                     rasters: ((String) -> CIImage?)? = nil) -> VectorPath {
        guard canvas.width > 0, canvas.height > 0 else { return VectorPath() }
        let k = min(1, 2048 / max(canvas.width, canvas.height))
        let w = max(1, Int((canvas.width * k).rounded())), h = max(1, Int((canvas.height * k).rounded()))
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        let grey = MaskRenderer.render(sel, base: CIImage(color: .black).cropped(to: rect), subject: nil, rasters: rasters).cropped(to: rect)
        guard let cg = MaskRaster.cgImage(grey), let bytes = greyBytes(cg) else { return VectorPath() }
        let sx = canvas.width / CGFloat(w), sy = canvas.height / CGFloat(h)
        let loops = CurveFitting.contours(bytes, w: w, h: h).map { $0.map { CGPoint(x: $0.x * sx, y: $0.y * sy) } }
        return CurveFitting.path(fromLoops: loops, fit: max(tolerance, 0.5), simplify: max(sx, sy) * 0.5, minArea: 4 * sx * sy)
    }

    /// The bytes of an 8-bit grey image, row 0 at the top.
    static func greyBytes(_ cg: CGImage) -> [UInt8]? {
        let w = cg.width, h = cg.height
        var out = [UInt8](repeating: 0, count: w * h)
        let ok = out.withUnsafeMutableBytes { buf -> Bool in
            guard let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? out : nil
    }
}
