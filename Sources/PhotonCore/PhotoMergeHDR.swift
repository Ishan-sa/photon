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
/// 5. Deghost (Low / Medium / High): where a photo disagrees with the reference (or, where the
///    reference is clipped or black, with its neighbour) by more than 0.7 / 0.45 / 0.3 EV, the
///    region (grown and cleaned) takes a single exposure: per connected region the best-exposed
///    photo, the reference when it's good enough. The masks are feathered.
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
            for i in sources.indices where i != ref {
                if cancelled() { throw PhotoMergeError.cancelled }
                let g = MergeFeatures.Gray(small[i], gain: Float(frames[i].gain))
                smallH[i] = align(g, onto: refGray, referenceFeatures: refFeatures) ?? .identity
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

        // weighted blend
        let ext = CGRect(origin: .zero, size: work)
        var acc = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: ext)
        let refBright = 1.0
        for (rank, i) in order.enumerated() {
            let darkest: Float = rank == 0 ? 1 : 0, brightest: Float = rank == order.count - 1 ? 1 : 0
            let exposureWeight = Float(refBright / frames[i].gain)
            acc = kernels.accumulate.apply(extent: ext, arguments: [acc, warped[i], Float(frames[i].gain), frames[i].clip,
                                                                     exposureWeight, darkest, brightest]) ?? acc
        }
        // where no photo counted (the reference clipped and the darker ones moved out of frame), the reference
        var out = kernels.normalize.apply(extent: ext, arguments: [acc, warped[ref]]) ?? acc

        // deghost
        var ghost: CIImage?
        PhotoMerge.timing("hdr: gains + blend graph", &t)
        if options.deghost != .none {
            defer { PhotoMerge.timing("hdr: deghost", &t) }
            if cancelled() { throw PhotoMergeError.cancelled }
            // worked out at half the analysis size (moving things are big; it's 4× quicker)
            let half = warpedSmall.map { $0.halved() }
            let mw = half[ref].w, mh = half[ref].h
            let masks = deghostMasks(half, frames, order: order, ref: ref, amount: options.deghost)
            if !masks.isEmpty {
                var union = [Float](repeating: 0, count: mw * mh)
                for (i, m) in masks {
                    let mi = maskImage(m, w: mw, h: mh, to: work)
                    let frame = warped[i].applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: frames[i].gain, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: frames[i].gain, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: frames[i].gain, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                    out = kernels.mix.apply(extent: ext, arguments: [out, frame, mi]) ?? out
                    for k in union.indices { union[k] = max(union[k], m[k]) }
                }
                ghost = maskImage(union, w: mw, h: mh, to: work)
            }
        }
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
            var r: [Float] = []
            let n = px[d].w * px[d].h
            var i = 0
            while i < n {
                defer { i += 2 }
                guard px[d].px[i * 4 + 3] > 0.5, px[b].px[i * 4 + 3] > 0.5 else { continue }
                let vd = px[d].peak(i) / frames[d].clip, vb = px[b].peak(i) / frames[b].clip
                guard vd > 0.01, vb < 0.8, vb > 0.02 else { continue }
                let ld = px[d].lum(i), lb = px[b].lum(i)
                if ld > 1e-5 { r.append(lb / ld) }
            }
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

    /// Per photo, where it alone should be used (0…1, analysis size).
    static func deghostMasks(_ px: [MergePixels], _ frames: [Frame], order: [Int], ref: Int,
                             amount: HDRMergeOptions.Deghost) -> [(Int, [Float])] {
        let w = px[ref].w, h = px[ref].h, n = w * h
        let threshold: Float = amount == .low ? 0.7 : amount == .medium ? 0.45 : 0.3
        // per photo: its level against its clipping, covered or not, blurred normalised luminance
        let unitR = max(1, Int((Float(max(w, h)) / 1024 * 2).rounded()))
        var level = [[Float]](), covered = [[Bool]]()
        for i in frames.indices {
            var v = [Float](repeating: 0, count: n), c = [Bool](repeating: false, count: n)
            let clip = frames[i].clip
            px[i].px.withUnsafeBufferPointer { pb in
                let p = pb.baseAddress!
                for k in 0..<n {
                    let q = p + k * 4
                    v[k] = max(q[0], q[1], q[2]) / clip
                    c[k] = q[3] > 0.99
                }
            }
            level.append(v); covered.append(c)
        }
        func goodPixel(_ i: Int, _ k: Int) -> Bool { covered[i][k] && level[i][k] > 0.04 && level[i][k] < 0.9 }
        // compared on blurred luminance: fine detail a resampled, sub-pixel-aligned frame renders
        // a little differently doesn't count as movement; a pixel counts for a photo only when its
        // whole neighbourhood is well exposed there (so clipped or black neighbours don't mix in)
        let goodMask = frames.indices.map { i in
            CAMask.erode((0..<n).map { goodPixel(i, $0) }, width: w, height: h, radius: Float(unitR * 2 + 1))
        }
        // usable as the comparison for clipping: above the noise floor
        let usableMask = frames.indices.map { i in
            CAMask.erode((0..<n).map { covered[i][$0] && level[i][$0] > 0.004 && level[i][$0] < 0.9 }, width: w, height: h, radius: Float(unitR * 2 + 1))
        }
        let blurred = frames.indices.map { i in
            CAMask.blur((0..<n).map { px[i].lum($0) * Float(frames[i].gain) }, width: w, height: h, radius: unitR, passes: 2)
        }
        let logs = blurred.map { b in b.map { log2(max($0, 1e-6)) } }
        let refRank = order.firstIndex(of: ref)!
        // the order of preference for the comparison picture: the reference, then outwards from it
        let byDistance = order.indices.sorted { abs($0 - refRank) < abs($1 - refRank) }.map { order[$0] }
        var ghost = [Bool](repeating: false, count: n)
        let gains = frames.map { Float($0.gain) }, clips = frames.map(\.clip)
        for k in 0..<n {
            var local = -1
            for j in byDistance where goodMask[j][k] { local = j; break }
            if local < 0 { for j in byDistance where usableMask[j][k] { local = j; break } }
            guard local >= 0 else { continue }
            let base = logs[local][k], localGood = goodMask[local][k]
            for i in frames.indices where i != local {
                if goodMask[i][k] && localGood {
                    if abs(logs[i][k] - base) > threshold { ghost[k] = true; break }
                } else if covered[i][k] {
                    // clipped where the comparison says it shouldn't be (or black where it should be bright)
                    let v = level[i][k]
                    // what this photo would read here, from the comparison photo's brightest channel
                    let expected = level[local][k] * clips[local] * gains[local] / gains[i] / clips[i]
                    if (v >= 0.97 && expected < 0.5 * exp2(-threshold)) || (v < 0.004 && expected > 0.05 * exp2(threshold)) {
                        ghost[k] = true; break
                    }
                }
            }
        }
        // grow over the moving thing's edges, then drop specks (regions with few disagreeing pixels)
        let unit = Float(max(w, h)) / 1024
        // a majority of the 3 × 3 neighbourhood must disagree (noise and JPEG steps don't)
        let votes = CAMask.blur(ghost.map { $0 ? Float(1) : 0 }, width: w, height: h, radius: 1, passes: 1)
        ghost = votes.map { $0 > 0.55 }
        let seeds = ghost
        if let path = ProcessInfo.processInfo.environment["PHOTON_MERGE_GHOSTS"] {     // debugging: where photos disagree
            let img = MergePixels(w: w, h: h, px: ghost.flatMap { $0 ? [Float(1), 0, 0, 1] : [Float(0), 0, 0, 1] }).ciImage()
            if let cg = PhotoMerge.context.createCGImage(img, from: img.extent),
               let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d)
            }
        }
        // close the gaps inside a moving thing (where no photo could be compared), then grow over its edges
        let grow = (amount == .high ? 14 : amount == .medium ? 11 : 8) * unit
        ghost = CAMask.dilate(ghost, width: w, height: h, radius: grow + 8 * unit)
        ghost = CAMask.erode(ghost, width: w, height: h, radius: 8 * unit)
        guard ghost.contains(true) else { return [] }
        // connected regions → one photo each
        var label = [Int](repeating: -1, count: n)
        var regions: [[Int]] = []
        for s in 0..<n where ghost[s] && label[s] < 0 {
            var stack = [s], members: [Int] = []
            label[s] = regions.count
            while let p = stack.popLast() {
                members.append(p)
                let x = p % w, y = p / w
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let X = x + dx, Y = y + dy
                    guard X >= 0, Y >= 0, X < w, Y < h else { continue }
                    let q = Y * w + X
                    if ghost[q] && label[q] < 0 { label[q] = regions.count; stack.append(q) }
                }
            }
            regions.append(members)
        }
        let minSeeds = max(24, Int(Float(n) * 0.0001))
        let keep = regions.map { m in m.reduce(0) { $0 + (seeds[$1] ? 1 : 0) } >= minSeeds }
        var chosen = [Int](repeating: ref, count: regions.count)
        for (r, members) in regions.enumerated() where keep[r] {
            var scores = [Double](repeating: 0, count: frames.count)
            var refLevel = 0.0
            for k in members {
                for i in frames.indices where covered[i][k] && level[i][k] > 0.004 && level[i][k] < 0.9 { scores[i] += 1 }
                refLevel += Double(level[ref][k])
            }
            refLevel /= Double(max(1, members.count))
            let top = scores.max() ?? 0
            if scores[ref] >= 0.8 * top { continue }
            // the reference can't be used: the nearest exposure that can, towards the light the
            // reference lacks (brighter where it's dark, darker where it's clipped)
            let refRank = order.firstIndex(of: ref)!
            let towards = refLevel < 0.5 ? 1 : -1
            let ranks = order.indices.sorted {
                let a = ($0 - refRank) * towards, b = ($1 - refRank) * towards
                let ka = a > 0 ? a : 100 - a, kb = b > 0 ? b : 100 - b
                return ka < kb
            }
            chosen[r] = ranks.map { order[$0] }.first { scores[$0] >= 0.6 * top } ?? ref
        }
        var out: [(Int, [Float])] = []
        let feather = max(2, Int((3 * unit).rounded()))
        for i in frames.indices {
            var m = [Float](repeating: 0, count: n)
            var any = false
            for (r, members) in regions.enumerated() where keep[r] && chosen[r] == i { for k in members { m[k] = 1 }; any = true }
            guard any else { continue }
            out.append((i, CAMask.blur(m, width: w, height: h, radius: feather)))
        }
        return out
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
        let accumulate: CIColorKernel, normalize: CIColorKernel, mix: CIColorKernel, overlay: CIColorKernel, warp: CIKernel
    }

    static let kernels: Kernels = {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // acc.rgb = Σ w·gain·x, acc.a = Σ w
        [[stitchable]] float4 hdrAccumulate(coreimage::sample_t acc, coreimage::sample_t x, float gain, float clip,
                                            float exposureWeight, float darkest, float brightest) {
            if (x.a < 0.5) { return acc; }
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
        [[stitchable]] float4 hdrMix(coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t m) {
            float k = clamp(m.r, 0.0, 1.0) * step(0.5, b.a);
            return float4(mix(a.rgb, b.rgb, k), 1.0);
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
                       mix: k("hdrMix") as! CIColorKernel, overlay: k("hdrOverlay") as! CIColorKernel, warp: k("mergeWarp"))
    }()
}
