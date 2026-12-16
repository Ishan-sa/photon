import CoreGraphics

/// Maps full-resolution output pixels (top-left origin) to view points.
struct ViewTransform: Equatable {
    var origin: CGPoint      // view position of the image's top-left corner
    var scale: CGFloat       // view points per output pixel

    static let padding: CGFloat = 16

    static func fit(_ image: CGSize, in view: CGSize) -> ViewTransform {
        guard image.width > 0, image.height > 0 else { return ViewTransform(origin: .zero, scale: 1) }
        let s = max(0.0001, min((view.width - 2 * padding) / image.width, (view.height - 2 * padding) / image.height))
        return ViewTransform(origin: CGPoint(x: (view.width - image.width * s) / 2, y: (view.height - image.height * s) / 2), scale: s)
    }

    /// 1 image pixel = 1 screen pixel, centred and offset by `pan` (view points).
    static func actualPixels(_ image: CGSize, in view: CGSize, backing: CGFloat, pan: CGSize) -> ViewTransform {
        let s = 1 / backing
        var o = CGPoint(x: (view.width - image.width * s) / 2 + pan.width, y: (view.height - image.height * s) / 2 + pan.height)
        // keep the image covering the view where it can
        if image.width * s > view.width { o.x = min(0, max(view.width - image.width * s, o.x)) }
        if image.height * s > view.height { o.y = min(0, max(view.height - image.height * s, o.y)) }
        return ViewTransform(origin: o, scale: s)
    }

    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x * scale, y: origin.y + p.y * scale) }
    func toImage(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale) }
    func rect(_ size: CGSize) -> CGRect { CGRect(origin: origin, size: CGSize(width: size.width * scale, height: size.height * scale)) }
}
