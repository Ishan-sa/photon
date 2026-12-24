import CoreGraphics
import CoreImage
import Foundation

// Where a Remove spot copies from, for the ones that find it themselves. A spot synced or pasted from another
// photo looks again there, as Lightroom's do: what was clean wall in one frame is a lamp in the next.

extension RetouchStroke {
    /// The same spot on another photo: one that finds its own source looks for it again, unless that photo has
    /// the spot already.
    func moved(onto strokes: [RetouchStroke]) -> RetouchStroke {
        guard finds else { return self }
        var s = self
        if let mine = strokes.first(where: { $0.finds && $0.stroke == stroke }) { s.dx = mine.dx; s.dy = mine.dy; s.pending = mine.pending } else { s.pending = true }
        return s
    }
}

extension Layer {
    /// A layer from another photo with its Remove spots ready to look for their sources here.
    func movedSpots(onto target: [Layer]) -> Layer {
        guard case .retouch(var r) = adjustment, r.strokes.contains(where: \.finds) else { return self }
        let there = target.flatMap { l -> [RetouchStroke] in if case .retouch(let t) = l.adjustment { t.strokes } else { [] } }
        r.strokes = r.strokes.map { $0.moved(onto: there) }
        var l = self
        l.adjustment = .retouch(r)
        return l
    }
}

extension EditSettings {
    /// Remove spots that came from another photo and haven't found their source on this one yet.
    public var hasPendingSpots: Bool { layers.contains { if case .retouch(let r) = $0.adjustment { r.strokes.contains(where: \.pending) } else { false } } }

    /// Something in these settings is still to be worked out from the photo itself: Upright's correction, or
    /// where Remove spots copy from.
    public var isPending: Bool { transform.upright.isPending || hasPendingSpots }

    /// The settings with that worked out, ready to draw.
    public func resolved(_ src: SourceImage) -> EditSettings { SpotHeal.resolved(Upright.resolved(self, src), src) }
}

extension SpotHeal {
    /// Finds the sources of the spots that came from another photo.
    public static func resolved(_ e: EditSettings, _ src: SourceImage) -> EditSettings {
        guard e.hasPendingSpots else { return e }
        var e = e
        for i in e.layers.indices {
            guard case .retouch(var r) = e.layers[i].adjustment, r.strokes.contains(where: \.pending) else { continue }
            // the photo as the layer sees it, before its own spots
            var below = e
            below.layers = Array(e.layers.prefix(i))
            below.effects = EffectsParams()
            r.strokes = found(r.strokes, on: Pipeline.render(src, below, maxDimension: DustDetector.workingEdge, crop: false))
            e.layers[i].adjustment = .retouch(r)
        }
        return e
    }

    /// The strokes with the pending ones' sources found on the picture.
    static func found(_ strokes: [RetouchStroke], on img: CIImage) -> [RetouchStroke] {
        guard strokes.contains(where: \.pending) else { return strokes }
        var out = strokes
        let dabs = strokes.compactMap { s in s.stroke.points.count == 1 ? (s.stroke.points[0].x, s.stroke.points[0].y, s.stroke.size / 2) : nil }
        var picture: DustDetector.Picture?, small: CIImage?
        for i in out.indices where out[i].pending {
            let s = out[i].stroke
            if s.points.count == 1, let p = picture ?? DustDetector.Picture(img) {
                picture = p
                if let o = p.source(for: (s.points[0].x, s.points[0].y, s.size / 2), avoiding: dabs) { out[i].dx = o.x; out[i].dy = o.y }
            } else if !s.points.isEmpty {
                let k = min(1, 1024 / max(img.extent.width, img.extent.height))
                let t = small ?? img.transformed(by: CGAffineTransform(scaleX: k, y: k))
                small = t
                let o = bestOffset(for: s, in: t.cropped(to: t.extent.insetBy(dx: 0.5, dy: 0.5).integral))
                out[i].dx = o.x; out[i].dy = o.y
            }
            out[i].pending = false
        }
        return out
    }
}

extension DustDetector.Picture {
    /// The best place near a round spot to copy from: its rim should look like the spot's own rim, there should be
    /// nothing in its middle, and it may not touch another spot. Everything normalised, radii in widths.
    func source(for spot: (x: Double, y: Double, r: Double), avoiding others: [(Double, Double, Double)]) -> CGPoint? {
        let W = Double(w), H = Double(h), r = max(1.5, spot.r * W), cx = spot.x * W, cy = spot.y * H
        let rays = (0..<16).map { (cos(Double($0) * .pi / 8), sin(Double($0) * .pi / 8)) }
        func colour(_ x: Double, _ y: Double) -> SIMD3<Float> { light(min(w - 1, max(0, Int(x))), min(h - 1, max(0, Int(y)))) }
        func rim(_ x: Double, _ y: Double) -> [SIMD3<Float>] { [1.15, 1.4, 1.7].flatMap { q in rays.map { colour(x + $0.0 * r * q, y + $0.1 * r * q) } } }
        func middle(_ x: Double, _ y: Double) -> [SIMD3<Float>] { [colour(x, y)] + [0.35, 0.7, 1].flatMap { q in rays.map { colour(x + $0.0 * r * q, y + $0.1 * r * q) } } }
        func mean(_ a: [SIMD3<Float>]) -> SIMD3<Float> { a.reduce(SIMD3(repeating: 0), +) / Float(a.count) }
        func spread(_ a: [SIMD3<Float>], _ m: SIMD3<Float>) -> Double { (a.reduce(0) { let d = $1 - m; return $0 + Double((d * d).sum()) } / Double(a.count * 3)).squareRoot() }
        let own = rim(cx, cy), ownMean = mean(own), ownSpread = spread(own, ownMean)
        var best: (score: Double, dx: Double, dy: Double)?
        for far in [2.3, 3, 4, 5.5, 7.5, 10, 14] {
            for k in 0..<24 {
                let a = Double(k) * .pi / 12, x = cx + cos(a) * far * r, y = cy + sin(a) * far * r, m = r * 1.8
                guard x - m >= 0, y - m >= 0, x + m < W, y + m < H else { continue }
                if others.contains(where: { hypot($0.0 * W - x, $0.1 * H - y) < r * 1.05 + $0.2 * W }) { continue }
                let there = rim(x, y), thereMean = mean(there), inside = middle(x, y), insideMean = mean(inside)
                var sum = 0.0
                for i in own.indices { let d = (own[i] - ownMean) - (there[i] - thereMean); sum += Double((d * d).sum()) }
                let shape = (sum / Double(own.count * 3)).squareRoot()
                let shift = ownMean - thereMean, colour = (Double((shift * shift).sum()) / 3).squareRoot()
                let lump = insideMean - thereMean, odd = (Double((lump * lump).sum()) / 3).squareRoot() + max(0, spread(inside, insideMean) - max(ownSpread, 0.004))
                let score = shape + 0.35 * colour + 1.5 * odd + 0.0004 * far
                if score < (best?.score ?? .infinity) { best = (score, (x - cx) / W, (y - cy) / H) }
            }
        }
        return best.map { CGPoint(x: $0.dx, y: $0.dy) }
    }
}
