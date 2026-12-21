import CoreImage
import Foundation
import Vision

// Select Sky. Apple has no sky segmentation, so this is a heuristic:
//  1. sky-coloured (blue, grey/white cloud, sunset), smooth pixels connected to the top of the frame
//     form the core of the sky;
//  2. a reference sky colour is spread from the core, and pixels near the core that match it
//     (sky seen through branches and leaves) join it, unless they belong to a large separate surface
//     (a pale wall);
//  3. small enclosed holes (birds, sun, cloud detail) are filled, the subject is taken out,
//     and a guided filter makes the edge follow the photo;
//  4. Vision's classifier vetoes the mask on photos with no sky at all.
extension AIMasks {
    static let skyEdge: CGFloat = 1024
    /// Tests turn this off to check the heuristic on synthetic pictures the classifier doesn't take for sky.
    nonisolated(unsafe) static var skyClassifierGate = true

    /// `gate`: whether Vision's classifier may say there is no sky (Sky Replacement asks for one outright).
    /// `beforeSubject`: is given the mask as it was before the subject was taken out of it.
    static func skyMask(_ base: CIImage, key: String, gate: Bool = skyClassifierGate, beforeSubject: ((MaskPlane) -> Void)? = nil) -> MaskPlane? {
        let (w, h) = MaskRGB.size(for: base.extent, edge: skyEdge)
        guard w >= 8, h >= 8, let img = MaskRGB(base, w: w, h: h) else { return nil }
        let n = w * h
        let L = img.luma
        let scores = skyClassification(img.cg)

        // colour plausibility and smoothness
        var colour = MaskPlane(w: w, h: h)
        var grad = MaskPlane(w: w, h: h)
        let night = scores.night > 0.3
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let r = img.r[i], g = img.g[i], b = img.b[i]
                let mx = max(r, g, b), mn = min(r, g, b), l = L.v[i]
                let sat = mx > 1e-4 ? (mx - mn) / mx : 0
                let hue = hueDegrees(r, g, b, mx, mn)
                // blue sky: cyan to violet-blue
                let blueHue = aiSmooth(165, 190, hue) * (1 - aiSmooth(255, 280, hue))
                let blue = blueHue * aiSmooth(0.04, 0.12, sat) * aiSmooth(0.1, 0.22, l)
                // overcast, haze and cloud: grey to white
                let grey = (1 - aiSmooth(0.14, 0.32, sat)) * aiSmooth(0.32, 0.55, l)
                // sunset and sunrise: orange, pink, magenta, purple
                let warmHue = max(1 - aiSmooth(40, 60, hue), aiSmooth(275, 300, hue))
                let warm = 0.85 * warmHue * aiSmooth(0.1, 0.2, sat) * aiSmooth(0.3, 0.5, l)
                // night sky: dark and plain (only when Vision says it's a night sky)
                let dark: Float = night ? (1 - aiSmooth(0.2, 0.35, l)) * (1 - aiSmooth(0.3, 0.5, sat)) : 0
                colour.v[i] = max(blue, grey, warm, dark)
                let gx = L.at(x + 1, y) - L.at(x - 1, y), gy = L.at(x, y + 1) - L.at(x, y - 1)
                grad.v[i] = (gx * gx + gy * gy).squareRoot() * 0.5
            }
        }
        let scale = Float(max(w, h)) / 1024
        let texture = grad.boxBlur(max(1, Int((2 * scale).rounded())))
        // sky is smooth; a 1-px-per-step gradient of 1.2% is a soft cloud edge, 5% is foliage or brick
        let smooth = texture.map { 1 - aiSmooth(0.012, 0.05, $0) }
        let cand = (colour * smooth).v.map { $0 > 0.35 }

        // 1. the core: candidate regions touching the top of the frame
        let comps = MaskPlane.components(cand, w, h)
        let nc = comps.size.count
        var isCore = comps.touchesTop
        // per-region mean colour, brightness and row
        var cr = [Float](repeating: 0, count: nc), cg = cr, cb = cr, cl = cr, cy = cr
        for i in 0..<n where comps.label[i] >= 0 {
            let c = Int(comps.label[i])
            cr[c] += img.r[i]; cg[c] += img.g[i]; cb[c] += img.b[i]; cl[c] += L.v[i]; cy[c] += Float(i / w)
        }
        for c in 0..<nc { let s = Float(comps.size[c]); cr[c] /= s; cg[c] /= s; cb[c] /= s; cl[c] /= s; cy[c] /= s }
        // regions cut off from the top by branches or wires join when they look like the same sky
        func coreStats() -> (r: Float, g: Float, b: Float, l: Float, bottom: Float, count: Int) {
            var r: Float = 0, g: Float = 0, b: Float = 0, l: Float = 0, count = 0
            var rows = [Int](repeating: 0, count: h)
            for i in 0..<n where comps.label[i] >= 0 && isCore[Int(comps.label[i])] {
                r += img.r[i]; g += img.g[i]; b += img.b[i]; l += L.v[i]; count += 1; rows[i / w] += 1
            }
            guard count > 0 else { return (0, 0, 0, 0, 0, 0) }
            var acc = 0, bottom = h - 1
            for y in 0..<h { acc += rows[y]; if acc >= count * 95 / 100 { bottom = y; break } }
            let k = Float(count)
            return (r / k, g / k, b / k, l / k, Float(bottom), count)
        }
        var stats = coreStats()
        /// Same hue as the sky found so far and at least nearly as bright (brighter is fine: the sky
        /// gets paler and brighter towards the sun and the horizon).
        func sameSky(_ i: Int) -> Bool {
            let sp = img.r[i] + img.g[i] + img.b[i] + 1e-3, sc = stats.r + stats.g + stats.b + 1e-3
            let dr = img.r[i] / sp - stats.r / sc, dg = img.g[i] / sp - stats.g / sc, db = img.b[i] / sp - stats.b / sc
            return (dr * dr + dg * dg + db * db).squareRoot() < 0.035 && L.v[i] > stats.l * 0.8
        }
        if stats.count > 0 {
            for c in 0..<nc where !isCore[c] && comps.size[c] >= max(4, n / 4000) {
                let d = ((cr[c] - stats.r) * (cr[c] - stats.r) + (cg[c] - stats.g) * (cg[c] - stats.g) + (cb[c] - stats.b) * (cb[c] - stats.b)).squareRoot()
                if d < 0.09 && cl[c] > stats.l * 0.8 && cy[c] < stats.bottom + Float(h) * 0.05 { isCore[c] = true }
            }
            stats = coreStats()
        }
        var core = MaskPlane(w: w, h: h)
        for i in 0..<n where comps.label[i] >= 0 && isCore[Int(comps.label[i])] { core.v[i] = 1 }
        // sky framed by a roof, a porch or branches doesn't reach the top: plain, bright patches in the
        // upper part of the frame (the colour of the top sky, if there is one) seed it too
        do {
            let brightFloor = stats.count > n / 100 ? max(0.7, stats.l * 0.9) : 0.75
            var ok = MaskPlane(w: w, h: h)
            for i in 0..<n where cand[i] && core.v[i] == 0 && i / w < h * 45 / 100 && L.v[i] >= brightFloor {
                if stats.count > 0 && !sameSky(i) { continue }
                ok.v[i] = 1
            }
            let patch = ok.boxBlur(max(2, Int(Float(max(w, h)) * 0.008)))
            var added = 0
            for i in 0..<n where ok.v[i] > 0 && patch.v[i] > 0.75 { core.v[i] = 1; added += 1 }
            if added > 0 && stats.count == 0 {
                // no top sky: the seeds' own colour is the reference
                var r: Float = 0, g: Float = 0, b: Float = 0, l: Float = 0
                for i in 0..<n where core.v[i] > 0 { r += img.r[i]; g += img.g[i]; b += img.b[i]; l += L.v[i] }
                let k = Float(added)
                stats = (r / k, g / k, b / k, l / k, Float(h - 1), added)
            }
        }
        // grow the core through smooth, sky-coloured pixels that stay close to the sky's colour and
        // brightness (fog between trees, haze down to the horizon), but not onto a grey road or wall
        if stats.count > 0 {
            var queue: [Int32] = []
            for i in 0..<n where core.v[i] > 0 { queue.append(Int32(i)) }
            var head = 0
            while head < queue.count {
                let i = Int(queue[head]); head += 1
                let x = i % w
                for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < n && core.v[j] == 0 && cand[j] {
                    let step = abs(img.r[j] - img.r[i]) + abs(img.g[j] - img.g[i]) + abs(img.b[j] - img.b[i])
                    if step < 0.06 && sameSky(j) {
                        core.v[j] = 1; queue.append(Int32(j))
                    }
                }
            }
            stats = (stats.r, stats.g, stats.b, stats.l, stats.bottom, Int(core.sum))
        }
        let coreCount = stats.count
        let coreFraction = Float(coreCount) / Float(n)
        // no sky: Vision's classifier is clear about photos without one (indoors, a wall, a backdrop),
        // where pale ceilings and coloured backdrops would otherwise pass for sky
        if gate && scores.sky < 0.03 {
            // the classifier misses blown-out white skies: let those through outdoors only
            let blownOut = scores.outdoor >= 0.1 && scores.indoor < 0.1 && stats.l >= 0.8
            if !blownOut { return nil }
        }
        if coreFraction > 0.97 { return nil }                  // all "sky": a plain backdrop, not a sky
        if coreCount < max(16, n / 2000) { return nil }

        // 2. reference sky colour, spread out from the core (normalised convolution, two radii)
        let R1 = max(4, w / 24), R2 = max(8, w / 5)
        func spread(_ r: Int) -> (MaskPlane, [Float], [Float], [Float]) {
            let den = core.boxBlur(r)
            var nr = [Float](repeating: 0, count: n), ng = nr, nb = nr
            for i in 0..<n { nr[i] = img.r[i] * core.v[i]; ng[i] = img.g[i] * core.v[i]; nb[i] = img.b[i] * core.v[i] }
            return (den, MaskPlane.box(nr, w, h, r), MaskPlane.box(ng, w, h, r), MaskPlane.box(nb, w, h, r))
        }
        let (d1, r1, g1, b1) = spread(R1), (d2, r2, g2, b2) = spread(R2)
        let mr = stats.r, mg = stats.g, mb = stats.b

        // big candidate regions that aren't sky (a pale wall, a lake) can't be joined through gaps
        var surface = [Bool](repeating: false, count: nc)
        for c in 0..<nc where !isCore[c] && comps.size[c] > n / 300 { surface[c] = true }

        // near the core: within ~8% of the frame
        let reachR = max(3, Int(Float(max(w, h)) * 0.08))
        let near = core.boxBlur(reachR).map { aiSmooth(0.0, 0.05, $0) }

        var sky = core
        for i in 0..<n where core.v[i] < 1 {
            if comps.label[i] >= 0 && surface[Int(comps.label[i])] { continue }
            guard near.v[i] > 0 else { continue }
            // reference colour here: the local spread where there's enough sky, else wider, else the mean
            let t1 = aiSmooth(0.02, 0.12, d1.v[i]), t2 = aiSmooth(0.0005, 0.01, d2.v[i])
            func ref(_ a: [Float], _ da: MaskPlane, _ b: [Float], _ db: MaskPlane, _ m: Float) -> Float {
                let wide = db.v[i] > 1e-6 ? b[i] / db.v[i] : m
                let farRef = wide * t2 + m * (1 - t2)
                let local = da.v[i] > 1e-6 ? a[i] / da.v[i] : farRef
                return local * t1 + farRef * (1 - t1)
            }
            let rr = ref(r1, d1, r2, d2, mr), rg = ref(g1, d1, g2, d2, mg), rb = ref(b1, d1, b2, d2, mb)
            // same chromaticity as the sky here, and nearly as bright: sky seen through leaves and
            // branches (pixels that mix sky and branch come out part-way, which is right)
            let s = img.r[i] + img.g[i] + img.b[i] + 1e-3, rs = rr + rg + rb + 1e-3
            let dcr = img.r[i] / s - rr / rs, dcg = img.g[i] / s - rg / rs, dcb = img.b[i] / s - rb / rs
            let chroma = exp(-(dcr * dcr + dcg * dcg + dcb * dcb) / (2 * 0.022 * 0.022))
            let refL = 0.2126 * rr + 0.7152 * rg + 0.0722 * rb
            let bright = aiSmooth(refL * 0.55, refL * 0.88, L.v[i]) * (1 - aiSmooth(refL * 1.25 + 0.05, refL * 1.45 + 0.1, L.v[i]))
            let v = chroma * bright * near.v[i]
            sky.v[i] = max(sky.v[i], v)
        }

        // 3a. fill small enclosed holes (birds, the sun, cloud texture)
        let holes = MaskPlane.components(sky.v.map { $0 < 0.5 }, w, h)
        let maxHole = n / 150
        for i in 0..<n where holes.label[i] >= 0 {
            let c = Int(holes.label[i])
            if !holes.touchesBorder[c] && holes.size[c] <= maxHole { sky.v[i] = 1 }
        }

        // 3b. take out the subject (a person or building standing against the sky)
        beforeSubject?(sky)
        if let subject = subjectPlane(base, key: key, w: w, h: h) {
            var overlap: Float = 0
            for i in 0..<n { overlap += subject.v[i] * core.v[i] }
            // ignore a "subject" that is mostly the sky itself
            if overlap < 0.5 * Float(coreCount) {
                for i in 0..<n { sky.v[i] *= 1 - aiSmooth(0.3, 0.7, subject.v[i]) }
            }
        }

        // 3c. edges follow the photo
        let r = max(2, Int((3 * scale).rounded()))
        var out = sky.guided(by: L, r: r, eps: 0.0015)
        out = MaskPlane.zip(out, sky) { g, s in max(0, min(1, g * 0.85 + s * 0.15)) }
        return out.map { aiSmooth(0.08, 0.92, $0) }
    }

    struct SkyScores { var sky: Float = 1, night: Float = 0, outdoor: Float = 1, indoor: Float = 0, blue: Float = 0, window: Float = 0, furniture: Float = 0 }

    /// Vision's classifier: how sure it is of a sky (and a night sky), and of being outdoors or in a room.
    static func skyClassification(_ cg: CGImage) -> SkyScores {
        let req = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? VisionTurn.perform([req], on: handler)) != nil, let obs = req.results else { return SkyScores() }   // unknown: don't veto
        var s = SkyScores(sky: 0, night: 0, outdoor: 0, indoor: 0)
        let skyLabels: Set<String> = ["sky", "blue_sky", "cloudy", "night_sky", "sunset_sunrise", "storm", "thunderstorm", "aurora", "rainbow", "haze"]
        let indoorLabels: Set<String> = ["interior_room", "kitchen", "bathroom", "bedroom", "living_room", "dining_room", "office",
                                         "hallway", "classroom", "restaurant", "studio", "ceiling", "kitchen_countertop", "bathroom_room"]
        for o in obs {
            if skyLabels.contains(o.identifier) { s.sky = max(s.sky, o.confidence) }
            if o.identifier == "night_sky" || o.identifier == "aurora" { s.night = max(s.night, o.confidence) }
            switch o.identifier {
            case "outdoor": s.outdoor = o.confidence
            case "blue_sky": s.blue = o.confidence
            case "window": s.window = o.confidence
            case "furniture": s.furniture = o.confidence
            default: break
            }
            if indoorLabels.contains(o.identifier) { s.indoor = max(s.indoor, o.confidence) }
        }
        return s
    }

    /// Select Subject's mask at analysis size (shared with Select Subject's cache when there's a key).
    static func subjectPlane(_ base: CIImage, key: String, w: Int, h: Int) -> MaskPlane? {
        if !key.isEmpty {
            guard let m = SubjectMasker.mask(for: base, key: key) else { return nil }
            return MaskPlane.from(m, w: w, h: h)
        }
        guard let img = MaskRGB(base, w: w, h: h) else { return nil }
        let inst = foregroundInstances(img.cg, w: w, h: h)
        guard !inst.isEmpty else { return nil }
        return inst.dropFirst().reduce(inst[0]) { MaskPlane.zip($0, $1, max) }
    }

    @inline(__always) static func hueDegrees(_ r: Float, _ g: Float, _ b: Float, _ mx: Float, _ mn: Float) -> Float {
        let d = mx - mn
        guard d > 1e-5 else { return 0 }
        var h: Float
        if mx == r { h = (g - b) / d } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h *= 60
        return h < 0 ? h + 360 : h
    }
}
