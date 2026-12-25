import CoreGraphics
import Foundation

// What the Neural Filters workspace shows. The whole picture is filtered as a small copy, without the filters that
// work on fine detail: on a small copy they would show something they don't do. At 100% it's the real pixels: the
// whole layer goes through the other filters once, and the detail filters run on the part that is looked at.

extension NeuralFilter {
    /// In the order they are listed and run in, whatever order they were turned on in: the ones for detail come last.
    public static func ordered(_ f: [NeuralFilter]) -> [NeuralFilter] {
        NeuralKind.allCases.flatMap { k in f.filter { $0.kind == k } }
    }
    /// The part of it that shows on a small copy; nil: nothing.
    var whole: NeuralFilter? {
        guard kind.worksOnDetail else { return self }
        guard kind == .photoRestoration, self["enhancement"] > 0 else { return nil }
        return NeuralFilter(.photoRestoration, ["enhancement": self["enhancement"]])
    }
    /// Something about it can only be seen at 100%.
    public var hasDetail: Bool {
        switch kind {
        case .photoRestoration: self["scratches"] > 0 || self["noise"] > 0 || self["colornoise"] > 0
        default: kind.worksOnDetail
        }
    }
}

extension NeuralEngine {
    /// The small copy with what can be judged on it.
    public static func fitPreview(_ filters: [NeuralFilter], on small: PixelAdjust.Pixels, space: DocColorSpace, models: NeuralModels = .current, cancelled: (@Sendable () -> Bool)? = nil) throws -> PixelAdjust.Pixels {
        if let e = refusal(filters, in: space, models: models) { throw e }
        let f = filters.compactMap(\.whole)
        return f.isEmpty ? small : try run(f, on: small, space: space, models: models, cancelled: cancelled).pixels
    }

    /// The whole layer with the filters that need all of it: what `partPreview` goes on from.
    public static func stage(_ filters: [NeuralFilter], on whole: PixelAdjust.Pixels, space: DocColorSpace, models: NeuralModels = .current, progress: Progress? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> PixelAdjust.Pixels {
        if let e = refusal(filters, in: space, models: models) { throw e }
        let f = filters.filter { !$0.kind.worksOnDetail }
        return f.isEmpty ? whole : try run(f, on: whole, space: space, models: models, progress: progress, cancelled: cancelled).pixels
    }

    /// `rect` (px from the top left) of the finished picture.
    public static func partPreview(_ filters: [NeuralFilter], stage: PixelAdjust.Pixels, measure: NeuralMeasure, rect: CGRect, space: DocColorSpace, models: NeuralModels = .current,
                                   progress: Progress? = nil, cancelled: (@Sendable () -> Bool)? = nil) throws -> PixelAdjust.Pixels {
        let all = CGRect(x: 0, y: 0, width: stage.width, height: stage.height), r = rect.integral.intersection(all)
        guard r.width >= 1, r.height >= 1 else { throw NeuralError.failed("That part is outside the picture.") }
        let f = filters.filter(\.kind.worksOnDetail), margin: CGFloat = 32
        guard let first = f.first else { return crop(stage, r) }
        if first.kind == .superZoom {
            let z = first["zoom"], p = part(first, stage.width, stage.height)
            let want = CGRect(x: p.minX + r.minX / z, y: p.minY + r.minY / z, width: r.width / z, height: r.height / z)
            let from = want.insetBy(dx: -margin / z - 2, dy: -margin / z - 2).integral.intersection(all)
            let big = try zoomed(first, stage, to: CGSize(width: (from.width * z).rounded(), height: (from.height * z).rounded()), part: from, models, { progress?($0) }, cancelled)
            let x = min(max(0, ((want.minX - from.minX) * z).rounded()), CGFloat(big.width) - 1), y = min(max(0, ((want.minY - from.minY) * z).rounded()), CGFloat(big.height) - 1)
            return crop(big, CGRect(x: x, y: y, width: min(r.width, CGFloat(big.width) - x), height: min(r.height, CGFloat(big.height) - y)))
        }
        let from = r.insetBy(dx: -margin, dy: -margin).intersection(all)
        let out = try run(f, on: crop(stage, from), space: space, measure: measure, models: models, progress: progress, cancelled: cancelled).pixels
        return crop(out, r.offsetBy(dx: -from.minX, dy: -from.minY))
    }

    /// The part of a layer this size that Super Zoom fills it with.
    public static func zoomPart(_ f: NeuralFilter, width: Int, height: Int) -> CGRect { part(f, width, height) }
    /// A part of `p`, in px from the top left.
    public static func cropped(_ p: PixelAdjust.Pixels, _ r: CGRect) -> PixelAdjust.Pixels {
        let c = r.integral.intersection(CGRect(x: 0, y: 0, width: p.width, height: p.height))
        return c.width >= 1 && c.height >= 1 ? crop(p, c) : p
    }
}
