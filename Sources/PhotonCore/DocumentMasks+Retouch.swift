import CoreImage
import Foundation

// Retouch layers in documents: full-canvas, strokes and fills normalised to the canvas. Remove's
// fill images live in the package's `assets/` instead of beside a photo (the compositor places them).

extension DocumentPackage {
    /// Runs Remove on `composite` (the canvas under the fill) and stores the fill in `assets/`.
    /// `format` is the document's (`canvas.pixelFormat`): an 8-bit sRGB document fills in 8-bit
    /// sRGB as it always did; any other fills in its profile's floats and keeps its depth.
    public func removeFill(engine: InpaintEngine, composite: CIImage, strokes: [BrushStroke], prompt: String?,
                           format: DocPixelFormat = .legacy) async throws -> FillPatch {
        let precision: RemovePrecision = format.isLegacy ? .legacy : .document(format)
        let (image, box) = try await Remover.fill(engine: engine, composite: composite, strokes: strokes, prompt: prompt, precision: precision)
        // as Remove made it (read colour-managed); a wide document's at its profile and depth
        let file = try addAsset(image: image, format: format.isLegacy ? .asGiven : format)
        return FillPatch(file: file, x: box.minX, y: box.minY, w: box.width, h: box.height, engine: engine.id, prompt: prompt)
    }
}
