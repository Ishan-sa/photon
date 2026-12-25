import CoreGraphics
import CoreImage
import Foundation

/// The Type Mask tools (T): type that becomes a selection instead of a layer. The text is laid out
/// and drawn exactly as a type layer's is, so its edges have the Anti-Alias setting's softness.
public enum TypeMask {
    /// The text as grey on the canvas (white letters, whatever their colours), `width` × `height`
    /// with Core Image's origin at the bottom left.
    public static func cgImage(_ text: TextContent, canvas: CGSize, ppi: Double, width: Int, height: Int) -> CGImage? {
        guard canvas.width > 0, canvas.height > 0, let ctx = LayerRaster.grayContext(width, height) else { return nil }
        var t = text
        for i in t.runs.indices { t.runs[i].color = .white }
        let lay = TypeLayout.cached(t, ppi: ppi)
        // the layout draws y-up from `H`; the canvas is y-down
        let H = lay.size.height
        ctx.scaleBy(x: CGFloat(width) / canvas.width, y: CGFloat(height) / canvas.height)
        ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: H)
            .concatenating(t.transform.affine(content: lay.size))
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.height)))
        lay.draw(in: ctx, flipHeight: H, placed: t.transform.affine(content: lay.size))
        return ctx.makeImage()
    }

    /// The selection the text makes, or nil when no letter reaches the canvas.
    public static func selection(_ text: TextContent, canvas: CGSize, ppi: Double, into package: DocumentPackage) throws -> Mask? {
        let r = DocumentSelection.rasterSize(canvas: canvas)
        guard !text.plainText.isEmpty, let cg = cgImage(text, canvas: canvas, ppi: ppi, width: r.width, height: r.height) else { return nil }
        let m = try DocumentSelection.frozenSelection(CIImage(cgImage: cg, options: [.colorSpace: NSNull()]), into: package)
        return DocumentSelection.isEmpty(m, canvas: canvas, rasters: DocumentSelection.rasters(package)) ? nil : m
    }
}
