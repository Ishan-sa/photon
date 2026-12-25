import CoreGraphics
import CoreImage
import Foundation

// Turning layers into pixels, for every command that does it (Rasterize, Merge, Apply Layer Mask,
// Content-Aware Fill's Current Layer, Convert to Smart Object): what goes into the pixels, and how
// much canvas they need, in one place.
//
// - The pixels are drawn in the document's own colours, depth and global light.
// - What stays on the layer (opacity, masks, styles…) isn't drawn into them as well.
// - Pixels past the canvas's edges are kept, as Photoshop keeps them: the bitmap covers the canvas
//   and whatever the layers have beyond it.

extension PhotonDocument {
    /// This document (canvas, depth, global light…) with only `layers` in it.
    func holding(_ layers: [DocLayer]) -> PhotonDocument {
        var d = self
        d.layers = layers
        d.guides = []; d.savedSelections = []; d.paths = []; d.workPath = nil; d.slices = []; d.clearRemarks()
        d.comps = []; d.appliedComp = nil; d.lastState = nil; d.compLook = nil; d.animation = nil; d.video = d.video?.still()
        return d
    }

    /// The document's canvas moved and resized to `frame` (canvas px): everything keeps its place.
    func canvas(on frame: CGRect) -> PhotonDocument {
        guard frame != canvasRect else { return self }
        return CanvasRemap(map: CGAffineTransform(translationX: -frame.minX, y: -frame.minY), oldSize: size, newSize: frame.size).apply(to: self)
    }
}

extension DocLayer {
    /// The layer's own pixels, nothing it does to them: full opacity, Normal, no masks, styles,
    /// Blend If, Advanced Blending or clipping (and without `filters`, no smart filters).
    func ownPixels(filters keep: Bool) -> DocLayer {
        var l = self
        l.visible = true; l.opacity = 1; l.fill = 1; l.blend = .normal; l.clipped = false; l.isBackground = false; l.link = nil
        l.mask = nil; l.vectorMask = nil; l.styles = []; l.blendIf = nil; l.advancedBlending = nil
        if !keep { l.filters = []; l.filterMask = nil }
        return l
    }
}

enum LayerBaking {
    /// The biggest bitmap a layer off the canvas may need (px); past it only the canvas is kept.
    static let maxPixels: CGFloat = 150_000_000

    /// The canvas, grown to everything `layers` have past its edges. Just the canvas when one of
    /// them spans it (a gradient or pattern fill, a smart filter, an artboard).
    static func frame(of layers: [DocLayer], in doc: PhotonDocument) -> CGRect {
        let canvas = doc.canvasRect
        func spans(_ l: DocLayer) -> Bool {
            if !l.filters.isEmpty || l.isArtboard { return true }
            if case .fill(let f) = l.content, case .gradient = f.kind { return true }
            return l.children.contains(where: spans)
        }
        guard !layers.contains(where: spans) else { return canvas }
        let all = layers.compactMap { doc.bounds(of: $0) }.reduce(canvas) { u, b in
            b.minX.isFinite && b.minY.isFinite && b.maxX.isFinite && b.maxY.isFinite ? u.union(b) : u
        }
        let f = all.insetBy(dx: 0.001, dy: 0.001).integral.union(canvas)
        return fits(f, canvas) ? f : canvas
    }

    /// Whether a bitmap covering `f` is of a size to make.
    static func fits(_ f: CGRect, _ canvas: CGRect) -> Bool {
        let limit = CGFloat(PSDFile.maxSide)
        return f.width * f.height <= max(maxPixels, canvas.width * canvas.height)
            && f.width <= max(limit, canvas.width) && f.height <= max(limit, canvas.height)
    }

    /// `doc` (or `ids` of it) over `frame` as an embedded bitmap.
    static func asset(_ doc: PhotonDocument, ids: Set<UUID>? = nil, frame: CGRect, renderer: DocumentRenderer) throws -> String {
        try DocumentLayerOps.renderAsset(doc.canvas(on: frame), ids: ids, renderer: renderer)
    }

    /// A pixel layer's content: an embedded bitmap covering `frame`.
    static func content(_ asset: String, _ frame: CGRect) -> LayerContent {
        .paint(PaintContent(width: Int(frame.width), height: Int(frame.height),
                            transform: LayerTransform(x: Double(frame.midX), y: Double(frame.midY)), bitmapAssetID: asset))
    }
}
