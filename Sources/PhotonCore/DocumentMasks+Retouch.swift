import CoreImage
import Foundation

// Retouch layers in documents: full-canvas, strokes and fills normalised to the canvas. Remove's
// fill images live in the package's `assets/` instead of beside a photo.

extension Retouch {
    /// Applies the strokes, then the fills read from `package` (documents). `img` is what's below
    /// the Retouch layer on the canvas ("sample all layers").
    public func apply(to img: CIImage, package: DocumentPackage) -> CIImage {
        var out = img
        for s in strokes where !s.stroke.points.isEmpty { out = Self.apply(s, to: out) }
        return Self.place(fills, on: out) { package.fillImage($0) }
    }

    /// Places fill patches on `img` using `load` to read each patch.
    static func place(_ fills: [FillPatch], on img: CIImage, load: (String) -> CIImage?) -> CIImage {
        var out = img
        let ext = img.extent
        for f in fills {
            guard var patch = load(f.file) else { continue }
            if f.turns % 4 != 0 { patch = Pipeline.turn(patch, f.turns) }
            let r = CGRect(x: ext.minX + CGFloat(f.x) * ext.width, y: ext.minY + (1 - CGFloat(f.y + f.h)) * ext.height,
                           width: CGFloat(f.w) * ext.width, height: CGFloat(f.h) * ext.height)
            let placed = patch
                .transformed(by: CGAffineTransform(translationX: -patch.extent.minX, y: -patch.extent.minY))
                .transformed(by: CGAffineTransform(scaleX: r.width / patch.extent.width, y: r.height / patch.extent.height))
                .transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY))
            out = placed.composited(over: out).cropped(to: ext)
        }
        return out
    }
}

extension DocumentPackage {
    private final class Box: NSObject, @unchecked Sendable { let image: CIImage; init(_ i: CIImage) { image = i } }
    nonisolated(unsafe) private static let fillCache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 32; return c }()

    /// A Remove fill image stored in `assets/` (cached).
    public func fillImage(_ file: String) -> CIImage? {
        let url = assetURL(file)
        let key = url.path as NSString
        if let hit = Self.fillCache.object(forKey: key) { return hit.image }
        guard let img = CIImage(contentsOf: url) else { return nil }
        Self.fillCache.setObject(Box(img), forKey: key)
        return img
    }

    /// Runs Remove on `composite` (the canvas under the fill) and stores the fill in `assets/`.
    public func removeFill(engine: InpaintEngine, composite: CIImage, strokes: [BrushStroke], prompt: String?) async throws -> FillPatch {
        let (image, box) = try await Remover.fill(engine: engine, composite: composite, strokes: strokes, prompt: prompt)
        let file = try addAsset(image: image)
        return FillPatch(file: file, x: box.minX, y: box.minY, w: box.width, h: box.height, engine: engine.id, prompt: prompt)
    }
}
