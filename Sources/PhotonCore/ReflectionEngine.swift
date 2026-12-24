import CoreGraphics
import CoreImage
import Foundation

/// Something that takes a window's reflection out of a photo taken through it: given the photo, it gives back
/// the scene behind the glass, the same size.
///
/// Nothing on the Mac does this well enough: telling two pictures apart that were added together needs a model
/// trained for it, and the classical ways (keeping the sharper gradients, looking for a doubled edge) leave ghosts
/// or take real detail along. So Photon has the place for one and shows Reflections only when an engine is there.
public protocol ReflectionEngine: Sendable {
    var id: String { get }
    var name: String { get }
    /// The longest side it works at; bigger photos get its correction scaled up.
    var workingSize: Int { get }
    func separate(_ image: CGImage) async throws -> CGImage
}

public enum ReflectionEngines {
    nonisolated(unsafe) private static var added: [ReflectionEngine] = []
    private static let lock = NSLock()

    /// Engines that can be used here. None comes with Photon.
    public static func available() -> [ReflectionEngine] { lock.lock(); defer { lock.unlock() }; return added }
    public static func add(_ e: ReflectionEngine) { lock.lock(); added.removeAll { $0.id == e.id }; added.append(e); lock.unlock() }
    public static func remove(_ id: String) { lock.lock(); added.removeAll { $0.id == id }; lock.unlock() }
}

public enum ReflectionCleanup {
    public static let layerName = "Reflections"

    /// Settings as they are by now, with the Reflections layer that was worked out on earlier ones.
    public static func adding(_ made: EditSettings, to now: EditSettings) -> EditSettings {
        var e = now
        e.layers.removeAll { l in l.name == layerName && l.isRetouch && !made.layers.contains { $0.id == l.id } }
        return e.taking(layerName, from: made)
    }

    /// Takes the reflections out: a fill over the whole photo on a Reflections layer, whose Opacity is the amount.
    /// Only the difference the engine made is applied, so the photo keeps its own detail and depth.
    public static func remove(from src: SourceImage, _ settings: EditSettings, photo: URL, engine: ReflectionEngine) async throws -> EditSettings {
        var e = settings
        e.layers.removeAll { $0.name == layerName && $0.isRetouch }
        let at = e.layers.firstIndex { !$0.isRetouch } ?? e.layers.count
        var below = e
        below.layers = Array(e.layers.prefix(at))
        let full = Pipeline.render(src, below.resolved(src), maxDimension: nil, crop: false)
        let ext = full.extent, k = min(1, CGFloat(engine.workingSize) / max(ext.width, ext.height))
        let size = CGSize(width: (ext.width * k).rounded(), height: (ext.height * k).rounded()), rect = CGRect(origin: .zero, size: size)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let small = full.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY)).clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: size.width / ext.width, y: size.height / ext.height)).cropped(to: rect)
        guard let input = Remover.ctx.createCGImage(small, from: rect, format: .RGBA8, colorSpace: srgb) else { throw InpaintError.badResult }
        let out = try await engine.separate(input)
        guard out.width == input.width, out.height == input.height else { throw InpaintError.badResult }
        // the photo plus what the engine changed (in light, not in display values), brought up to full size
        let w = input.width, h = input.height, linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        func light(_ cg: CGImage) -> [Float] {
            var px = [Float](repeating: 0, count: w * h * 4)
            Remover.ctx.render(CIImage(cgImage: cg), toBitmap: &px, rowBytes: w * 16, bounds: rect, format: .RGBAf, colorSpace: linear)
            return px
        }
        let had = light(input)
        var change = light(out)
        for i in change.indices { change[i] = i % 4 == 3 ? 0 : change[i] - had[i] }       // (no alpha: it only adds)
        let delta = CIImage(bitmapData: change.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: linear)
            .clampedToExtent().transformed(by: CGAffineTransform(scaleX: ext.width / size.width, y: ext.height / size.height)).cropped(to: CGRect(origin: .zero, size: ext.size))
        let result = delta.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: full.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))])
            .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1), "inputMaxComponents": CIVector(x: 64, y: 64, z: 64, w: 1)])
            .cropped(to: CGRect(origin: .zero, size: ext.size))
        guard let patch = Remover.ctx.createCGImage(result, from: result.extent, format: .RGBAh, colorSpace: linear) else { throw InpaintError.badResult }
        let file = try FillStore.save(patch, for: photo)
        e.layers.insert(Layer(.retouch(Retouch(strokes: [], fills: [FillPatch(file: file, x: 0, y: 0, w: 1, h: 1, engine: engine.id)])), name: layerName), at: at)
        return e
    }
}
