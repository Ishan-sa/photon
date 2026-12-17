import CoreGraphics
import CoreImage
import Foundation

// Moving masks between spaces, and the mask commands that need it (owner: core/agents; shared
// with the app's mask gestures).
//
// - Link / Unlink re-express a layer mask (or vector mask) in the other space so it stays where
//   it is on the canvas: a linked mask lives in the layer's own content (normalised), an
//   unlinked one on the canvas. Shapes are mapped exactly; frozen `.raster` items are resampled
//   into a new raster in the package; image-reading items (luminance, colour range, AI) read
//   pixels in whichever space they land in, so they stay as they are.
// - Canvas-px paths (selections, the Paths panel) become `.path` mask items in a mask's space.
// - Apply Layer Mask bakes a pixel layer's mask into its pixels.

extension DocumentMaskSpace {
    /// This space's px → `other`'s px, as a remap of normalised coordinates (old = self, new = other).
    public func remap(to other: DocumentMaskSpace) -> CanvasRemap {
        CanvasRemap(map: toCanvas.concatenating(other.fromCanvas), oldSize: size, newSize: other.size)
    }

    /// A canvas-px path as a mask item shape in this space (normalised, top-left origin).
    public func shape(canvasPath p: VectorPath) -> MaskShape {
        .path(p.applying(fromCanvas.concatenating(CGAffineTransform(scaleX: 1 / max(size.width, 1e-9), y: 1 / max(size.height, 1e-9)))))
    }
}

public enum DocumentMaskOps {
    public enum MaskError: Error, LocalizedError, Equatable {
        case noMask(String)
        case cantApply(String)
        public var errorDescription: String? {
            switch self {
            case .noMask(let s), .cantApply(let s): s
            }
        }
    }

    // MARK: Link / Unlink

    /// Re-expresses `mask` (living in `from`) in `to`, so it covers the same canvas pixels.
    /// Frozen rasters are resampled into new rasters in `package` (left as they are without one).
    public static func convert(_ mask: LayerMask, from: DocumentMaskSpace, to: DocumentMaskSpace,
                               package: DocumentPackage?) throws -> LayerMask {
        guard from != to else { return mask }
        let remap = from.remap(to: to)
        var out = mask
        out.mask = remap.apply(to: mask.mask)
        var recipes: [String: MaskShape] = [:]
        for (i, item) in out.mask.items.enumerated() {
            guard case .raster(let id) = item.shape else { continue }
            guard let package, let old = package.maskImage(id) else { continue }
            let newID = try package.freezeMask(resample(old, remap: remap, newSize: to.size))
            out.mask.items[i] = MaskItem(item.op, .raster(id: newID))
            if let r = mask.recipes[id] { recipes[newID] = remap.apply(to: r) }
        }
        // recipes of rasters that are no longer in the mask go with them
        out.recipes = recipes
        return out
    }

    /// A grey raster covering one whole space, redrawn to cover `newSize`'s space (black where the
    /// old space didn't reach). Kept at about the old raster's density, at most `frozenMaxEdge`.
    static func resample(_ img: CIImage, remap: CanvasRemap, newSize: CGSize) -> CIImage {
        let ow = img.extent.width, oh = img.extent.height
        // raster px per old-space px, over new-space px per old-space px
        let density = ow / max(remap.oldSize.width, 1) / max(CGFloat(remap.lengthScale), 1e-9)
        var nw = max(1, (newSize.width * density).rounded()), nh = max(1, (newSize.height * density).rounded())
        let k = min(1, DocumentMasks.frozenMaxEdge / max(nw, nh))
        nw = max(1, (nw * k).rounded()); nh = max(1, (nh * k).rounded())
        // old raster CI px → old normalised (top-left) → new normalised → new raster CI px
        let toOldNorm = CGAffineTransform(a: 1 / ow, b: 0, c: 0, d: -1 / oh, tx: -img.extent.minX / ow, ty: 1 + img.extent.minY / oh)
        let toNewCI = CGAffineTransform(a: nw, b: 0, c: 0, d: -nh, tx: 0, ty: nh)
        let t = toOldNorm.concatenating(remap.normalised).concatenating(toNewCI)
        let rect = CGRect(x: 0, y: 0, width: nw, height: nh)
        return img.transformed(by: t).composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0))).cropped(to: rect)
    }

    /// Link (true) or unlink (false) a layer's mask, keeping it where it is on the canvas.
    /// Full-canvas layers (adjustment, fill, group) only flip the switch: their masks are on the
    /// canvas either way.
    public static func setMaskLinked(_ linked: Bool, layer l: inout DocLayer, in doc: PhotonDocument,
                                     package: DocumentPackage?) throws {
        guard let lm = l.mask else { throw MaskError.noMask("“\(l.name)” has no layer mask.") }
        guard lm.linked != linked else { return }
        let from = DocumentMaskSpace(layer: l, in: doc, linked: lm.linked)
        let to = DocumentMaskSpace(layer: l, in: doc, linked: linked)
        var out = try convert(lm, from: from, to: to, package: package)
        out.linked = linked
        l.mask = out
    }

    /// The same for a vector mask: its path moves between the layer's content px and canvas px.
    public static func setVectorMaskLinked(_ linked: Bool, layer l: inout DocLayer, in doc: PhotonDocument) throws {
        guard var vm = l.vectorMask else { throw MaskError.noMask("“\(l.name)” has no vector mask.") }
        guard vm.linked != linked else { return }
        if let t = l.content.placement, t.isWarped {
            let size = DocumentRenderer.contentSize(of: l, in: doc)   // through the warp too
            vm.path = linked ? vm.path.mapped { t.toContent($0, content: size) ?? $0 } : vm.path.mapped { t.toCanvas($0, content: size) }
        } else if let t = l.content.transform {
            let h = t.homography(content: DocumentRenderer.contentSize(of: l, in: doc))   // projective when distorted
            vm.path = vm.path.applying(linked ? h.inverse() : h)
        }
        vm.linked = linked
        l.vectorMask = vm
    }

    // MARK: Masks from canvas paths

    /// A layer mask that reveals inside canvas-px `paths` (Photoshop's Add Mask with a selection),
    /// in the space the layer's mask uses (linked unless `linked` says otherwise).
    public static func mask(revealing paths: [VectorPath], layer l: DocLayer, in doc: PhotonDocument, linked: Bool = true) -> LayerMask {
        let space = DocumentMaskSpace(layer: l, in: doc, linked: linked)
        return LayerMask(Mask(base: 0, items: paths.map { MaskItem(.add, space.shape(canvasPath: $0)) }), linked: linked)
    }

    // MARK: Apply Layer Mask

    /// Why Apply Layer Mask isn't available on `l` (Photoshop's rules), or nil when it is.
    public static func applyRefusal(_ l: DocLayer) -> String? {
        guard l.mask != nil else { return "“\(l.name)” has no layer mask." }
        switch l.content {
        case .paint: return nil
        case .image: return "“\(l.name)” is a smart object: Photoshop can't apply a mask to it. Rasterize it first, or keep the mask (it is non-destructive)."
        case .text, .shape: return "“\(l.name)” is a \(l.kindLabel.lowercased()): rasterize it before applying its mask."
        case .adjustment, .fill: return "An adjustment or fill layer's mask is its only pixels, so it can't be applied."
        case .group: return "A group's mask can't be applied; merge the group first."
        }
    }

    /// Layer ▸ Layer Mask ▸ Apply: bakes the layer mask into a pixel layer's pixels (rendered into an
    /// embedded canvas-sized bitmap, like a merge) and removes the mask. Opacity, Fill, blend,
    /// styles, clipping and the vector mask stay on the layer.
    public static func apply(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { throw MaskError.cantApply("No such layer.") }
        if let why = applyRefusal(l) { throw MaskError.cantApply(why) }
        var src = doc
        src.update(id) { x in
            x.visible = true; x.opacity = 1; x.fill = 1; x.blend = .normal; x.styles = []; x.vectorMask = nil; x.clipped = false
            x.mask?.enabled = true
        }
        let asset = try DocumentLayerOps.renderAsset(src, ids: [id], renderer: renderer)
        let canvas = doc.canvas
        var vector = l.vectorMask
        if var vm = vector, vm.linked, let t = l.content.transform {
            // the new content is the canvas itself (centred, 100%): content px = canvas px
            vm.path = vm.path.applying(t.homography(content: DocumentRenderer.contentSize(of: l, in: doc)))
            vector = vm
        }
        doc.update(id) { x in
            x.content = .paint(PaintContent(width: canvas.width, height: canvas.height, transform: .centred(in: canvas), bitmapAssetID: asset))
            x.mask = nil
            x.vectorMask = vector
        }
    }
}
