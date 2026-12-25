import CoreGraphics
import CoreImage
import Foundation

/// Where a Clone Stamp or Healing Brush stroke copies from when it isn't simply so far away: a source that is
/// scaled, turned or flipped, or another document's picture (Window ▸ Clone Source).
public struct CloneMap: Codable, Equatable, Hashable, Sendable {
    /// A point of the canvas (0…1, from the top left) to the point of the picture it copies.
    public var a, b, c, d, tx, ty: Double
    /// The other document's picture, in the package's assets; nil: the document itself.
    public var image: String?

    public init(_ m: CGAffineTransform, image: String? = nil) {
        a = m.a; b = m.b; c = m.c; d = m.d; tx = m.tx; ty = m.ty; self.image = image
    }
    public var transform: CGAffineTransform { CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty) }

    /// The map after the canvas is remapped by `n` (its 0…1 to the new one's).
    func moved(_ n: CGAffineTransform) -> CloneMap {
        guard abs(n.a * n.d - n.b * n.c) > 1e-12 else { return self }
        let m = n.inverted().concatenating(transform)
        return CloneMap(image == nil ? m.concatenating(n) : m, image: image)
    }

    /// `src`, drawn so that each point of `ext` shows the point it copies.
    func placed(_ src: CIImage, in ext: CGRect) -> CIImage? {
        let m = transform
        guard abs(m.a * m.d - m.b * m.c) > 1e-12, !src.extent.isInfinite, src.extent.width > 0, src.extent.height > 0 else { return nil }
        func toPixels(_ r: CGRect) -> CGAffineTransform { CGAffineTransform(a: r.width, b: 0, c: 0, d: -r.height, tx: r.minX, ty: r.maxY) }
        let t = toPixels(src.extent).inverted().concatenating(m.inverted()).concatenating(toPixels(ext))
        return (image == nil ? src.clampedToExtent() : src).transformed(by: t)
    }
}

/// How the Clone Source panel shows a source: W and H, the angle and the flips.
public struct CloneTurn: Codable, Equatable, Hashable, Sendable {
    /// 1 = 100 %; below zero, flipped.
    public var scaleX = 1.0, scaleY = 1.0
    /// Degrees, clockwise.
    public var angle = 0.0
    public init(scaleX: Double = 1, scaleY: Double = 1, angle: Double = 0) { self.scaleX = scaleX; self.scaleY = scaleY; self.angle = angle }

    public static let scales = 0.01...10.0
    public var isPlain: Bool { scaleX == 1 && scaleY == 1 && angle.truncatingRemainder(dividingBy: 360) == 0 }

    /// From the canvas to the source, px, when `source` is copied to `target` and the picture is scaled and turned about it.
    public func map(source: CGPoint, target: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: -target.x, y: -target.y)
            .concatenating(CGAffineTransform(rotationAngle: -angle * .pi / 180))
            .concatenating(CGAffineTransform(scaleX: 1 / scaleX, y: 1 / scaleY))
            .concatenating(CGAffineTransform(translationX: source.x, y: source.y))
    }

    /// What a stroke keeps: nil when it only copies from so far away.
    public func stored(source: CGPoint, target: CGPoint, canvas: CGSize, from image: (asset: String, size: CGSize)? = nil) -> CloneMap? {
        isPlain && image == nil ? nil : full(source: source, target: target, canvas: canvas, from: image)
    }

    /// The same, for a source that is only so far away too (the overlay).
    public func full(source: CGPoint, target: CGPoint, canvas: CGSize, from image: (asset: String, size: CGSize)? = nil) -> CloneMap {
        let size = image?.size ?? canvas
        return CloneMap(CGAffineTransform(scaleX: canvas.width, y: canvas.height).concatenating(map(source: source, target: target))
            .concatenating(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height)), image: image?.asset)
    }
}

/// The Clone Source panel's Show Overlay: what the brush would copy, over the picture.
public enum CloneOverlay {
    public enum Blend: String, CaseIterable, Codable, Sendable {
        case normal, darken, lighten, difference
        public var label: String { rawValue.capitalized }
    }

    /// The part `area` (canvas px, from the top left) of the overlay at `scale` view px per canvas px.
    /// `source` and `base` are whole pictures of any size.
    public static func picture(source: CIImage, base: CIImage, map: CloneMap, canvas: CGSize, area: CGRect, scale: CGFloat, blend: Blend = .normal, invert: Bool = false) -> CIImage? {
        let ext = CGRect(origin: .zero, size: CGSize(width: canvas.width * scale, height: canvas.height * scale))
        guard var top = map.placed(source, in: ext), base.extent.width > 0, base.extent.height > 0 else { return nil }
        if invert { top = top.applyingFilter("CIColorInvert") }
        let x0 = (area.minX * scale).rounded(), x1 = (area.maxX * scale).rounded()
        let y0 = (ext.height - area.maxY * scale).rounded(), y1 = (ext.height - area.minY * scale).rounded()
        let r = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).intersection(ext)
        guard r.width >= 1, r.height >= 1 else { return nil }
        if blend != .normal {
            let under = base.transformed(by: CGAffineTransform(translationX: -base.extent.minX, y: -base.extent.minY))
                .transformed(by: CGAffineTransform(scaleX: ext.width / base.extent.width, y: ext.height / base.extent.height))
            let name = switch blend { case .darken: "CIDarkenBlendMode"; case .lighten: "CILightenBlendMode"; default: "CIDifferenceBlendMode" }
            top = top.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: under])
        }
        return top.cropped(to: r)
    }
}
