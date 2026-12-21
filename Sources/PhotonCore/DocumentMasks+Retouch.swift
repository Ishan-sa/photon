import CoreImage
import Foundation

// Retouch layers in documents: full-canvas, strokes and fills normalised to the canvas. Remove's
// fill images live in the package's `assets/` instead of beside a photo (the compositor places them).

extension DocumentPackage {
    /// Runs Remove on `composite` (the canvas under the fill) and stores the fill in `assets/`.
    public func removeFill(engine: InpaintEngine, composite: CIImage, strokes: [BrushStroke], prompt: String?) async throws -> FillPatch {
        let (image, box) = try await Remover.fill(engine: engine, composite: composite, strokes: strokes, prompt: prompt)
        let file = try addAsset(image: image, format: .asGiven)     // as Remove made it (read colour-managed)
        return FillPatch(file: file, x: box.minX, y: box.minY, w: box.width, h: box.height, engine: engine.id, prompt: prompt)
    }
}
