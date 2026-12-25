import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Neural Filters: what each filter does to pixels, what it refuses, where the result goes, and what a document keeps.
/// The networks, the depth and the faces are small stand-ins here: nothing depends on what is installed.
@Suite struct NeuralFilterTests {
    let dir: URL
    let package: DocumentPackage
    let renderer: DocumentRenderer
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("photon-neural-\(UUID().uuidString)", isDirectory: true)
        package = DocumentPackage(directory: dir.appendingPathComponent("a.photon", isDirectory: true))
        try FileManager.default.createDirectory(at: package.assetsDirectory, withIntermediateDirectories: true)
        renderer = DocumentRenderer(package: package)
    }

    // MARK: Stand-ins

    /// Near on the left, far on the right.
    struct Slope: DepthEngine {
        let name = "Slope"
        func depth(of image: CGImage) throws -> DepthMap {
            DepthMap(width: 32, height: 24, values: (0..<(32 * 24)).map { Float($0 % 32) / 31 })
        }
    }
    static func models(all: Bool = true, skin: (@Sendable (CIImage) -> NeuralSkin?)? = nil) -> NeuralModels {
        NeuralModels(denoiser: { all ? BoxBlurTileModel() : nil }, upscaler: { all ? NearestTileModel() : nil }, depth: { all ? Slope() : nil }, installed: { m in all && m.install != nil },
                     skin: skin ?? { _ in nil }, subject: { _ in nil })
    }

    /// Pixels by their encoded sRGB numbers.
    static func pixels(_ w: Int, _ h: Int, _ f: (Int, Int) -> (Double, Double, Double)) -> PixelAdjust.Pixels {
        var px = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let c = f(x, y), i = (y * w + x) * 4; px[i] = PixelAdjust.decode(Float(c.0)); px[i + 1] = PixelAdjust.decode(Float(c.1)); px[i + 2] = PixelAdjust.decode(Float(c.2)) } }
        return PixelAdjust.Pixels(width: w, height: h, px: px, frame: CGRect(x: 0, y: 0, width: w, height: h), scale: 1)
    }
    static func at(_ p: PixelAdjust.Pixels, _ x: Int, _ y: Int) -> (Double, Double, Double) {
        let c = p.rgb(y * p.width + x)
        return (Double(PixelAdjust.encode(c.x)), Double(PixelAdjust.encode(c.y)), Double(PixelAdjust.encode(c.z)))
    }
    static func spread(_ p: PixelAdjust.Pixels, _ r: CGRect) -> Double {
        var v: [Double] = []
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { v.append(at(p, x, y).1) } }
        let m = v.reduce(0, +) / Double(v.count)
        return (v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)).squareRoot()
    }
    /// Repeatable noise, −1…1.
    static func noise(_ x: Int, _ y: Int) -> Double { let s = sin(Double(x) * 12.9898 + Double(y) * 78.233) * 43758.5453; return (s - s.rounded(.down)) * 2 - 1 }

    /// A document with a pixel layer `p` at (x, y) on a canvas.
    func document(_ p: PixelAdjust.Pixels, canvas: (Int, Int)? = nil, at o: CGPoint = .zero, bits: Int = 16, space: DocColorSpace = .sRGB) throws -> (PhotonDocument, UUID) {
        var doc = DocumentFactory.blank(width: canvas?.0 ?? p.width, height: canvas?.1 ?? p.height, colorSpace: space, bitDepth: bits)
        let cg = try #require(DocumentPixels.cgImage(PixelAdjust.image(p), doc.canvas.pixelFormat))
        let id = try package.addAsset(image: cg, format: doc.canvas.pixelFormat)
        let l = DocLayer(.paint(PaintContent(width: p.width, height: p.height, transform: LayerTransform(x: Double(o.x) + Double(p.width) / 2, y: Double(o.y) + Double(p.height) / 2), bitmapAssetID: id)), name: "Picture")
        doc.layers.append(l)
        return (doc, l.id)
    }
    func color(_ doc: PhotonDocument, _ x: Int, _ y: Int, scale: CGFloat = 1) -> (Double, Double, Double) {
        let p = PixelAdjust.readMerged(doc, renderer: renderer)
        return Self.at(p, x, y)
    }
    static let warm = NeuralReference(name: "warm.jpg", statistics: ColorStatistics(mean: [70, 25, 40], deviation: [15, 8, 8]))

    // MARK: The list

    @Test func theListIsPhotoshopsAndSaysWhatEachNeeds() {
        #expect(NeuralKind.allCases.count == 12)
        #expect(NeuralKind.allCases.map(\.group).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } } == ["Portraits", "Creative", "Color", "Photography", "Restoration"])
        for k in NeuralKind.allCases {
            #expect(NeuralKind.named(k.label) == k && NeuralKind.named(k.rawValue) == k && !k.about.isEmpty)
            #expect(k.isWaiting == k.params.isEmpty, "\(k.label): a filter that can't run has no settings to play with")
            if k.isWaiting {
                let m = NeuralModel.wanted(for: k)
                #expect(m?.install == nil && m?.license.isEmpty == false && m?.size.isEmpty == false && m?.source.contains("/") == true)
            }
        }
        #expect(NeuralKind.named("JPEG") == .jpegArtifacts && NeuralKind.named("nothing") == nil)
    }

    @Test func nothingRunsWithoutWhatItNeeds() throws {
        let p = Self.pixels(16, 12) { _, _ in (0.5, 0.5, 0.5) }
        func why(_ f: [NeuralFilter], _ m: NeuralModels = Self.models(), _ s: DocColorSpace = .sRGB) -> String { do { _ = try NeuralEngine.run(f, on: p, space: s, models: m); return "" } catch { return error.localizedDescription } }
        for k in NeuralKind.allCases where k.isWaiting { #expect(why([NeuralFilter(k)]).contains("needs a model that Photon doesn't have"), "\(k.label)") }
        let none = Self.models(all: false)
        #expect(why([NeuralFilter(.jpegArtifacts)], none).contains("SCUNet") && why([NeuralFilter(.jpegArtifacts)], none).contains("Apache-2.0"))
        #expect(why([NeuralFilter(.superZoom)], none).contains("SwinIR"))
        #expect(why([NeuralFilter(.depthBlur)], none).contains("Depth Anything"))
        // Photo Restoration needs the network only for its Noise Reduction
        #expect(why([NeuralFilter(.photoRestoration)], none).isEmpty && why([NeuralFilter(.photoRestoration, ["noise": 10])], none).contains("SCUNet"))
        #expect(why([NeuralFilter(.colorTransfer)]).contains("reference") && why([NeuralFilter(.harmonization)]).contains("reference"))
        #expect(why([NeuralFilter(.skinSmoothing)]).contains("no face"))
        #expect(why([NeuralFilter(.colorTransfer, reference: Self.warm)], Self.models(), .grayGamma22).contains("Grayscale"))
        #expect(why([NeuralFilter(.photoRestoration)], Self.models(), .grayGamma22).isEmpty)
        #expect(why([NeuralFilter(.superZoom), NeuralFilter(.jpegArtifacts)]).contains("combined"))
        #expect(why([]).contains("Turn on"))
    }

    // MARK: The filters

    @Test func skinSmoothingEvensSkinOnly() throws {
        // blotches of a twentieth of the face on the left half, which is the skin; the same on the right
        let p = Self.pixels(120, 80) { x, y in let b = 0.05 * sin(Double(x) / 1.2) * sin(Double(y) / 1.2); return (0.75 + b, 0.55 + b, 0.45 + b) }
        let m = Self.models(skin: { _ in var s = MaskPlane(w: 60, h: 40); for y in 0..<40 { for x in 0..<30 { s.v[y * 60 + x] = 1 } }; return NeuralSkin(mask: s, face: 0.7) })
        let left = CGRect(x: 10, y: 10, width: 40, height: 60), right = CGRect(x: 70, y: 10, width: 40, height: 60)
        let was = Self.spread(p, left)
        let r = try NeuralEngine.run([NeuralFilter(.skinSmoothing)], on: p, models: m), hard = try NeuralEngine.run([NeuralFilter(.skinSmoothing, ["blur": 100, "smoothness": 50])], on: p, models: m)
        #expect(Self.spread(r.pixels, left) < was * 0.5 && Self.spread(hard.pixels, left) < Self.spread(r.pixels, left))
        #expect(abs(Self.spread(r.pixels, right) - Self.spread(p, right)) < 1e-4, "what isn't skin is left alone")
        let c = Self.at(r.pixels, 30, 40)
        #expect(abs(c.0 - 0.75) < 0.03 && abs(c.1 - 0.55) < 0.03, "the colour stays")
        #expect(r.area.map { $0[40 * 120 + 20] > 0.9 && $0[40 * 120 + 100] < 0.1 } == true)
        let off = try NeuralEngine.run([NeuralFilter(.skinSmoothing, ["blur": 0])], on: p, models: m)
        #expect(off.pixels.px == p.px)
    }

    @Test func colorTransferTakesTheReferencesColors() throws {
        let p = Self.pixels(64, 48) { x, y in (0.2 + 0.4 * Double(x) / 63, 0.3 + 0.3 * Double(y) / 47, 0.6) }
        func stats(_ f: NeuralFilter) throws -> ColorStatistics { try #require(ColorStatistics(NeuralEngine.run([f], on: p, models: Self.models()).pixels)) }
        let own = try #require(ColorStatistics(p))
        let kept = try stats(NeuralFilter(.colorTransfer, reference: Self.warm))
        #expect(abs(kept.mean[1] - 25) < 4 && abs(kept.mean[2] - 40) < 4 && abs(kept.mean[0] - own.mean[0]) < 3, "\(kept.mean)")
        let all = try stats(NeuralFilter(.colorTransfer, ["luminance": 0], reference: Self.warm))
        #expect(abs(all.mean[0] - 70) < 4, "\(all.mean)")
        let none = try NeuralEngine.run([NeuralFilter(.colorTransfer, ["strength": 0], reference: Self.warm)], on: p, models: Self.models()).pixels
        #expect(zip(none.px, p.px).allSatisfy { abs($0 - $1) < 2e-3 })
    }

    @Test func harmonizationLeansTowardsTheReferenceAndItsSlidersPush() throws {
        let p = Self.pixels(64, 48) { x, y in (0.4 + 0.1 * Double(x) / 63, 0.45, 0.6 + 0.1 * Double(y) / 47) }
        let own = try #require(ColorStatistics(p))
        func mean(_ v: [String: Double]) throws -> [Double] { try #require(ColorStatistics(NeuralEngine.run([NeuralFilter(.harmonization, v, reference: Self.warm)], on: p, models: Self.models()).pixels)).mean }
        let half = try mean([:]), full = try mean(["strength": 100])
        #expect(half[2] > own.mean[2] + 5 && full[2] > half[2] + 5 && half[0] > own.mean[0])
        let red = try mean(["cyanred": 40]), green = try mean(["magentagreen": 40]), blue = try mean(["yellowblue": 40]), bright = try mean(["brightness": 40]), pale = try mean(["saturation": -50])
        #expect(red[1] > half[1] + 5 && green[1] < half[1] - 5 && blue[2] < half[2] - 5 && bright[0] > half[0] + 5 && abs(pale[1]) < 1 && abs(pale[2]) < 1)
    }

    @Test func depthBlurKeepsItsDistanceSharp() throws {
        let p = Self.pixels(192, 96) { x, y in (x / 4 + y / 4) % 2 == 0 ? (0.8, 0.8, 0.8) : (0.2, 0.2, 0.2) }
        let near = CGRect(x: 8, y: 20, width: 24, height: 56), far = CGRect(x: 160, y: 20, width: 24, height: 56)
        let r = try NeuralEngine.run([NeuralFilter(.depthBlur, ["strength": 100, "subject": 0, "distance": 5, "range": 40])], on: p, models: Self.models()).pixels
        #expect(Self.spread(r, near) > 0.27 && Self.spread(r, far) < 0.2, "\(Self.spread(r, near)) \(Self.spread(r, far))")
        let other = try NeuralEngine.run([NeuralFilter(.depthBlur, ["strength": 100, "subject": 0, "distance": 95, "range": 40])], on: p, models: Self.models()).pixels
        #expect(Self.spread(other, near) < 0.2 && Self.spread(other, far) > 0.27)
        // haze is where it's far
        let haze = try NeuralEngine.run([NeuralFilter(.depthBlur, ["strength": 0, "haze": 100])], on: p, models: Self.models()).pixels
        #expect(Self.at(haze, 188, 40).0 > 0.7 && Self.at(haze, 188, 44).0 > 0.7 && abs(Self.at(haze, 1, 1).0 - 0.8) < 0.05)
        let map = try NeuralEngine.run([NeuralFilter(.depthBlur, ["depthmap": 1])], on: p, models: Self.models()).pixels
        #expect(Self.at(map, 4, 40).0 > 0.85 && Self.at(map, 187, 40).0 < 0.15)
    }

    @Test func jpegArtifactsUseTheNetworkByStrength() throws {
        let p = Self.pixels(80, 70) { x, y in let v = 0.5 + 0.1 * Self.noise(x, y); return (v, v, v) }
        let r = CGRect(x: 10, y: 10, width: 60, height: 50)
        let s = try (0...2).map { Self.spread(try NeuralEngine.run([NeuralFilter(.jpegArtifacts, ["strength": Double($0)])], on: p, models: Self.models()).pixels, r) }
        #expect(Self.spread(p, r) > s[0] * 1.5 && s[0] > s[1] * 1.2 && s[1] > s[2] * 1.2)
        // progress is reported and a stop is obeyed
        final class Seen: @unchecked Sendable { let lock = NSLock(); var v: [Double] = [] }
        let seen = Seen()
        _ = try NeuralEngine.run([NeuralFilter(.jpegArtifacts)], on: p, models: Self.models(), progress: { d in seen.lock.withLock { seen.v.append(d) } })
        #expect(seen.v.max() == 1)
        #expect(throws: CancellationError.self) { try NeuralEngine.run([NeuralFilter(.jpegArtifacts)], on: p, models: Self.models(), cancelled: { true }) }
    }

    @Test func coloursPastSRGBAreKept() throws {
        var p = Self.pixels(70, 70) { _, _ in (0.5, 0.5, 0.5) }
        for i in 0..<p.count { p.px[i * 4] = 1.4; p.px[i * 4 + 1] = -0.05 }
        let r = try NeuralEngine.run([NeuralFilter(.jpegArtifacts), NeuralFilter(.photoRestoration, ["enhancement": 0, "scratches": 50, "colornoise": 0])], on: p, models: Self.models()).pixels
        #expect(abs(r.px[4 * 800] - 1.4) < 1e-3 && abs(r.px[4 * 800 + 1] + 0.05) < 1e-3)
    }

    @Test func restorationFindsScratchesAndLeavesDetail() throws {
        func scene(_ x: Int, _ y: Int, damaged: Bool) -> (Double, Double, Double) {
            var v = 0.35 + 0.2 * Double(y) / 299
            if x > 250, x < 300, y > 100, y < 200 { v = (x / 6 + y / 6) % 2 == 0 ? 0.75 : 0.2 }               // detail: a chequered cloth
            if x > 60, x < 110, y > 220, y < 260 { v = 0.8 }                                                 // a box
            if damaged {
                if x == 150 + y / 15, y > 20, y < 280 { v = 0.95 }                                            // a long scratch
                if abs(x - 40) < 1, abs(y - 60) < 1 { v = 0.05 }                                              // a speck
            }
            return (v, v * 0.95, v * 0.85)
        }
        let clean = Self.pixels(400, 300) { scene($0, $1, damaged: false) }, hurt = Self.pixels(400, 300) { scene($0, $1, damaged: true) }
        let r = try NeuralEngine.run([NeuralFilter(.photoRestoration, ["enhancement": 0, "scratches": 70])], on: hurt, models: Self.models()).pixels
        func worst(_ p: PixelAdjust.Pixels, _ q: CGRect) -> Double {
            var w = 0.0
            for y in Int(q.minY)..<Int(q.maxY) { for x in Int(q.minX)..<Int(q.maxX) { w = max(w, abs(Self.at(p, x, y).0 - Self.at(clean, x, y).0)) } }
            return w
        }
        let all = CGRect(x: 0, y: 0, width: 400, height: 300)
        #expect(worst(hurt, all) > 0.3 && worst(r, all) < 0.03, "\(worst(r, all))")
        #expect(worst(r, CGRect(x: 248, y: 98, width: 56, height: 106)) < 1e-4, "the cloth isn't a scratch")
        let none = try NeuralEngine.run([NeuralFilter(.photoRestoration, ["enhancement": 0])], on: hurt, models: Self.models()).pixels
        #expect(none.px == hurt.px, "off until asked for")
    }

    @Test func restorationBringsBackFadedTonesAndEvensColorNoise() throws {
        let faded = Self.pixels(100, 60) { x, _ in let v = Double(x) / 99; return (0.45 + 0.4 * v, 0.35 + 0.35 * v, 0.3 + 0.3 * v) }
        let r = try NeuralEngine.run([NeuralFilter(.photoRestoration, ["enhancement": 100])], on: faded, models: Self.models()).pixels
        let dark = Self.at(r, 1, 30), light = Self.at(r, 98, 30)
        #expect(dark.0 < 0.1 && light.0 > 0.85 && abs(dark.0 - dark.2) < 0.06 && abs(light.0 - light.2) < 0.12, "\(dark) \(light)")
        // a flat grey isn't faded into noise
        let flat = try NeuralEngine.run([NeuralFilter(.photoRestoration, ["enhancement": 100])], on: Self.pixels(30, 30) { _, _ in (0.5, 0.5, 0.5) }, models: Self.models()).pixels
        #expect(abs(Self.at(flat, 5, 5).0 - 0.5) < 0.08, "\(Self.at(flat, 5, 5))")
        // a part of the picture comes out as in the whole
        let part = NeuralEngine.crop(faded, CGRect(x: 40, y: 10, width: 20, height: 20))
        let q = try NeuralEngine.run([NeuralFilter(.photoRestoration, ["enhancement": 100])], on: part, measure: NeuralMeasure(faded), models: Self.models()).pixels
        #expect(abs(Self.at(q, 5, 5).0 - Self.at(r, 45, 15).0) < 1e-4)

        let noisy = Self.pixels(90, 60) { x, y in let n = 0.1 * Self.noise(x, y); return (0.5 + n, 0.5 - n * 0.3 / 0.59, 0.5) }
        let even = try NeuralEngine.run([NeuralFilter(.photoRestoration, ["enhancement": 0, "colornoise": 100])], on: noisy, models: Self.models()).pixels
        func red(_ p: PixelAdjust.Pixels) -> Double { var s = 0.0; for y in 15..<45 { for x in 15..<75 { let c = Self.at(p, x, y); s += abs(c.0 - c.1) } }; return s / 1800 }
        #expect(red(even) < red(noisy) * 0.4)
    }

    @Test func superZoomEnlargesAPartOrTheWhole() throws {
        let p = Self.pixels(96, 64) { x, y in x < 48 ? (0.9, 0.1, 0.1) : (y < 32 ? (0.1, 0.9, 0.1) : (0.1, 0.1, 0.9)) }
        let r = try NeuralEngine.run([NeuralFilter(.superZoom, ["zoom": 2, "centerx": 100, "centery": 0])], on: p, models: Self.models()).pixels
        #expect(r.width == 96 && r.height == 64 && Self.at(r, 10, 10).1 > 0.85 && Self.at(r, 90, 60).1 > 0.85, "the top right corner fills it")
        let odd = try NeuralEngine.run([NeuralFilter(.superZoom, ["zoom": 3])], on: p, models: Self.models()).pixels
        #expect(Self.at(odd, 10, 32).0 > 0.85 && Self.at(odd, 90, 5).1 > 0.85 && Self.at(odd, 90, 60).2 > 0.85)

        let (doc, id) = try document(p, bits: 8)
        let out = try NeuralFilters.newDocument([NeuralFilter(.superZoom, ["zoom": 2.5])], from: id, at: dir.appendingPathComponent("big.photon"), in: doc, renderer: renderer, models: Self.models())
        #expect(out.document.canvas.width == 240 && out.document.canvas.height == 160 && out.document.canvas.ppi == doc.canvas.ppi)
        let q = PixelAdjust.readMerged(try out.package.read(), renderer: DocumentRenderer(package: out.package))
        #expect(q.width == 240 && Self.at(q, 60, 80).0 > 0.85 && Self.at(q, 200, 140).2 > 0.85)
        #expect(throws: NeuralError.self) { try NeuralFilters.newDocument([NeuralFilter(.superZoom)], from: id, at: dir.appendingPathComponent("big.photon"), in: doc, renderer: renderer, models: Self.models()) }
        // more than there is room for is refused before any work
        #expect(throws: NeuralError.self) { try NeuralEngine.zoomed(NeuralFilter(.superZoom), p, to: CGSize(width: 20_000, height: 20_000), part: CGRect(x: 0, y: 0, width: 96, height: 64), Self.models(), { _ in }, nil) }
    }

    // MARK: The workspace's preview

    @Test func theFullSizePreviewIsWhatComesOut() throws {
        let p = Self.pixels(200, 150) { x, y in let n = 0.08 * Self.noise(x, y); return (0.3 + 0.3 * Double(x) / 199 + n, 0.4 + n, 0.5 + 0.1 * Double(y) / 149 + n) }
        let f = NeuralFilter.ordered([NeuralFilter(.photoRestoration, ["enhancement": 60, "colornoise": 50, "noise": 30]), NeuralFilter(.jpegArtifacts), Self.warmer])
        #expect(f.map(\.kind) == [.colorTransfer, .jpegArtifacts, .photoRestoration])
        let m = Self.models(), out = try NeuralEngine.run(f, on: p, models: m).pixels
        let stage = try NeuralEngine.stage(f, on: p, space: .sRGB, models: m)
        let q = try NeuralEngine.partPreview(f, stage: stage, measure: NeuralMeasure(stage), rect: CGRect(x: 60, y: 50, width: 50, height: 40), space: .sRGB, models: m)
        #expect(q.width == 50 && q.height == 40)
        var worst = 0.0
        for y in 0..<40 { for x in 0..<50 { worst = max(worst, abs(Self.at(q, x, y).0 - Self.at(out, x + 60, y + 50).0)) } }
        // the network's tiles fall elsewhere on a part than on the whole: up to three levels at a tile's edge
        #expect(worst < 0.012, "\(worst)")
        let z = [NeuralFilter(.superZoom, ["zoom": 2])], big = try NeuralEngine.run(z, on: p, models: m).pixels
        let part = try NeuralEngine.partPreview(z, stage: p, measure: NeuralMeasure(p), rect: CGRect(x: 100, y: 60, width: 40, height: 30), space: .sRGB, models: m)
        #expect(part.width == 40 && part.height == 30)
        worst = 0
        for y in 0..<30 { for x in 0..<40 { worst = max(worst, abs(Self.at(part, x, y).0 - Self.at(big, x + 100, y + 60).0)) } }
        #expect(worst < 0.01, "\(worst)")
    }

    @Test func theSmallPreviewLeavesDetailFiltersOut() throws {
        let p = Self.pixels(60, 40) { x, y in let n = 0.1 * Self.noise(x, y); return (0.5 + n, 0.5 + n, 0.5 + n) }
        #expect(try NeuralEngine.fitPreview([NeuralFilter(.jpegArtifacts)], on: p, space: .sRGB, models: Self.models()).px == p.px)
        #expect(NeuralFilter(.jpegArtifacts).hasDetail && !NeuralFilter(.photoRestoration).hasDetail && NeuralFilter(.photoRestoration, ["scratches": 5]).hasDetail && !Self.warmer.hasDetail)
        #expect(throws: NeuralError.self) { try NeuralEngine.fitPreview([NeuralFilter(.jpegArtifacts)], on: p, space: .sRGB, models: Self.models(all: false)) }
    }

    // MARK: Output

    static let warmer = NeuralFilter(.colorTransfer, ["luminance": 0], reference: warm)
    static func grey(_ w: Int = 60, _ h: Int = 40) -> PixelAdjust.Pixels { pixels(w, h) { x, y in (0.3 + 0.2 * Double(x) / 59, 0.4, 0.5) } }

    @Test func currentLayerChangesThePixelsInsideTheSelection() throws {
        var (doc, id) = try document(Self.grey())
        let was = color(doc, 10, 20), sel = DocumentSelection.rect(CGRect(x: 30, y: 0, width: 30, height: 40), canvas: doc.size)
        try NeuralFilters.apply([Self.warmer], to: id, output: .currentLayer, selection: sel, in: &doc, renderer: renderer, models: Self.models())
        let a = color(doc, 10, 20), b = color(doc, 50, 20)
        #expect(abs(a.0 - was.0) < 0.004 && b.0 > 0.7 && doc.layers.count == 2 && doc.layer(id)?.filters.isEmpty == true)
        // a smart object's pixels are its own
        var (d, i) = try document(Self.grey())
        let cg = try #require(DocumentPixels.cgImage(PixelAdjust.image(Self.grey()), d.canvas.pixelFormat))
        let canvas = d.canvas
        d.update(i) { $0.content = .image(ImageContent(assetID: "x.png", originalName: nil, settings: EditSettings(), pixelWidth: cg.width, pixelHeight: cg.height, transform: .centred(in: canvas))) }
        #expect(throws: NeuralError.self) { try NeuralFilters.apply([Self.warmer], to: i, output: .currentLayer, in: &d, renderer: renderer, models: Self.models()) }
    }

    @Test func newLayersLeaveTheOldOneAlone() throws {
        let (doc, id) = try document(Self.grey())
        let sel = DocumentSelection.rect(CGRect(x: 30, y: 0, width: 30, height: 40), canvas: doc.size)
        for out in [NeuralOutput.newLayer, .newLayerMasked] {
            var d = doc
            let new = try NeuralFilters.apply([Self.warmer], to: id, output: out, selection: sel, in: &d, renderer: renderer, models: Self.models())
            #expect(new != id && d.layer(id) == doc.layer(id) && d.layers.map(\.id) == [doc.layers[0].id, id, new] && d.layer(new)?.name == "Color Transfer")
            #expect((d.layer(new)?.mask != nil) == (out == .newLayerMasked))
            #expect(abs(color(d, 10, 20).0 - color(doc, 10, 20).0) < 0.004 && color(d, 50, 20).0 > 0.7, "\(out)")
            if out == .newLayerMasked {
                d.update(new) { $0.mask = nil }
                #expect(color(d, 10, 20).0 > 0.7, "the whole result is under the mask")
            }
        }
    }

    @Test func aSmartFilterKeepsItsResultAndFollowsTheLayer() throws {
        for space in [DocColorSpace.sRGB, .displayP3] { for bits in [8, 16] {
            var (doc, id) = try document(Self.grey(), canvas: (100, 80), at: CGPoint(x: 10, y: 10), bits: bits, space: space)
            var flat = doc
            try NeuralFilters.apply([Self.warmer], to: id, output: .currentLayer, in: &flat, renderer: renderer, models: Self.models())
            try NeuralFilters.apply([Self.warmer], to: id, output: .smartFilter, in: &doc, renderer: renderer, models: Self.models())
            #expect(doc.layer(id)?.filters.map(\.kind) == [.neural] && doc.layer(id)?.filters.first?.label == "Color Transfer" && doc.layer(id)?.filterMask != nil)
            for (x, y) in [(12, 12), (40, 30), (68, 48)] {
                let a = color(doc, x, y), b = color(flat, x, y)
                #expect(max(abs(a.0 - b.0), abs(a.1 - b.1), abs(a.2 - b.2)) < 0.01, "\(space) \(bits): \(a) \(b)")
            }
            #expect(color(doc, 5, 5).0 > 0.99 && color(doc, 85, 60).0 > 0.99, "nothing beside the layer")
            // moved, even past the canvas's edge and back: still its result
            doc.update(id) { $0.content.transform?.x += 60; $0.content.transform?.y += 5 }
            #expect(NeuralFilters.isCurrent(doc.layer(id)!, at: 0, in: doc) && color(doc, 95, 40).0 > 0.7 && color(doc, 60, 40).0 > 0.99)
            doc.update(id) { $0.content.transform?.x -= 60 }
            #expect(abs(color(doc, 40, 35).0 - color(flat, 40, 30).0) < 0.01)
        } }
    }

    @Test func aResultThatIsntTheLayersAnyMoreDoesntShow() throws {
        var (doc, id) = try document(Self.grey())
        let was = color(doc, 50, 20)
        try NeuralFilters.apply([Self.warmer], to: id, output: .smartFilter, in: &doc, renderer: renderer, models: Self.models())
        #expect(NeuralFilters.notice(doc.layer(id)!, at: 0, in: doc) == nil && color(doc, 50, 20).0 > 0.7)
        let good = doc
        // another filter before it, a scaled layer, other pixels
        doc.update(id) { $0.filters.insert(SmartFilter(.gaussianBlur, ["radius": 3]), at: 0) }
        #expect(NeuralFilters.notice(doc.layer(id)!, at: 1, in: doc)?.contains("has changed") == true && abs(color(doc, 50, 20).0 - was.0) < 0.02)
        // one that is off, or after it, changes nothing about it
        doc.update(id) { $0.filters[0].enabled = false }
        #expect(NeuralFilters.isCurrent(doc.layer(id)!, at: 1, in: doc) && color(doc, 50, 20).0 > 0.7)
        doc = good
        doc.update(id) { $0.content.transform?.scaleX = 0.5 }
        #expect(!NeuralFilters.isCurrent(doc.layer(id)!, at: 0, in: doc))
        // run again, in its place, with its blending options kept
        doc.update(id) { $0.filters[0].opacity = 0.5 }
        let f = doc.layer(id)!.filters[0]
        try NeuralFilters.apply(f.neural!.filters, to: id, output: .smartFilter, replacing: f.id, in: &doc, renderer: renderer, models: Self.models())
        #expect(doc.layer(id)?.filters.count == 1 && doc.layer(id)?.filters[0].id == f.id && doc.layer(id)?.filters[0].opacity == 0.5 && NeuralFilters.isCurrent(doc.layer(id)!, at: 0, in: doc))
    }

    @Test func theSmartFilterIsSavedWithItsResultAndOlderFilesReadAsBefore() throws {
        var (doc, id) = try document(Self.grey())
        try NeuralFilters.apply([Self.warmer, NeuralFilter(.photoRestoration)], to: id, output: .smartFilter, in: &doc, renderer: renderer, models: Self.models())
        let asset = try #require(doc.layer(id)?.filters[0].neural?.assetID)
        #expect(doc.referencedFiles.contains(asset))
        try package.write(doc, preview: nil)
        package.collectGarbage(keeping: doc)
        let back = try package.read()
        #expect(back == doc && FileManager.default.fileExists(atPath: package.assetURL(asset).path) && back.layer(id)?.filters[0].label == "Neural Filters")
        // the same picture on a Mac with no models
        let shown = NeuralModels.$scoped.withValue(Self.models(all: false)) { color(back, 50, 20) }
        #expect(abs(shown.0 - color(doc, 50, 20).0) < 1e-6)

        func filter(_ s: String) throws -> SmartFilter { try JSONDecoder().decode(SmartFilter.self, from: Data(s.utf8)) }
        // no way out of the document, no numbers that aren't
        for bad in ["../../secret.png", "/etc/hosts", "neural-../x.png", "photo.png"] {
            #expect(try filter(#"{"kind": "neural", "neural": {"filters": [{"kind": "colorize"}], "assetID": "\#(bad)", "key": "", "frame": [[0, 0], [5, 5]]}}"#).neural?.assetID == nil)
        }
        #expect(try filter(#"{"kind": "neural", "neural": {"filters": [{"kind": "skin-smoothing", "values": {"blur": 900}}, {"kind": "from-later"}], "assetID": "neural-1.png", "key": "", "frame": [[0, 0], [1e300, 5]]}}"#).neural.map { $0.filters.count == 1 && $0.filters[0]["blur"] == 100 && $0.assetID == nil } == true)
        #expect(try filter(#"{"kind": "gaussianBlur", "values": {"radius": 3}}"#).neural == nil)
        let plain = String(decoding: try JSONEncoder().encode(SmartFilter(.gaussianBlur)), as: UTF8.self)
        #expect(!plain.contains("neural"))
    }
}
