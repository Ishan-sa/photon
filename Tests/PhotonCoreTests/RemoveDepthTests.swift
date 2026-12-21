import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// An 8-bit stand-in for an AI engine (LaMa, a cloud model): fills each row of the hole by
/// interpolating between the known pixels left and right of it, in the 8-bit numbers it was given,
/// and answers in 8 bits. A smooth ramp comes back as 1/255 stairs, colours outside 0…1 clipped.
struct StairsEngine: InpaintEngine {
    let id = "stairs", name = "Stairs", acceptsPrompt = false
    var workingSize = 2048
    let needsExactSize = false
    func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage {
        let w = image.width, h = image.height
        var img = CAImage(cgImage: image)
        let m = CAMask.from(cgImage: mask, width: w, height: h)
        for y in 0..<h {
            var x = 0
            while x < w {
                guard m[y * w + x] > 0.5 else { x += 1; continue }
                var e = x
                while e < w, m[y * w + e] > 0.5 { e += 1 }
                let l = max(0, x - 1), r = min(w - 1, e)
                for xx in x..<e {
                    let t = Float(xx - l) / Float(max(1, r - l))
                    for c in 0..<3 { img.rgb[(y * w + xx) * 3 + c] = img.rgb[(y * w + l) * 3 + c] * (1 - t) + img.rgb[(y * w + r) * 3 + c] * t }
                }
                x = e
            }
        }
        return img.cgImage()!      // 8 bits
    }
}

/// Remove (Compose and Photos) and AI fills at the picture's own precision.
struct RemoveDepthTests {
    let ca = ContentAwareDepthTests()

    /// Remove on `d` along a stroke at (x, y) canvas px, `diameter` px; the fill on a new Retouch layer.
    func remove(_ d: inout PhotonDocument, _ r: DocumentRenderer, at x: Double, _ y: Double, diameter: Double,
                engine: InpaintEngine = ContentAwareEngine(), format: DocPixelFormat) async throws -> FillPatch {
        let W = Double(d.canvas.width), H = Double(d.canvas.height)
        let stroke = BrushStroke(points: [CurvePoint(x / W, y / H)], size: diameter / W, hardness: 1)
        let patch = try await r.package.removeFill(engine: engine, composite: r.render(d, scale: 1), strokes: [stroke], prompt: nil, format: format)
        d.layers.append(DocLayer(.adjustment(.retouch(Retouch(strokes: [], fills: [patch]))), name: d.uniqueName("Retouch")))
        return patch
    }

    @Test func removeOnASixteenBitProPhotoDocumentKeepsTheStepsAndColours() async throws {
        let p = try ca.tempPackage()
        var d = try ca.scene(p)
        let r = DocumentRenderer(package: p)
        let ref = ca.numbers(d, r, CGRect(x: 200, y: 180, width: 1, height: 1))[0]
        let f = d.canvas.pixelFormat
        let a = try await remove(&d, r, at: 115, 45, diameter: 24, format: f)
        _ = try await remove(&d, r, at: 115, 150, diameter: 24, format: f)
        let stored = try #require(p.bitmap(a.file))
        #expect(stored.bitsPerComponent == 16 && DocColorSpace.matching(stored.colorSpace) == .proPhotoRGB, "the fill is stored at the document's depth and profile")
        let ramp = ca.numbers(d, r, CGRect(x: 105, y: 37, width: 20, height: 16))
        let l = ca.levels(ramp)
        #expect(ramp.allSatisfy { $0.0 > 0.39 && $0.0 < 0.46 && abs($0.1 - 0.3) < 0.01 }, "filled from the ramp")
        #expect(l.fine > 3 * l.eight, "16-bit steps survive: \(l.fine) fine levels for \(l.eight) 8-bit ones")
        let row = ca.numbers(d, r, CGRect(x: 105, y: 45, width: 20, height: 1)).map { Int(($0.0 * 65535).rounded()) }
        #expect(Set(row).count >= 12, "a value per pixel along the ramp: \(Set(row).count)")
        let green = ca.numbers(d, r, CGRect(x: 108, y: 143, width: 14, height: 14))
        #expect(green.allSatisfy { ca.near($0, ref, 0.004) }, "the out-of-sRGB green survives: \(green[0]) vs \(ref)")
    }

    @Test func removeAsBeforeWouldBandAndClip() async throws {
        // what Remove did before: 8-bit sRGB in and out (proves the test above can tell)
        let p = try ca.tempPackage()
        var d = try ca.scene(p)
        let r = DocumentRenderer(package: p)
        let ref = ca.numbers(d, r, CGRect(x: 200, y: 180, width: 1, height: 1))[0]
        let a = try await remove(&d, r, at: 115, 45, diameter: 24, format: .legacy)
        _ = try await remove(&d, r, at: 115, 150, diameter: 24, format: .legacy)
        #expect(p.bitmap(a.file)?.bitsPerComponent == 8)
        // an 8-bit sRGB fill read into ProPhoto: a few dozen values at most where the ramp had a step per pixel
        let ramp = ca.numbers(d, r, CGRect(x: 105, y: 45, width: 20, height: 1)).map { Int(($0.0 * 65535).rounded()) }
        #expect(Set(ramp).count < 8, "8-bit: \(Set(ramp).count) values along 20 px of ramp")
        #expect(!ca.near(ca.numbers(d, r, CGRect(x: 115, y: 150, width: 1, height: 1))[0], ref, 0.02), "8-bit sRGB clips ProPhoto green")
    }

    @Test func removeOnAnEightBitSRGBDocumentIsAsBefore() async throws {
        let p = try ca.tempPackage()
        var d = try ca.scene(p, space: .sRGB, bits: 8)
        let r = DocumentRenderer(package: p)
        let comp = r.render(d, scale: 1)
        let stroke = BrushStroke(points: [CurvePoint(115 / 240, 45 / 200)], size: 24 / 240, hardness: 1)
        let (old, _) = try await Remover.fill(engine: ContentAwareEngine(), composite: comp, strokes: [stroke], prompt: nil)
        let patch = try await remove(&d, r, at: 115, 45, diameter: 24, format: d.canvas.pixelFormat)
        let stored = try #require(p.bitmap(patch.file))
        #expect(stored.bitsPerComponent == 8)
        let a = Self.bytes(stored), b = Self.bytes(old)
        // (to within the PNG's straight-alpha rounding on the feathered rim)
        let worst = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(a.count == b.count && worst <= 1, "an 8-bit sRGB document's Remove makes the same pixels as before (off by \(worst))")
    }

    /// An image's pixels as 8-bit premultiplied sRGB.
    static func bytes(_ cg: CGImage) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = CGContext(data: &buf, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return buf
    }

    @Test func anAIRemoveOnASixteenBitDocumentComesBackWithoutStairs() async throws {
        let p = try ca.tempPackage()
        var d = try ca.scene(p)
        let r = DocumentRenderer(package: p)
        _ = try await remove(&d, r, at: 115, 45, diameter: 24, engine: StairsEngine(), format: d.canvas.pixelFormat)
        let row = ca.numbers(d, r, CGRect(x: 100, y: 45, width: 30, height: 1))
        let l = ca.levels(row)
        #expect(l.fine > 3 * l.eight, "AI fill re-based: \(l.fine) fine levels for \(l.eight) 8-bit ones")
        // and it follows the ramp (the stairs engine interpolates it): no step at the seam
        for (i, v) in row.enumerated() {
            let truth = 0.40 + 0.05 * Double(100 + i) / 239
            #expect(abs(v.0 - truth) < 1.2 / 255, "x \(100 + i): \(v.0) vs \(truth)")
        }
    }

    // MARK: Content-Aware Fill with an AI engine

    func aiFill(format: DocPixelFormat) async throws -> [(Double, Double, Double)] {
        let p = try ca.tempPackage()
        var d = try ca.scene(p)
        let r = DocumentRenderer(package: p)
        let sel = DocumentSelection.rect(CGRect(x: 90, y: 30, width: 60, height: 30), canvas: d.size)
        let comp = ContentAwareDocument.composite(d, upTo: nil, renderer: r)
        let grey = ContentAwareDocument.selectionImage(sel, doc: d, package: p)
        let plan = try ContentAwareFillOp.plan(selection: grey, canvas: d.size, settings: .init(), maxEdge: 400, composite: comp, format: format)
        let res = try await ContentAwareFillOp.fill(plan, composite: comp, settings: .init(), engine: StairsEngine(), format: format)
        try ContentAwareDocument.applyFill(res.patch, selection: sel, output: .newLayer, active: d.layers.last?.id, in: &d, renderer: r)
        return ca.numbers(d, r, CGRect(x: 80, y: 45, width: 80, height: 1))
    }

    @Test func contentAwareFillWithAnAIEngineIsRebasedOnTheFullPrecisionPicture() async throws {
        let row = try await aiFill(format: DocPixelFormat(space: .proPhotoRGB, bits: 16))
        let l = ca.levels(Array(row[12..<68]))
        #expect(l.fine > 3 * l.eight, "inside the fill: \(l.fine) fine levels for \(l.eight) 8-bit ones")
        for (i, v) in row.enumerated() {
            let truth = 0.40 + 0.05 * Double(80 + i) / 239
            #expect(abs(v.0 - truth) < 1.2 / 255, "x \(80 + i): \(v.0) vs \(truth)")
        }
        // the old 8-bit answer: stairs (proves the test can tell)
        let old = try await aiFill(format: .legacy)
        let lo = ca.levels(Array(old[12..<68]))
        #expect(lo.fine < 2 * lo.eight, "8-bit: \(lo.fine) fine levels for \(lo.eight) 8-bit ones")
    }

    // MARK: Photos: the pipeline's linear floats

    /// A 200×120 linear picture: a ramp from 0.2 to 0.21 across (finer than 8 bits) in the top
    /// half, a colour outside sRGB and brighter than white (1.4, 0.5, −0.05) in the bottom half.
    static let hot: (Float, Float, Float) = (1.4, 0.5, -0.05)
    func linearScene() -> CIImage {
        let w = 200, h = 120
        var buf = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            let c: (Float, Float, Float) = y < 60 ? (0.2 + 0.01 * Float(x) / 199, 0.1, 0.05) : Self.hot
            buf[i] = c.0; buf[i + 1] = c.1; buf[i + 2] = c.2
        } }
        let data = buf.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
    }

    /// `img`'s linear numbers over `rect` (top-left px), rows top first.
    func linear(_ img: CIImage, _ rect: CGRect) -> [SIMD3<Float>] {
        let H = img.extent.height
        let ci = CGRect(x: rect.minX, y: H - rect.maxY, width: rect.width, height: rect.height)
        let w = Int(rect.width), h = Int(rect.height)
        var buf = [Float](repeating: 0, count: w * h * 4)
        CIContext().render(img, toBitmap: &buf, rowBytes: w * 16, bounds: ci, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        return (0..<(w * h)).map { i in let a = max(buf[i * 4 + 3], 1e-9); return SIMD3(buf[i * 4] / a, buf[i * 4 + 1] / a, buf[i * 4 + 2] / a) }
    }

    func photoRemove(engine: InpaintEngine) async throws -> CIImage {
        let dir = TestImages.dir()
        let photo = dir.appendingPathComponent("lin.png")
        let base = linearScene()
        let strokes = [BrushStroke(points: [CurvePoint(0.5, 0.25)], size: 0.12, hardness: 1),
                       BrushStroke(points: [CurvePoint(0.5, 0.78)], size: 0.12, hardness: 1)]
        let patch = try await Remover.run(engine: engine, composite: base, strokes: strokes, prompt: nil, photo: photo)
        #expect(patch.file.hasSuffix(".exr"), "a linear fill is stored as half-float EXR")
        _ = try #require(FillStore.image(patch.file, photoPath: photo.path))
        return Retouch(strokes: [], fills: [patch]).applyFills(to: base, photoPath: photo.path).cropped(to: base.extent)
    }

    @Test func photoRemoveKeepsTheLinearNumbers() async throws {
        for engine in [ContentAwareEngine() as InpaintEngine, StairsEngine()] {
            let out = try await photoRemove(engine: engine)
            let ramp = linear(out, CGRect(x: 90, y: 30, width: 20, height: 1))
            for (i, v) in ramp.enumerated() {
                let truth = 0.2 + 0.01 * Float(90 + i) / 199
                #expect(abs(v.x - truth) < 0.0015 && abs(v.y - 0.1) < 0.002, "\(engine.id) ramp x \(90 + i): \(v) vs \(truth)")
            }
            #expect(Set(ramp.map { Int(($0.x * 65535).rounded()) }).count > 8, "\(engine.id): finer than 8-bit steps")
            let hot = linear(out, CGRect(x: 92, y: 88, width: 16, height: 10))
            #expect(hot.allSatisfy { abs($0.x - Self.hot.0) < 0.01 && abs($0.y - Self.hot.1) < 0.005 && abs($0.z - Self.hot.2) < 0.005 },
                    "\(engine.id): brighter than white and outside sRGB survives: \(hot[0])")
        }
    }

    // MARK: The pieces

    @Test func dequantizingTurnsStairsBackIntoARampAndKeepsEdges() {
        let w = 400, h = 8
        var img = CAImage(width: w, height: h)
        for y in 0..<h { for x in 0..<w {
            let v: Float = x < 300 ? 0.3 + 0.02 * Float(x) / 299 : 0.9          // a slow ramp, then an edge
            for c in 0..<3 { img.rgb[(y * w + x) * 3 + c] = (v * 255).rounded() / 255 }
        } }
        let d = PreciseInpaint.dequantize(img)
        var worst: Float = 0
        for x in 40..<260 { worst = max(worst, abs(d.rgb[(4 * w + x) * 3] - (0.3 + 0.02 * Float(x) / 299))) }
        #expect(worst < 0.6 / 255, "the ramp is back within \(worst * 255)/255")
        #expect(abs(d.rgb[(4 * w + 310) * 3] - 0.9) < 0.51 / 255, "the edge stays")
    }

    @Test func linearFillsRoundTripThroughEXR() throws {
        let dir = TestImages.dir()
        let photo = dir.appendingPathComponent("x.png")
        var img = CAImage(width: 4, height: 1)
        for (i, v) in [Float(1.3), 0.5, -0.1, 0.25].enumerated() { img.rgb[i * 3] = PreciseInpaint.encode(v); img.rgb[i * 3 + 1] = PreciseInpaint.encode(0.25) }
        let cg = try #require(PreciseInpaint.linearCGImage(img, alpha: [1, 1, 1, 0.5]))
        let name = try FillStore.save(cg, for: photo)
        #expect(name.hasSuffix(".exr"))
        let back = try #require(FillStore.image(name, photoPath: photo.path))
        let v = linear(back, CGRect(x: 0, y: 0, width: 4, height: 1))
        for (a, b) in zip(v.map(\.x), [Float(1.3), 0.5, -0.1, 0.25]) { #expect(abs(a - b) < 0.002, "\(a) vs \(b)") }
        FillStore.collectGarbage(for: photo, keeping: [])
        #expect(!FileManager.default.fileExists(atPath: FillStore.folder(for: photo).appendingPathComponent(name).path), "EXR fills are collected too")
    }
}
