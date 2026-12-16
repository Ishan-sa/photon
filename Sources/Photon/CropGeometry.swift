import CoreGraphics
import PhotonCore

enum CropHandle { case topLeft, topRight, bottomLeft, bottomRight, body

    static func hit(_ p: CGPoint, in r: CGRect) -> CropHandle? {
        let tol: CGFloat = 14
        let corners: [(CropHandle, CGPoint)] = [(.topLeft, CGPoint(x: r.minX, y: r.minY)), (.topRight, CGPoint(x: r.maxX, y: r.minY)),
                                                (.bottomLeft, CGPoint(x: r.minX, y: r.maxY)), (.bottomRight, CGPoint(x: r.maxX, y: r.maxY))]
        for (h, c) in corners where abs(p.x - c.x) < tol && abs(p.y - c.y) < tol { return h }
        return r.insetBy(dx: -4, dy: -4).contains(p) ? .body : nil
    }
}

/// Crop maths in normalised output coordinates (0…1, top-left origin).
enum CropGeometry {
    static let minSize = 0.05

    static func drag(_ start: CropRect, handle: CropHandle, to p: CGPoint, delta: CGSize, ratio: Double?, imageSize: CGSize) -> CropRect {
        var c = start
        if handle == .body {
            c.x = min(max(start.x + delta.width, 0), 1 - start.w)
            c.y = min(max(start.y + delta.height, 0), 1 - start.h)
            return c
        }
        // anchor = opposite corner
        let ax = (handle == .topLeft || handle == .bottomLeft) ? start.x + start.w : start.x
        let ay = (handle == .topLeft || handle == .topRight) ? start.y + start.h : start.y
        let px = min(max(Double(p.x), 0), 1), py = min(max(Double(p.y), 0), 1)
        var w = max(abs(px - ax), minSize), h = max(abs(py - ay), minSize)
        let dirX: Double = px < ax ? -1 : 1, dirY: Double = py < ay ? -1 : 1
        if let r = ratio {
            // r is width/height in pixels: h_norm = w_norm * W / (r * H)
            let k = Double(imageSize.width) / (r * Double(imageSize.height))
            if w * k > h { h = w * k } else { w = h / k }
            let maxW = dirX < 0 ? ax : 1 - ax, maxH = dirY < 0 ? ay : 1 - ay
            if w > maxW { w = maxW; h = w * k }
            if h > maxH { h = maxH; w = h / k }
        } else {
            w = min(w, dirX < 0 ? ax : 1 - ax); h = min(h, dirY < 0 ? ay : 1 - ay)
        }
        c.w = w; c.h = h
        c.x = dirX < 0 ? ax - w : ax
        c.y = dirY < 0 ? ay - h : ay
        return c
    }

    /// Largest rect of the given ratio inside the image, centred on the current crop.
    static func applyRatio(_ c: CropRect, ratio: CropRatio, imageSize: CGSize) -> CropRect {
        var out = c
        out.ratio = ratio
        guard let r = ratio.value(imageAspect: Double(imageSize.width / imageSize.height)) else { return out }
        let k = Double(imageSize.width) / (r * Double(imageSize.height))   // h = w * k
        var w = 1.0, h = k
        if h > 1 { h = 1; w = 1 / k }
        let cx = c.x + c.w / 2, cy = c.y + c.h / 2
        out.w = w; out.h = h
        out.x = min(max(cx - w / 2, 0), 1 - w)
        out.y = min(max(cy - h / 2, 0), 1 - h)
        return out
    }
}
