import CoreGraphics
import CoreImage
import Foundation

// Moving masks between spaces, and the mask commands that need it (owner: core/agents; shared
// with the app's mask gestures).
//
// - Link / Unlink re-express a layer mask (or vector mask) in the other space so it stays where
//   it is on the canvas: a linked mask lives in the layer's own content (normalised), an
//   unlinked one on the canvas. Shapes are mapped exactly; frozen `.raster` items keep their pixels
//   and note where they sit (MaskRasterPlacement.swift); image-reading items (luminance, colour range, AI) read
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
        .path(path(fromCanvas: p).applying(CGAffineTransform(scaleX: 1 / max(size.width, 1e-9), y: 1 / max(size.height, 1e-9))))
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
    /// Frozen rasters keep their pixels and note where they sit (MaskRasterPlacement.swift); into or
    /// out of a distorted or warped layer they are redrawn into new rasters in `package`, with
    /// `canvas` the document's size.
    public static func convert(_ mask: LayerMask, from: DocumentMaskSpace, to: DocumentMaskSpace, canvas: CGSize,
                               package: DocumentPackage?) throws -> LayerMask {
        guard from != to else { return mask }
        if from.isBent || to.isBent, let package { return try convertBent(mask, from: from, to: to, canvas: canvas, package: package) }
        var out = from.remap(to: to).apply(to: mask)
        // recipes of rasters that are no longer in the mask go with them
        let used = Set(DocumentSelection.rasterIDs(out.mask))
        out.recipes = out.recipes.filter { used.contains($0.key) }
        return out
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
        var out = try convert(lm, from: from, to: to, canvas: doc.size, package: package)
        out.linked = linked
        l.mask = out
    }

    /// The same for a vector mask: its path moves between the layer's content px and canvas px.
    public static func setVectorMaskLinked(_ linked: Bool, layer l: inout DocLayer, in doc: PhotonDocument) throws {
        guard var vm = l.vectorMask else { throw MaskError.noMask("“\(l.name)” has no vector mask.") }
        guard vm.linked != linked else { return }
        if l.content.transform != nil {
            let sp = DocumentMaskSpace(layer: l, in: doc, linked: true)      // through its distortion and warp too
            vm.path = linked ? sp.path(fromCanvas: vm.path) : sp.path(toCanvas: vm.path)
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

    /// Layer ▸ Layer Mask ▸ Apply: bakes the layer mask into a pixel layer's pixels
    /// (`DocumentMasks.apply`) and removes the mask. Opacity, Fill, blend,
    /// styles, clipping and the vector mask stay on the layer.
    public static func apply(_ id: UUID, in doc: inout PhotonDocument, renderer: DocumentRenderer) throws {
        guard let l = doc.layer(id) else { throw MaskError.cantApply("No such layer.") }
        if let why = applyRefusal(l) { throw MaskError.cantApply(why) }
        _ = try DocumentMasks.apply(id, in: &doc, renderer: renderer)
    }
}
