import CoreGraphics
import CoreImage
import CoreML
import Foundation
import ImageIO
import Testing
@testable import PhotonCore

/// Small Swift stand-ins for Enhance's networks.
struct IdentityTileModel: EnhanceTileModel {
    var tile = 64, scale = 1, workers = 2
    func run(worker: Int, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) throws {
        output.update(from: input, count: 3 * tile * tile)
    }
}

/// Each pixel repeated 2 × 2.
struct NearestTileModel: EnhanceTileModel {
    var tile = 48, scale = 2, workers = 1
    func run(worker: Int, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) throws {
        let t = tile, s = t * 2
        for c in 0..<3 { for y in 0..<s { for x in 0..<s { output[c * s * s + y * s + x] = input[c * t * t + (y / 2) * t + x / 2] } } }
    }
}

/// A 5 × 5 box blur (inside the tile): a crude denoiser.
struct BoxBlurTileModel: EnhanceTileModel {
    var tile = 64, scale = 1, workers = 2
    func run(worker: Int, input: UnsafePointer<Float>, output: UnsafeMutablePointer<Float>) throws {
        let t = tile
        for c in 0..<3 { for y in 0..<t { for x in 0..<t {
            var s: Float = 0, n: Float = 0
            for dy in -2...2 { for dx in -2...2 {
                let yy = min(max(y + dy, 0), t - 1), xx = min(max(x + dx, 0), t - 1)
                s += input[c * t * t + yy * t + xx]; n += 1
            } }
            output[c * t * t + y * t + x] = s / n
        } } }
    }
}

/// Deterministic Gaussian noise.
struct EnhanceNoise {
    var state: UInt64
    mutating func uniform() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(state >> 40) / Float(1 << 24)
    }
    mutating func gaussian() -> Float {
        let u1 = max(uniform(), 1e-7), u2 = uniform()
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}

enum EnhanceFixtures {
    /// A linear test picture: a left-to-right ramp in the top half, a hard vertical edge (dark | light)
    /// in the bottom half, slightly coloured.
    static func scene(width w: Int = 320, height h: Int = 240) -> PlanarImage {
        var img = PlanarImage(width: w, height: h)
        let n = w * h
        for y in 0..<h { for x in 0..<w {
            let v: Float = y < h / 2 ? 0.02 + 0.5 * Float(x) / Float(w) : (x < w / 2 ? 0.05 : 0.3)
            img.data[y * w + x] = v * 1.1
            img.data[n + y * w + x] = v
            img.data[2 * n + y * w + x] = v * 0.8
        } }
        return img
    }

    /// Camera-like noise: σ² = a·x + b on each channel.
    static func noisy(_ img: PlanarImage, a: Float = 0.0008, b: Float = 0.00004, seed: UInt64 = 7) -> PlanarImage {
        var out = img
        var r = EnhanceNoise(state: seed)
        for i in out.data.indices { out.data[i] += sqrt(a * max(out.data[i], 0) + b) * r.gaussian() }
        return out
    }

    /// RMS difference over a rectangle, all channels.
    static func rms(_ p: PlanarImage, _ q: PlanarImage, x: Range<Int>, y: Range<Int>) -> Double {
        let n = p.width * p.height
        var s = 0.0, k = 0
        for c in 0..<3 { for yy in y { for xx in x {
            let d = Double(p.data[c * n + yy * p.width + xx] - q.data[c * n + yy * q.width + xx]); s += d * d; k += 1
        } } }
        return (s / Double(k)).squareRoot()
    }

    /// The bottom half's edge: its 10–90 % rise width in pixels on the green channel, averaged over rows.
    static func edgeWidth(_ img: PlanarImage) -> Double {
        let w = img.width, h = img.height, n = w * h
        var total = 0.0, rows = 0
        for y in (h / 2 + 10)..<(h - 10) {
            let lo = Double(img.data[n + y * w + w / 2 - 12]), hi = Double(img.data[n + y * w + w / 2 + 12])
            let t10 = lo + 0.1 * (hi - lo), t90 = lo + 0.9 * (hi - lo)
            var x10 = Double(w / 2), x90 = Double(w / 2)
            for x in (w / 2 - 12)..<(w / 2 + 12) {
                let a = Double(img.data[n + y * w + x]), b = Double(img.data[n + y * w + x + 1])
                if a < t10, b >= t10 { x10 = Double(x) + (t10 - a) / (b - a) }
                if a < t90, b >= t90 { x90 = Double(x) + (t90 - a) / (b - a) }
            }
            total += x90 - x10; rows += 1
        }
        return total / Double(rows)
    }

    /// Writes a linear picture as a test RAW (a linear DNG that isn't Enhance's).
    static func writeRAW(_ img: PlanarImage, to url: URL, white: SIMD2<Double> = EnhanceDNGWriter.d65) throws {
        let md = EnhanceDNGWriter.Metadata(make: "Test", model: "Camera", whiteXY: white,
                                           exif: .init(dateTimeOriginal: "2026:01:02 03:04:05", iso: 6400), software: "Photon tests")
        try EnhanceDNGWriter.write(img, metadata: md, to: url)
    }

    static func tempDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("photon-enhance-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// The installed models for the quality tests: PHOTON_TEST_ENHANCE_MODELS=<folder holding
    /// EnhanceDenoise.mlmodelc / EnhanceSuperResolution.mlmodelc> (photon-cli install-enhance-models
    /// with PHOTON_MODELS_DIR set makes one). The tests skip without it.
    static func model(_ k: EnhanceModelKind) -> CoreMLTileModel? {
        guard let d = ProcessInfo.processInfo.environment["PHOTON_TEST_ENHANCE_MODELS"] else { return nil }
        let u = URL(fileURLWithPath: d).appendingPathComponent(k == .denoise ? "EnhanceDenoise.mlmodelc" : "EnhanceSuperResolution.mlmodelc")
        return try? CoreMLTileModel(compiled: u, scale: k == .denoise ? 1 : 2, units: [.cpuAndGPU])
    }
}

@Suite struct EnhanceTilingTests {
    @Test func tilesCoverThePictureWithTheLastOneFlush() {
        let p = EnhanceTilePlan(width: 1000, height: 300, tile: 256, overlap: 32)
        let xs = Set(p.origins.map(\.x)), ys = Set(p.origins.map(\.y))
        #expect(xs.sorted() == [0, 224, 448, 672, 744])
        #expect(ys.sorted() == [0, 44])
        #expect(p.origins.count == 10)
        // a picture smaller than a tile is one tile at 0,0
        #expect(EnhanceTilePlan(width: 100, height: 80, tile: 256, overlap: 32).origins.map { [$0.x, $0.y] } == [[0, 0]])
    }

    @Test func weightsRampInTheOverlapAndStayOneElsewhere() {
        let p = EnhanceTilePlan(width: 448, height: 256, tile: 256, overlap: 64)
        // tiles at x 0 and 192: they share 192..<256
        let (w0, _) = p.weights(forTileAt: 0), (w1, _) = p.weights(forTileAt: 1)
        #expect(w0[0] == 1 && w0[191] == 1)
        #expect(w1[255] == 1 && w1[64] == 1)
        for i in 192..<256 { #expect(abs(w0[i] + w1[i - 192] - 1) < 1e-6) }
        #expect(w0[255] < 0.02 && w1[0] < 0.02)
    }

    @Test func anIdentityModelGivesThePictureBackExactly() throws {
        let img = EnhanceFixtures.noisy(EnhanceFixtures.scene(width: 203, height: 157))
        let out = try Enhance.run(IdentityTileModel(), on: img, overlap: 12)
        #expect(out.width == 203 && out.height == 157)
        let maxErr = zip(out.data, img.data).map { abs($0 - $1) }.max() ?? 1
        #expect(maxErr < 1e-5)
    }

    @Test func aTwoTimesModelStitchesATwiceAsLargePicture() throws {
        let img = EnhanceFixtures.scene(width: 101, height: 77)
        let out = try Enhance.run(NearestTileModel(), on: img, overlap: 8)
        #expect(out.width == 202 && out.height == 154)
        let n = img.width * img.height, m = out.width * out.height
        for (x, y) in [(0, 0), (50, 60), (100, 76), (37, 12)] {
            for c in 0..<3 {
                #expect(abs(out.data[c * m + (2 * y + 1) * out.width + 2 * x] - img.data[c * n + y * img.width + x]) < 1e-5)
            }
        }
    }

    @Test func tilesPastTheEdgeRepeatTheEdgePixels() {
        let img = EnhanceFixtures.scene(width: 40, height: 30)
        var buf = [Float](repeating: -1, count: 3 * 64 * 64)
        buf.withUnsafeMutableBufferPointer { img.tile(x: 20, y: 10, size: 64, into: $0.baseAddress!) }
        #expect(buf[0] == img.data[10 * 40 + 20])
        #expect(buf[63] == img.data[10 * 40 + 39])                 // past the right edge
        #expect(buf[63 * 64] == img.data[29 * 40 + 20])            // past the bottom
        #expect(!buf.contains(-1))
    }
}

@Suite struct EnhanceCurveAndNamingTests {
    @Test func theCurveRoundTripsAndKeepsHighlightsUnderOne() {
        let c = Enhance.ToneCurve(gain: 3)
        var v: [Float] = [-0.01, 0, 0.0005, 0.01, 0.1, 0.25, 0.3, 0.5, 1, 3, 10]
        let orig = v
        v.withUnsafeMutableBufferPointer { c.forward($0) }
        #expect(v.allSatisfy { $0 < 1 })
        for (i, x) in orig.enumerated() { #expect(abs(v[i] - c.forward(x)) < 1e-4) }      // vector = scalar
        v.withUnsafeMutableBufferPointer { c.inverse($0) }
        // exact up to well into the shoulder (gain · x = 1.5); past that values only need to stay put
        for (i, x) in orig.enumerated() where x * 3 <= 1.5 { #expect(abs(v[i] - x) <= 1e-3 * max(1, abs(x))) }
    }

    @Test func amountMapsToStrength() {
        #expect(Enhance.strength(amount: 0) == 0)
        #expect(Enhance.strength(amount: 50) == 0.75)
        #expect(Enhance.strength(amount: 100) == 1)
    }

    @Test func namesFollowLightroom() {
        #expect(EnhanceOptions(denoise: true).suffix == "Enhanced-NR")
        #expect(EnhanceOptions(denoise: false, rawDetails: true).suffix == "Enhanced-RD")
        #expect(EnhanceOptions(denoise: false, superResolution: true).suffix == "Enhanced-SR")
        #expect(EnhanceOptions(denoise: true, superResolution: true).suffix == "Enhanced-NR-SR")
        #expect(EnhanceOptions(denoise: false, rawDetails: true, superResolution: true).suffix == "Enhanced-RD-SR")
        // Denoise includes Raw Details; a JPEG takes only Super Resolution
        #expect(EnhanceOptions(denoise: true).fitted(isRAW: true).rawDetails)
        #expect(EnhanceOptions(denoise: true, rawDetails: true, superResolution: true).fitted(isRAW: false).suffix == "Enhanced-SR")

        let photo = URL(fileURLWithPath: "/x/IMG_1.ARW")
        let taken: Set<String> = ["/x/IMG_1-Enhanced-NR.dng", "/x/IMG_1-Enhanced-NR-2.dng"]
        #expect(Enhance.outputURL(for: photo, options: EnhanceOptions(), isRAW: true, exists: { _ in false }).path == "/x/IMG_1-Enhanced-NR.dng")
        #expect(Enhance.outputURL(for: photo, options: EnhanceOptions(), isRAW: true, exists: { taken.contains($0.path) }).path == "/x/IMG_1-Enhanced-NR-3.dng")
        #expect(Enhance.outputURL(for: URL(fileURLWithPath: "/x/a.jpg"), options: EnhanceOptions(superResolution: true), isRAW: false,
                                  exists: { _ in false }).path == "/x/a-Enhanced-SR.tif")
        #expect(Enhance.isEnhanced(URL(fileURLWithPath: "/x/IMG_1-Enhanced-NR-SR.dng")))
        #expect(Enhance.isEnhanced(URL(fileURLWithPath: "/x/IMG_1-Enhanced-SR-2.tif")))
        #expect(!Enhance.isEnhanced(URL(fileURLWithPath: "/x/Enhanced.jpg")))
    }

    @Test func availabilityFollowsTheKindOfPhoto() {
        #expect(Enhance.availability(URL(fileURLWithPath: "/x/a.ARW"), isRAW: true).denoise)
        let jpg = Enhance.availability(URL(fileURLWithPath: "/x/a.jpg"), isRAW: false)
        #expect(!jpg.denoise && !jpg.rawDetails && jpg.superResolution && jpg.note != nil)
        #expect(!Enhance.availability(URL(fileURLWithPath: "/x/a-Enhanced-NR.dng"), isRAW: true).any)
    }

    @Test func settingsAndLibraryMetadataCarryOver() {
        var e = EditSettings()
        e.light.exposure = 0.7
        e.detail.noiseLuminance = 30; e.detail.noiseColor = 25
        let nr = Enhance.settings(from: e, options: EnhanceOptions(denoise: true))
        #expect(nr.light.exposure == 0.7 && nr.detail.noiseLuminance == 0 && nr.detail.noiseColor == 0)
        let sr = Enhance.settings(from: e, options: EnhanceOptions(denoise: false, superResolution: true))
        #expect(sr.detail.noiseLuminance == 30)

        let m = LibraryMetadata(rating: 4, flag: .pick, label: .red, keywords: ["dubai"])
        let (o, n) = Enhance.metadata(original: m, stack: true, stackID: "S")
        #expect(n.rating == 4 && n.label == .red && n.keywords == ["dubai"] && n.flag == .pick)
        #expect(o.stack?.id == "S" && n.stack?.id == "S" && n.stack?.top == true && o.stack?.top == false)
        // already in a stack: the new photo joins it
        var inStack = m
        inStack.stack = PhotoStack(id: "OLD", top: true, collapsed: true)
        let (o2, n2) = Enhance.metadata(original: inStack, stack: true, stackID: "S")
        #expect(o2.stack?.id == "OLD" && n2.stack?.id == "OLD" && n2.stack?.collapsed == true)
        #expect(Enhance.metadata(original: m, stack: false, stackID: "S").enhanced.stack == nil)
    }

    @Test func estimatedTimeReadsLikeLightroom() {
        #expect(Enhance.estimatedTimeText(0.2) == "Estimated time: 1 second")
        #expect(Enhance.estimatedTimeText(12.3) == "Estimated time: 13 seconds")
        #expect(Enhance.estimatedTimeText(150) == "Estimated time: 3 minutes")
    }
}

@Suite(.serialized, .isolatedEngines) struct EnhancePipelineTests {
    @Test func theDNGOpensAsARAWWithItsWhiteAndColours() throws {
        let dir = EnhanceFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Apple's decoder won't open a DNG much under 200 pixels across
        let W = 256, H = 192
        var img = PlanarImage(width: W, height: H)
        let patches: [(Float, Float, Float)] = [(0.18, 0.18, 0.18), (0.5, 0.2, 0.1), (0.05, 0.3, 0.1), (0.1, 0.1, 0.6)]
        let n = W * H
        for y in 0..<H { for x in 0..<W {
            let p = patches[(x / (W / 2)) + 2 * (y / (H / 2))]
            img.data[y * W + x] = p.0; img.data[n + y * W + x] = p.1; img.data[2 * n + y * W + x] = p.2
        } }
        let tungsten = SIMD2(0.4476, 0.4074)
        let url = dir.appendingPathComponent("t.dng")
        var md = EnhanceDNGWriter.Metadata(make: "Test", model: "Camera", whiteXY: tungsten)
        md.shadowBias = 3
        try EnhanceDNGWriter.write(img, metadata: md, to: url)

        let f = try #require(CIRAWFilter(imageURL: url))
        #expect(abs(Double(f.neutralChromaticity.x) - tungsten.x) < 0.003 && abs(Double(f.neutralChromaticity.y) - tungsten.y) < 0.003)
        #expect(f.neutralTemperature > 2600 && f.neutralTemperature < 3100)
        f.boostAmount = 0; f.shadowBias = 0; f.isGamutMappingEnabled = false     // the pixels as written
        let out = try #require(f.outputImage)
        #expect(out.extent.size == CGSize(width: W, height: H))
        var px = [Float](repeating: 0, count: n * 4)
        CIContext().render(out, toBitmap: &px, rowBytes: W * 16, bounds: out.extent, format: .RGBAf,
                           colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!)
        for (i, p) in patches.enumerated() {
            let x = (i % 2) * W / 2 + W / 4, y = (i / 2) * H / 2 + H / 4
            let k = (y * W + x) * 4
            for (got, want) in zip([px[k], px[k + 1], px[k + 2]], [p.0, p.1, p.2]) {
                #expect(abs(got - want) <= 0.04 * max(want, 0.1), "patch \(i): \(got) vs \(want)")
            }
        }
        // the note Photon reads back, and the capture details
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil) as? [CFString: Any]
        let desc = (props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFImageDescription] as? String
        #expect(EnhanceDNGWriter.note(inDescription: desc)?.shadowBias == 3)
        #expect(Enhance.isEnhanced(url))
    }

    @Test func denoiseThroughTheCurveLowersNoiseAndAmountScalesIt() throws {
        let clean = EnhanceFixtures.scene()
        let noisy = EnhanceFixtures.noisy(clean)
        let flat = (x: 20..<140, y: 130..<230)
        let before = EnhanceFixtures.rms(noisy, clean, x: flat.x, y: flat.y)
        let full = try Enhance.denoise(noisy, model: BoxBlurTileModel(), amount: 100)
        let half = try Enhance.denoise(noisy, model: BoxBlurTileModel(), amount: 50)
        let none = try Enhance.denoise(noisy, model: BoxBlurTileModel(), amount: 0)
        let a = EnhanceFixtures.rms(full, clean, x: flat.x, y: flat.y), b = EnhanceFixtures.rms(half, clean, x: flat.x, y: flat.y)
        #expect(a < before / 3)
        #expect(b > a && b < before)
        #expect(EnhanceFixtures.rms(none, noisy, x: 0..<clean.width, y: 0..<clean.height) < 1e-6)
    }

    @Test func aRAWBecomesAnEnhancedDNGBesideItStacked() throws {
        let dir = EnhanceFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("IMG_7.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.noisy(EnhanceFixtures.scene()), to: raw)
        var e = EditSettings()
        e.light.exposure = 0.5; e.detail.noiseLuminance = 40
        try Sidecar.save(e, for: raw)
        try Sidecar.saveMetadata(LibraryMetadata(rating: 3, keywords: ["night"]), for: raw)

        let r = try Enhance.enhance(photo: raw, isRAW: true, settings: e, options: EnhanceOptions(denoise: true, amount: 80, createStack: true),
                                    denoiser: BoxBlurTileModel())
        #expect(r.output.lastPathComponent == "IMG_7-Enhanced-NR.dng")
        #expect(r.width == 320 && r.height == 240)
        try Enhance.finish(r, original: raw, settings: e)
        let s = try #require(try Sidecar.load(for: r.output))
        #expect(s.light.exposure == 0.5 && s.detail.noiseLuminance == 0)
        let m = try #require(Sidecar.metadata(for: r.output)), om = try #require(Sidecar.metadata(for: raw))
        #expect(m.rating == 3 && m.keywords == ["night"] && m.stack?.top == true && om.stack?.id == m.stack?.id)
        // it opens as a RAW, at the same size, and can't be enhanced again
        let src = try SourceImage(url: r.output, isRAW: true)
        #expect(src.size == CGSize(width: 320, height: 240))
        #expect(throws: EnhanceError.self) { try Enhance.enhance(photo: r.output, isRAW: true, settings: e, options: EnhanceOptions(), denoiser: IdentityTileModel()) }
        // a second run doesn't overwrite the first
        let r2 = try Enhance.enhance(photo: raw, isRAW: true, settings: e, options: EnhanceOptions(denoise: false, rawDetails: true))
        #expect(r2.output.lastPathComponent == "IMG_7-Enhanced-RD.dng")
    }

    @Test func superResolutionOnAJPEGMakesATwiceAsLargeTIFF() throws {
        let dir = EnhanceFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let jpg = dir.appendingPathComponent("a.jpg")
        let cg = CIContext().createCGImage(CIImage(color: .init(red: 0.3, green: 0.5, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: 90, height: 60)),
                                           from: CGRect(x: 0, y: 0, width: 90, height: 60))!
        let d = CGImageDestinationCreateWithURL(jpg as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, cg, nil)
        #expect(CGImageDestinationFinalize(d))
        let r = try Enhance.enhance(photo: jpg, isRAW: false, settings: EditSettings(),
                                    options: EnhanceOptions(denoise: true, superResolution: true), upscaler: NearestTileModel())
        #expect(r.output.lastPathComponent == "a-Enhanced-SR.tif")
        #expect(SourceImage.orientedSize(r.output) == CGSize(width: 180, height: 120))
        #expect(throws: EnhanceError.self) {
            try Enhance.enhance(photo: jpg, isRAW: false, settings: EditSettings(), options: EnhanceOptions(denoise: true), upscaler: NearestTileModel())
        }
    }

    @Test func withoutTheModelsEnhanceSaysHowToInstallThem() throws {
        let dir = EnhanceFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("IMG_8.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.scene(width: 256, height: 192), to: raw)
        #expect(!EnhanceModels.isInstalled(.denoise))
        do {
            _ = try Enhance.enhance(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions())
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription.contains("install-enhance-models"))
        }
        // Raw Details needs no model
        let r = try Enhance.enhance(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions(denoise: false, rawDetails: true))
        #expect(FileManager.default.fileExists(atPath: r.output.path))
    }

    @Test func thePreviewShowsTheSameAreaBeforeAndAfter() throws {
        let dir = EnhanceFixtures.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("IMG_9.dng")
        try EnhanceFixtures.writeRAW(EnhanceFixtures.noisy(EnhanceFixtures.scene()), to: raw)
        let p = try Enhance.preview(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions(), center: CGPoint(x: 0.5, y: 0.5),
                                    size: CGSize(width: 100, height: 80), denoiser: BoxBlurTileModel())
        #expect(p.before.width == 100 && p.before.height == 80 && p.after.width == 100)
        let sr = try Enhance.preview(photo: raw, isRAW: true, settings: EditSettings(), options: EnhanceOptions(denoise: false, superResolution: true),
                                     center: CGPoint(x: 0.1, y: 0.9), size: CGSize(width: 100, height: 80), upscaler: NearestTileModel())
        #expect(sr.after.width == 100 && sr.after.height == 80)
    }
}

/// The networks themselves (with PHOTON_TEST_ENHANCE_MODELS set): Denoise lowers real-looking noise
/// by a large factor and keeps an edge as sharp; Super Resolution beats bicubic.
@Suite(.serialized) struct EnhanceModelQualityTests {
    @Test(.enabled(if: EnhanceFixtures.model(.denoise) != nil, "needs PHOTON_TEST_ENHANCE_MODELS"))
    func denoiseRemovesMostNoiseAndKeepsEdges() throws {
        let m = try #require(EnhanceFixtures.model(.denoise))
        let clean = EnhanceFixtures.scene(width: 640, height: 480)
        let noisy = EnhanceFixtures.noisy(clean)
        let out = try Enhance.denoise(noisy, model: m, amount: 100)
        let flat = (x: 40..<280, y: 280..<460)
        let before = EnhanceFixtures.rms(noisy, clean, x: flat.x, y: flat.y), after = EnhanceFixtures.rms(out, clean, x: flat.x, y: flat.y)
        let ramp = (x: 40..<600, y: 30..<200)
        let rb = EnhanceFixtures.rms(noisy, clean, x: ramp.x, y: ramp.y), ra = EnhanceFixtures.rms(out, clean, x: ramp.x, y: ramp.y)
        let edgeClean = EnhanceFixtures.edgeWidth(clean), edgeOut = EnhanceFixtures.edgeWidth(out)
        print("denoise: flat rms \(before) → \(after) (×\(before / after)), ramp \(rb) → \(ra), edge 10–90 % \(edgeClean) → \(edgeOut) px")
        #expect(after < before / 4)
        #expect(ra < rb / 3)
        #expect(edgeOut < edgeClean + 1.0)
    }

    @Test(.enabled(if: EnhanceFixtures.model(.superResolution) != nil, "needs PHOTON_TEST_ENHANCE_MODELS"))
    func superResolutionBeatsBicubic() throws {
        let m = try #require(EnhanceFixtures.model(.superResolution))
        // a known picture: rings, bars and text at 512 × 512
        let size = 512
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.85, green: 0.8, blue: 0.7, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        for i in 0..<14 {
            ctx.setStrokeColor(CGColor(red: 0.1, green: 0.2 + 0.04 * CGFloat(i), blue: 0.4, alpha: 1)); ctx.setLineWidth(3)
            ctx.strokeEllipse(in: CGRect(x: 40 + i * 7, y: 40 + i * 7, width: 220 - i * 14, height: 220 - i * 14))
        }
        for i in 0..<20 {
            ctx.setFillColor(CGColor(red: 0.2, green: 0.1, blue: 0.1, alpha: 1))
            ctx.fill(CGRect(x: 290 + i * 10, y: 60, width: 4 + i % 3, height: 180))
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, 22, nil)
        for (row, s) in ["Photon Enhance 2×", "Super Resolution", "the quick brown fox"].enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            ctx.textPosition = CGPoint(x: 40, y: 330 + row * 40)
            CTLineDraw(line, ctx)
        }
        let hr = ctx.makeImage()!
        func planar(_ cg: CGImage) -> PlanarImage {
            var px = [Float](repeating: 0, count: cg.width * cg.height * 4)
            let c = CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 32, bytesPerRow: cg.width * 16,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            c.interpolationQuality = .high
            c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return px.withUnsafeBufferPointer { PlanarImage(interleaved: $0, width: cg.width, height: cg.height, stride: 4) }
        }
        func resized(_ cg: CGImage, _ w: Int) -> CGImage {
            let c = CGContext(data: nil, width: w, height: w, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.interpolationQuality = .high
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: w))
            return c.makeImage()!
        }
        let lr = resized(hr, size / 2)
        let truth = planar(hr)
        let bicubic = planar(CIContext().createCGImage(CIImage(cgImage: lr).applyingFilter("CIBicubicScaleTransform", parameters: ["inputScale": 2]),
                                                       from: CGRect(x: 0, y: 0, width: size, height: size))!)
        let sr = try Enhance.run(m, on: planar(lr))
        #expect(sr.width == size && sr.height == size)
        func psnr(_ a: PlanarImage) -> Double {
            let r = EnhanceFixtures.rms(a, truth, x: 8..<(size - 8), y: 8..<(size - 8))
            return 20 * log10(1 / r)
        }
        print("super resolution: bicubic \(psnr(bicubic)) dB, SwinIR \(psnr(sr)) dB")
        #expect(psnr(sr) > psnr(bicubic) + 1)
    }
}
