import CoreGraphics

/// Maps full-resolution output pixels (top-left origin) to view points:
/// `view = centre + R(rotation) · ((p − size/2) · scale)`.
struct ViewTransform: Equatable {
    var center: CGPoint      // view position of the image centre
    var scale: CGFloat       // view points per output pixel
    var rotation: CGFloat    // radians, clockwise on screen
    var size: CGSize         // output size in pixels

    static let padding: CGFloat = 16

    /// Scale that fits the (rotated) image inside the view.
    static func fitScale(_ image: CGSize, in view: CGSize, rotation: CGFloat = 0) -> CGFloat {
        guard image.width > 0, image.height > 0 else { return 1 }
        let b = bounds(image, rotation: rotation)
        return max(0.0001, min((view.width - 2 * padding) / b.width, (view.height - 2 * padding) / b.height))
    }

    /// Size of the axis-aligned box around the image turned by `rotation`, at scale 1.
    static func bounds(_ image: CGSize, rotation: CGFloat) -> CGSize {
        let c = abs(cos(rotation)), s = abs(sin(rotation))
        return CGSize(width: c * image.width + s * image.height, height: s * image.width + c * image.height)
    }

    /// Largest pan (view points) that still keeps the image over the view where it can.
    static func panLimit(_ image: CGSize, in view: CGSize, scale: CGFloat, rotation: CGFloat) -> CGSize {
        let b = bounds(image, rotation: rotation)
        return CGSize(width: max(0, (b.width * scale - view.width) / 2), height: max(0, (b.height * scale - view.height) / 2))
    }

    func toView(_ p: CGPoint) -> CGPoint {
        let q = CGPoint(x: (p.x - size.width / 2) * scale, y: (p.y - size.height / 2) * scale)
        let r = Self.rotate(q, rotation)
        return CGPoint(x: center.x + r.x, y: center.y + r.y)
    }

    func toImage(_ v: CGPoint) -> CGPoint {
        let r = Self.rotate(CGPoint(x: v.x - center.x, y: v.y - center.y), -rotation)
        return CGPoint(x: r.x / scale + size.width / 2, y: r.y / scale + size.height / 2)
    }

    /// The same transform with the rotation taken out (for drawing inside a rotated canvas).
    var unrotated: ViewTransform { ViewTransform(center: center, scale: scale, rotation: 0, size: size) }

    /// A view point moved into the unrotated frame.
    func unrotate(_ v: CGPoint) -> CGPoint {
        let r = Self.rotate(CGPoint(x: v.x - center.x, y: v.y - center.y), -rotation)
        return CGPoint(x: center.x + r.x, y: center.y + r.y)
    }

    /// Rotates drawing done in the unrotated frame onto the screen.
    var canvasRotation: CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: center.y).rotated(by: rotation).translatedBy(x: -center.x, y: -center.y)
    }

    /// The image's rectangle in the unrotated frame.
    var rect: CGRect {
        CGRect(x: center.x - size.width * scale / 2, y: center.y - size.height * scale / 2,
               width: size.width * scale, height: size.height * scale)
    }

    static func rotate(_ p: CGPoint, _ a: CGFloat) -> CGPoint {
        let c = cos(a), s = sin(a)
        return CGPoint(x: p.x * c - p.y * s, y: p.x * s + p.y * c)
    }
}
