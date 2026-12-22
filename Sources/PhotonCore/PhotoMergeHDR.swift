import CoreImage
import Foundation
import ImageIO
import Vision

/// Photo ▸ Photo Merge ▸ HDR: merges a bracket into one scene-referred picture.
///
/// 1. Each photo as linear light (`MergeSource`). The reference is the middle exposure; the merge
///    keeps its brightness (BaselineExposure in the DNG brings it back).
/// 2. Exposure normalisation: the gain that takes each photo to the reference, from EXIF (shutter
///    × ISO ÷ f-number²), checked against the pixels (median ratio of well-exposed pixels between
///    neighbouring exposures, after alignment); the pixels win when EXIF is missing, the photos are
///    JPEGs (camera processing), or the two disagree by more than ⅓ EV.
/// 3. Auto Align: a homography per photo onto the reference, from Vision's homographic
///    registration on exposure-matched grey pictures, checked against (and replaced by, when
///    better) Harris/BRIEF matches with RANSAC.
/// 4. Weighting: each photo's pixel counts by a hat on its own level (nothing near the noise floor
///    or near clipping) times its exposure (more light, less noise); the darkest photo always
///    counts a little in highlights and the brightest in deep shadows, so nothing is left empty.
/// 5. Deghost (Low / Medium / High): a photo is left out of the blend where it's more than 0.7 /
///    0.45 / 0.3 EV off what the reference says it should show (`HDRDeghost`).
public enum HDRMerge {
    public struct Frame: @unchecked Sendable {
        public let source: MergeSource
        /// Gain taking this photo to the reference's brightness.
        public var gain: Double
        /// Frame pixels (top-left origin, working scale) → reference pixels.
        public var homography: Matrix3 = .identity
        /// The photo's clipping level (its own linear units).
        public var clip: Float = 1
    }

    public struct Result: @unchecked Sendable {
        /// Linear light at the reference exposure, origin 0,0, working size.
        public var image: CIImage
        /// Where deghosting replaced the blend (0…1), working size; nil without deghosting.
        public var ghostMask: CIImage?
        public var frames: [Frame]
        public var referenceIndex: Int
        /// Brightest ÷ darkest exposure, in EV.
        public var evRange: Double
        /// Mean misalignment left after Auto Align (pixels at the analysis size, on well-exposed detail).
        public var alignmentError: Double
        public var analysisScale: Double
        /// The part of the reference every photo covers (top-left pixels of the working size): with
        /// Auto Align the merge is cropped to it, as Lightroom crops the uneven edges.
        public var coveredArea: CGRect
        /// The working size before that crop.
        public var alignedSize: CGSize
    }

    /// Long edge of the pictures used for gains, alignment and deghosting.
    static let analysisEdge: CGFloat = 1024

    public static func merge(_ sources: [MergeSource], options: HDRMergeOptions, maxDimension: CGFloat?,
                             whiteBalance: (kelvin: Double, tint: Double)? = nil, cancelled: () -> Bool = { false }) throws -> Result {
        guard sources.count >= 2 else { throw PhotoMergeError.needTwo }
        let size = sources[0].size
        for s in sources where abs(s.size.width - size.width) > 2 || abs(s.size.height - size.height) > 2 {
            throw PhotoMergeError.cantAlign("the photos aren't the same size (\(s.url.lastPathComponent)).")
        }
        var t = Date()
        var images = sources.map { $0.linear(maxDimension: maxDimension) }
        let work = images[0].extent.size
        let aScale = min(1, analysisEdge / max(work.width, work.height))
        var small = images.map { MergePixels(downscaled($0, aScale)) }
        PhotoMerge.timing("hdr: load + analysis pictures", &t)
        if cancelled() { throw PhotoMergeError.cancelled }

        // order and rough gains
        let means = small.map { median(lums($0)) }
        let evs = sources.map(\.exposureEV)
        let order: [Int] = evs.allSatisfy { $0 != nil }
            ? sources.indices.sorted { evs[$0]! < evs[$1]! }
            : sources.indices.sorted { means[$0] < means[$1] }
        let ref = order[order.count / 2]
        // one white balance for the whole bracket (the reference's): Auto White Balance changes it from
        // shot to shot, and mixing them tinted the shadows and highlights differently
        let wb = whiteBalance ?? sources[ref].asShot
        for i in sources.indices where sources[i].differs(from: wb) {
            images[i] = sources[i].linear(maxDimension: maxDimension, whiteBalance: wb)
            small[i] = MergePixels(downscaled(images[i], aScale))
        }
        var frames = sources.indices.map { i -> Frame in
            var g = 1.0
            if let e = evs[i], let r = evs[ref] { g = exp2(r - e) } else if means[i] > 0 { g = Double(means[ref] / means[i]) }
            return Frame(source: sources[i], gain: g)
        }
        // a RAW clips where its brightest channel piles up; a JPEG at white
        for i in frames.indices { frames[i].clip = sources[i].isRAW ? small[i].peakQuantile(0.9995) : 1 }

        // Auto Align on exposure-matched grey pictures
        var smallH = [Matrix3](repeating: .identity, count: sources.count)
        if options.autoAlign {
            let refGray = MergeFeatures.Gray(small[ref], gain: 1)
            let refFeatures = MergeFeatures.features(refGray, maxPoints: 1500)
            let refRank = order.firstIndex(of: ref)!
            for rank in order.indices.sorted(by: { abs($0 - refRank) < abs($1 - refRank) }) where rank != refRank {
                if cancelled() { throw PhotoMergeError.cancelled }
                let i = order[rank], near = order[rank < refRank ? rank + 1 : rank - 1]
                let g = MergeFeatures.Gray(small[i], gain: Float(frames[i].gain))
                smallH[i] = align(g, onto: refGray, referenceFeatures: refFeatures) ?? .identity
                guard near != ref else { continue }
                // two steps away, the reference shares little with it that isn't burnt out or black in
                // one of them: also through the photo between, and whichever fits that one better
                let a = MergeFeatures.Gray(small[i], gain: Float(frames[i].gain / frames[near].gain)), b = MergeFeatures.Gray(small[near], gain: 1)
                let step = align(a, onto: b) ?? .identity, direct = smallH[near].inverse() * smallH[i]
                if grayDifference(a, b, step) < grayDifference(a, b, direct) { smallH[i] = smallH[near] * step }
            }
        }
        // warped analysis pictures, then gains from the pixels
        let warpedSmall = small.indices.map { i in smallH[i].isApproximatelyIdentity() ? small[i] : MergePixels(warp(small[i].ciImage(), smallH[i], size: CGSize(width: small[ref].w, height: small[ref].h))) }
        PhotoMerge.timing("hdr: align", &t)
        refineGains(&frames, warpedSmall, order: order, ref: ref)
        let alignErr = alignmentError(warpedSmall, frames, ref: ref)

        // full-size warps
        let S = Matrix3.scale(Double(1 / aScale), Double(1 / aScale)), Si = Matrix3.scale(Double(aScale), Double(aScale))
        var warped: [CIImage] = []
        for i in frames.indices {
            frames[i].homography = smallH[i].isApproximatelyIdentity() ? .identity : S * smallH[i] * Si
            warped.append(frames[i].homography.isApproximatelyIdentity() ? images[i] : warp(images[i], frames[i].homography, size: work))
        }
        if cancelled() { throw PhotoMergeError.cancelled }

        // deghost: where each photo shows something else than the reference, and is left out
        let ext = CGRect(origin: .zero, size: work)
        var without: [Int: CIImage] = [:]
        var ghost: CIImage?
        if options.deghost != .none {
            let w = warpedSmall[ref].w, h = warpedSmall[ref].h
            var burnt: [Int: [Float]] = [:]
            for i in HDRDeghost.bases(order: order, ref: ref) {
                guard let b = kernels.burnt.apply(extent: images[i].extent, arguments: [images[i], frames[i].clip * 0.9]) else { continue }
                var p = downscaled(b, aScale)
                if !smallH[i].isApproximatelyIdentity() { p = warp(p, smallH[i], size: CGSize(width: w, height: h)) }
                let m = MergePixels(p)
                if m.w == w, m.h == h { burnt[i] = (0..<(w * h)).map { m.px[$0 * 4] } }
            }
            let masks = HDRDeghost.masks(warpedSmall, burnt: burnt, frames, order: order, ref: ref, amount: options.deghost)
            if cancelled() { throw PhotoMergeError.cancelled }
            without = masks.mapValues { maskImage($0, w: w, h: h, to: work) }
            if !masks.isEmpty { ghost = maskImage(masks.values.reduce([Float](repeating: 0, count: w * h)) { zip($0, $1).map(max) }, w: w, h: h, to: work) }
            PhotoMerge.timing("hdr: deghost", &t)
        }

        // weighted blend
        var acc = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: ext)
        let refBright = 1.0
        for (rank, i) in order.enumerated() {
            let darkest: Float = rank == 0 ? 1 : 0, brightest: Float = rank == order.count - 1 ? 1 : 0
            let exposureWeight = Float(refBright / frames[i].gain)
            var photo = warped[i]
            if let m = without[i] { photo = kernels.without.apply(extent: ext, arguments: [photo, m]) ?? photo }
            acc = kernels.accumulate.apply(extent: ext, arguments: [acc, photo, Float(frames[i].gain), frames[i].clip,
                                                                     exposureWeight, darkest, brightest]) ?? acc
        }
        // where no photo counted (the reference clipped and the darker ones moved out of frame), the reference
        let out = kernels.normalize.apply(extent: ext, arguments: [acc, warped[ref]]) ?? acc
        PhotoMerge.timing("hdr: gains + blend graph", &t)
        let evRange: Double = {
            let gs = frames.map { log2($0.gain) }
            return (gs.max() ?? 0) - (gs.min() ?? 0)
        }()
        // Auto Align moved photos off the edges: keep only what every photo covers (Lightroom
        // "will automatically align the images and crop any uneven edges")
        let keep = coveredArea(frames.map(\.homography), sizes: images.map(\.extent.size), canvas: work)
        var image = out.cropped(to: ext)
        if keep != ext {
            let ci = CGRect(x: keep.minX, y: work.height - keep.maxY, width: keep.width, height: keep.height)
            let t = CGAffineTransform(translationX: -ci.minX, y: -ci.minY)
            image = image.cropped(to: ci).transformed(by: t)
            ghost = ghost?.cropped(to: ci).transformed(by: t)
        }
        return Result(image: image, ghostMask: ghost, frames: frames, referenceIndex: ref, evRange: evRange,
                      alignmentError: alignErr, analysisScale: Double(aScale), coveredArea: keep, alignedSize: work)
    }

    /// The largest rectangle of the canvas (top-left pixels, whole pixels) whose every pixel centre
    /// lies inside every photo once warped by its homography (photo pixels → canvas pixels).
    /// The whole canvas when nothing moved.
    static func coveredArea(_ homographies: [Matrix3], sizes: [CGSize], canvas: CGSize) -> CGRect {
        let full = CGRect(origin: .zero, size: canvas)
        let moved = homographies.indices.filter { !homographies[$0].isApproximatelyIdentity() }
        guard !moved.isEmpty else { return full }
        let inv = moved.map { (homographies[$0].inverse(), Double(sizes[$0].width), Double(sizes[$0].height)) }
        let W = Int(canvas.width), H = Int(canvas.height)
        // a pixel centre is inside a photo when it maps into the photo's rectangle
        func inside(_ x: Double, _ y: Double) -> Bool {
            for (Hi, w, h) in inv {
                let p = Hi.apply(x, y)
                if p.w <= 0 || p.x < 0 || p.y < 0 || p.x > w || p.y > h { return false }
            }
            return true
        }
        // the covered region is convex: a rectangle is covered when its corner pixels are
        func covered(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Bool {
            guard x0 >= 0, y0 >= 0, x1 <= W, y1 <= H, x1 > x0, y1 > y0 else { return false }
            let l = Double(x0) + 0.5, r = Double(x1) - 0.5, t = Double(y0) + 0.5, b = Double(y1) - 0.5
            return inside(l, t) && inside(r, t) && inside(l, b) && inside(r, b)
        }
        // coarse: cells wholly inside, their largest rectangle; then each side pushed out pixel by pixel
        let step = max(1, Int((Double(max(W, H)) / 400).rounded(.up)))
        let gw = W / step, gh = H / step
        var cells = [Bool](repeating: false, count: gw * gh)
        for gy in 0..<gh { for gx in 0..<gw { cells[gy * gw + gx] = covered(gx * step, gy * step, gx * step + step, gy * step + step) } }
        guard let g = PanoMerge.largestRectangle(cells, w: gw, h: gh) else { return CGRect(x: W / 2, y: H / 2, width: 1, height: 1) }
        var x0 = Int(g.minX) * step, y0 = Int(g.minY) * step, x1 = Int(g.maxX) * step, y1 = Int(g.maxY) * step
        var grew = true
        while grew {
            grew = false
            if covered(x0 - 1, y0, x1, y1) { x0 -= 1; grew = true }
            if covered(x0, y0 - 1, x1, y1) { y0 -= 1; grew = true }
            if covered(x0, y0, x1 + 1, y1) { x1 += 1; grew = true }
            if covered(x0, y0, x1, y1 + 1) { y1 += 1; grew = true }
        }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    // MARK: Pieces

    static func downscaled(_ img: CIImage, _ k: CGFloat) -> CIImage {
        guard k < 1 else { return img }
        let r = CGRect(x: 0, y: 0, width: (img.extent.width * k).rounded(), height: (img.extent.height * k).rounded())
        return img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1]).cropped(to: r)
    }

    static func lums(_ p: MergePixels) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(p.w * p.h / 3)
        var i = 0
        while i < p.w * p.h { out.append(p.lum(i)); i += 3 }
        return out
    }

    static func median(_ v: [Float]) -> Float {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[s.count / 2]
    }

    /// Homography taking `moving`'s pixels onto `reference`'s (top-left origin), or nil.
    static func align(_ moving: MergeFeatures.Gray, onto reference: MergeFeatures.Gray,
                      referenceFeatures: MergeFeatures.Features? = nil) -> Matrix3? {
        var candidates: [Matrix3] = []
        if let v = visionHomography(moving, reference) { candidates.append(v) }
        let fa = MergeFeatures.features(moving, maxPoints: 1500), fb = referenceFeatures ?? MergeFeatures.features(reference, maxPoints: 1500)
        let m = MergeFeatures.match(fa, fb)
        if m.count >= 12,
           let r = MergeFeatures.ransacHomography(m.map { (Double(fa.points[$0.a].x), Double(fa.points[$0.a].y)) },
                                                   m.map { (Double(fb.points[$0.b].x), Double(fb.points[$0.b].y)) }, threshold: 2.5) {
            candidates.append(r.H)
        }
        guard !candidates.isEmpty else { return nil }
        // keep whichever leaves the smaller difference (and identity when nothing beats it)
        var best: Matrix3? = nil
        var bestErr = grayDifference(moving, reference, .identity)
        for H in candidates where plausible(H, w: Double(moving.w), h: Double(moving.h)) {
            let e = grayDifference(moving, reference, H)
            if e < bestErr * 0.98 { bestErr = e; best = H }
        }
        return best
    }

    /// A homography that moves no corner by more than a fifth of the picture.
    static func plausible(_ H: Matrix3, w: Double, h: Double) -> Bool {
        for (x, y) in [(0.0, 0.0), (w, 0), (0, h), (w, h)] {
            let p = H.apply(x, y)
            if p.w <= 0 || abs(p.x - x) > w / 5 || abs(p.y - y) > h / 5 { return false }
        }
        return true
    }

    /// Mean absolute grey difference after taking `moving` through H, over textured, unclipped pixels.
    static func grayDifference(_ moving: MergeFeatures.Gray, _ reference: MergeFeatures.Gray, _ H: Matrix3) -> Double {
        let Hi = H.inverse()
        var sum = 0.0, n = 0
        let step = 2
        for y in stride(from: 8, to: reference.h - 8, by: step) {
            for x in stride(from: 8, to: reference.w - 8, by: step) {
                let r = reference.v[y * reference.w + x]
                guard r > 0.05, r < 0.95 else { continue }
                let gx = abs(reference.v[y * reference.w + x + 1] - reference.v[y * reference.w + x - 1])
                let gy = abs(reference.v[(y + 1) * reference.w + x] - reference.v[(y - 1) * reference.w + x])
                guard gx + gy > 0.02 else { continue }
                let p = Hi.apply(Double(x), Double(y))
                guard p.x >= 1, p.y >= 1, p.x < Double(moving.w - 2), p.y < Double(moving.h - 2) else { continue }
                let x0 = Int(p.x), y0 = Int(p.y)
                let fx = Float(p.x) - Float(x0), fy = Float(p.y) - Float(y0)
                let a = moving.v[y0 * moving.w + x0], b = moving.v[y0 * moving.w + x0 + 1]
                let c = moving.v[(y0 + 1) * moving.w + x0], d = moving.v[(y0 + 1) * moving.w + x0 + 1]
                let m = (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
                guard m > 0.03, m < 0.97 else { continue }
                sum += Double(abs(m - r)); n += 1
            }
        }
        return n > 50 ? sum / Double(n) : .infinity
    }

    /// Vision's homographic registration of `moving` onto `reference`, as a matrix in top-left pixels.
    static func visionHomography(_ moving: MergeFeatures.Gray, _ reference: MergeFeatures.Gray) -> Matrix3? {
        guard let a = cgGray(moving), let b = cgGray(reference) else { return nil }
        let req = VNHomographicImageRegistrationRequest(targetedCGImage: a, options: [:])
        let handler = VNImageRequestHandler(cgImage: b, options: [:])
        guard (try? VisionTurn.perform([req], on: handler)) != nil,
              let obs = req.results?.first as? VNImageHomographicAlignmentObservation else { return nil }
        let t = obs.warpTransform    // column-major simd_float3x3, Core Image (bottom-left) pixel coordinates
        let M = Matrix3([Double(t.columns.0.x), Double(t.columns.1.x), Double(t.columns.2.x),
                         Double(t.columns.0.y), Double(t.columns.1.y), Double(t.columns.2.y),
                         Double(t.columns.0.z), Double(t.columns.1.z), Double(t.columns.2.z)])
        // M maps the targeted (moving) picture onto the reference in y-up pixels: flip both ends
        let F = Matrix3([1, 0, 0, 0, -1, Double(moving.h), 0, 0, 1])
        let H = F * M * F
        guard abs(H.m[8]) > 1e-12 else { return nil }
        return Matrix3(H.m.map { $0 / H.m[8] })
    }

    static func cgGray(_ g: MergeFeatures.Gray) -> CGImage? {
        var bytes = g.v.map { UInt8(min(max($0 * 255, 0), 255)) }
        let cs = CGColorSpaceCreateDeviceGray()
        return bytes.withUnsafeMutableBytes { b -> CGImage? in
            CGContext(data: b.baseAddress, width: g.w, height: g.h, bitsPerComponent: 8, bytesPerRow: g.w, space: cs,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
        }
    }

    /// Warps `img` by H (its top-left pixels → output top-left pixels) onto a canvas of `size`.
    public static func warp(_ img: CIImage, _ H: Matrix3, size: CGSize) -> CIImage {
        let W = Double(size.width), Hh = Double(size.height)
        let srcH = Double(img.extent.height)
        let Fout = Matrix3([1, 0, 0, 0, -1, Hh, 0, 0, 1]), Fsrc = Matrix3([1, 0, 0, 0, -1, srcH, 0, 0, 1])
        let inv = (Fsrc * H.inverse() * Fout).m              // output (y-up) → source (y-up)
        let ext = img.extent
        let out = kernels.warp.apply(extent: CGRect(x: 0, y: 0, width: W, height: Hh),
                                     roiCallback: { _, _ in ext.insetBy(dx: -2, dy: -2) },
                                     arguments: [img.clampedToExtent(), CIVector(x: inv[0], y: inv[1], z: inv[2]),
                                                 CIVector(x: inv[3], y: inv[4], z: inv[5]), CIVector(x: inv[6], y: inv[7], z: inv[8]),
                                                 CIVector(cgRect: ext)])
        return out?.cropped(to: CGRect(x: 0, y: 0, width: W, height: Hh)) ?? img
    }

    /// Gains from the pixels: neighbouring exposures compared where both are well exposed.
    static func refineGains(_ frames: inout [Frame], _ px: [MergePixels], order: [Int], ref: Int) {
        // ratio between consecutive exposures (brighter ÷ darker), in their own units
        var stepRatio: [Double?] = []
        for k in 1..<order.count {
            let d = order[k - 1], b = order[k]
            let n = px[d].w * px[d].h
            // only pixels the darker photo says aren't near clipping in the brighter one, whatever that
            // one shows: picking by the brighter one's own level keeps just the pixels that came out too
            // dark once most of it is burnt out, and a +4 EV photo measured as +2.7
            func ratios(_ expected: Float) -> [Float] {
                var r: [Float] = []
                for i in stride(from: 0, to: n, by: 2) where px[d].px[i * 4 + 3] > 0.5 && px[b].px[i * 4 + 3] > 0.5 {
                    let vd = px[d].peak(i) / frames[d].clip, would = vd * expected
                    guard would > 0.03, would < 0.5, vd > 0.004 else { continue }
                    let ld = px[d].lum(i)
                    if ld > 1e-5 { r.append(px[b].lum(i) / ld) }
                }
                return r
            }
            var guess = Float(frames[d].gain / frames[b].gain) * frames[d].clip / frames[b].clip
            if sources(d, b, frames).contains(nil) {                 // no EXIF: from the medians, then again from what that gives
                let first = ratios(guess)
                if first.count > 200 { guess = median(first) * frames[d].clip / frames[b].clip }
            }
            let r = ratios(guess)
            stepRatio.append(r.count > 200 ? Double(median(r)) : nil)
        }
        // pixel-based gains relative to the reference
        var est = [Double?](repeating: nil, count: frames.count)
        est[ref] = 1
        let refRank = order.firstIndex(of: ref)!
        var g = 1.0
        for k in stride(from: refRank - 1, through: 0, by: -1) {      // darker: gain = product of ratios
            guard let s = stepRatio[k] else { break }
            g *= s; est[order[k]] = g
        }
        g = 1
        for k in (refRank + 1)..<order.count {                          // brighter
            guard let s = stepRatio[k - 1] else { break }
            g /= s; est[order[k]] = g
        }
        for i in frames.indices where i != ref {
            guard let e = est[i], e > 0 else { continue }
            let exif = frames[i].source.exposureEV != nil && frames[ref].source.exposureEV != nil
            if !exif || !frames[i].source.isRAW || abs(log2(e) - log2(frames[i].gain)) > 1.0 / 3 { frames[i].gain = e }
        }
    }

    private static func sources(_ a: Int, _ b: Int, _ f: [Frame]) -> [Double?] { [f[a].source.exposureEV, f[b].source.exposureEV] }

    /// Mean |difference| (in EV) between each photo and the reference on well-exposed detail.
    static func alignmentError(_ px: [MergePixels], _ frames: [Frame], ref: Int) -> Double {
        var sum = 0.0, n = 0
        let r = px[ref]
        for i in px.indices where i != ref {
            var k = 0
            while k < r.w * r.h {
                defer { k += 3 }
                guard px[i].px[k * 4 + 3] > 0.99 else { continue }
                let a = px[i].lum(k) * Float(frames[i].gain), b = r.lum(k)
                let va = px[i].peak(k) / frames[i].clip, vb = r.peak(k) / frames[ref].clip
                guard va > 0.03, va < 0.8, vb > 0.03, vb < 0.8, a > 1e-5, b > 1e-5 else { continue }
                sum += Double(abs(log2(a / b))); n += 1
            }
        }
        return n > 0 ? sum / Double(n) : 0
    }

    /// A mask (top row first) as a CIImage stretched to `size`.
    static func maskImage(_ m: [Float], w: Int, h: Int, to size: CGSize) -> CIImage {
        var rgba = [Float](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) { rgba[i * 4] = m[i]; rgba[i * 4 + 1] = m[i]; rgba[i * 4 + 2] = m[i]; rgba[i * 4 + 3] = 1 }
        let img = MergePixels(w: w, h: h, px: rgba).ciImage()
        let s = img.transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(w), y: size.height / CGFloat(h)))
        return s.cropped(to: CGRect(origin: .zero, size: size))
    }

    /// `img` with the ghost mask drawn over it in red (Show Deghost Overlay).
    public static func overlay(_ img: CIImage, mask: CIImage) -> CIImage {
        kernels.overlay.apply(extent: img.extent, arguments: [img, mask]) ?? img
    }

    // MARK: Kernels

    struct Kernels {
        let accumulate: CIColorKernel, normalize: CIColorKernel, without: CIColorKernel, burnt: CIColorKernel, overlay: CIColorKernel, warp: CIKernel
    }

    static let kernels: Kernels = {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // acc.rgb = Σ w·gain·x, acc.a = Σ w
        [[stitchable]] float4 hdrAccumulate(coreimage::sample_t acc, coreimage::sample_t x, float gain, float clip,
                                            float exposureWeight, float darkest, float brightest) {
            if (x.a <= 0.0) { return acc; }
            float v = max(x.r, max(x.g, x.b)) / clip;
            float w = smoothstep(0.002, 0.03, v) * (1.0 - smoothstep(0.75, 0.97, v)) * exposureWeight;
            if (darkest > 0.5) { w = max(w, v > 0.3 ? 1e-3 : 1e-7); }
            if (brightest > 0.5 && v < 0.3) { w = max(w, 1e-4 * exposureWeight); }
            w *= x.a;
            return float4(acc.rgb + w * gain * x.rgb, acc.a + w);
        }
        [[stitchable]] float4 hdrNormalize(coreimage::sample_t acc, coreimage::sample_t ref) {
            return float4(acc.a > 1e-9 ? acc.rgb / acc.a : ref.rgb, 1.0);
        }
        // a photo's say, in its alpha, taken back where the mask is set
        [[stitchable]] float4 hdrWithout(coreimage::sample_t x, coreimage::sample_t m) {
            return float4(x.rgb, x.a < 0.5 ? 0.0 : 1.0 - clamp(m.r, 0.0, 1.0));
        }
        [[stitchable]] float4 hdrBurnt(coreimage::sample_t x, float level) {
            float b = max(x.r, max(x.g, x.b)) >= level ? 1.0 : 0.0;
            return float4(b, b, b, 1.0);
        }
        [[stitchable]] float4 hdrOverlay(coreimage::sample_t a, coreimage::sample_t m) {
            float k = clamp(m.r, 0.0, 1.0) * 0.55;
            return float4(mix(a.rgb, float3(1.0, 0.05, 0.05) * max(0.4, dot(a.rgb, float3(0.3, 0.6, 0.1))), k), a.a);
        }
        // projective warp, bilinear; outside the source → transparent
        [[stitchable]] float4 mergeWarp(coreimage::sampler src, float3 r0, float3 r1, float3 r2, float4 bounds,
                                        coreimage::destination dest) {
            float3 q = float3(dest.coord(), 1.0);
            float w = dot(r2, q);
            if (w <= 0.0) { return float4(0.0); }
            float2 s = float2(dot(r0, q), dot(r1, q)) / w;
            if (s.x < bounds.x || s.y < bounds.y || s.x > bounds.x + bounds.z || s.y > bounds.y + bounds.w) { return float4(0.0); }
            float4 c = src.sample(src.transform(s));
            return float4(c.rgb, 1.0);
        }
        """
        let ks = try! CIKernel.kernels(withMetalString: src)
        func k(_ n: String) -> CIKernel { ks.first { $0.name == n }! }
        return Kernels(accumulate: k("hdrAccumulate") as! CIColorKernel, normalize: k("hdrNormalize") as! CIColorKernel,
                       without: k("hdrWithout") as! CIColorKernel, burnt: k("hdrBurnt") as! CIColorKernel, overlay: k("hdrOverlay") as! CIColorKernel, warp: k("mergeWarp"))
    }()
}
