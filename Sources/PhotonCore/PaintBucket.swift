import CoreGraphics
import CoreImage
import Foundation

/// Photoshop's Paint Bucket: the colour-similar area around a click (Magic Wand's rule: every
/// channel within `tolerance`, 0…255; only connected pixels when `contiguous`), softened by one
/// pixel with `antiAlias`, limited to the selection, then filled as a `PaintFill` (a frozen raster
/// area) on a paint layer, or into a mask.
public enum PaintBucket {
    /// Long edge the bucket samples and freezes its area at.
    public static var maxEdge: CGFloat = 4096

    public struct Options: Equatable, Sendable {
        public var tolerance: Int = 32
        public var contiguous = true
        public var antiAlias = true
        /// Sample the composite (true) or the target layer alone.
        public var sampleAll = false
        public init(tolerance: Int = 32, contiguous: Bool = true, antiAlias: Bool = true, sampleAll: Bool = false) {
            self.tolerance = tolerance; self.contiguous = contiguous; self.antiAlias = antiAlias; self.sampleAll = sampleAll
        }
    }

    /// The area (1 = fill) a click at pixel (`x`, `y`) of `src` fills, times `selection` if any.
    public static func area(_ src: RGBABitmap, x: Int, y: Int, options o: Options, selection: SelectionMatte? = nil) -> SelectionMatte {
        var m = MagicWand.select(src, x: x, y: y, tolerance: o.tolerance, contiguous: o.contiguous)
        if o.antiAlias { m = m.antialiased() }
        if let sel = selection, sel.width == m.width, sel.height == m.height {
            m.values.withUnsafeMutableBufferPointer { v in
                sel.values.withUnsafeBufferPointer { s in for i in 0..<v.count { v[i] *= s[i] } }
            }
        }
        return m
    }

    /// The bucket's area for a click at canvas px `p`, canvas-normalised (one frozen raster in
    /// `package`), or nil when the click is off the canvas or nothing would be filled.
    /// `layer` is what's sampled when `sampleAll` is off.
    public static func area(at p: CGPoint, layer: UUID?, selection: Mask?, options o: Options, doc: PhotonDocument,
                            renderer: DocumentRenderer, package: DocumentPackage) throws -> Mask? {
        let c = doc.canvas
        let k = min(1, maxEdge / CGFloat(max(c.width, c.height, 1)))
        let w = max(1, Int((CGFloat(c.width) * k).rounded())), h = max(1, Int((CGFloat(c.height) * k).rounded()))
        let x = Int((p.x * CGFloat(w) / CGFloat(c.width)).rounded(.down)), y = Int((p.y * CGFloat(h) / CGFloat(c.height)).rounded(.down))
        guard x >= 0, y >= 0, x < w, y < h else { return nil }
        let img = (o.sampleAll || layer == nil) ? renderer.render(doc, scale: k) : renderer.render(doc, layers: [layer!], scale: k)
        let src = RGBABitmap(ciImage: img.cropped(to: CGRect(x: 0, y: 0, width: w, height: h)), colorSpace: c.colorSpace.cgSpace)
        let sel = selection.map { SelectionMatte(DocumentSelection.bitmap($0, width: w, height: h, rasters: DocumentSelection.rasters(package), deep: c.deepMasks)) }
        let m = area(src, x: x, y: y, options: o, selection: sel)
        guard !m.isEmpty else { return nil }
        return Mask(base: 0, items: [MaskItem(.add, .raster(id: try DocumentSelection.freeze(m.bitmap(deep: package.deepMasks), into: package)))])
    }

    /// Clicks the bucket on a document: fills `color` at `opacity` into the area on paint layer
    /// `layer` (or a new paint layer above it when it isn't one). Returns the layer filled, or nil
    /// when nothing was.
    @discardableResult
    public static func fill(at p: CGPoint, color: RGB, opacity: Double, layer: UUID?, selection: Mask?, options: Options,
                            in d: inout PhotonDocument, renderer: DocumentRenderer, package: DocumentPackage) throws -> UUID? {
        guard let a = try area(at: p, layer: layer, selection: selection, options: options, doc: d, renderer: renderer, package: package) else { return nil }
        return try DocumentSelection.paintFill(a, color: color, opacity: opacity, layer: layer, in: &d, package: package)
    }
}
