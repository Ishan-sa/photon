import CoreImage
import Foundation

/// One Clone Stamp or Healing Brush stroke. The stroke paints at its points; pixels come from
/// the same spot shifted by (dx, dy) (normalised: dx in widths, dy in heights, top-left origin).
public struct RetouchStroke: Codable, Equatable, Hashable, Sendable {
    public var heal: Bool
    public var stroke: BrushStroke
    public var dx: Double
    public var dy: Double
    public init(heal: Bool, stroke: BrushStroke, dx: Double, dy: Double) {
        self.heal = heal; self.stroke = stroke; self.dx = dx; self.dy = dy
    }
}

/// A Retouch layer: strokes applied in order, each sampling the result of the ones before it.
public struct Retouch: Codable, Equatable, Hashable, Sendable {
    public var strokes: [RetouchStroke] = []
    /// Areas filled by Remove (Content-Aware, local AI or a cloud engine), placed after the strokes.
    public var fills: [FillPatch] = []
    public init() {}
    public init(strokes: [RetouchStroke], fills: [FillPatch] = []) { self.strokes = strokes; self.fills = fills }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // one unreadable entry mustn't drop the rest
        strokes = (try? c.decodeIfPresent(LossyArray<RetouchStroke>.self, forKey: .strokes))?.values ?? []
        fills = (try? c.decodeIfPresent(LossyArray<FillPatch>.self, forKey: .fills))?.values ?? []
    }
}

extension Retouch {
    /// `photoPath` says whose fill images to use (fills are files beside that photo).
    public func apply(to img: CIImage, photoPath: String? = nil) -> CIImage {
        var out = img
        for s in strokes where !s.stroke.points.isEmpty { out = Self.apply(s, to: out) }
        return fills.isEmpty || photoPath == nil ? out : applyFills(to: out, photoPath: photoPath)
    }

    /// Bounding box of a stroke in Core Image (y-up) pixels, grown by `pad` × radius.
    static func bounds(_ s: BrushStroke, extent ext: CGRect, pad: CGFloat) -> CGRect {
        let W = ext.width, H = ext.height
        let r = CGFloat(s.size) * W / 2 * pad * CGFloat(s.brush?.settings.reach ?? 1)
        let xs = s.points.map { CGFloat($0.x) * W }, ys = s.points.map { (1 - CGFloat($0.y)) * H }
        return CGRect(x: xs.min()! - r, y: ys.min()! - r, width: xs.max()! - xs.min()! + 2 * r, height: ys.max()! - ys.min()! + 2 * r)
            .offsetBy(dx: ext.minX, dy: ext.minY)
            .integral
    }

    static func apply(_ s: RetouchStroke, to img: CIImage) -> CIImage {
        let ext = img.extent
        let W = ext.width, H = ext.height
        // dest(p) = img(p + offset); in y-up pixels the offset is (dx·W, −dy·H).
        let shifted = img.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -CGFloat(s.dx) * W, y: CGFloat(s.dy) * H))
        let mask = MaskRenderer.vector([MaskItem(.add, .stroke(s.stroke))], extent: ext)
        let radius = max(CGFloat(s.stroke.size) * W / 2, 1)
        let area = bounds(s.stroke, extent: ext, pad: s.heal ? 3.5 : 1.2).intersection(ext)
        guard !area.isEmpty else { return img }
        var patch = shifted.cropped(to: area)
        if s.heal {
            // weight 1 outside the stroke, 0 inside: only the surroundings set the colour
            let w = mask.applyingFilter("CIColorInvert").cropped(to: area)
            let sigma = Double(radius) * 0.8
            func blur(_ i: CIImage) -> CIImage {
                i.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: area)
            }
            func weighted(_ i: CIImage) -> CIImage {
                AdjustKernels.color("weightBy").apply(extent: area, arguments: [i.cropped(to: area), w]) ?? i
            }
            let bt = blur(weighted(img)), bs = blur(weighted(shifted)), bw = blur(w)
            patch = AdjustKernels.color("healCombine").apply(extent: area, arguments: [patch, bt, bs, bw]) ?? patch
        }
        let alpha = mask.cropped(to: area)
        let mixed = AdjustKernels.color("layerMix").apply(extent: area, arguments: [img.cropped(to: area), patch, alpha, 1.0]) ?? patch
        return mixed.composited(over: img).cropped(to: ext)
    }
}
