import CoreGraphics
import CoreImage
import Foundation

/// A Sampling Brush stroke in Content-Aware Fill's workspace (canvas-normalised, like masks):
/// adds to or takes away from the area the fill may copy from.
public struct ContentAwareSamplingStroke: Codable, Equatable, Hashable, Sendable {
    public var add: Bool
    public var stroke: BrushStroke
    public init(add: Bool, stroke: BrushStroke) { self.add = add; self.stroke = stroke }
}

/// A content-aware result: an RGBA picture (alpha = where it applies) to place at `box`
/// (canvas px, top-left origin).
public struct ContentAwarePatch: @unchecked Sendable {
    public var image: CGImage
    public var box: CGRect
    public init(image: CGImage, box: CGRect) { self.image = image; self.box = box }
}

public enum ContentAwareError: Error, LocalizedError {
    case noSelection
    case nothingToSample
    case noRedEye
    case badLayer(String)
    public var errorDescription: String? {
        switch self {
        case .noSelection: "Make a selection first: it's the area to fill."
        case .nothingToSample: "There's nothing to sample from: paint a sampling area with the Sampling Brush."
        case .noRedEye: "No red pupil found there. Click inside the red part of the eye."
        case .badLayer(let m): m
        }
    }
}

/// Where a picture of the canvas lives at work size: `box` on the canvas (px, top-left) scaled by `k`.
public struct ContentAwareFrame: Sendable, Equatable {
    public var box: CGRect
    public var k: CGFloat
    public var width: Int
    public var height: Int
    public var canvas: CGSize

    public init(box: CGRect, canvas: CGSize, maxEdge: Int) {
        let b = box.integral.intersection(CGRect(origin: .zero, size: canvas))
        self.box = b.isNull ? CGRect(origin: .zero, size: canvas) : b
        self.canvas = canvas
        k = min(1, CGFloat(maxEdge) / max(self.box.width, self.box.height, 1))
        width = max(1, Int((self.box.width * k).rounded()))
        height = max(1, Int((self.box.height * k).rounded()))
    }

    /// The box in Core Image's (y-up) canvas coordinates.
    public var ciRect: CGRect { CGRect(x: box.minX, y: canvas.height - box.maxY, width: box.width, height: box.height) }

    /// The canvas picture's box at work size.
    public func picture(_ composite: CIImage, format: DocPixelFormat = .legacy) -> CAImage {
        CAImage(ciImage: composite.keepingInk { scaled($0.clampedToExtent()) }, rect: CGRect(x: 0, y: 0, width: width, height: height), format: format)
    }

    /// A grey canvas-sized image (value in red, extent (0, 0, W, H)) at work size, 0…1.
    public func mask(_ grey: CIImage) -> [Float] {
        CAMask.from(ciImage: scaled(grey.composited(over: CIImage(color: .black))), rect: CGRect(x: 0, y: 0, width: width, height: height))
    }

    func scaled(_ img: CIImage) -> CIImage {
        img.cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / box.width, y: CGFloat(height) / box.height))
    }

    /// Canvas px → work px.
    public func toWork(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - box.minX) * CGFloat(width) / box.width, y: (p.y - box.minY) * CGFloat(height) / box.height) }

    /// A work-size result (alpha = `alpha`) back at canvas size, as a patch for `box`.
    public func patch(_ img: CAImage, alpha: [Float], format: DocPixelFormat = .legacy) -> ContentAwarePatch? {
        var out = img
        out.alpha = alpha
        let full = out.resized(Int(box.width), Int(box.height))
        guard let cg = full.cgImage(format: format) else { return nil }
        return ContentAwarePatch(image: cg, box: box)
    }
}

// MARK: - Content-Aware Fill

/// Edit ▸ Content-Aware Fill (and Fill ▸ Content-Aware): the selection filled from the sampling area.
public enum ContentAwareFillOp {
    /// The work size (long edge of the selection and its surroundings, px) of a fill at full
    /// quality: the picture's own pixels for anything but a huge selection (a fill worked out
    /// smaller and scaled up comes out soft). The workspace's live preview works smaller.
    public static let fullQualityEdge = 4096
    public static let previewEdge = 360

    /// What a fill will work on: the frame, the hole and the sampling area (work size).
    public struct Plan: Sendable {
        public var frame: ContentAwareFrame
        /// The selection at work size (0…1).
        public var selection: [Float]
        public var hole: [Bool]
        public var sample: [Bool]
    }

    /// The selection's bounds on the canvas (px), from its grey image.
    public static func bounds(of selection: CIImage, canvas: CGSize) -> CGRect? {
        let k = min(1, 1024 / max(canvas.width, canvas.height, 1))
        let w = max(1, Int((canvas.width * k).rounded())), h = max(1, Int((canvas.height * k).rounded()))
        let small = selection.composited(over: CIImage(color: .black))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(w) / canvas.width, y: CGFloat(h) / canvas.height))
        let m = CAMask.from(ciImage: small, rect: CGRect(x: 0, y: 0, width: w, height: h))
        guard let b = CAMask.bounds(m, width: w, height: h, threshold: 0.02) else { return nil }
        return CGRect(x: b.minX / k, y: b.minY / k, width: b.width / k, height: b.height / k).insetBy(dx: -2, dy: -2)
            .intersection(CGRect(origin: .zero, size: canvas))
    }

    /// `composite` (optional) lets Auto sampling leave out areas unlike the hole's surroundings.
    public static func plan(selection: CIImage, canvas: CGSize, settings: ContentAwareFillSettings,
                            strokes: [ContentAwareSamplingStroke] = [], maxEdge: Int, composite: CIImage? = nil,
                            format: DocPixelFormat = .legacy) throws -> Plan {
        guard let sb = bounds(of: selection, canvas: canvas), sb.width >= 1, sb.height >= 1 else { throw ContentAwareError.noSelection }
        // context around the hole: as wide as the hole (Auto / Rectangular), plus painted sampling
        let band = max(24, max(sb.width, sb.height) * 1.0)
        var box = sb.insetBy(dx: -band, dy: -band)
        for s in strokes where s.add {
            let r = s.stroke.size * canvas.width / 2
            for p in s.stroke.points {
                box = box.union(CGRect(x: p.x * canvas.width - r, y: p.y * canvas.height - r, width: 2 * r, height: 2 * r))
            }
        }
        if settings.sampling == .custom, strokes.isEmpty { box = CGRect(origin: .zero, size: canvas) }
        let frame = ContentAwareFrame(box: box, canvas: canvas, maxEdge: maxEdge)
        let w = frame.width, h = frame.height
        let sel = frame.mask(selection)
        // the hole covers every partly selected pixel and a little more, so the selection's soft
        // edge shows fill, not the original
        let hole = CAMask.dilate(sel.map { $0 > 0.02 }, width: w, height: h, radius: max(1.5, Float(frame.k) * 2))
        let minBand = Float(max(8, 16 * frame.k))
        let picture = composite.map { frame.picture($0, format: format) }
        var sample: [Bool]
        switch settings.sampling {
        case .auto: sample = ContentAwareSynth.autoSample(hole: hole, width: w, height: h, minBand: minBand, image: picture)
        case .rectangular: sample = ContentAwareSynth.rectangularSample(hole: hole, width: w, height: h, minBand: minBand)
        case .custom: sample = [Bool](repeating: false, count: w * h)
        }
        if !strokes.isEmpty { paint(strokes, into: &sample, frame: frame) }
        for i in 0..<(w * h) where hole[i] { sample[i] = false }
        return Plan(frame: frame, selection: sel, hole: hole, sample: sample)
    }

    /// The Sampling Brush strokes painted onto a work-size area.
    static func paint(_ strokes: [ContentAwareSamplingStroke], into area: inout [Bool], frame: ContentAwareFrame) {
        let w = frame.width, h = frame.height
        for s in strokes {
            var buf = [UInt8](repeating: 0, count: w * h)
            let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            // CG is y-up: flip so rows come out top first
            ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
            ctx.setStrokeColor(gray: 1, alpha: 1); ctx.setFillColor(gray: 1, alpha: 1)
            let width = max(1, CGFloat(s.stroke.size) * frame.canvas.width * frame.k)
            ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            let pts = s.stroke.points.map { frame.toWork(CGPoint(x: $0.x * frame.canvas.width, y: $0.y * frame.canvas.height)) }
            if pts.count == 1, let p = pts.first {
                ctx.fillEllipse(in: CGRect(x: p.x - width / 2, y: p.y - width / 2, width: width, height: width))
            } else if !pts.isEmpty {
                ctx.addLines(between: pts); ctx.strokePath()
            }
            for i in 0..<(w * h) where buf[i] > 127 { area[i] = s.add }
        }
    }

    /// Fills the plan's hole on `composite` (the canvas as the fill sees it). With an engine other
    /// than the built-in one (LaMa…), the engine fills and the sampling options don't apply.
    public static func fill(_ plan: Plan, composite: CIImage, settings: ContentAwareFillSettings, engine: InpaintEngine? = nil,
                            format: DocPixelFormat = .legacy) async throws -> (result: CAImage, patch: ContentAwarePatch) {
        guard let engine, engine.id != ContentAwareEngine().id else {
            return try synthesised(plan, composite: composite, settings: settings, format: format)
        }
        let img = plan.frame.picture(composite, format: format)
        return try patched(try await inpaint(img, hole: plan.hole, engine: engine, precise: format.wide), plan, format: format)
    }

    /// The same with the built-in engine, without waiting on another one.
    public static func synthesised(_ plan: Plan, composite: CIImage, settings: ContentAwareFillSettings,
                                   format: DocPixelFormat = .legacy) throws -> (result: CAImage, patch: ContentAwarePatch) {
        guard plan.sample.contains(true) || settings.sampling != .custom else { throw ContentAwareError.nothingToSample }
        let img = plan.frame.picture(composite, format: format)
        return try patched(ContentAwareSynth.fill(img, hole: plan.hole, sample: plan.sample, options: settings.synthOptions), plan, format: format)
    }

    private static func patched(_ out: CAImage, _ plan: Plan, format: DocPixelFormat) throws -> (result: CAImage, patch: ContentAwarePatch) {
        let f = plan.frame
        // alpha: the hole, softened by a pixel (the layer's mask is the selection itself)
        let alpha = CAMask.blur(plan.hole.map { $0 ? 1 : 0 }, width: f.width, height: f.height, radius: 1, passes: 1)
            .enumerated().map { plan.hole[$0.offset] ? 1 : $0.element }
        guard let patch = f.patch(out, alpha: alpha, format: format) else { throw InpaintError.badResult }
        return (out, patch)
    }

    /// Runs another inpaint engine on a work picture. The engine works in 8-bit sRGB; `precise`
    /// (a 16-bit or wide-gamut document) re-bases its result on the full-precision picture
    /// (`PreciseInpaint.rebase`), so the fill has no 8-bit steps and no seam.
    static func inpaint(_ img: CAImage, hole: [Bool], engine: InpaintEngine, precise: Bool = false) async throws -> CAImage {
        var k = CGFloat(engine.workingSize) / CGFloat(max(img.width, img.height))
        if !engine.needsExactSize { k = min(k, 1) }
        let w = max(8, Int((CGFloat(img.width) * k).rounded())), h = max(8, Int((CGFloat(img.height) * k).rounded()))
        let small = img.resized(w, h)
        let m = CAMask.dilate(hole, width: img.width, height: img.height, radius: 2)
        let maskSmall = CAImage(width: img.width, height: img.height, rgb: m.flatMap { $0 ? [Float(1), 1, 1] : [Float(0), 0, 0] }).resized(w, h)
        let hard: [Float] = (0..<(w * h)).map { maskSmall.rgb[$0 * 3] > 0.01 ? 1 : 0 }
        guard let cgImg = small.cgImage(mask: [Float](repeating: 1, count: w * h)), let cgMask = CAMask.cgImage(hard, width: w, height: h)
        else { throw InpaintError.badResult }
        let filled = try await engine.inpaint(image: cgImg, mask: cgMask, prompt: nil)
        var back = precise ? PreciseInpaint.rebase(CAImage(cgImage: filled), onto: img, hole: m, dequantize: true)
                           : CAImage(cgImage: filled).resized(img.width, img.height)
        // keep the known pixels exactly
        for i in 0..<img.count where !hole[i] {
            back.rgb[i * 3] = img.rgb[i * 3]; back.rgb[i * 3 + 1] = img.rgb[i * 3 + 1]; back.rgb[i * 3 + 2] = img.rgb[i * 3 + 2]
        }
        back.alpha = img.alpha
        if img.ink != nil {                                     // new pixels in the hole; the picture's own inks everywhere else
            back.ink = img.ink
            back.inksFromLook(hole.map { $0 ? 1 : 0 })
        }
        return back
    }
}

// MARK: - Patch

/// The Patch tool: the selected area blended with texture from where it's dragged to (Source) or
/// copied to where it's dragged (Destination), Poisson-blended like the Healing Brush. With
/// Content-Aware on, the destination is synthesised from the source area instead.
public enum ContentAwarePatchOp {
    public enum Mode: String, Codable, CaseIterable, Sendable, Identifiable {
        case source, destination
        public var id: String { rawValue }
        public var label: String { self == .source ? "Source" : "Destination" }
    }
    public struct Options: Codable, Equatable, Hashable, Sendable {
        public var mode = Mode.source
        public var contentAware = false
        /// Normal patch: how quickly the pasted edge blends in, 1…7.
        public var diffusion = 5
        /// Content-aware: how closely the result keeps the source's structure, 1…7.
        public var structure = 4
        /// Content-aware: colour blending, 0…10.
        public var color = 0
        public init() {}
    }

    /// The patch (canvas px). `offset`: how far the region was dragged (canvas px).
    public static func run(composite: CIImage, selection: CIImage, canvas: CGSize, offset: CGPoint, options o: Options,
                           maxEdge: Int = 900, format: DocPixelFormat = .legacy) throws -> ContentAwarePatch {
        guard let sb = ContentAwareFillOp.bounds(of: selection, canvas: canvas) else { throw ContentAwareError.noSelection }
        let moved = sb.offsetBy(dx: offset.x, dy: offset.y)
        let pad = max(12, max(sb.width, sb.height) * (o.contentAware ? 0.35 : 0.12))
        let frame = ContentAwareFrame(box: sb.union(moved).insetBy(dx: -pad, dy: -pad), canvas: canvas, maxEdge: maxEdge)
        let w = frame.width, h = frame.height
        let img = frame.picture(composite, format: format)
        let selW = frame.mask(selection)
        let dx = Float(offset.x * frame.k), dy = Float(offset.y * frame.k)
        // the area that changes, and where each of its pixels copies from
        let (dest, delta): ([Float], (Float, Float)) = o.mode == .source ? (selW, (dx, dy)) : (shift(selW, w, h, dx, dy), (-dx, -dy))
        let region = CAMask.dilate(dest.map { $0 > 0.02 }, width: w, height: h, radius: 1)
        // the source shifted over the region and a ring around it (Poisson cloning reads the ring)
        let reach = CAMask.dilate(region, width: w, height: h, radius: 2.5)
        var pasted = img
        for y in 0..<h { for x in 0..<w where reach[y * w + x] {
            pasted.paste(y * w + x, from: img, Float(x) + delta.0, Float(y) + delta.1)
        } }
        var out = CABlend.seamless(patch: pasted, base: img, region: region)
        if o.contentAware {
            // synthesise the destination from the source area (and a ring around it), starting
            // from the pasted source; Structure keeps more of the plain blended paste
            let srcArea = o.mode == .source ? shift(selW, w, h, -dx, -dy) : selW
            let ring = CAMask.dilate(srcArea.map { $0 > 0.02 }, width: w, height: h, radius: Float(max(4, 12 * frame.k)))
            var opt = ContentAwareSynth.Options()
            opt.colorAdaptation = Float(max(0, min(10, o.color))) / 10 * 0.8 + 0.2
            let synth = ContentAwareSynth.fill(img, hole: region, sample: ring, options: opt, initial: out)
            let keep = Float(max(1, min(7, o.structure)) - 1) / 6
            for i in 0..<(w * h) where region[i] {
                for c in 0..<3 { out.rgb[i * 3 + c] = keep * out.rgb[i * 3 + c] + (1 - keep) * synth.rgb[i * 3 + c] }
            }
            if let k = synth.ink, var own = out.ink {
                for i in 0..<(w * h) where region[i] { for c in (i * 4)..<(i * 4 + 4) { own.px[c] = keep * own.px[c] + (1 - keep) * k.px[c] } }
                out.ink = own
            }
        }
        // the edge: the selection's own softness, plus Diffusion
        let soft = Int(max(0, min(7, o.diffusion)) / 2)
        let alpha = CAMask.blur(dest, width: w, height: h, radius: max(0, Int(CGFloat(soft) * max(frame.k, 0.5))), passes: 1)
            .enumerated().map { region[$0.offset] ? max($0.element, dest[$0.offset]) : 0 }
        guard let p = frame.patch(out, alpha: alpha, format: format) else { throw InpaintError.badResult }
        return p
    }

    /// A mask moved by (dx, dy) work px (bilinear).
    static func shift(_ m: [Float], _ w: Int, _ h: Int, _ dx: Float, _ dy: Float) -> [Float] {
        var out = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let sx = Float(x) - dx, sy = Float(y) - dy
            guard sx >= 0, sy >= 0, sx <= Float(w - 1), sy <= Float(h - 1) else { continue }
            let x0 = Int(sx), y0 = Int(sy), x1 = min(w - 1, x0 + 1), y1 = min(h - 1, y0 + 1)
            let tx = sx - Float(x0), ty = sy - Float(y0)
            out[y * w + x] = (m[y0 * w + x0] * (1 - tx) + m[y0 * w + x1] * tx) * (1 - ty) + (m[y1 * w + x0] * (1 - tx) + m[y1 * w + x1] * tx) * ty
        } }
        return out
    }
}

// MARK: - Content-Aware Move

/// The Content-Aware Move tool: the selection moved (the hole it leaves filled content-aware) or
/// extended (copied), its edge re-synthesised and its colour blended where it lands.
public enum ContentAwareMoveOp {
    public enum Mode: String, Codable, CaseIterable, Sendable, Identifiable {
        case move, extend
        public var id: String { rawValue }
        public var label: String { self == .move ? "Move" : "Extend" }
    }
    public struct Options: Codable, Equatable, Hashable, Sendable {
        public var mode = Mode.move
        /// How closely the moved patch keeps its own edge, 1…7 (7: only a thin seam is re-made).
        public var structure = 4
        /// How much its colour adapts to where it lands, 0…10.
        public var color = 3
        public init() {}
    }

    public static func run(composite: CIImage, selection: CIImage, canvas: CGSize, offset: CGPoint, options o: Options,
                           maxEdge: Int = 900, format: DocPixelFormat = .legacy) throws -> ContentAwarePatch {
        guard let sb = ContentAwareFillOp.bounds(of: selection, canvas: canvas) else { throw ContentAwareError.noSelection }
        let moved = sb.offsetBy(dx: offset.x, dy: offset.y)
        let pad = max(24, max(sb.width, sb.height) * 0.9)
        let frame = ContentAwareFrame(box: sb.union(moved).insetBy(dx: -pad, dy: -pad), canvas: canvas, maxEdge: maxEdge)
        let w = frame.width, h = frame.height
        let img = frame.picture(composite, format: format)
        let selW = frame.mask(selection)
        let dx = Float(offset.x * frame.k), dy = Float(offset.y * frame.k)
        let src = CAMask.dilate(selW.map { $0 > 0.02 }, width: w, height: h, radius: max(1.5, Float(frame.k) * 2))
        let destW = ContentAwarePatchOp.shift(selW, w, h, dx, dy)
        let dest = CAMask.dilate(destW.map { $0 > 0.02 }, width: w, height: h, radius: 1)

        // 1. Move: fill the hole the selection leaves
        var base = img
        if o.mode == .move {
            let sample = ContentAwareSynth.autoSample(hole: src, width: w, height: h, minBand: Float(max(8, 16 * frame.k)), image: img)
            var opt = ContentAwareSynth.Options()
            opt.colorAdaptation = 0.45
            base = ContentAwareSynth.fill(img, hole: src, sample: sample, options: opt)
        }
        // 2. the patch where it lands, colour-blended into what's there
        let reach = CAMask.dilate(dest, width: w, height: h, radius: 2.5)
        var pasted = base
        for y in 0..<h { for x in 0..<w where reach[y * w + x] {
            pasted.paste(y * w + x, from: img, Float(x) - dx, Float(y) - dy)
        } }
        let amount = 0.3 + 0.07 * Float(max(0, min(10, o.color)))
        var out = CABlend.seamless(patch: pasted, base: base, region: dest, amount: amount)
        // 3. re-make a seam band at its edge (narrower with more Structure)
        let bandWidth = Float(8 - max(1, min(7, o.structure))) * 0.6 * max(1, Float(frame.k))
        let inner = CAMask.erode(dest, width: w, height: h, radius: bandWidth)
        let outer = CAMask.dilate(dest, width: w, height: h, radius: bandWidth * 0.5)
        let band = (0..<(w * h)).map { outer[$0] && !inner[$0] }
        if band.contains(true) {
            let around = CAMask.dilate(outer, width: w, height: h, radius: bandWidth * 3)
            let sample = (0..<(w * h)).map { !band[$0] && (inner[$0] || around[$0]) }
            var opt = ContentAwareSynth.Options()
            opt.radius = 2
            opt.colorAdaptation = 0.6
            out = ContentAwareSynth.fill(out, hole: band, sample: sample, options: opt)
        }
        // what changed: the hole (move) and the landing area with its seam band
        let changed = (0..<(w * h)).map { (o.mode == .move && src[$0]) || outer[$0] }
        let alpha = CAMask.blur(changed.map { $0 ? 1 : 0 }, width: w, height: h, radius: 1, passes: 1)
            .enumerated().map { changed[$0.offset] ? 1 : $0.element }
        guard let p = frame.patch(out, alpha: alpha, format: format) else { throw InpaintError.badResult }
        return p
    }
}

// MARK: - Red Eye

/// The Red Eye tool: the red blob around a click darkened and desaturated.
public enum ContentAwareRedEye {
    /// How red a pixel is: 0 for neutral or other hues, towards 1 for pure red.
    @inline(__always) static func redness(_ r: Float, _ g: Float, _ b: Float) -> Float {
        guard r > 0.12 else { return 0 }
        return max(0, (r - max(g, b)) / r)
    }

    /// The pupil mask (0…1) around `p` (work px) in `img`, or nil if nothing red is there.
    /// `pupilSize` 1…100 (50 = the red blob as found) grows or shrinks it.
    public static func detect(_ img: CAImage, at p: CGPoint, pupilSize: Double = 50) -> [Float]? {
        let w = img.width, h = img.height
        var red = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) { red[i] = redness(img.rgb[i * 3], img.rgb[i * 3 + 1], img.rgb[i * 3 + 2]) }
        let threshold: Float = 0.35
        // the red pixel nearest the click
        let cx = Int(p.x.rounded(.down)), cy = Int(p.y.rounded(.down))
        var seed = -1
        let reach = max(3, min(w, h) / 3)
        var best = Int.max
        for y in max(0, cy - reach)...min(h - 1, cy + reach) { for x in max(0, cx - reach)...min(w - 1, cx + reach) where red[y * w + x] >= threshold {
            let d = (x - cx) * (x - cx) + (y - cy) * (y - cy)
            if d < best { best = d; seed = y * w + x }
        } }
        guard seed >= 0 else { return nil }
        // the connected red blob (a little looser than the seed test, to take its rim)
        var blob = [Bool](repeating: false, count: w * h)
        var stack = [seed]
        blob[seed] = true
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < w && ny < h {
                let j = ny * w + nx
                if !blob[j], red[j] >= threshold * 0.6 { blob[j] = true; stack.append(j) }
            }
        }
        guard let b = CAMask.bounds(blob.map { $0 ? 1 : 0 }, width: w, height: h) else { return nil }
        // Pupil Size: grow (or shrink) by up to half the blob's radius
        let radius = Float(max(b.width, b.height)) / 2
        let change = Float((pupilSize - 50) / 50) * radius * 0.5
        var area = blob
        if change > 0.5 { area = CAMask.dilate(blob, width: w, height: h, radius: change) }
        else if change < -0.5 { area = CAMask.erode(blob, width: w, height: h, radius: -change) }
        // soft edge; catchlights (not red) keep most of their brightness
        var m = CAMask.blur(area.map { $0 ? 1 : 0 }, width: w, height: h, radius: 1, passes: 1)
        for i in 0..<(w * h) { m[i] *= min(1, 0.25 + red[i] * 2.5) }
        return m
    }

    /// Pupils darkened: red brought down to the green/blue level, then everything darkened by
    /// `darken` (1…100 %), mixed in by `mask`.
    public static func correct(_ img: CAImage, mask: [Float], darken: Double = 50) -> CAImage {
        var out = img
        let k = Float(1 - max(0, min(100, darken)) / 100 * 0.85)
        for i in 0..<img.count where mask[i] > 0 {
            let r = img.rgb[i * 3], g = img.rgb[i * 3 + 1], b = img.rgb[i * 3 + 2]
            let n = (g + b) / 2
            let v = (min(r, n), g, b)
            let m = mask[i]
            out.rgb[i * 3] = r * (1 - m) + v.0 * k * m
            out.rgb[i * 3 + 1] = g * (1 - m) + v.1 * k * m
            out.rgb[i * 3 + 2] = b * (1 - m) + v.2 * k * m
        }
        if img.ink != nil { out.inksFromLook(mask.map { $0 > 0 ? 1 : 0 }) }        // a new colour, in the pupil alone
        return out
    }

    /// Red Eye at a canvas point: the corrected pupil as a patch, or nil if there's no red there.
    public static func run(composite: CIImage, canvas: CGSize, point: CGPoint, pupilSize: Double = 50, darken: Double = 50,
                           selection: CIImage? = nil, format: DocPixelFormat = .legacy) -> ContentAwarePatch? {
        let r = max(12, min(canvas.width, canvas.height) * 0.05)
        let frame = ContentAwareFrame(box: CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r), canvas: canvas, maxEdge: 800)
        let img = frame.picture(composite, format: format)
        guard var m = detect(img, at: frame.toWork(point), pupilSize: pupilSize) else { return nil }
        if let selection { let s = frame.mask(selection); for i in m.indices { m[i] *= s[i] } }
        let out = correct(img, mask: m, darken: darken)
        guard let b = CAMask.bounds(m, width: frame.width, height: frame.height, threshold: 0.001) else { return nil }
        // only the pupil's own box
        let crop = b.insetBy(dx: -2, dy: -2).intersection(CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        var cut = out.cropped(crop)
        let mc = CAImage(width: frame.width, height: frame.height, rgb: m.flatMap { [$0, $0, $0] }).cropped(crop)
        cut.alpha = (0..<cut.count).map { mc.rgb[$0 * 3] }
        guard let cg = cut.cgImage(format: format) else { return nil }
        let box = CGRect(x: frame.box.minX + crop.minX / frame.k, y: frame.box.minY + crop.minY / frame.k,
                         width: crop.width / frame.k, height: crop.height / frame.k)
        return ContentAwarePatch(image: cg, box: box)
    }
}
