import CoreGraphics
import Foundation

/// Lightroom's Navigator: its zoom presets (FIT, FILL, 1:1 and a ratio picked from its menu) and
/// the arithmetic for its frame. Zoom is a fraction of 100% (1 = 1:1, one image pixel per screen
/// pixel); nil is Fit.
public enum NavigatorZoom: Equatable, Sendable, CustomStringConvertible {
    case fit, fill
    /// A ratio n:d (1:4 … 11:1).
    case ratio(Int, Int)

    /// The ratios the Navigator's menu offers, smallest first.
    public static let menu: [NavigatorZoom] = [.ratio(1, 4), .ratio(1, 3), .ratio(1, 2), .ratio(2, 3), .ratio(3, 4), .ratio(1, 1),
                                               .ratio(2, 1), .ratio(3, 1), .ratio(4, 1), .ratio(8, 1), .ratio(11, 1)]
    /// The fourth button's ratio until another is picked (Lightroom shows 3:1).
    public static let defaultCustom = NavigatorZoom.ratio(3, 1)

    public var description: String {
        switch self {
        case .fit: "FIT"
        case .fill: "FILL"
        case .ratio(let n, let d): "\(n):\(d)"
        }
    }

    /// "3:1" → .ratio(3, 1); "fit", "fill" too.
    public init?(_ s: String) {
        switch s.lowercased() {
        case "fit": self = .fit
        case "fill": self = .fill
        default:
            let p = s.split(separator: ":").compactMap { Int($0) }
            guard p.count == 2, p[0] > 0, p[1] > 0 else { return nil }
            self = .ratio(p[0], p[1])
        }
    }

    /// The zoom (fraction of 100%) for an image of `image` pixels in a view of `view` points with
    /// `backing` pixels per point; nil for Fit.
    public func zoom(image: CGSize, view: CGSize, backing: CGFloat) -> CGFloat? {
        switch self {
        case .fit: return nil
        case .fill:
            guard image.width > 0, image.height > 0 else { return nil }
            return max(view.width / image.width, view.height / image.height) * backing
        case .ratio(let n, let d): return CGFloat(n) / CGFloat(d)
        }
    }

    /// Which preset a zoom is (within 1%), for the Navigator's highlight.
    public static func matching(_ zoom: CGFloat?, image: CGSize, view: CGSize, backing: CGFloat, custom: NavigatorZoom) -> NavigatorZoom? {
        guard let z = zoom else { return .fit }
        for p in [NavigatorZoom.fill, .ratio(1, 1), custom] {
            if let pz = p.zoom(image: image, view: view, backing: backing), abs(pz - z) <= pz * 0.01 { return p }
        }
        return nil
    }
}

public enum NavigatorFrame {
    /// The part of the image the view shows, as fractions of the image (0…1, top-left origin),
    /// from the image points under the view's corners.
    public static func visible(corners: [CGPoint], image: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, !corners.isEmpty else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let xs = corners.map { $0.x / image.width }, ys = corners.map { $0.y / image.height }
        let x0 = max(0, xs.min()!), x1 = min(1, xs.max()!), y0 = max(0, ys.min()!), y1 = min(1, ys.max()!)
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
}
