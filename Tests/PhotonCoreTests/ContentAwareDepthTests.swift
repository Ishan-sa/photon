import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Content-Aware Fill / Patch / Move / Scale and Select and Mask's pixel outputs at the
/// document's colour space and bit depth.
struct ContentAwareDepthTests {
    func tempPackage() throws -> DocumentPackage {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cadepth-\(UUID().uuidString).photon")
        let p = DocumentPackage(directory: dir)
        try p.ensureFolders()
        return p
    }

    /// A 16-bit RGBA CGImage in `space` from a function giving (r, g, b) numbers 0…1 per pixel.
    static func image16(_ w: Int, _ h: Int, space: CGColorSpace, _ f: (Int, Int) -> (Double, Double, Double)) -> CGImage {
        var buf = [UInt16](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let c = f(x, y), i = (y * w + x) * 4
            buf[i] = UInt16((min(max(c.0, 0), 1) * 65535).rounded())
            buf[i + 1] = UInt16((min(max(c.1, 0), 1) * 65535).rounded())
            buf[i + 2] = UInt16((min(max(c.2, 0), 1) * 65535).rounded())
            buf[i + 3] = 65535
        } }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                       provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// FNV-1a of a CGImage's bytes (to compare runs).
    static func hash(_ cg: CGImage) -> String {
        guard let d = cg.dataProvider?.data as Data? else { return "nil" }
        var h: UInt64 = 0xcbf29ce484222325
        for b in d { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    // MARK: A 16-bit ProPhoto document

    /// ProPhoto RGB's green: far outside sRGB (DocumentPixelsTests checks that).
    static let green = (0.1, 0.9, 0.1)

    /// 240×200, `space` at `bits`: the top half a smooth red ramp 0.40…0.45 across (steps far
    /// finer than 8 bits allow), the bottom half ProPhoto green.
    func scene(_ p: DocumentPackage, space: DocColorSpace = .proPhotoRGB, bits: Int = 16) throws -> PhotonDocument {
        let canvas = DocCanvas(width: 240, height: 200, colorSpace: space, bitDepth: bits)
        let cg = Self.image16(240, 200, space: DocColorSpace.proPhotoRGB.cgSpace) { x, y in
            y < 100 ? (0.40 + 0.05 * Double(x) / 239, 0.3, 0.2) : Self.green
        }
        let layer = try DocumentFactory.imageLayer(for: cg, name: "Photo", canvas: canvas, into: p)
        return PhotonDocument(canvas: canvas, layers: [layer])
    }

    /// The composite's numbers in ProPhoto at 16-bit precision over `rect` (canvas px, top-left), rows top first.
    func numbers(_ d: PhotonDocument, _ r: DocumentRenderer, _ rect: CGRect) -> [(Double, Double, Double)] {
        let w = Int(rect.width), h = Int(rect.height)
        var px = [UInt16](repeating: 0, count: w * h * 4)
        let ci = CGRect(x: rect.minX, y: CGFloat(d.canvas.height) - rect.maxY, width: rect.width, height: rect.height)
        DocumentRenderer.context.render(r.render(d, scale: 1).cropped(to: ci), toBitmap: &px, rowBytes: w * 8, bounds: ci, format: .RGBA16,
                                        colorSpace: DocColorSpace.proPhotoRGB.cgSpace)
        return (0..<(w * h)).map { i in
            let a = max(Double(px[i * 4 + 3]) / 65535, 1e-9)
            return (Double(px[i * 4]) / 65535 / a, Double(px[i * 4 + 1]) / 65535 / a, Double(px[i * 4 + 2]) / 65535 / a)
        }
    }

    /// How many different 16-bit values, and how many different 8-bit ones, the red channel takes.
    func levels(_ v: [(Double, Double, Double)]) -> (fine: Int, eight: Int) {
        (Set(v.map { Int(($0.0 * 65535).rounded()) }).count, Set(v.map { Int(($0.0 * 255).rounded()) }).count)
    }

    func near(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ tol: Double) -> Bool {
        abs(a.0 - b.0) < tol && abs(a.1 - b.1) < tol && abs(a.2 - b.2) < tol
    }

    /// Content-Aware Fill of `hole` (canvas px) as a new layer, in `format`.
    func fill(_ d: inout PhotonDocument, _ r: DocumentRenderer, hole: CGRect, format: DocPixelFormat) async throws {
        let sel = DocumentSelection.rect(hole, canvas: d.size)
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: r.package)
        let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: .init(), maxEdge: 400, composite: comp, format: format)
        let res = try await ContentAwareFillOp.fill(plan, composite: comp, settings: .init(), format: format)
        if format.wide { #expect(res.patch.image.bitsPerComponent == 32, "the patch keeps float precision") }
        try ContentAwareDocument.applyFill(res.patch, selection: sel, output: .newLayer, active: d.layers.last?.id, in: &d, renderer: r)
    }

    @Test func contentAwareFillKeepsSixteenBitStepsAndProPhotoColours() async throws {
        let p = try tempPackage()
        var d = try scene(p)
        let r = DocumentRenderer(package: p)
        let ref = numbers(d, r, CGRect(x: 200, y: 180, width: 1, height: 1))[0]
        #expect(near(ref, Self.green, 0.01), "the green reads back: \(ref)")
        let before = levels(numbers(d, r, CGRect(x: 0, y: 40, width: 240, height: 1)))
        #expect(before.fine > 3 * before.eight, "the ramp has 16-bit steps: \(before)")
        try await fill(&d, r, hole: CGRect(x: 100, y: 30, width: 30, height: 30), format: d.canvas.pixelFormat)
        try await fill(&d, r, hole: CGRect(x: 100, y: 140, width: 30, height: 30), format: d.canvas.pixelFormat)
        #expect(d.layers.count == 3)
        // the ramp's hole: filled from the ramp with finer than 8-bit steps
        let ramp = numbers(d, r, CGRect(x: 104, y: 34, width: 22, height: 22))
        let l = levels(ramp)
        #expect(ramp.allSatisfy { $0.0 > 0.39 && $0.0 < 0.46 && abs($0.1 - 0.3) < 0.01 }, "filled from the ramp")
        #expect(l.fine > 3 * l.eight, "16-bit steps survive: \(l.fine) fine levels for \(l.eight) 8-bit ones")
        // the green's hole: still ProPhoto green, not clipped to sRGB
        let filled = numbers(d, r, CGRect(x: 104, y: 144, width: 22, height: 22))
        #expect(filled.allSatisfy { near($0, ref, 0.004) }, "the out-of-sRGB green survives: \(filled[0]) vs \(ref)")
    }

    @Test func theOld8BitSRGBWorkingPictureWouldBandAndClip() async throws {
        // what the fill did before: 8-bit sRGB numbers (proves the test above can tell)
        let p = try tempPackage()
        var d = try scene(p)
        let r = DocumentRenderer(package: p)
        let ref = numbers(d, r, CGRect(x: 200, y: 180, width: 1, height: 1))[0]
        try await fill(&d, r, hole: CGRect(x: 100, y: 30, width: 30, height: 30), format: .legacy)
        try await fill(&d, r, hole: CGRect(x: 100, y: 140, width: 30, height: 30), format: .legacy)
        let l = levels(numbers(d, r, CGRect(x: 104, y: 34, width: 22, height: 22)))
        #expect(l.fine <= 3 * l.eight, "8-bit (the test above asks for more than 3): \(l.fine) fine levels for \(l.eight) 8-bit ones")
        #expect(!near(numbers(d, r, CGRect(x: 115, y: 155, width: 1, height: 1))[0], ref, 0.02), "8-bit sRGB clips ProPhoto green")
    }

    @Test func patchMoveRedEyeAndScaleCarryTheDepth() throws {
        let p = try tempPackage()
        var d = try scene(p)
        let r = DocumentRenderer(package: p)
        let f = d.canvas.pixelFormat
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let sel = DocumentSelection.rect(CGRect(x: 100, y: 140, width: 30, height: 30), canvas: d.size)
        let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: p)
        let patch = try ContentAwarePatchOp.run(composite: comp, selection: grey, canvas: d.size, offset: CGPoint(x: 60, y: 0), options: .init(), format: f)
        let move = try ContentAwareMoveOp.run(composite: comp, selection: grey, canvas: d.size, offset: CGPoint(x: -60, y: 0), options: .init(), format: f)
        #expect(patch.image.bitsPerComponent == 32 && move.image.bitsPerComponent == 32)
        #expect(DocColorSpace.matching(patch.image.colorSpace) == .proPhotoRGB)
        try ContentAwareDocument.addRetouchPatch(patch, engine: "patch", active: d.layers[0].id, in: &d, package: p)
        let ref = numbers(d, r, CGRect(x: 200, y: 180, width: 1, height: 1))[0]
        #expect(numbers(d, r, CGRect(x: 108, y: 148, width: 14, height: 14)).allSatisfy { near($0, ref, 0.004) }, "patched green stays green")
        // Content-Aware Scale of the layer: the ramp keeps its fine steps
        let id = try ContentAwareDocument.scaleLayer(d.layers[0].id, to: CGRect(x: 0, y: 0, width: 200, height: 200), in: &d, renderer: r)
        let row = numbers(d, r, CGRect(x: 10, y: 50, width: 180, height: 1))
        let l = levels(row)
        #expect(l.fine > 3 * l.eight, "scaled ramp: \(l.fine) fine levels for \(l.eight) 8-bit ones")
    }

    // MARK: 8-bit sRGB documents: as before

    @Test func eightBitSRGBReadsAndWritesExactlyAsBefore() throws {
        let p = try tempPackage()
        let d = try scene(p, space: .sRGB, bits: 8)
        let r = DocumentRenderer(package: p)
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let frame = ContentAwareFrame(box: CGRect(x: 20, y: 20, width: 200, height: 160), canvas: d.size, maxEdge: 120)
        let old = CAImage(ciImage: frame.scaled(comp.clampedToExtent()), rect: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        let now = frame.picture(comp, format: d.canvas.pixelFormat)
        #expect(now == old, "the 8-bit sRGB working picture is unchanged")
        #expect(now.rgb.allSatisfy { abs($0 * 255 - ($0 * 255).rounded()) < 1e-3 })
        let cg = now.cgImage(format: d.canvas.pixelFormat)
        #expect(cg?.bitsPerComponent == 8 && cg.flatMap { Self.hash($0) } == old.cgImage().flatMap { Self.hash($0) })
    }

    // MARK: Select and Mask outputs

    func refined(_ d: PhotonDocument, _ r: DocumentRenderer, decontaminate: Bool) -> (RefineEdgeDocument.OutputPixels, SelectionMatte) {
        var s = RefineEdgeSettings()
        s.decontaminate = decontaminate
        s.decontaminateAmount = 100
        s.feather = 2
        s.output = .newLayer
        let edge: CGFloat = 4096
        let size = RefineEdgeDocument.size(d.canvas, maxEdge: edge)
        let sel = DocumentSelection.rect(CGRect(x: 20, y: 20, width: 200, height: 160), canvas: d.size)
        let src = RefineEdgeDocument.source(layer: d.layers[0].id, in: d, renderer: r, maxEdge: edge)
        let input = RefineEdgeDocument.matte(selection: sel, package: r.package, width: size.width, height: size.height)
        let m = RefineEdge.refine(image: src, matte: input, settings: s, scale: Double(size.scale))
        return (RefineEdgeDocument.outputPixels(source: src, matte: m, settings: s, scale: Double(size.scale), layer: d.layers[0].id,
                                                in: d, renderer: r, maxEdge: edge), m)
    }

    @Test func selectAndMaskNewLayerKeepsSixteenBitStepsAndProPhotoColours() throws {
        for decontaminate in [false, true] {
            let p = try tempPackage()
            var d = try scene(p)
            let r = DocumentRenderer(package: p)
            let ref = numbers(d, r, CGRect(x: 200, y: 180, width: 1, height: 1))[0]
            let (px, m) = refined(d, r, decontaminate: decontaminate)
            guard case .deep = px else { Issue.record("a 16-bit document gets float output pixels"); return }
            let id = try RefineEdgeDocument.newPixelLayer(px, matte: m, asMask: false, name: "Photo copy", above: d.layers[0].id, in: &d, package: p)
            guard case .paint(let pc) = d.layer(id)?.content, let a = pc.bitmapAssetID, let cg = p.bitmap(a) else { Issue.record("no pixel layer"); return }
            #expect(cg.bitsPerComponent == 16 && DocColorSpace.matching(cg.colorSpace) == .proPhotoRGB)
            #expect(d.layers[0].visible == false)
            let row = numbers(d, r, CGRect(x: 40, y: 50, width: 160, height: 1))
            let l = levels(row)
            #expect(l.fine > 3 * l.eight, "decontaminate \(decontaminate): \(l.fine) fine levels for \(l.eight) 8-bit ones")
            #expect(numbers(d, r, CGRect(x: 60, y: 130, width: 120, height: 30)).allSatisfy { near($0, ref, 0.004) }, "green stays ProPhoto green")
        }
    }

    @Test func theOld8BitSRGBOutputWouldBandAndClip() throws {
        // what New Layer did before on a 16-bit ProPhoto document (proves the test above can tell)
        let p = try tempPackage()
        var d = try scene(p)
        let r = DocumentRenderer(package: p)
        let ref = numbers(d, r, CGRect(x: 200, y: 180, width: 1, height: 1))[0]
        let (_, m) = refined(d, r, decontaminate: false)
        let src = RefineEdgeDocument.source(layer: d.layers[0].id, in: d, renderer: r, maxEdge: 4096)
        try RefineEdgeDocument.newPixelLayer(.legacy(src), matte: m, asMask: false, name: "old", above: d.layers[0].id, in: &d, package: p)
        let l = levels(numbers(d, r, CGRect(x: 40, y: 50, width: 160, height: 1)))
        #expect(l.fine <= 3 * l.eight, "8-bit (the test above asks for more than 3): \(l.fine) fine levels for \(l.eight) 8-bit ones")
        #expect(!near(numbers(d, r, CGRect(x: 100, y: 140, width: 1, height: 1))[0], ref, 0.02), "8-bit sRGB clips ProPhoto green")
    }

    @Test func selectAndMaskOn8BitSRGBGivesTheOldPixels() throws {
        let p = try tempPackage()
        let d = try scene(p, space: .sRGB, bits: 8)
        let r = DocumentRenderer(package: p)
        let (px, m) = refined(d, r, decontaminate: true)
        guard case .legacy(let b) = px else { Issue.record("8-bit sRGB keeps the 8-bit picture"); return }
        let src = RefineEdgeDocument.source(layer: d.layers[0].id, in: d, renderer: r, maxEdge: 4096)
        #expect(b.pixels == RefineEdge.decontaminate(image: src, alpha: m, amount: 1, reach: max(4, RefineEdgeSettings().radius)).pixels)
        #expect(b.pixels != src.pixels, "decontaminated")
    }

    // MARK: Speed (PHOTON_PERF_CA=1 swift test --filter ContentAwareDepthTests)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTON_PERF_CA"] != nil))
    func fillSpeedOnA4000PxDocument() async throws {
        for deep in [false, true] {
            let p = try tempPackage()
            let W = 4000, H = 3000
            let space: DocColorSpace = deep ? .proPhotoRGB : .sRGB
            let canvas = DocCanvas(width: W, height: H, colorSpace: space, bitDepth: deep ? 16 : 8)
            var rng = SplitMix(seed: 9)
            let cg = Self.image16(W, H, space: space.cgSpace) { x, y in
                let n = Double(rng.int(1000)) / 1000 - 0.5
                let s = 0.3 + 0.4 * Double(x) / Double(W) + 0.1 * sin(Double(x) * 0.05) * cos(Double(y) * 0.04) + 0.03 * n
                return (s, s * 0.8 + 0.1, 0.25 + 0.2 * Double(y) / Double(H))
            }
            let src: CGImage = deep ? cg : CAImage(cgImage: cg).cgImage()!
            let layer = try DocumentFactory.imageLayer(for: src, name: "Photo", canvas: canvas, into: p)
            var d = PhotonDocument(canvas: canvas, layers: [layer])
            let r = DocumentRenderer(package: p)
            let sel = DocumentSelection.rect(CGRect(x: 1800, y: 1300, width: 400, height: 400), canvas: d.size)
            let t0 = Date()
            let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
            let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: p)
            let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: .init(), maxEdge: ContentAwareFillOp.fullQualityEdge, composite: comp,
                                                   format: canvas.pixelFormat)
            let t1 = Date()
            let res = try await ContentAwareFillOp.fill(plan, composite: comp, settings: .init(), format: canvas.pixelFormat)
            let t2 = Date()
            let id = try ContentAwareDocument.applyFill(res.patch, selection: sel, output: .newLayer, active: d.layers[0].id, in: &d, renderer: r)
            let t3 = Date()
            var assetHash = "?"
            if case .paint(let pc) = d.layer(id)?.content, let a = pc.bitmapAssetID, let b = p.bitmap(a) { assetHash = Self.hash(b) }
            print(String(format: "CA-PERF %@ plan %.2fs fill %.2fs apply %.2fs total %.2fs patch %@ asset %@",
                         deep ? "16-bit ProPhoto" : "8-bit sRGB", t1.timeIntervalSince(t0), t2.timeIntervalSince(t1), t3.timeIntervalSince(t2),
                         t3.timeIntervalSince(t0), Self.hash(res.patch.image), assetHash))
        }
    }
}
