import CoreImage
import Foundation

/// One Clone Stamp or Healing Brush stroke. The stroke paints at its points; pixels come from
/// the same spot shifted by (dx, dy) (normalised: dx in widths, dy in heights, top-left origin).
public struct RetouchStroke: Codable, Equatable, Hashable, Sendable {
    public var heal: Bool
    public var stroke: BrushStroke
    public var dx: Double
    public var dy: Double
    /// Photon found where it copies from (nobody ⌥-clicked a source): on another photo it's found again.
    public var finds = false
    /// It came from another photo and is still to find its source here (`SpotHeal.resolved`).
    public var pending = false
    /// A source that is scaled, turned, flipped or in another document (Clone Source); dx and dy are then where it starts.
    public var from: CloneMap?
    public init(heal: Bool, stroke: BrushStroke, dx: Double, dy: Double, finds: Bool = false, pending: Bool = false) {
        self.heal = heal; self.stroke = stroke; self.dx = dx; self.dy = dy; self.finds = finds; self.pending = pending
    }

    private enum CodingKeys: String, CodingKey { case heal, stroke, dx, dy, finds, pending, from }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        heal = try c.decode(Bool.self, forKey: .heal); stroke = try c.decode(BrushStroke.self, forKey: .stroke)
        dx = try c.decode(Double.self, forKey: .dx); dy = try c.decode(Double.self, forKey: .dy)
        finds = (try? c.decodeIfPresent(Bool.self, forKey: .finds)) ?? false
        pending = (try? c.decodeIfPresent(Bool.self, forKey: .pending)) ?? false
        from = (try? c.decodeIfPresent(CloneMap.self, forKey: .from)) ?? nil
    }
    /// The newer fields are written only when they say something, so other strokes' files are as before.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(heal, forKey: .heal); try c.encode(stroke, forKey: .stroke); try c.encode(dx, forKey: .dx); try c.encode(dy, forKey: .dy)
        if finds { try c.encode(true, forKey: .finds) }
        if pending { try c.encode(true, forKey: .pending) }
        try c.encodeIfPresent(from, forKey: .from)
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
    /// `load`: a document's assets, for strokes that copy from another document's picture.
    public func apply(to img: CIImage, photoPath: String? = nil, load: (String) -> CIImage? = { _ in nil }) -> CIImage {
        var out = img
        for s in strokes where !s.stroke.points.isEmpty { out = Self.apply(s, to: out, load: load) }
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

    static func apply(_ s: RetouchStroke, to img: CIImage, load: (String) -> CIImage? = { _ in nil }) -> CIImage {
        let ext = img.extent
        let W = ext.width, H = ext.height
        // dest(p) = img(p + offset); in y-up pixels the offset is (dx·W, −dy·H).
        var shifted = img.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -CGFloat(s.dx) * W, y: CGFloat(s.dy) * H))
        if let f = s.from {
            guard let src = f.image.map({ load($0) }) ?? img, let p = f.placed(src, in: ext) else { return img }
            shifted = f.image == nil ? p : p.composited(over: img).cropped(to: ext)       // past the other picture's edge nothing is copied
        }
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
