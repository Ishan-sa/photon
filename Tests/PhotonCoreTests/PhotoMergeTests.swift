import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Photo ▸ Photo Merge: the floating-point DNG, the base curve, HDR merging (exposure, alignment,
/// deghosting) and panoramas (geometry, seams, crop), on test sets made from a drawn scene.
@Suite struct PhotoMergeTests {
    static func scene(_ dir: URL, w: Int = 900, h: Int = 600, seed: UInt64 = 11) throws -> URL {
        let url = dir.appendingPathComponent("scene.jpg")
        try PhotoMergeSynth.writeScene(to: url, width: w, height: h, seed: seed)
        return url
    }

    // MARK: DNG

    @Test func floatDNGRoundTripsTheRangeAndMetadata() throws {
        let dir = TestImages.dir()
        let w = 300, h = 200
        var d = Data(count: w * h * 8)
        d.withUnsafeMutableBytes { b in
            let p = b.bindMemory(to: Float16.self)
            for y in 0..<h { for x in 0..<w {
                let i = (y * w + x) * 4
                let v = Float(exp2(Double(x) / Double(w) * 16 - 8))            // 2^-8 … 2^8: 16 stops
                p[i] = Float16(v); p[i + 1] = Float16(v * 0.5); p[i + 2] = Float16(Float(y) / Float(h)); p[i + 3] = 1
            } }
        }
        var exif = LinearDNG.Exif()
        exif.exposureTime = 1.0 / 125; exif.fNumber = 8; exif.iso = 200; exif.dateTimeOriginal = "2026:12:21 10:00:00"
        exif.cameraMake = "Sony"; exif.cameraModel = "ILCE-7RM3"; exif.focalLength35mm = 24
        let url = dir.appendingPathComponent("a-HDR.dng")
        let info = LinearDNG.Info(asShotKelvin: 3200, asShotTint: 5, kind: "hdr", sourceEVRange: 4)
        try LinearDNG.write(rgba: d, width: w, height: h, to: url, info: info, exif: exif, preview: nil)

        let probe = try #require(LinearDNG.probe(url))
        #expect(probe.isFloatLinear && probe.width == w && probe.height == h)
        #expect(probe.info == info)
        #expect(abs(probe.baselineExposure - 8) < 0.1)             // brightest 2^8 → about 1, so +8 EV back
        let img = try LinearDNG.read(url)
        #expect(img.exif.exposureTime.map { abs($0 - 1.0 / 125) < 1e-6 } == true)
        #expect(img.exif.iso == 200 && img.exif.cameraMake == "Sony" && img.exif.focalLength35mm == 24)
        #expect(img.exif.dateTimeOriginal == "2026:12:21 10:00:00")
        // every value comes back (half precision), darkest to brightest
        let scale = Float(exp2(img.baselineExposure))
        img.rgba.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let p = b.bindMemory(to: Float16.self)
            for x in stride(from: 0, to: w, by: 7) {
                let want = Float(exp2(Double(x) / Double(w) * 16 - 8))
                let got = Float(p[(50 * w + x) * 4]) * scale
                #expect(abs(got / want - 1) < 0.003, "x \(x): \(got) vs \(want)")
            }
        }
        // straight to a smaller size: box averages
        let small = try LinearDNG.read(url, maxDimension: 100)
        #expect(small.width == 100 && small.height == 67)
    }

    @Test func floatingPointPredictorRoundTrips() {
        var row = [UInt8](repeating: 0, count: 384)
        for i in 0..<384 { row[i] = UInt8((i * 37 + 11) % 256) }
        let original = row
        row.withUnsafeMutableBufferPointer { LinearDNG.applyFloatPredictor($0, samples: 64 * 3, bytes: 2, stride: 3) }
        #expect(row != original)
        row.withUnsafeMutableBufferPointer { LinearDNG.undoFloatPredictor($0, samples: 64 * 3, bytes: 2, stride: 3) }
        #expect(row == original)
    }

    @Test func baseCurveInverts() {
        for v in [0.0005, 0.003, 0.02, 0.1, 0.18, 0.4, 0.75, 0.99, 1.5, 3] {
            #expect(abs(BaseCurve.inverse(BaseCurve.apply(v)) / v - 1) < 1e-6)
        }
        #expect(BaseCurve.apply(0.18) > 0.3)                       // the RAW look lifts the mid-tones
    }

    @Test func mergedDNGDevelopsAsHDRWithItsRange() throws {
        let dir = TestImages.dir()
        let w = 64, h = 32
        var d = Data(count: w * h * 8)
        d.withUnsafeMutableBytes { b in
            let p = b.bindMemory(to: Float16.self)
            for i in 0..<(w * h) { let v = Float16(i % w < w / 2 ? 0.18 : 0.18 * 64); p[i * 4] = v; p[i * 4 + 1] = v; p[i * 4 + 2] = v; p[i * 4 + 3] = 1 }
        }
        let url = dir.appendingPathComponent("b-HDR.dng")
        try LinearDNG.write(rgba: d, width: w, height: h, to: url, info: LinearDNG.Info(asShotKelvin: 5000), exif: LinearDNG.Exif(), preview: nil)
        let src = try SourceImage(url: url, isRAW: true)
        #expect(src.isHDR)
        #expect(src.asShotWhiteBalance?.kelvin == 5000)
        func right(_ ev: Double) -> Float {
            var e = EditSettings(); e.light.exposure = ev
            let px = TestImages.pixels(Pipeline.render(src, e, maxDimension: nil))
            return px.p[(16 * px.w + 48) * 4 + 1]
        }
        #expect(right(0) >= 0.99)                    // six stops over: white at 0 EV
        #expect(right(-6) < 0.6 && right(-6) > 0.2)  // and all there at −6 EV (beyond the ±5 of a photo)
    }

    // MARK: HDR

    @Test func hdrMergeNormalisesAlignsAndExtendsTheRange() throws {
        let dir = TestImages.dir()
        let set = try PhotoMergeSynth.bracket(from: try Self.scene(dir), to: dir, evs: [-2, 0, 2], maxEdge: nil, shift: true, movingObject: false)
        let sources = try set.urls.map { try MergeSource(url: $0) }
        let r = try HDRMerge.merge(sources, options: HDRMergeOptions(), maxDimension: nil)
        #expect(r.referenceIndex == 1)
        for (i, f) in r.frames.enumerated() {
            #expect(abs(log2(f.gain) + set.evs[i]) < 0.15, "frame \(i) gain \(log2(f.gain)) EV")
            // the alignment found against the shift that was made, at the corners
            for (x, y) in [(0.0, 0.0), (900.0, 0.0), (0.0, 600.0), (900.0, 600.0)] {
                let a = f.homography.apply(x, y), b = set.transforms[i].apply(x, y)
                #expect(hypot(a.x - b.x, a.y - b.y) < 1.0, "frame \(i) corner \(x),\(y): \(a.x),\(a.y) vs \(b.x),\(b.y)")
            }
        }
        #expect(r.alignmentError < 0.08)
        #expect(r.evRange > 3.9 && r.evRange < 4.1)
        // the merge holds the window's light: well above what the reference clips at
        let px = MergePixels(r.image)
        var peak: Float = 0
        for i in 0..<(px.w * px.h) { peak = max(peak, px.peak(i)) }
        #expect(peak > 3)
    }

    @Test func autoAlignCropsTheHDRToWhatEveryPhotoCovers() throws {
        let dir = TestImages.dir()
        // handheld: each frame shifted by up to 1.2 % and turned by up to 0.7°
        let set = try PhotoMergeSynth.bracket(from: try Self.scene(dir), to: dir, evs: [-2, 0, 2], maxEdge: nil, shift: true, movingObject: false)
        let sources = try set.urls.map { try MergeSource(url: $0) }
        let r = try HDRMerge.merge(sources, options: HDRMergeOptions(), maxDimension: nil)
        let keep = r.coveredArea, full = CGRect(origin: .zero, size: r.alignedSize)
        #expect(r.image.extent == CGRect(origin: .zero, size: keep.size))
        #expect(keep.width < full.width && keep.height < full.height)
        #expect(keep.width > 0.93 * full.width && keep.height > 0.93 * full.height, "kept \(keep) of \(full)")
        // every pixel of the result lies inside every photo; the whole canvas didn't
        let keepCI = CGRect(x: keep.minX, y: full.height - keep.maxY, width: keep.width, height: keep.height)
        var uncoveredBefore = 0
        for (i, f) in r.frames.enumerated() {
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: sources[i].linear(maxDimension: nil).extent)
            let warped = f.homography.isApproximatelyIdentity() ? white : HDRMerge.warp(white, f.homography, size: full.size)
            let inside = MergePixels(warped.cropped(to: keepCI).transformed(by: CGAffineTransform(translationX: -keepCI.minX, y: -keepCI.minY)))
            let empty = (0..<(inside.w * inside.h)).filter { inside.px[$0 * 4 + 3] < 0.999 }.count
            #expect(empty == 0, "frame \(i): \(empty) uncovered pixels inside the result")
            let all = MergePixels(warped)
            uncoveredBefore += (0..<(all.w * all.h)).filter { all.px[$0 * 4 + 3] < 0.999 }.count
        }
        #expect(uncoveredBefore > 1000)
        // the saved DNG is the cropped picture, with no empty part
        let out = try PhotoMerge.mergeHDR(set.urls, options: HDRMergeOptions())
        #expect(abs(out.width - Int(keep.width)) <= 1 && abs(out.height - Int(keep.height)) <= 1)
        #expect(LinearDNG.probe(out.url)?.hasTransparency == false)
        // no Auto Align: nothing to crop
        var o = HDRMergeOptions(); o.autoAlign = false
        let still = try HDRMerge.merge(sources, options: o, maxDimension: nil)
        #expect(still.coveredArea == CGRect(origin: .zero, size: still.alignedSize))
    }

    @Test func deghostTakesOneExposureWhereTheBallMoved() throws {
        let dir = TestImages.dir()
        let set = try PhotoMergeSynth.bracket(from: try Self.scene(dir), to: dir, evs: [-2, 0, 2], maxEdge: nil, shift: false, movingObject: true)
        let sources = try set.urls.map { try MergeSource(url: $0) }
        func redness(_ o: HDRMergeOptions, at c: (Double, Double)) throws -> Float {
            let r = try HDRMerge.merge(sources, options: o, maxDimension: nil)
            let px = MergePixels(r.image)
            var red: Float = 0, n: Float = 0
            let rad = set.ballRadius * 0.6
            for y in Int(c.1 - rad)..<Int(c.1 + rad) { for x in Int(c.0 - rad)..<Int(c.0 + rad) where hypot(Double(x) - c.0, Double(y) - c.1) < rad {
                let i = y * px.w + x
                red += px.px[i * 4] / max(px.px[i * 4 + 1] + px.px[i * 4 + 2], 1e-4); n += 1
            } }
            return red / n
        }
        var o = HDRMergeOptions()
        // without deghosting the darker photo's ball shows through; with it, it's gone, and the
        // reference's own ball stays whole
        let ghost = try redness(o, at: set.ball[0])
        o.deghost = .medium
        let clean = try redness(o, at: set.ball[0])
        let kept = try redness(o, at: set.ball[1])
        print("deghost redness: ghost \(ghost) clean \(clean) kept \(kept)")
        #expect(ghost > clean + 0.05, "ghost \(ghost) clean \(clean)")
        #expect(clean < 1.2)
        #expect(kept > 3)
    }

    @Test func deghostFindsNothingInAStillBracket() throws {
        let dir = TestImages.dir()
        let set = try PhotoMergeSynth.bracket(from: try Self.scene(dir), to: dir, evs: [-2, 0, 2], maxEdge: nil, shift: true, movingObject: false)
        var o = HDRMergeOptions(); o.deghost = .high
        let r = try HDRMerge.merge(try set.urls.map { try MergeSource(url: $0) }, options: o, maxDimension: nil)
        if let m = r.ghostMask {
            let px = MergePixels(m)
            let covered = (0..<(px.w * px.h)).filter { px.px[$0 * 4] > 0.5 }.count
            #expect(Double(covered) < 0.01 * Double(px.w * px.h), "\(covered) px marked as moving")
        }
    }

    @Test func mergeHDRWritesTheDNGSettingsAndStack() throws {
        let dir = TestImages.dir()
        let set = try PhotoMergeSynth.bracket(from: try Self.scene(dir, w: 600, h: 400), to: dir, evs: [-1, 1], maxEdge: nil, shift: false, movingObject: false)
        var o = HDRMergeOptions(); o.createStack = true
        let out = try PhotoMerge.mergeHDR(set.urls, options: o)
        #expect(out.url.lastPathComponent == "bracket-1-HDR.dng")
        #expect(out.width == 600 && out.height == 400)
        #expect(LinearDNG.isFloatLinear(out.url))
        #expect(try Sidecar.load(for: out.url) != nil)              // Auto Settings
        let top = try #require(Sidecar.metadata(for: out.url)?.stack)
        #expect(top.top && top.collapsed)
        for u in set.urls { #expect(Sidecar.metadata(for: u)?.stack?.id == top.id && Sidecar.metadata(for: u)?.stack?.top == false) }
        // a second merge doesn't overwrite the first
        #expect(PhotoMergeNaming.outputURL(for: set.urls, kind: .hdr).lastPathComponent == "bracket-1-HDR-2.dng")
        #expect(PhotoMergeNaming.outputURL(for: set.urls, kind: .pano).lastPathComponent == "bracket-1-Pano.dng")
        #expect(PhotoMergeNaming.outputURL(for: set.urls, kind: .hdrPano).lastPathComponent == "bracket-1-HDR-Pano.dng")
    }

    @Test func bracketsGroupByRepeatingExposure() throws {
        let dir = TestImages.dir()
        let scene = try Self.scene(dir, w: 200, h: 150)
        var urls: [URL] = []
        for g in 0..<2 {
            urls += try PhotoMergeSynth.bracket(from: scene, to: dir, name: "g\(g)", evs: [-2, 0, 2], maxEdge: nil, shift: false,
                                                movingObject: false, startSecond: g * 10).urls
        }
        let groups = PhotoMerge.groupBrackets(try urls.map { try MergeSource(url: $0) })
        #expect(groups.count == 2 && groups.allSatisfy { $0.count == 3 })
    }

    // MARK: Panorama

    @Test func panoramaRecoversTheCameraAndStitchesWithoutSeams() throws {
        let dir = TestImages.dir()
        let scene = try Self.scene(dir, w: 2400, h: 1200)
        let set = try PhotoMergeSynth.panorama(from: scene, to: dir, frames: 4, totalFOV: 100, frameFOV: 34,
                                               frameSize: CGSize(width: 600, height: 800))
        let frames = try set.urls.map { u -> PanoMerge.Frame in
            let s = try MergeSource(url: u)
            return PanoMerge.Frame(image: s.linear(maxDimension: nil), exif: LinearDNG.Exif())    // no EXIF focal: estimated
        }
        let r = try PanoMerge.merge(frames, options: PanoMergeOptions())
        let f35 = try #require(Double(r.report["focal35"] ?? ""))
        let truth = set.focal / 800 * 36
        #expect(abs(f35 / truth - 1) < 0.05, "focal \(f35) vs \(truth)")
        #expect(Double(r.report["reprojectionErrorPx"] ?? "9")! < 1.5)
        #expect(Double(r.report["overlapDifference"] ?? "1")! < 0.05)
        #expect(r.projection == .perspective)           // ~100° wide, one row
        // exposure drift is taken out: gains within 0.1 EV of the drift put in
        let gains = (r.report["gainsEV"] ?? "").split(separator: " ").compactMap { Double($0) }
        #expect(gains.count == 4)
        let mean = set.gainsEV.reduce(0, +) / 4, gmean = gains.reduce(0, +) / 4
        for (g, e) in zip(gains, set.gainsEV) { #expect(abs((g - gmean) + (e - mean)) < 0.1, "gain \(g) drift \(e)") }
        let crop = try #require(r.crop)
        #expect(crop.w > 0.6 && crop.h > 0.6)
    }

    @Test func projectionsAndBoundaryWarp() throws {
        let dir = TestImages.dir()
        let scene = try Self.scene(dir, w: 1800, h: 900)
        let set = try PhotoMergeSynth.panorama(from: scene, to: dir, frames: 3, totalFOV: 90, frameFOV: 36, frameSize: CGSize(width: 400, height: 500))
        let frames = try set.urls.map { PanoMerge.Frame(image: try MergeSource(url: $0).linear(maxDimension: nil), exif: LinearDNG.Exif()) }
        var o = PanoMergeOptions()
        o.autoSelectProjection = false
        for p in PanoMergeOptions.Projection.allCases {
            o.projection = p
            let r = try PanoMerge.merge(frames, options: o)
            #expect(r.projection == p)
            #expect(r.image.extent.width > r.image.extent.height)
        }
        // Boundary Warp 100 fills the rectangle (nothing left for Auto Crop)
        o.projection = .cylindrical; o.boundaryWarp = 100
        let warped = try PanoMerge.merge(frames, options: o)
        if let c = warped.crop { #expect(c.w * c.h > 0.97) }
        // Fill Edges: every pixel covered
        o.boundaryWarp = 0; o.fillEdges = true
        let filled = try PanoMerge.merge(frames, options: o)
        let px = MergePixels(HDRMerge.downscaled(filled.image, 0.25))
        let empty = (0..<(px.w * px.h)).filter { px.lum($0) <= 0 }.count
        #expect(Double(empty) < 0.002 * Double(px.w * px.h))
        #expect(filled.crop == nil)
    }

    @Test func panoramaWithoutAutoCropKeepsItsEmptyEdgesTransparentAndShowsThemWhite() throws {
        let dir = TestImages.dir()
        let scene = try Self.scene(dir, w: 1800, h: 900)
        let set = try PhotoMergeSynth.panorama(from: scene, to: dir, frames: 3, totalFOV: 90, frameFOV: 36, frameSize: CGSize(width: 400, height: 500))
        var o = PanoMergeOptions(); o.autoCrop = false; o.fillEdges = false
        let frames = try set.urls.map { PanoMerge.Frame(image: try MergeSource(url: $0).linear(maxDimension: nil), exif: LinearDNG.Exif()) }
        let r = try PanoMerge.merge(frames, options: o)
        #expect(r.crop == nil)
        // alpha is the photos' coverage, pixel by pixel: nothing black inside it
        let px = MergePixels(r.image)
        let n = px.w * px.h
        let empty = (0..<n).filter { px.px[$0 * 4 + 3] < 0.5 }.count
        let blackInside = (0..<n).filter { px.px[$0 * 4 + 3] >= 0.5 && px.peak($0) <= 1e-6 }.count
        #expect(empty > n / 50, "\(empty) empty of \(n)")
        // (the frames' own black pixels aside)
        let ownBlack = frames.reduce(0) { t, f in let q = MergePixels(f.image); return t + (0..<(q.w * q.h)).filter { q.peak($0) <= 1e-6 }.count }
        #expect(blackInside <= ownBlack, "\(blackInside) black pixels inside the panorama (\(ownBlack) in the frames)")

        // the DNG carries a transparency mask; Photon shows the empty parts white, whatever the Exposure
        let out = try PhotoMerge.mergePano(set.urls, options: o)
        #expect(LinearDNG.probe(out.url)?.hasTransparency == true)
        let img = try LinearDNG.read(out.url)
        let alpha = img.rgba.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> [Float] in
            let p = b.bindMemory(to: Float16.self)
            return (0..<(img.width * img.height)).map { Float(p[$0 * 4 + 3]) }
        }
        #expect(alpha.filter { $0 < 0.5 }.count > alpha.count / 50)
        let src = try SourceImage(url: out.url, isRAW: true)
        for ev in [-3.0, 0, 3] {
            var e = EditSettings(); e.light.exposure = ev
            let shown = TestImages.pixels(Pipeline.render(src, e, maxDimension: nil))
            #expect(shown.w == img.width && shown.h == img.height)
            var notWhite = 0, checked = 0
            for i in stride(from: 0, to: alpha.count, by: 7) where alpha[i] < 0.01 {
                checked += 1
                if shown.p[i * 4] < 0.99 || shown.p[i * 4 + 1] < 0.99 || shown.p[i * 4 + 2] < 0.99 { notWhite += 1 }
            }
            #expect(checked > 100 && notWhite == 0, "exposure \(ev): \(notWhite) of \(checked) empty pixels not white")
        }

        // Auto Crop on: the crop holds only covered pixels
        o.autoCrop = true
        let cropped = try PanoMerge.merge(frames, options: o)
        let crop = try #require(cropped.crop)
        let cpx = MergePixels(Pipeline.applyCrop(cropped.image, crop))
        let outside = (0..<(cpx.w * cpx.h)).filter { cpx.px[$0 * 4 + 3] < 0.5 || cpx.peak($0) <= 1e-6 }.count
        #expect(outside == 0, "\(outside) empty pixels inside Auto Crop")
    }

    @Test func largestRectangleInsideTheCoverage() {
        // a ragged shape: rows 2…7 full width except a notch
        let w = 10, h = 10
        var v = [Bool](repeating: false, count: w * h)
        for y in 2..<8 { for x in 0..<w { v[y * w + x] = true } }
        v[2 * w + 0] = false
        let r = PanoMerge.largestRectangle(v, w: w, h: h)
        #expect(r == CGRect(x: 1, y: 2, width: 9, height: 6))          // 54 px beats the full-width 50
    }

    @Test func homographyFromMatchesIsExact() throws {
        let H = Matrix3([1.02, 0.03, 12, -0.02, 0.99, -7, 1e-5, -2e-5, 1])
        var src: [(Double, Double)] = []
        for k in 0..<40 { src.append((Double((k * 37) % 400), Double((k * 53) % 300))) }
        let dst = src.map { p -> (Double, Double) in let q = H.apply(p.0, p.1); return (q.x, q.y) }
        let r = try #require(MergeFeatures.ransacHomography(src, dst, threshold: 1))
        for (p, q) in zip(src, dst) { let a = r.H.apply(p.0, p.1); #expect(hypot(a.x - q.0, a.y - q.1) < 1e-4) }
    }
}
