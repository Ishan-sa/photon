import CoreGraphics
import Foundation

// Draws the strokes of a brush with settings (BrushModel.swift): lays the dabs along the stroke, each
// with the size, angle, place, opacity and colour its dynamics give it, and builds the paint up in
// 16 bits a pixel. A stroke being painted keeps its build-up, so each move costs its new dabs only.

/// One dab, px from the top-left.
struct BrushDab {
    var x: Double, y: Double
    /// Half the tip's width and height.
    var rx: Double, ry: Double
    /// Radians, clockwise in memory (y down).
    var turn: Double
    var flipX = false, flipY = false
    /// The most it covers, and how much of that it adds.
    var opacity = 1.0, flow = 1.0
    /// Transfer's two for the Mixer Brush.
    var wet = 1.0, mix = 1.0
    /// Texture Each Tip's depth.
    var depth = 1.0
    var color = RGB.black
    var grain: UInt32 = 0

    /// Half the box round it.
    var half: (w: Double, h: Double) {
        let c = abs(cos(turn)), s = abs(sin(turn))
        return (c * rx + s * ry, s * rx + c * ry)
    }
}

/// Walks a stroke and says where the dabs go. The same points and seed give the same dabs, however
/// many come at a time and at whatever size the stroke is drawn.
struct BrushWalker {
    let mark: BrushMark
    /// The tip at full size: half its width and height, px.
    private let rx: Double, ry: Double
    private let radius: Double
    /// The second tip's walker lays these.
    private let dual: DualBrush?
    /// px a canvas px.
    private let k: Double
    private let flow: Double
    private let color: RGB
    private let bounds: CGRect

    private var index = 0
    private var last: (p: CGPoint, pen: PenPoint)?
    private var next = 0.0
    private var direction: CGVector?
    private var firstDirection: Double?
    private var firstRotation: Double?
    /// The first dab waits for the pointer to set off when its angle follows it.
    private(set) var waiting = false

    /// `size`: the brush in px; `within`: the picture (dabs that can't reach it are left out).
    init(_ mark: BrushMark, size: Double, flow: Double, color: RGB, within: CGRect, dual: DualBrush? = nil) {
        self.mark = mark; self.dual = dual; self.flow = flow; self.color = color
        let s = mark.settings
        k = size / max(s.tip.diameter, 0.01)
        let tip = dual?.tip ?? s.tip
        radius = dual == nil ? max(size / 2, 0.25) : max(tip.diameter * k / 2, 0.25)
        var w = 1.0, h = 1.0
        if let id = tip.sample, let t = BrushTips.image(id) {
            let m = Double(max(t.width, t.height))
            w = Double(t.width) / m; h = Double(t.height) / m
        }
        rx = radius * w; ry = radius * h
        let reach = radius * (dual == nil ? s.reach : 1.4143 + (dual?.scatter ?? 0) * 1.4143) + 2
        bounds = within.insetBy(dx: -reach, dy: -reach)
        waiting = false
    }

    private var tip: BrushTip { dual?.tip ?? mark.settings.tip }
    private var followsDirection: Bool {
        guard dual == nil, let a = mark.settings.shape?.angle.control else { return false }
        return a == .direction || a == .initialDirection
    }

    /// The pen as Brush Pose has it.
    private func posed(_ p: PenPoint) -> PenPoint {
        guard let o = mark.settings.pose else { return p }
        var p = p
        if o.overrideTiltX || p.tiltX == 0 && p.tiltY == 0 { p.tiltX = o.tiltX }
        if o.overrideTiltY || p.tiltX == o.tiltX && p.tiltY == 0 { p.tiltY = o.tiltY }
        if o.overrideRotation || p.rotation == 0 { p.rotation = o.rotation }
        if o.overridePressure { p.pressure = o.pressure } else if p.pressure >= 0.9999 { p.pressure = o.pressure }
        return p
    }

    /// Adds a point; the dabs up to it. `rest`: with Build-up a point where the last one was lays another dab.
    mutating func add(_ q: CGPoint, _ pen: PenPoint) -> [BrushDab] {
        let pen = posed(pen)
        guard q.x.isFinite, q.y.isFinite else { return [] }
        guard let a = last else {
            last = (q, pen)
            if followsDirection { waiting = true; return [] }
            defer { next = spacing }
            return step(q, pen)
        }
        let dx = Double(q.x - a.p.x), dy = Double(q.y - a.p.y), len = (dx * dx + dy * dy).squareRoot()
        guard len > 0 else {
            last = (q, pen)
            return mark.settings.buildUp && !waiting ? step(q, pen) : []       // (the next one keeps its distance from the line's)
        }
        // the way it is going, evened out over a third of the brush
        let u = 1 - exp(-len / max(radius * 0.6, 1e-6)), was = direction
        var d = CGVector(dx: dx / len, dy: dy / len)
        if let w = was { d = CGVector(dx: w.dx + (d.dx - w.dx) * u, dy: w.dy + (d.dy - w.dy) * u) }
        direction = d
        if firstDirection == nil { firstDirection = atan2(-dy, dx) * 180 / .pi }
        var out: [BrushDab] = []
        if waiting { waiting = false; out += step(a.p, a.pen); next = spacing }
        // only the part that reaches the picture is laid; the rest is counted, so that what is laid is the same
        var at = next
        func pass(_ n: Double) { if n > 0 { at += n * spacing; index += Int(min(n, 1e9)) } }
        if let (lo, hi) = Self.inside(a.p, dx, dy, bounds) {
            pass(((lo * len - at) / spacing).rounded(.up))
            while at <= hi * len {
                let t = at / len
                out += step(CGPoint(x: a.p.x + CGFloat(dx * t), y: a.p.y + CGFloat(dy * t)), a.pen.to(pen, t))
                at += spacing
            }
        }
        if at <= len { pass(((len - at) / spacing).rounded(.down) + 1) }
        next = max(at - len, 0)
        last = (q, pen)
        return out
    }

    /// The stroke is over: the dab that waited for a direction that never came.
    mutating func finish() -> [BrushDab] {
        guard waiting, let l = last else { return [] }
        waiting = false
        return step(l.p, l.pen)
    }

    /// How much of the way a → a + (dx, dy) is in `box`.
    private static func inside(_ a: CGPoint, _ dx: Double, _ dy: Double, _ box: CGRect) -> (Double, Double)? {
        var lo = 0.0, hi = 1.0
        for (p, d, c0, c1) in [(Double(a.x), dx, Double(box.minX), Double(box.maxX)), (Double(a.y), dy, Double(box.minY), Double(box.maxY))] {
            if d == 0 { if p < c0 || p > c1 { return nil }; continue }
            let u = (c0 - p) / d, v = (c1 - p) / d
            lo = max(lo, min(u, v)); hi = min(hi, max(u, v))
        }
        return lo <= hi ? (lo, hi) : nil
    }

    /// To the next dab, px.
    private var spacing = 1.0

    /// A slider's value at a dab, 0…1: what its control says between the minimum and 1, less the jitter.
    private func value(_ d: BrushDynamic, _ pen: PenPoint, _ random: Double) -> Double {
        let v = amount(d, pen) * (1 - d.jitter * random)
        return d.minimum + (1 - d.minimum) * v
    }
    private func amount(_ d: BrushDynamic, _ pen: PenPoint) -> Double {
        switch d.control {
        case .fade: max(1 - Double(index) / Double(max(d.fade, 1)), 0)
        case .initialRotation: PenPoint(rotation: firstRotation ?? 0).amount(.rotation) ?? 1
        default: pen.amount(d.control) ?? 1
        }
    }

    /// The dabs of one step.
    private mutating func step(_ p: CGPoint, _ pen: PenPoint) -> [BrushDab] {
        let s = mark.settings
        if firstRotation == nil { firstRotation = pen.rotation }
        // each step draws the same numbers in the same order, whatever is ticked
        var r = PatternRNG(seed: UInt64(mark.seed) << 32 ^ UInt64(index) &* 0x9E37_79B9 ^ (dual == nil ? 0 : 0xD0A1 << 16))
        func one() -> Double { r.unit() }
        let base = tip
        var scale = 1.0, stretch = 1.0, angle = base.angle, round = base.roundness
        let jSize = one(), jAngle = one() * 2 - 1, jRound = one(), jFlipX = one(), jFlipY = one()
        var flipX = base.flipX, flipY = base.flipY
        if let d = dual {
            if d.flip { if jFlipX < 0.5 { flipX.toggle() }; if jFlipY < 0.5 { flipY.toggle() } }
        } else if let sh = s.shape {
            scale = max(value(sh.size, pen, jSize), 0.001)
            if sh.size.control == .penTilt { stretch = 1 + (sh.tiltScale - 1) * pen.tilt }
            switch sh.angle.control {
            case .off: break
            case .fade: angle += 360 * min(Double(index) / Double(max(sh.angle.fade, 1)), 1)
            case .penPressure: angle += 360 * pen.pressure
            case .stylusWheel: angle += 360 * pen.wheel
            case .penTilt: angle += pen.azimuth
            case .rotation: angle += pen.rotation
            case .initialRotation: angle += firstRotation ?? 0
            case .initialDirection: angle += firstDirection ?? 0
            case .direction: angle += direction.map { atan2(-$0.dy, $0.dx) * 180 / .pi } ?? 0
            }
            angle += jAngle * 180 * sh.angle.jitter
            round = max(round * value(sh.roundness, pen, jRound), 0.01)
            if sh.roundness.isOff { round = base.roundness }
            if sh.flipXJitter, jFlipX < 0.5 { flipX.toggle() }
            if sh.flipYJitter, jFlipY < 0.5 { flipY.toggle() }
            if sh.projection { round = max(round * cos(pen.tilt * .pi / 2), 0.05); angle += pen.azimuth }
        }
        // never closer than half a canvas px
        spacing = max((base.spacing ?? 0.125) * 2 * radius * scale, 0.5 * k, 1e-3)

        let scatter = dual.map { BrushScatter($0.scatter, bothAxes: $0.bothAxes, count: $0.count) } ?? s.scatter
        var n = 1
        let jCount = one()
        if let sc = scatter { n = max(Int((Double(sc.count) * value(sc.countJitter, pen, jCount)).rounded()), 1) }
        let strew = scatter.map { $0.scatter.jitter * amount($0.scatter, pen) } ?? 0

        var out: [BrushDab] = []
        for _ in 0..<n {
            let across = one() * 2 - 1, along = one() * 2 - 1, jOpacity = one(), jFlow = one(), jDepth = one()
            let grain = UInt32(truncatingIfNeeded: r.next())
            var d = BrushDab(x: Double(p.x), y: Double(p.y), rx: rx * scale, ry: max(ry * scale * stretch * round, 0.25), turn: -angle * .pi / 180,
                             flipX: flipX, flipY: flipY, opacity: 1, flow: flow, color: color, grain: grain)
            if strew > 0 {
                let way = direction ?? CGVector(dx: 1, dy: 0), l = max(hypot(way.dx, way.dy), 1e-9)
                let ux = way.dx / l, uy = way.dy / l, far = strew * radius * scale
                d.x += (-uy * across + (scatter?.bothAxes == true ? ux * along : 0)) * far
                d.y += (ux * across + (scatter?.bothAxes == true ? uy * along : 0)) * far
            }
            if dual == nil {
                if let t = s.transfer {
                    d.opacity = value(t.opacity, pen, jOpacity)
                    d.flow = flow * value(t.flow, pen, jFlow)
                    if !t.wetness.isOff { d.wet = value(t.wetness, pen, one()) }
                    if !t.mix.isOff { d.mix = value(t.mix, pen, one()) }
                }
                if let t = s.texture, t.eachTip { d.depth = t.depth * value(t.depthJitter, pen, jDepth) }
                if let c = s.color, c.perTip {
                    d.color = c.color(color, mark.background ?? .white, amount: amount(c.foregroundBackground, pen), &r)
                }
            }
            out.append(d)
        }
        index += 1
        return out
    }
}

/// Paint built up over an area of a layer.
public final class BrushBuild {
    public let mark: BrushMark
    /// The layer, and the part of it this covers (whole px, top-left origin).
    let W: Double, H: Double
    let x0: Int, y0: Int, w: Int, h: Int
    let size: Double, opacity: Double, aliased: Bool

    private var walker: BrushWalker
    private var second: BrushWalker?
    private let tip: BrushTipImage?, secondTip: BrushTipImage?
    private let texture: BrushTextureTile?
    /// Texture px a layer px.
    private let grainScale: Float
    private let paint: UnsafeMutablePointer<UInt16>
    private let other: UnsafeMutablePointer<UInt16>?
    /// Color Dynamics: each px's colour × its paint.
    private let tint: UnsafeMutablePointer<SIMD4<UInt16>>?
    /// The coverage as it is shown, kept up to date where dabs land.
    private let shown: CGContext
    private let shownTint: CGContext?
    /// What dabs changed since `shown` was made, px of this area.
    private var dirty: (x0: Int, y0: Int, x1: Int, y1: Int)?
    private var done = 0

    /// The first dab waits for the pointer to set off.
    public var waiting: Bool { walker.waiting }

    /// `size`: the brush, and `W`, `H` and `area`: the layer and the part of it to cover, all in the same px.
    public init?(_ mark: BrushMark, size: Double, flow: Double, opacity: Double, aliased: Bool = false, color: RGB = .black, W: Double, H: Double, area: CGRect) {
        let a = area.integral
        guard a.width >= 1, a.height >= 1, a.width * a.height < 2e9, W >= 1, H >= 1 else { return nil }
        self.mark = mark; self.W = W; self.H = H; self.size = max(size, 0.5); self.aliased = aliased
        self.opacity = min(max(opacity, 0), 1)
        x0 = Int(a.minX); y0 = Int(a.minY); w = Int(a.width); h = Int(a.height)
        let s = mark.settings, all = CGRect(x: 0, y: 0, width: W, height: H), f = min(max(flow, 0.01), 1)
        let px = max(size, 0.5)
        walker = BrushWalker(mark, size: px, flow: f, color: color.clipped, within: all)
        second = s.dual.map { BrushWalker(mark, size: px, flow: 1, color: .black, within: all, dual: $0) }
        tip = s.tip.sample.flatMap(BrushTips.image)
        secondTip = s.dual?.tip.sample.flatMap(BrushTips.image)
        texture = s.texture.flatMap(BrushTextureTile.of)
        let k = px / max(s.tip.diameter, 0.01)
        grainScale = Float(100 / max(s.texture?.pattern.scale ?? 100, 1) / k)
        guard let c = LayerRaster.grayContext(w, h) else { return nil }
        shown = c
        if mark.coloursDabs {
            guard let t = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: LayerRaster.srgb,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            shownTint = t
        } else { shownTint = nil }
        guard let p = calloc(w * h, 2) else { return nil }
        paint = p.assumingMemoryBound(to: UInt16.self)
        other = second == nil ? nil : calloc(w * h, 2)?.assumingMemoryBound(to: UInt16.self)
        tint = mark.coloursDabs ? calloc(w * h, 8)?.assumingMemoryBound(to: SIMD4<UInt16>.self) : nil
    }
    deinit { free(paint); free(other); free(tint) }

    /// Lays the dabs of the points past those it has had. Points are the layer's fractions.
    func add(_ points: [CurvePoint], _ pen: (Int) -> PenPoint) {
        for i in done..<max(done, points.count) { add(CGPoint(x: points[i].x * W, y: points[i].y * H), pen(i)) }
        done = max(done, points.count)
    }

    /// Lays the dabs up to a point, px; what they changed, px of the layer.
    @discardableResult
    public func add(_ p: CGPoint, _ pen: PenPoint) -> CGRect {
        let a = walker.add(p, pen), b = second?.add(p, pen) ?? []
        return stamp(a, b)
    }

    /// The stroke is over; what that changed.
    @discardableResult
    public func finish() -> CGRect { let a = walker.finish(), b = second?.finish() ?? []; return stamp(a, b) }

    // MARK: Stamping

    /// What a dab's pixels need, worked out once.
    private struct Cut {
        var dab: BrushDab
        var x0: Int, x1: Int, y0: Int, y1: Int
        var level: BrushTipImage.Level?
        var second: Bool
    }

    private func cut(_ d: BrushDab, _ tip: BrushTipImage?, second: Bool) -> Cut? {
        let half = d.half
        let l = max(Int((d.x - half.w - 1).rounded(.down)) - x0, 0), r = min(Int((d.x + half.w + 1).rounded(.up)) - x0, w)
        let t = max(Int((d.y - half.h - 1).rounded(.down)) - y0, 0), b = min(Int((d.y + half.h + 1).rounded(.up)) - y0, h)
        guard l < r, t < b else { return nil }
        return Cut(dab: d, x0: l, x1: r, y0: t, y1: b, level: tip.map { $0.level(for: 2 * max(d.rx, d.ry)) }, second: second)
    }

    private func stamp(_ dabs: [BrushDab], _ more: [BrushDab]) -> CGRect {
        let cuts = dabs.compactMap { cut($0, tip, second: false) } + more.compactMap { cut($0, secondTip, second: true) }
        guard let f = cuts.first else { return .null }
        var b = (x0: f.x0, y0: f.y0, x1: f.x1, y1: f.y1), work = 0
        for c in cuts {
            b = (min(b.x0, c.x0), min(b.y0, c.y0), max(b.x1, c.x1), max(b.y1, c.y1))
            work += (c.x1 - c.x0) * (c.y1 - c.y0)
        }
        dirty = dirty.map { (min($0.x0, b.x0), min($0.y0, b.y0), max($0.x1, b.x1), max($0.y1, b.y1)) } ?? b
        Self.bands(b.y0, b.y1, work: work) { from, to in
            for c in cuts where c.y0 < to && c.y1 > from { self.stamp(c, max(c.y0, from), min(c.y1, to)) }
        }
        return CGRect(x: x0 + b.x0, y: y0 + b.y0, width: b.x1 - b.x0, height: b.y1 - b.y0)
    }

    /// Runs `body` over rows `a..<b`, on several cores when there's enough to do.
    private static func bands(_ a: Int, _ b: Int, work: Int, _ body: (Int, Int) -> Void) {
        let n = min(work / 24_000 + 1, 8, b - a)
        guard n > 1 else { body(a, b); return }
        withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) let body = body
            DispatchQueue.concurrentPerform(iterations: n) { i in body(a + (b - a) * i / n, a + (b - a) * (i + 1) / n) }
        }
    }

    private func stamp(_ c: Cut, _ from: Int, _ to: Int) {
        let n = c.x1 - c.x0
        withUnsafeTemporaryAllocation(of: Float.self, capacity: n) { row in
            let m = row.baseAddress!
            for y in from..<to {
                let any = c.level.map { sampled(c, $0, y, m, n) } ?? round(c, y, m, n)
                guard any else { continue }
                shape(c, y, m, n)
                lay(c, y, m, n)
            }
        }
    }

    /// A round tip's row. False when it's empty.
    private func round(_ c: Cut, _ y: Int, _ m: UnsafeMutablePointer<Float>, _ n: Int) -> Bool {
        let d = c.dab, t = c.second ? (mark.settings.dual?.tip ?? BrushTip()) : mark.settings.tip
        let cs = cos(d.turn), sn = sin(d.turn), dy = Double(y + y0) + 0.5 - d.y
        // across the row the tip's own coordinates (its edge at 1) move evenly
        let dx0 = Double(c.x0 + x0) + 0.5 - d.x
        var u = Float((dx0 * cs + dy * sn) / d.rx), v = Float((-dx0 * sn + dy * cs) / d.ry)
        let du = Float(cs / d.rx), dv = Float(-sn / d.ry)
        // a pixel of softness at a hard edge
        let px = Float(1 / max(min(d.rx, d.ry), 0.5)), hard = Float(min(max(t.hardness, 0), 1))
        let outer: Float = 1 + px * 0.5 * hard, inner = min(hard, outer - px)
        let slope = 1 / max(outer - inner, 1e-4)
        let small = Float(min(4 * d.rx * d.ry, 1))              // a tip under a pixel paints less of it
        var any = false
        if aliased {
            for i in 0..<n { let on = u * u + v * v <= 1; m[i] = on ? 1 : 0; any = any || on; u += du; v += dv }
            return any
        }
        var i = 0
        let step = SIMD8<Float>(0, 1, 2, 3, 4, 5, 6, 7)
        while i + 8 <= n {
            let us = u + step * du, vs = v + step * dv
            let q = us * us + vs * vs
            let a = ((outer - q.squareRoot()) * slope).clamped(lowerBound: .zero, upperBound: .one) * small
            UnsafeMutableRawPointer(m + i).storeBytes(of: a, as: SIMD8<Float>.self)
            any = any || a.max() > 0
            u += 8 * du; v += 8 * dv; i += 8
        }
        while i < n {
            let a = min(max((outer - (u * u + v * v).squareRoot()) * slope, 0), 1) * small
            m[i] = a; any = any || a > 0
            u += du; v += dv; i += 1
        }
        return any
    }

    /// A sampled tip's row.
    private func sampled(_ c: Cut, _ l: BrushTipImage.Level, _ y: Int, _ m: UnsafeMutablePointer<Float>, _ n: Int) -> Bool {
        let d = c.dab, cs = cos(d.turn), sn = sin(d.turn), dy = Double(y + y0) + 0.5 - d.y, dx0 = Double(c.x0 + x0) + 0.5 - d.x
        let fx = (d.flipX ? -0.5 : 0.5) * Double(l.w) / d.rx, fy = (d.flipY ? -0.5 : 0.5) * Double(l.h) / d.ry
        var u = Float((dx0 * cs + dy * sn) * fx + Double(l.w) / 2 - 0.5), v = Float((-dx0 * sn + dy * cs) * fy + Double(l.h) / 2 - 0.5)
        let du = Float(cs * fx), dv = Float(-sn * fy)
        let W = l.w, H = l.h, hard = aliased
        var any = false
        l.px.withUnsafeBufferPointer { b in
            let p = b.baseAddress!
            for i in 0..<n {
                let fu = u.rounded(.down), fv = v.rounded(.down)
                if fu >= -1, fv >= -1, fu < Float(W), fv < Float(H) {
                    let x = Int(fu), y = Int(fv), a = u - fu, b = v - fv
                    let l0 = x >= 0, l1 = x + 1 < W, t0 = y >= 0, t1 = y + 1 < H
                    let r0 = p + max(y, 0) * W, r1 = p + min(y + 1, H - 1) * W
                    let p00: Float = l0 && t0 ? Float(r0[x]) : 0, p10: Float = l1 && t0 ? Float(r0[x + 1]) : 0
                    let p01: Float = l0 && t1 ? Float(r1[x]) : 0, p11: Float = l1 && t1 ? Float(r1[x + 1]) : 0
                    let top = p00 + (p10 - p00) * a, low = p01 + (p11 - p01) * a
                    let s = (top + (low - top) * b) * (1 / 65535)
                    m[i] = hard ? (s >= 0.5 ? 1 : 0) : s
                    any = any || s > 0
                } else { m[i] = 0 }
                u += du; v += dv
            }
        }
        return any
    }

    /// Noise and Texture Each Tip on a dab's row.
    private func shape(_ c: Cut, _ y: Int, _ m: UnsafeMutablePointer<Float>, _ n: Int) {
        guard !c.second else { return }
        if mark.settings.noise {
            for i in 0..<n where m[i] > 0 && m[i] < 1 {
                var z = UInt32(truncatingIfNeeded: (c.x0 + i + x0) &* 73_856_093 ^ (y + y0) &* 19_349_663) ^ c.dab.grain
                z = (z ^ (z >> 15)) &* 0x2C1B_3C6D; z = (z ^ (z >> 12)) &* 0x297A_2D39; z ^= z >> 15
                let a = m[i], strength = min(a, 1 - a) * 2
                m[i] = min(max(a + (Float(z & 0xFFFF) / 65535 - 0.5) * strength * 1.4, 0), 1)
            }
        }
        if let t = texture, let s = mark.settings.texture, s.eachTip {
            let d = Float(c.dab.depth), mode = s.mode
            for i in 0..<n where m[i] > 0 { m[i] = mode.mix(m[i], height(t, c.x0 + i, y), d) }
        }
    }

    /// The texture's height at a px of this area.
    @inline(__always) private func height(_ t: BrushTextureTile, _ x: Int, _ y: Int) -> Float {
        let u = (Float(x + x0) + 0.5) * grainScale, v = (Float(y + y0) + 0.5) * grainScale
        let i = Int(u) % t.w, j = Int(v) % t.h
        return t.px[j * t.w + i]
    }

    /// Adds a dab's row to the paint: each dab brings what's there towards its own opacity.
    private func lay(_ c: Cut, _ y: Int, _ m: UnsafeMutablePointer<Float>, _ n: Int) {
        let at = y * w + c.x0, cap = Float(min(max(c.dab.opacity, 0), 1)) * 65535, flow = Float(min(max(c.dab.flow, 0), 1))
        let p = (c.second ? other! : paint) + at
        if let tint, !c.second {
            let q = tint + at, col = SIMD4<Float>(Float(c.dab.color.r), Float(c.dab.color.g), Float(c.dab.color.b), 0)
            for i in 0..<n where m[i] > 0 {
                let f = m[i] * flow, a = Float(p[i]), new = a < cap ? a + (cap - a) * f : a
                guard new > 0.5 else { continue }
                // the colour under the dab, weighed by what each of them brings
                let old = a > 0 ? SIMD4<Float>(q[i]) / a : col
                let c = old + (col - old) * min(f * cap / new, 1)
                p[i] = UInt16(new + 0.5)
                q[i] = SIMD4<UInt16>((c * new + 0.5).clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 65535)))
            }
            return
        }
        var i = 0
        let half = SIMD8<Float>(repeating: 0.5), top = SIMD8<Float>(repeating: cap)
        while i + 8 <= n {
            let s = UnsafeRawPointer(m + i).loadUnaligned(as: SIMD8<Float>.self)
            let u = UnsafeRawPointer(p + i).loadUnaligned(as: SIMD8<UInt16>.self)
            let a = SIMD8<Float>(u)
            let new = a + (top - a).clamped(lowerBound: .zero, upperBound: top) * s * flow + half
            UnsafeMutableRawPointer(p + i).storeBytes(of: SIMD8<UInt16>(new), as: SIMD8<UInt16>.self)
            i += 8
        }
        while i < n {
            let a = Float(p[i])
            if a < cap { p[i] = UInt16(a + (cap - a) * m[i] * flow + 0.5) }
            i += 1
        }
    }

    // MARK: Showing

    /// Wet Edges: where paint is thick it runs off to the edge of the stroke.
    private static let wet: [Float] = (0...1024).map { i in
        let a = Float(i) / 1024, t = min(max((a - 0.45) / 0.55, 0), 1)
        return a * (1.35 - 0.85 * t * t * (3 - 2 * t))
    }

    /// Brings `shown` up to date.
    private func settle() {
        guard let d = dirty, let out = shown.data?.assumingMemoryBound(to: UInt8.self) else { return }
        dirty = nil
        let row = shown.bytesPerRow, s = mark.settings, top = Float(opacity) * 255
        let dual = s.dual?.mode, grain = s.texture.flatMap { $0.eachTip ? nil : $0 }, depth = Float(grain?.depth ?? 0), wet = s.wetEdges
        let plain = dual == nil && (grain == nil || texture == nil) && !wet
        let tintOut = shownTint?.data?.assumingMemoryBound(to: UInt8.self), tintRow = shownTint?.bytesPerRow ?? 0
        Self.bands(d.y0, d.y1, work: (d.x1 - d.x0) * (d.y1 - d.y0) / (plain ? 4 : 1)) { from, to in
            for y in from..<to {
                let p = self.paint + y * self.w, o = out + y * row
                if plain {
                    let k = UInt32((top / 255 * 65536).rounded())
                    for x in d.x0..<d.x1 { o[x] = UInt8(truncatingIfNeeded: ((UInt32(p[x]) &* 255 &+ 32767) / 65535 &* k &+ 32768) >> 16) }
                } else {
                    for x in d.x0..<d.x1 {
                        guard p[x] > 0 else { o[x] = 0; continue }
                        var a = Float(p[x]) / 65535
                        if let dual, let q = self.other { a = dual.mix(a, Float(q[y * self.w + x]) / 65535, 1) }
                        if let grain, let t = self.texture { a = grain.mode.mix(a, self.height(t, x, y), depth) }
                        if wet { a = Self.wet[Int(a * 1024)] }
                        o[x] = UInt8(min(max(a * top + 0.5, 0), 255))
                    }
                }
                if let tintOut, let q = self.tint {
                    let r = q + y * self.w, o = tintOut + y * tintRow
                    for x in d.x0..<d.x1 where p[x] > 0 {
                        let c = SIMD4<Float>(r[x]) / Float(p[x]) * 255 + 0.5
                        o[x * 4] = UInt8(min(c.x, 255)); o[x * 4 + 1] = UInt8(min(c.y, 255)); o[x * 4 + 2] = UInt8(min(c.z, 255))
                    }
                }
            }
        }
    }

    /// The coverage over `box` (px of the layer, top-left origin), and the dabs' colours when they have their own.
    public func picture(_ box: CGRect) -> (mask: CGImage, colour: CGImage?)? {
        settle()
        guard let m = Self.cut(shown, box.offsetBy(dx: -CGFloat(x0), dy: -CGFloat(y0))) else { return nil }
        return (m, shownTint.flatMap { Self.cut($0, box.offsetBy(dx: -CGFloat(x0), dy: -CGFloat(y0))) })
    }

    private static func cut(_ c: CGContext, _ b: CGRect) -> CGImage? {
        guard b.minX >= 0, b.minY >= 0, b.maxX <= CGFloat(c.width), b.maxY <= CGFloat(c.height), b.width >= 1, b.height >= 1, let data = c.data else { return nil }
        let from = data + Int(b.minY) * c.bytesPerRow + Int(b.minX) * c.bitsPerPixel / 8
        return CGContext(data: from, width: Int(b.width), height: Int(b.height), bitsPerComponent: 8, bytesPerRow: c.bytesPerRow,
                         space: c.colorSpace ?? LayerRaster.gray, bitmapInfo: c.bitmapInfo.rawValue)?.makeImage()
    }
}

// MARK: - For the tools that work pixel by pixel

/// One dab of a brush with settings, for Smudge and the Mixer Brush.
public struct TipDab: Sendable {
    public var centre: CGPoint
    /// How strongly the tip paints, brush-local rows of 2 × `TipWalker.r` + 1.
    public var weights: [Float]
    /// What Transfer leaves of the strength, the flow, the wetness and the mix, 0…1.
    public var strength: Float, flow: Float, wet: Float, mix: Float
}

/// Lays such dabs along a stroke, as it comes.
public struct TipWalker {
    /// Half the side of the dabs' squares, less the middle px.
    public let r: Int
    private var walker: BrushWalker
    private let stamp: BrushBuild
    private var last: (dab: BrushDab, weights: [Float])?

    /// `size`: the brush in the picture's px; `within`: the picture.
    public init?(_ mark: BrushMark, size: CGFloat, within: CGRect) {
        var s = mark.settings
        s.texture = nil; s.dual = nil; s.color = nil; s.wetEdges = false
        var tip = s; tip.scatter = nil                      // where the dabs land is not in their squares
        r = max(1, Int((size / 2 * CGFloat(tip.reach)).rounded(.up)))
        let side = 2 * r + 1
        let m = BrushMark(s, seed: mark.seed), box = CGRect(x: 0, y: 0, width: side, height: side)
        guard let b = BrushBuild(m, size: Double(size), flow: 1, opacity: 1, W: Double(side), H: Double(side), area: box) else { return nil }
        stamp = b
        walker = BrushWalker(m, size: max(Double(size), 0.5), flow: 1, color: .black, within: within)
    }

    public mutating func add(_ p: CGPoint, _ pen: PenPoint = PenPoint()) -> [TipDab] { walker.add(p, pen).map { dab($0) } }
    public mutating func finish() -> [TipDab] { walker.finish().map { dab($0) } }

    private mutating func dab(_ d: BrushDab) -> TipDab {
        var here = d
        here.x = Double(r) + 0.5; here.y = here.x; here.opacity = 1; here.flow = 1
        let w: [Float]
        if let l = last, !stamp.mark.settings.noise, l.dab.rx == here.rx, l.dab.ry == here.ry, l.dab.turn == here.turn, l.dab.flipX == here.flipX, l.dab.flipY == here.flipY {
            w = l.weights
        } else { w = stamp.weights(here); last = (here, w) }
        return TipDab(centre: CGPoint(x: d.x, y: d.y), weights: w, strength: Float(d.opacity), flow: Float(d.flow), wet: Float(d.wet), mix: Float(d.mix))
    }
}

extension BrushBuild {
    /// One dab on its own.
    fileprivate func weights(_ d: BrushDab) -> [Float] {
        memset(paint, 0, w * h * 2)
        _ = stamp([d], [])
        return (0..<(w * h)).map { Float(paint[$0]) / 65535 }
    }
}
