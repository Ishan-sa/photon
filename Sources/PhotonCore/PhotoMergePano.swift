import CoreImage
import Foundation

/// Photo ▸ Photo Merge ▸ Panorama: stitches overlapping photos taken by turning the camera.
///
/// 1. Geometry (`PanoSolver`): Harris/BRIEF matches, RANSAC, focal length, bundle-adjusted
///    rotations, straightened.
/// 2. Projection: Spherical, Cylindrical or Perspective (Auto Select Projection: Perspective while
///    the view stays within about 110° × 75° and nothing is near 90° off-centre, Cylindrical for wider
///    single-row panoramas, Spherical for multi-row or very wide ones). The output's scale keeps the
///    photos' own resolution at the centre.
/// 3. Exposure compensation: one gain per photo from the mean light where photos overlap (Brown
///    & Lowe's least squares, pulled towards 1).
/// 4. Seams: each canvas pixel starts with the photo it lies deepest inside; between neighbouring
///    photos the seam is then re-routed by dynamic programming along the path of least difference
///    through their overlap (round moving things and detail rather than through them).
/// 5. Multi-band blending in three bands: fine detail switches sharply at the seam, mid frequencies
///    over a short distance, broad light and colour over a long one (no visible seam, no ghosting).
/// 6. Boundary Warp (0–100) stretches the panorama's ragged edges towards the rectangle, column by
///    column and row by row with smooth profiles; Fill Edges fills what's left with Content-Aware
///    Fill; Auto Crop finds the largest rectangle of picture (applied as a crop on the result).
public enum PanoMerge {
    public struct Frame: @unchecked Sendable {
        public var image: CIImage
        public var exif: LinearDNG.Exif
        public init(image: CIImage, exif: LinearDNG.Exif) { self.image = image; self.exif = exif }
    }

    public struct Result: @unchecked Sendable {
        /// Linear light; alpha = covered by a photo (after Boundary Warp / Fill Edges).
        public var image: CIImage
        public var projection: PanoMergeOptions.Projection
        /// Auto Crop's rectangle (fractions of the result, y from the top), nil without Auto Crop.
        public var crop: CropRect?
        public var report: [String: String]
    }

    static let analysisEdge: CGFloat = 1000
    static let seamEdge = 1600

    public static func merge(_ frames: [Frame], options: PanoMergeOptions, maxPixels: Double = 160e6,
                             cancelled: () -> Bool = { false }) throws -> Result {
        guard frames.count >= 2 else { throw PhotoMergeError.needTwo }
        let n = frames.count
        var t = Date()
        // analysis pictures and features
        let work = frames.map { $0.image.extent.size }
        let aScales = work.map { min(1, analysisEdge / max($0.width, $0.height)) }
        let small = frames.indices.map { MergePixels(HDRMerge.downscaled(frames[$0].image, aScales[$0])) }
        let feats = small.map { p -> MergeFeatures.Features in
            let med = HDRMerge.median(HDRMerge.lums(p))
            return MergeFeatures.features(MergeFeatures.Gray(p, gain: med > 0 ? 0.18 / med : 1), maxPoints: 2500)
        }
        if cancelled() { throw PhotoMergeError.cancelled }
        let f35 = frames.compactMap { $0.exif.focalLength35mm }.first.map(Double.init)
        PhotoMerge.timing("analysis pictures + features", &t)
        let sol = try PanoSolver.solve(feats, sizes: small.map { ($0.w, $0.h) }, focal35: f35)
        PhotoMerge.timing("matching + bundle adjustment", &t)
        if cancelled() { throw PhotoMergeError.cancelled }

        // cameras at working scale
        let fWork = sol.focal / Double(aScales[0])
        let cams = (0..<n).map { i in Cam(R: sol.cameras[i].R, f: sol.focal / Double(aScales[i]),
                                         cx: Double(work[i].width) / 2, cy: Double(work[i].height) / 2,
                                         w: Double(work[i].width), h: Double(work[i].height)) }

        // projection and canvas
        let spans = angularSpans(cams)
        var projection = options.projection
        if options.autoSelectProjection {
            projection = spans.maxOffAxis > 75 || spans.yaw > 110 || spans.pitch > 75
                ? (spans.pitch > 70 || spans.yaw > 200 ? .spherical : .cylindrical) : .perspective
        }
        if projection == .perspective && spans.maxOffAxis > 80 { projection = .cylindrical }
        let bounds = canvasBounds(cams, projection)
        var scale = fWork
        let area = Double(bounds.width * bounds.height) * scale * scale
        if area > maxPixels { scale *= (maxPixels / area).squareRoot() }
        let canvas = CGSize(width: (Double(bounds.width) * scale).rounded(), height: (Double(bounds.height) * scale).rounded())
        guard canvas.width >= 2, canvas.height >= 2 else { throw PhotoMergeError.cantStitch("The photos don't make a panorama.") }
        let geo = Geometry(projection: projection, u0: Double(bounds.minX), v0: Double(bounds.minY), scale: scale, size: canvas)

        // low-resolution canvas for exposure, seams and masks
        let lowK = min(1, Double(seamEdge) / Double(max(canvas.width, canvas.height)))
        let lowGeo = geo.scaled(lowK)
        let lw = Int(lowGeo.size.width), lh = Int(lowGeo.size.height)
        var lowFrames: [MergePixels] = []
        for i in 0..<n {
            let src = HDRMerge.downscaled(frames[i].image, aScales[i])
            let c = cams[i].scaled(Double(aScales[i]))
            lowFrames.append(MergePixels(warpFrame(src, c, lowGeo)))
        }
        if cancelled() { throw PhotoMergeError.cancelled }
        let planes = lowFrames.map(plane)
        let gains = exposureGains(planes)
        let overlapDiff = overlapDifference(planes, gains: gains)
        var labels = initialLabels(planes, w: lw, h: lh)
        PhotoMerge.timing("low-res canvas + gains + labels", &t)
        let seamCount = refineSeams(&labels, planes, gains: gains, w: lw, h: lh)
        PhotoMerge.timing("seams", &t)

        // blend at full size
        let ext = CGRect(origin: .zero, size: canvas)
        let long = Double(max(canvas.width, canvas.height))
        let r1 = max(2, 0.004 * long), r2 = max(8, 0.03 * long)
        var acc = [CIImage](repeating: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: ext), count: 3)
        var coverage = [Float](repeating: 0, count: lw * lh)
        // what the photos cover, pixel by pixel at full size (the low-res labels are too coarse for the edges)
        var covered = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: ext)
        for i in 0..<n {
            if cancelled() { throw PhotoMergeError.cancelled }
            let warped = warpFrame(frames[i].image, cams[i], geo)
            covered = kernels.cover.apply(extent: ext, arguments: [covered, warped]) ?? covered
            let g = CGFloat(gains[i])
            let W = warped.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: g, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            let B1 = normalizedBlur(W, radius: r1, ext: ext)
            let lowW = lowFrames[i].ciImage().applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: g, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            let B2 = upscale(normalizedBlur(lowW, radius: r2 * lowK, ext: lowW.extent), to: canvas)
            var label = [Float](repeating: 0, count: lw * lh)
            for k in 0..<(lw * lh) where labels[k] == i { label[k] = 1; coverage[k] = 1 }
            let masks = [0.8, max(0.8, r1 * lowK * 0.8), max(1.6, r2 * lowK * 0.8)].map { sigma in
                maskImage(MergeFeatures.blur(MergeFeatures.Gray(w: lw, h: lh, v: label), sigma: Float(sigma)).v, w: lw, h: lh, to: canvas)
            }
            acc[0] = kernels.band.apply(extent: ext, arguments: [acc[0], W, B1, masks[0], W, Float(0)]) ?? acc[0]
            acc[1] = kernels.band.apply(extent: ext, arguments: [acc[1], B1, B2, masks[1], W, Float(0)]) ?? acc[1]
            acc[2] = kernels.band.apply(extent: ext, arguments: [acc[2], B2, B2, masks[2], W, Float(1)]) ?? acc[2]
        }
        // alpha: covered by a photo (Lightroom leaves the rest transparent)
        var out = kernels.combine.apply(extent: ext, arguments: [acc[0], acc[1], acc[2], covered]) ?? acc[2]

        // Boundary Warp
        var validLow = coverage.map { $0 > 0.5 }
        if options.boundaryWarp > 0 {
            let bw = boundaryWarpField(validLow, w: lw, h: lh, amount: options.boundaryWarp / 100)
            out = applyBoundaryWarp(out, field: bw, lowSize: (lw, lh), canvas: canvas)
            validLow = bw.valid
        }
        // Fill Edges
        if options.fillEdges, validLow.contains(false) {
            out = fillEdges(out, valid: validLow, lw: lw, lh: lh, canvas: canvas)
            validLow = [Bool](repeating: true, count: lw * lh)
        }
        // Auto Crop
        var crop: CropRect?
        if options.autoCrop, validLow.contains(false), var r = largestRectangle(validLow, w: lw, h: lh) {
            // a low-res pixel counts as covered by its centre: one in from each side, so no full-size
            // pixel at the crop's edge is outside the photos
            r = r.insetBy(dx: min(1, (r.width - 1) / 2), dy: min(1, (r.height - 1) / 2))
            crop = CropRect(x: Double(r.minX) / Double(lw), y: Double(r.minY) / Double(lh),
                            w: Double(r.width) / Double(lw), h: Double(r.height) / Double(lh))
        }
        let report: [String: String] = [
            "projection": projection.rawValue,
            "focal35": String(format: "%.1f", sol.focal / Double(max(small[0].w, small[0].h)) * 36),
            "fieldOfView": String(format: "%.0f°×%.0f°", spans.yaw, spans.pitch),
            "pairs": "\(sol.pairs)", "matches": "\(sol.matches)",
            "reprojectionErrorPx": String(format: "%.3f", sol.rmsError),
            "gainsEV": gains.map { String(format: "%+.2f", log2($0)) }.joined(separator: " "),
            "seams": "\(seamCount)",
            "overlapDifference": String(format: "%.4f", overlapDiff),
            "size": "\(Int(canvas.width))×\(Int(canvas.height))",
        ]
        return Result(image: out.cropped(to: ext), projection: projection, crop: crop, report: report)
    }

    // MARK: Cameras and projections

    struct Cam {
        var R: Matrix3, f: Double, cx: Double, cy: Double, w: Double, h: Double
        func scaled(_ k: Double) -> Cam { Cam(R: R, f: f * k, cx: cx * k, cy: cy * k, w: w * k, h: h * k) }
        /// World direction of a pixel (top-left origin).
        func ray(_ x: Double, _ y: Double) -> (Double, Double, Double) {
            let c = ((x - cx) / f, (y - cy) / f, 1.0)
            let m = R.m
            return (m[0] * c.0 + m[1] * c.1 + m[2] * c.2, m[3] * c.0 + m[4] * c.1 + m[5] * c.2, m[6] * c.0 + m[7] * c.1 + m[8] * c.2)
        }
        func boundary(_ steps: Int = 24) -> [(Double, Double)] {
            var p: [(Double, Double)] = []
            for k in 0...steps {
                let t = Double(k) / Double(steps)
                p += [(t * w, 0), (t * w, h), (0, t * h), (w, t * h)]
            }
            return p
        }
    }

    struct Geometry {
        var projection: PanoMergeOptions.Projection
        var u0: Double, v0: Double, scale: Double, size: CGSize
        func scaled(_ k: Double) -> Geometry {
            Geometry(projection: projection, u0: u0, v0: v0, scale: scale * k,
                     size: CGSize(width: max(1, (size.width * k).rounded()), height: max(1, (size.height * k).rounded())))
        }
        var mode: Float { projection == .perspective ? 0 : projection == .cylindrical ? 1 : 2 }
    }

    static func project(_ d: (Double, Double, Double), _ p: PanoMergeOptions.Projection) -> (Double, Double)? {
        switch p {
        case .perspective:
            guard d.2 > 1e-3 else { return nil }
            return (d.0 / d.2, d.1 / d.2)
        case .cylindrical:
            let r = (d.0 * d.0 + d.2 * d.2).squareRoot()
            guard r > 1e-6 else { return nil }
            return (atan2(d.0, d.2), d.1 / r)
        case .spherical:
            let r = (d.0 * d.0 + d.2 * d.2).squareRoot()
            return (atan2(d.0, d.2), atan2(d.1, r))
        }
    }

    static func angularSpans(_ cams: [Cam]) -> (yaw: Double, pitch: Double, maxOffAxis: Double) {
        var ymin = 1e9, ymax = -1e9, pmin = 1e9, pmax = -1e9, off = 0.0
        for c in cams {
            for (x, y) in c.boundary() {
                let d = c.ray(x, y)
                let r = (d.0 * d.0 + d.2 * d.2).squareRoot()
                let yaw = atan2(d.0, d.2) * 180 / .pi, pitch = atan2(d.1, r) * 180 / .pi
                ymin = min(ymin, yaw); ymax = max(ymax, yaw); pmin = min(pmin, pitch); pmax = max(pmax, pitch)
                let l = (d.0 * d.0 + d.1 * d.1 + d.2 * d.2).squareRoot()
                off = max(off, acos(min(1, max(-1, d.2 / l))) * 180 / .pi)
            }
        }
        return (ymax - ymin, pmax - pmin, off)
    }

    static func canvasBounds(_ cams: [Cam], _ p: PanoMergeOptions.Projection) -> CGRect {
        var umin = 1e9, umax = -1e9, vmin = 1e9, vmax = -1e9
        for c in cams {
            for (x, y) in c.boundary() {
                guard let uv = project(c.ray(x, y), p) else { continue }
                umin = min(umin, uv.0); umax = max(umax, uv.0); vmin = min(vmin, uv.1); vmax = max(vmax, uv.1)
            }
        }
        // a perspective canvas can run off to infinity: keep it to 4× the photos' extent
        if p == .perspective {
            let lim = 4.0
            umin = max(umin, -lim); umax = min(umax, lim); vmin = max(vmin, -lim); vmax = min(vmax, lim)
        }
        return CGRect(x: umin, y: vmin, width: max(umax - umin, 1e-3), height: max(vmax - vmin, 1e-3))
    }

    /// One photo on the canvas (alpha = inside the photo).
    static func warpFrame(_ img: CIImage, _ c: Cam, _ g: Geometry) -> CIImage {
        let Rt = PanoSolver.transpose(c.R).m
        let ext = img.extent
        let out = kernels.warp.apply(extent: CGRect(origin: .zero, size: g.size),
                                     roiCallback: { _, _ in ext.insetBy(dx: -2, dy: -2) },
                                     arguments: [img.clampedToExtent(),
                                                 CIVector(x: Rt[0], y: Rt[1], z: Rt[2]), CIVector(x: Rt[3], y: Rt[4], z: Rt[5]),
                                                 CIVector(x: Rt[6], y: Rt[7], z: Rt[8]),
                                                 CIVector(x: c.f, y: c.cx, z: c.cy, w: ext.height),
                                                 CIVector(x: CGFloat(g.mode), y: g.scale, z: g.u0, w: g.v0),
                                                 CIVector(x: ext.width, y: ext.height, z: g.size.height, w: 0)])
        return out?.cropped(to: CGRect(origin: .zero, size: g.size)) ?? CIImage.empty()
    }

    // MARK: Low-resolution planes

    /// A photo on the low-resolution canvas: luminance and coverage.
    struct Plane { var lum: [Float]; var valid: [Bool] }

    static func plane(_ p: MergePixels) -> Plane {
        let n = p.w * p.h
        var lum = [Float](repeating: 0, count: n), valid = [Bool](repeating: false, count: n)
        p.px.withUnsafeBufferPointer { pb in
            let s = pb.baseAddress!
            lum.withUnsafeMutableBufferPointer { lb in valid.withUnsafeMutableBufferPointer { vb in
                for i in 0..<n {
                    let q = s + i * 4
                    lb[i] = 0.2126 * q[0] + 0.7152 * q[1] + 0.0722 * q[2]
                    vb[i] = q[3] > 0.99
                }
            } }
        }
        return Plane(lum: lum, valid: valid)
    }

    // MARK: Exposure

    /// Brown & Lowe's gain compensation on the low-resolution canvas.
    static func exposureGains(_ f: [Plane]) -> [Double] {
        let n = f.count
        guard let count = f.first?.lum.count else { return [] }
        var N = [Double](repeating: 0, count: n * n), I = [Double](repeating: 0, count: n * n)
        for i in 0..<n {
            for j in 0..<n where j != i {
                var s = 0.0, c = 0.0
                f[i].lum.withUnsafeBufferPointer { li in f[i].valid.withUnsafeBufferPointer { vi in f[j].valid.withUnsafeBufferPointer { vj in
                    var k = 0
                    while k < count {
                        if vi[k] && vj[k] && li[k].isFinite { s += Double(li[k]); c += 1 }
                        k += 2
                    }
                } } }
                N[i * n + j] = c; I[i * n + j] = c > 0 ? s / c : 0
            }
        }
        let positive = I.filter { $0 > 0 }
        let meanI = positive.reduce(0, +) / Double(max(1, positive.count))
        guard meanI > 0 else { return [Double](repeating: 1, count: n) }
        let sn = 0.1 * meanI, sg = 0.1
        var A = [Double](repeating: 0, count: n * n), b = [Double](repeating: 0, count: n)
        for i in 0..<n {
            for j in 0..<n where j != i && N[i * n + j] > 0 {
                let nij = N[i * n + j] / 1000
                A[i * n + i] += nij * (I[i * n + j] * I[i * n + j] / (sn * sn) + 1 / (sg * sg))
                A[i * n + j] -= nij * I[i * n + j] * I[j * n + i] / (sn * sn)
                b[i] += nij / (sg * sg)
            }
            if A[i * n + i] == 0 { A[i * n + i] = 1; b[i] = 1 }
        }
        let g = MergeMath.solve(A, b, n: n) ?? [Double](repeating: 1, count: n)
        return g.map { $0.isFinite && $0 > 0.1 ? $0 : 1 }
    }

    /// How much overlapping photos still differ after alignment and gains: mean |difference| of
    /// perceptual luminance over the mean, where two photos overlap (0 = identical).
    static func overlapDifference(_ f: [Plane], gains: [Double]) -> Double {
        guard let count = f.first?.lum.count else { return 0 }
        let g = f.indices.map { i in f[i].lum.map { pow(max($0 * Float(gains[i]), 0), 1 / 2.2) } }
        var diff = 0.0, sum = 0.0
        for i in f.indices {
            for j in (i + 1)..<f.count {
                g[i].withUnsafeBufferPointer { a in g[j].withUnsafeBufferPointer { b in
                    f[i].valid.withUnsafeBufferPointer { vi in f[j].valid.withUnsafeBufferPointer { vj in
                        var k = 0
                        while k < count {
                            if vi[k] && vj[k] { diff += Double(abs(a[k] - b[k])); sum += Double(a[k] + b[k]) / 2 }
                            k += 2
                        }
                    } }
                } }
            }
        }
        return sum > 0 ? diff / sum : 0
    }

    // MARK: Seams

    /// Chamfer distance (3-4) to the nearest pixel that isn't `inside`, in pixels.
    static func insideDistance(_ inside: [Bool], w: Int, h: Int) -> [Float] {
        var d = [Float](repeating: 0, count: w * h)
        inside.withUnsafeBufferPointer { ib in
            d.withUnsafeMutableBufferPointer { db in
                let big: Float = 1e9
                for i in 0..<(w * h) { db[i] = ib[i] ? big : 0 }
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * w + x
                        var v = db[i]
                        if v == 0 { continue }
                        if x == 0 || y == 0 || x == w - 1 || y == h - 1 { db[i] = 1; continue }
                        v = min(v, db[i - 1] + 1, db[i - w] + 1, db[i - w - 1] + 1.4142, db[i - w + 1] + 1.4142)
                        db[i] = v
                    }
                }
                for y in stride(from: h - 1, through: 0, by: -1) {
                    for x in stride(from: w - 1, through: 0, by: -1) {
                        let i = y * w + x
                        var v = db[i]
                        if v <= 1 { continue }
                        v = min(v, db[i + 1] + 1, db[i + w] + 1, db[i + w + 1] + 1.4142, db[i + w - 1] + 1.4142)
                        db[i] = v
                    }
                }
            }
        }
        return d
    }

    /// Each pixel → the photo it lies deepest inside (−1 = none).
    static func initialLabels(_ f: [Plane], w: Int, h: Int) -> [Int] {
        var best = [Float](repeating: -1, count: w * h), label = [Int](repeating: -1, count: w * h)
        for (i, p) in f.enumerated() where p.valid.contains(true) {
            let d = insideDistance(p.valid, w: w, h: h)
            d.withUnsafeBufferPointer { db in best.withUnsafeMutableBufferPointer { bb in label.withUnsafeMutableBufferPointer { lb in
                for k in 0..<(w * h) where db[k] > 0 && db[k] > bb[k] { bb[k] = db[k]; lb[k] = i }
            } } }
        }
        return label
    }

    /// Re-routes the seam between every two neighbouring photos along the least-difference path
    /// through their overlap. Returns how many seams were routed.
    static func refineSeams(_ label: inout [Int], _ f: [Plane], gains: [Double], w: Int, h: Int) -> Int {
        let n = f.count, count = w * h
        var routed = 0
        // perceptual luminance per photo (−1 outside it)
        let L: [[Float]] = (0..<n).map { i in
            var out = [Float](repeating: -1, count: count)
            f[i].lum.withUnsafeBufferPointer { lb in f[i].valid.withUnsafeBufferPointer { vb in out.withUnsafeMutableBufferPointer { ob in
                let g = Float(gains[i])
                for k in 0..<count where vb[k] { ob[k] = pow(max(lb[k] * g, 0), 1 / 2.2) }
            } } }
            return out
        }
        let centres = (0..<n).map { i -> (Double, Double) in
            var sx = 0.0, sy = 0.0, c = 0.0
            f[i].valid.withUnsafeBufferPointer { vb in
                var k = 0
                while k < count { if vb[k] { sx += Double(k % w); sy += Double(k / w); c += 1 }; k += 3 }
            }
            return c > 0 ? (sx / c, sy / c) : (0, 0)
        }
        for i in 0..<n {
            for j in (i + 1)..<n {
                // do they share a seam?
                var adjacent = 0
                label.withUnsafeBufferPointer { lb in
                    for k in 0..<(count - w) where lb[k] == i {
                        if (k % w + 1 < w && lb[k + 1] == j) || lb[k + w] == j { adjacent += 1; if adjacent > 8 { break } }
                    }
                }
                guard adjacent > 8 else { continue }
                let horizontal = abs(centres[i].0 - centres[j].0) >= abs(centres[i].1 - centres[j].1)
                let (first, second) = horizontal ? (centres[i].0 <= centres[j].0 ? (i, j) : (j, i))
                                                 : (centres[i].1 <= centres[j].1 ? (i, j) : (j, i))
                let lines = horizontal ? h : w, along = horizontal ? w : h
                var acc = [Float](repeating: .infinity, count: lines * along)
                var from = [Int32](repeating: -1, count: lines * along)
                var band = [Bool](repeating: false, count: lines * along)
                var any = false
                L[i].withUnsafeBufferPointer { li in L[j].withUnsafeBufferPointer { lj in label.withUnsafeBufferPointer { lb in
                    acc.withUnsafeMutableBufferPointer { ab in from.withUnsafeMutableBufferPointer { fb in band.withUnsafeMutableBufferPointer { bb in
                        for l in 0..<lines {
                            for p in 0..<along {
                                let k = horizontal ? l * w + p : p * w + l
                                guard li[k] >= 0, lj[k] >= 0, lb[k] == i || lb[k] == j else { continue }
                                bb[l * along + p] = true
                                // the difference here, plus the difference of the two photos' gradients
                                var c = abs(li[k] - lj[k]) + 0.002
                                let k2 = horizontal ? (p + 1 < along ? k + 1 : k) : (p + 1 < along ? k + w : k)
                                if li[k2] >= 0, lj[k2] >= 0 { c += 0.5 * abs((li[k2] - li[k]) - (lj[k2] - lj[k])) }
                                var best: Float = l == 0 ? 0 : .infinity, bi: Int32 = -1
                                if l > 0 {
                                    for d in -1...1 {
                                        let q = p + d
                                        guard q >= 0, q < along else { continue }
                                        let a = ab[(l - 1) * along + q]
                                        if a < best { best = a; bi = Int32(q) }
                                    }
                                    if bi < 0 { best = 0 }       // the band starts again here
                                }
                                ab[l * along + p] = best + c; fb[l * along + p] = bi; any = true
                            }
                        }
                    } } }
                } } }
                guard any else { continue }
                // trace back from the cheapest end of each run of lines
                var path = [Int](repeating: -1, count: lines)
                var l = lines - 1
                while l >= 0 {
                    var bp = -1; var bv = Float.infinity
                    for p in 0..<along where acc[l * along + p] < bv { bv = acc[l * along + p]; bp = p }
                    if bp < 0 { l -= 1; continue }
                    var p = bp
                    while l >= 0 && p >= 0 {
                        path[l] = p
                        let prev = Int(from[l * along + p])
                        l -= 1
                        if prev < 0 { break }
                        p = prev
                    }
                }
                // relabel the band by side of the path
                label.withUnsafeMutableBufferPointer { lb in
                    for l in 0..<lines where path[l] >= 0 {
                        for p in 0..<along where band[l * along + p] {
                            lb[horizontal ? l * w + p : p * w + l] = p <= path[l] ? first : second
                        }
                    }
                }
                routed += 1
            }
        }
        return routed
    }

    // MARK: Blending helpers

    /// Blur that ignores what lies outside the photo (premultiplied blur ÷ blurred coverage).
    static func normalizedBlur(_ img: CIImage, radius: Double, ext: CGRect) -> CIImage {
        let pre = kernels.premultiply.apply(extent: ext, arguments: [img]) ?? img
        let blurred = pre.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: ext)
        return kernels.divideAlpha.apply(extent: ext, arguments: [blurred]) ?? blurred
    }

    static func upscale(_ img: CIImage, to size: CGSize) -> CIImage {
        img.transformed(by: CGAffineTransform(scaleX: size.width / img.extent.width, y: size.height / img.extent.height))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    static func maskImage(_ m: [Float], w: Int, h: Int, to size: CGSize, nearest: Bool = false) -> CIImage {
        var rgba = [Float](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) { rgba[i * 4] = m[i]; rgba[i * 4 + 1] = m[i]; rgba[i * 4 + 2] = m[i]; rgba[i * 4 + 3] = 1 }
        var img = MergePixels(w: w, h: h, px: rgba).ciImage()
        if nearest { img = img.samplingNearest() }
        return upscale(img, to: size)
    }

    // MARK: Boundary Warp

    /// A displacement field on a coarse grid over the output (low-res canvas units): each output
    /// point reads the panorama at itself + the displacement.
    struct WarpField { var gw: Int, gh: Int; var dx: [Float], dy: [Float]; var valid: [Bool] }

    /// Boundary Warp: the rectangle's edges are pulled onto the panorama's ragged edges (each edge
    /// point straight across to the picture's edge there, by `amount`), and the displacement is
    /// spread smoothly over the inside (a harmonic field), so straight lines bend gently instead of
    /// the stretch piling up at the edges.
    static func boundaryWarpField(_ valid: [Bool], w: Int, h: Int, amount: Double) -> WarpField {
        func smooth(_ v: [Float], radius: Int) -> [Float] {
            guard v.count > 2 else { return v }
            var out = v
            for _ in 0..<3 {
                var s = out
                for i in out.indices {
                    var a: Float = 0, c: Float = 0
                    for d in -radius...radius { let k = min(max(i + d, 0), out.count - 1); a += out[k]; c += 1 }
                    s[i] = a / c
                }
                out = s
            }
            return out
        }
        var top = [Float](repeating: 0, count: w), bottom = [Float](repeating: Float(h), count: w)
        for x in 0..<w {
            var t = -1, b = -1
            for y in 0..<h where valid[y * w + x] { if t < 0 { t = y }; b = y }
            if t >= 0 { top[x] = Float(t + 1); bottom[x] = Float(b) } else { top[x] = Float(h) / 2; bottom[x] = Float(h) / 2 }
        }
        var left = [Float](repeating: 0, count: h), right = [Float](repeating: Float(w), count: h)
        for y in 0..<h {
            var l = -1, r = -1
            for x in 0..<w where valid[y * w + x] { if l < 0 { l = x }; r = x }
            if l >= 0 { left[y] = Float(l + 1); right[y] = Float(r) } else { left[y] = Float(w) / 2; right[y] = Float(w) / 2 }
        }
        top = smooth(top, radius: max(1, w / 50)); bottom = smooth(bottom, radius: max(1, w / 50))
        left = smooth(left, radius: max(1, h / 50)); right = smooth(right, radius: max(1, h / 50))
        // the grid and its fixed edge displacements
        let gw = 64, gh = max(8, Int((64 * Double(h) / Double(w)).rounded()))
        var dx = [Float](repeating: 0, count: gw * gh), dy = dx
        var fixed = [Bool](repeating: false, count: gw * gh)
        let a = Float(amount)
        func sample(_ v: [Float], _ t: Float) -> Float { v[min(max(Int((t * Float(v.count - 1)).rounded()), 0), v.count - 1)] }
        for i in 0..<gw {
            let u = Float(i) / Float(gw - 1)
            dy[i] = sample(top, u) * a; fixed[i] = true
            let j = (gh - 1) * gw + i
            dy[j] = (sample(bottom, u) - Float(h)) * a; fixed[j] = true
        }
        for jj in 0..<gh {
            let v = Float(jj) / Float(gh - 1)
            let l = jj * gw, r = jj * gw + gw - 1
            dx[l] = sample(left, v) * a; fixed[l] = true
            dx[r] = (sample(right, v) - Float(w)) * a; fixed[r] = true
        }
        // the inside: Laplace (Gauss–Seidel); each component only fixed where its edge sets it
        func relax(_ f: inout [Float], _ isFixed: (Int, Int) -> Bool) {
            for _ in 0..<1500 {
                for j in 0..<gh {
                    for i in 0..<gw where !isFixed(i, j) {
                        var s: Float = 0, c: Float = 0
                        if i > 0 { s += f[j * gw + i - 1]; c += 1 }
                        if i < gw - 1 { s += f[j * gw + i + 1]; c += 1 }
                        if j > 0 { s += f[(j - 1) * gw + i]; c += 1 }
                        if j < gh - 1 { s += f[(j + 1) * gw + i]; c += 1 }
                        f[j * gw + i] = s / c
                    }
                }
            }
        }
        relax(&dy) { _, j in j == 0 || j == gh - 1 }          // dy set on the top and bottom rows
        relax(&dx) { i, _ in i == 0 || i == gw - 1 }          // dx on the left and right columns
        _ = fixed
        // which low-res pixels have picture after the warp
        var v2 = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let gx = Float(x) / Float(max(1, w - 1)) * Float(gw - 1), gy = Float(y) / Float(max(1, h - 1)) * Float(gh - 1)
                let i0 = min(Int(gx), gw - 2), j0 = min(Int(gy), gh - 2)
                let fx = gx - Float(i0), fy = gy - Float(j0)
                func bil(_ f: [Float]) -> Float {
                    let a = f[j0 * gw + i0], b = f[j0 * gw + i0 + 1], c = f[(j0 + 1) * gw + i0], d = f[(j0 + 1) * gw + i0 + 1]
                    return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
                }
                let X = min(max(Int(Float(x) + bil(dx)), 0), w - 1), Y = min(max(Int(Float(y) + bil(dy)), 0), h - 1)
                v2[y * w + x] = valid[Y * w + X]
            }
        }
        return WarpField(gw: gw, gh: gh, dx: dx, dy: dy, valid: v2)
    }

    static func applyBoundaryWarp(_ img: CIImage, field f: WarpField, lowSize: (Int, Int), canvas: CGSize) -> CIImage {
        var rgba = [Float](repeating: 0, count: f.gw * f.gh * 4)
        for i in 0..<(f.gw * f.gh) { rgba[i * 4] = f.dx[i]; rgba[i * 4 + 1] = f.dy[i]; rgba[i * 4 + 3] = 1 }
        let field = MergePixels(w: f.gw, h: f.gh, px: rgba).ciImage()
        let ext = CGRect(origin: .zero, size: canvas)
        let out = kernels.boundary.apply(extent: ext, roiCallback: { i, _ in i == 0 ? img.extent : field.extent },
                                         arguments: [img.clampedToExtent(), field,
                                                     CIVector(x: CGFloat(lowSize.0), y: CGFloat(lowSize.1), z: canvas.width, w: canvas.height),
                                                     CIVector(x: CGFloat(f.gw), y: CGFloat(f.gh))])
        return out?.cropped(to: ext) ?? img
    }

    // MARK: Fill Edges

    /// Content-Aware Fill of the transparent edges, worked out at up to 1600 px and laid into the
    /// full-size picture (soft detail there, as the edges are sky, ground and walls).
    static func fillEdges(_ img: CIImage, valid fullValid: [Bool], lw fullW: Int, lh fullH: Int, canvas: CGSize) -> CIImage {
        // at most 800 px: the patch search is the slow part, and edges are soft anyway
        let f = max(1, Int((Double(max(fullW, fullH)) / 800).rounded(.up)))
        let lw = max(1, fullW / f), lh = max(1, fullH / f)
        var valid = [Bool](repeating: true, count: lw * lh)
        for y in 0..<lh { for x in 0..<lw {
            var all = true
            for dy in 0..<f where all { for dx in 0..<f where !fullValid[min(fullH - 1, y * f + dy) * fullW + min(fullW - 1, x * f + dx)] { all = false; break } }
            valid[y * lw + x] = all
        } }
        let ext = CGRect(origin: .zero, size: canvas)
        let k = CGFloat(lw) / canvas.width
        let small = MergePixels(img.transformed(by: CGAffineTransform(scaleX: k, y: CGFloat(lh) / canvas.height))
            .cropped(to: CGRect(x: 0, y: 0, width: lw, height: lh)))
        // to perceptual 0…1 for the patch search
        var peak: Float = 1e-6
        for i in 0..<(lw * lh) where valid[i] { peak = max(peak, small.peak(i)) }
        var rgb = [Float](repeating: 0, count: lw * lh * 3)
        for i in 0..<(lw * lh) { for c in 0..<3 { rgb[i * 3 + c] = valid[i] ? pow(max(small.px[i * 4 + c] / peak, 0), 1 / 2.2) : 0 } }
        let hole = CAMask.dilate(valid.map { !$0 }, width: lw, height: lh, radius: 1.5)
        var opts = ContentAwareSynth.Options()
        opts.locality = 1
        let filled = ContentAwareSynth.fill(CAImage(width: lw, height: lh, rgb: rgb), hole: hole, sample: hole.map { !$0 }, options: opts)
        var px = [Float](repeating: 0, count: lw * lh * 4)
        for i in 0..<(lw * lh) {
            for c in 0..<3 { px[i * 4 + c] = pow(max(filled.rgb[i * 3 + c], 0), 2.2) * peak }
            px[i * 4 + 3] = 1
        }
        let fill = upscale(MergePixels(w: lw, h: lh, px: px).ciImage(), to: canvas)
        let holeMask = maskImage(CAMask.blur(hole.map { $0 ? 1 : 0 }, width: lw, height: lh, radius: 1), w: lw, h: lh, to: canvas)
        return kernels.fill.apply(extent: ext, arguments: [img, fill, holeMask]) ?? img
    }

    // MARK: Auto Crop

    /// The largest axis-aligned rectangle of `true` (histogram-stack method).
    static func largestRectangle(_ valid: [Bool], w: Int, h: Int) -> CGRect? {
        var heights = [Int](repeating: 0, count: w + 1)
        var stack = [Int](repeating: 0, count: w + 2)
        var best = 0, bestRect = CGRect.zero
        valid.withUnsafeBufferPointer { vb in heights.withUnsafeMutableBufferPointer { hb in stack.withUnsafeMutableBufferPointer { sb in
            for y in 0..<h {
                for x in 0..<w { hb[x] = vb[y * w + x] ? hb[x] + 1 : 0 }
                hb[w] = 0
                var top = 0                                   // stack size
                for x in 0...w {
                    let cur = hb[x]
                    while top > 0 && hb[sb[top - 1]] >= cur {
                        let height = hb[sb[top - 1]]
                        top -= 1
                        let left = top > 0 ? sb[top - 1] + 1 : 0
                        let area = height * (x - left)
                        if area > best { best = area; bestRect = CGRect(x: left, y: y - height + 1, width: x - left, height: height) }
                    }
                    sb[top] = x; top += 1
                }
            }
        } } }
        return best > 0 ? bestRect : nil
    }

    // MARK: Kernels

    struct Kernels {
        let warp: CIKernel, band: CIColorKernel, combine: CIColorKernel, cover: CIColorKernel, fill: CIColorKernel
        let premultiply: CIColorKernel, divideAlpha: CIColorKernel, boundary: CIKernel
    }

    static let kernels: Kernels = {
        let src = """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // canvas pixel → world ray (projection) → camera → photo pixel
        // cam = f, cx, cy, srcH; proj = mode, scale, u0, v0; dims = srcW, srcH, canvasH, 0
        [[stitchable]] float4 panoWarp(coreimage::sampler src, float3 r0, float3 r1, float3 r2, float4 cam, float4 proj,
                                       float4 dims, coreimage::destination dest) {
            float2 d = dest.coord();
            float u = proj.z + d.x / proj.y;
            float v = proj.w + (dims.z - d.y) / proj.y;
            float3 ray;
            if (proj.x < 0.5) { ray = float3(u, v, 1.0); }
            else if (proj.x < 1.5) { ray = float3(sin(u), v, cos(u)); }
            else { ray = float3(sin(u) * cos(v), sin(v), cos(u) * cos(v)); }
            float3 c = float3(dot(r0, ray), dot(r1, ray), dot(r2, ray));
            if (c.z <= 1e-4) { return float4(0.0); }
            float px = cam.x * c.x / c.z + cam.y;
            float py = cam.x * c.y / c.z + cam.z;
            if (px < 0.0 || py < 0.0 || px > dims.x || py > dims.y) { return float4(0.0); }
            float4 s = src.sample(src.transform(float2(px, cam.w - py)));
            return float4(s.rgb, 1.0);
        }
        // one band of one photo into the accumulator: rgb Σ band·m, a Σ m; only where the photo is
        // (`in`.a), and a photo always counts a little there, so the panorama's outer edge, where the
        // seam labels (worked out at low resolution) may name a photo that isn't there, isn't left empty
        [[stitchable]] float4 panoBand(coreimage::sample_t acc, coreimage::sample_t a, coreimage::sample_t b,
                                       coreimage::sample_t m, coreimage::sample_t in, float last) {
            float w = (clamp(m.r, 0.0, 1.0) + 1e-4) * step(0.5, in.a);
            float3 band = last > 0.5 ? a.rgb : a.rgb - b.rgb;
            return float4(acc.rgb + band * w, acc.a + w);
        }
        [[stitchable]] float4 panoCombine(coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t c, coreimage::sample_t cov) {
            float3 x = (a.a > 1e-5 ? a.rgb / a.a : float3(0.0)) + (b.a > 1e-5 ? b.rgb / b.a : float3(0.0)) + (c.a > 1e-5 ? c.rgb / c.a : float3(0.0));
            float k = step(0.5, cov.r) * step(1e-5, a.a);
            return float4(max(x, float3(0.0)) * k, k);
        }
        // coverage so far (r) and one warped photo (alpha = inside it)
        [[stitchable]] float4 panoCover(coreimage::sample_t acc, coreimage::sample_t x) {
            float k = max(acc.r, step(0.5, x.a));
            return float4(k, k, k, 1.0);
        }
        // Fill Edges: the fill where the mask says, and wherever no photo reached
        [[stitchable]] float4 panoFill(coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t m) {
            float k = max(clamp(m.r, 0.0, 1.0), 1.0 - step(0.5, a.a));
            return float4(mix(a.rgb, b.rgb, k), 1.0);
        }
        [[stitchable]] float4 panoPremultiply(coreimage::sample_t s) { return float4(s.rgb * s.a, s.a); }
        [[stitchable]] float4 panoDivideAlpha(coreimage::sample_t s) { return s.a > 1e-4 ? float4(s.rgb / s.a, 1.0) : float4(0.0); }
        // Boundary Warp: output (x, y) reads the panorama at itself + the displacement field
        // (low-res canvas units, on a gw × gh grid); dims = lowW, lowH, canvasW, canvasH
        [[stitchable]] float4 panoBoundary(coreimage::sampler img, coreimage::sampler field, float4 dims, float2 grid,
                                           coreimage::destination dest) {
            float2 d = dest.coord();
            float lx = d.x / dims.z * dims.x, ly = (dims.w - d.y) / dims.w * dims.y;          // low-res, y from the top
            float2 g = float2(lx / max(dims.x - 1.0, 1.0) * (grid.x - 1.0), ly / max(dims.y - 1.0, 1.0) * (grid.y - 1.0));
            // grid rows are top first in the field picture, whose y runs up
            float2 fc = float2(g.x + 0.5, grid.y - 0.5 - g.y);
            float4 disp = field.sample(field.transform(fc));
            float sx = lx + disp.r, sy = ly + disp.g;
            float2 p = float2(sx / dims.x * dims.z, dims.w - sy / dims.y * dims.w);
            return img.sample(img.transform(p));
        }
        """
        let ks = try! CIKernel.kernels(withMetalString: src)
        func k(_ n: String) -> CIKernel { ks.first { $0.name == n }! }
        return Kernels(warp: k("panoWarp"), band: k("panoBand") as! CIColorKernel, combine: k("panoCombine") as! CIColorKernel,
                       cover: k("panoCover") as! CIColorKernel, fill: k("panoFill") as! CIColorKernel,
                       premultiply: k("panoPremultiply") as! CIColorKernel,
                       divideAlpha: k("panoDivideAlpha") as! CIColorKernel, boundary: k("panoBoundary"))
    }()
}
