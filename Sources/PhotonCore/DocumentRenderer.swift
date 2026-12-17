import CoreGraphics
import CoreImage
import Foundation

/// Composites a `PhotonDocument` (owner: compositor agent).
///
/// Contract:
/// - `render` returns the canvas at `scale` (1 = full size) with extent origin (0,0) and size
///   canvas × scale, transparent where nothing is painted (the view draws the checkerboard).
/// - Rules follow the design doc: bottom to top; per layer content → erase → Fill → styles →
///   layer mask × vector mask → blend + Opacity; clipping sets; Pass Through vs isolated groups;
///   gamma-encoded blending; adjustment layers act on what is below them in their group/clip set.
/// - Image layers render through `Pipeline.render` from the package's asset, at the size their
///   transform needs, cached per (asset, settings, size).
public final class DocumentRenderer: @unchecked Sendable {
    public let package: DocumentPackage

    public init(package: DocumentPackage) { self.package = package }

    /// The whole canvas, composited.
    public func render(_ doc: PhotonDocument, scale: CGFloat) -> CIImage {
        let w = CGFloat(doc.canvas.width) * scale, h = CGFloat(doc.canvas.height) * scale
        return CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))   // stub
    }

    /// Only some layers (merge down, stamp, thumbnails), composited on transparency.
    public func render(_ doc: PhotonDocument, layers ids: Set<UUID>, scale: CGFloat) -> CIImage {
        render(doc, scale: scale)   // stub
    }

    /// One layer's own content (before mask/blend), for the Layers panel thumbnail, fitted in `maxEdge`.
    public func thumbnail(_ layerID: UUID, in doc: PhotonDocument, maxEdge: CGFloat) -> CGImage? { nil }   // stub

    /// The layer's mask as rendered (grey, canvas extent at `scale`), for mask thumbnails and overlays.
    public func maskImage(_ layerID: UUID, in doc: PhotonDocument, scale: CGFloat) -> CIImage? { nil }   // stub

    /// A rendered image as a CGImage in the document's colour space (export, preview.jpg, merges).
    public func cgImage(_ image: CIImage, colorSpace: DocColorSpace) -> CGImage? {
        DocumentRenderer.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace.cgSpace)
    }

    /// Forget cached renders (after an asset changed on disk).
    public func invalidate() {}

    public static let context = CIContext(options: [.cacheIntermediates: false])
}
