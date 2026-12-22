import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Box Blur, Motion Blur and Mosaic against averages worked out here, and the look filters saved
/// before they were exact keep.
struct ExactBlursTests {
    static let w = 97, h = 71
    /// Noise with a transparent corner, premultiplied.
    static let pixels: [Float] = {
        var seed: UInt64 = 11, v = [Float](repeating: 0, count: w * h * 4)
        func random() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
        for i in 0..<(w * h) { let a: Float = i % w > 80 && i / w < 12 ? 0 : 1; for c in 0..<3 { v[i * 4 + c] = random() * a }; v[i * 4 + 3] = a }
        return v
    }()
    static let ctx = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false])
    static let extent = CGRect(x: 0, y: 0, width: w, height: h)
    static let image = CIImage(bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil)

    static func read(_ i: CIImage, _ e: CGRect = extent) -> [Float] {
        var o = [Float](repeating: 0, count: Int(e.width * e.height) * 4)
        ctx.render(i, toBitmap: &o, rowBytes: Int(e.width) * 16, bounds: e, format: .RGBAf, colorSpace: nil)
        return o
    }

    func run(_ f: SmartFilter, bounds: CGRect = extent) -> [Float] {
        Self.read(SmartFilterEngine.run(f, Self.image, SmartFilterContext(scale: 1, extent: Self.extent, bounds: bounds)).cropped(to: Self.extent))
    }

    /// The input as the engine extends it: its border is the pixel one in, repeated outwards.
    static func at(_ x: Int, _ y: Int, _ c: Int) -> Float { pixels[(min(max(y, 1), h - 2) * w + min(max(x, 1), w - 2)) * 4 + c] }

    func largest(_ a: [Float], _ f: (Int, Int, Int) -> Float) -> Float {
        var m: Float = 0
        for y in 0..<Self.h { for x in 0..<Self.w { for c in 0..<4 { m = max(m, abs(a[(y * Self.w + x) * 4 + c] - f(x, y, c))) } } }
        return m
    }

    @Test(arguments: [1, 2, 4, 10, 25]) func boxBlurIsTheMeanOfTheBox(_ r: Int) {
        let off = largest(run(SmartFilter(.boxBlur, ["radius": Double(r)]))) { x, y, c in
            var s = 0.0
            for j in -r...r { for i in -r...r { s += Double(Self.at(x + i, y + j, c)) } }
            return Float(s / Double((2 * r + 1) * (2 * r + 1)))
        }
        #expect(off < 0.001, "radius \(r): off by \(off)")
    }

    @Test(arguments: [2, 3, 8, 9, 13, 60]) func mosaicCellsAreTheirPixelsMean(_ cell: Int) {
        let w = Self.w, h = Self.h, px = Self.pixels
        let off = largest(run(SmartFilter(.mosaic, ["cell": Double(cell)]))) { x, y, c in
            let x0 = x / cell * cell, y0 = y / cell * cell
            var s = 0.0, n = 0.0
            for j in y0..<min(y0 + cell, h) { for i in x0..<min(x0 + cell, w) { s += Double(px[(j * w + i) * 4 + c]); n += 1 } }
            return Float(s / n)
        }
        #expect(off < 0.001, "cell \(cell): off by \(off)")
    }

    /// The cells start at the layer's own corner, wherever it is on the canvas.
    @Test func mosaicStartsAtTheLayersCorner() {
        let b = CGRect(x: 5, y: 0, width: 60, height: CGFloat(Self.h - 7))                       // 7 rows down from the top
        let o = run(SmartFilter(.mosaic, ["cell": 10]), bounds: b)
        func same(_ a: (Int, Int), _ b: (Int, Int)) -> Bool { (0..<3).allSatisfy { abs(o[(a.1 * Self.w + a.0) * 4 + $0] - o[(b.1 * Self.w + b.0) * 4 + $0]) < 1e-5 } }
        #expect(same((5, 7), (14, 16)) && !same((4, 7), (5, 7)) && !same((5, 6), (5, 7)) && !same((14, 16), (15, 16)))
    }

    @Test(arguments: [3, 20, 21, 64]) func motionBlurIsAnEvenStreak(_ d: Int) {
        let off = largest(run(SmartFilter(.motionBlur, ["distance": Double(d), "angle": 0]))) { x, y, c in
            // `d` px centred on the pixel: an even length covers half of the pixel at either end
            let k = d / 2
            var s = 0.0
            for i in -k...k { s += Double(Self.at(x + i, y, c)) * (d % 2 == 0 && abs(i) == k ? 0.5 : 1) }
            return Float(s / Double(d))
        }
        #expect(off < (d <= 24 ? 0.001 : 0.03), "distance \(d): off by \(off)")                  // long ones are put together from steps
    }

    /// Reduced previews: the same picture as the full render scaled down.
    @Test func previewsLookLikeTheExport() {
        let smooth = Self.image.clampedToExtent().applyingGaussianBlur(sigma: 4).cropped(to: Self.extent)
        let half = CGRect(x: 0, y: 0, width: 48, height: 35)
        func small(_ i: CIImage) -> [Float] { Self.read(i.clampedToExtent().applyingFilter("CIBoxBlur", parameters: ["inputRadius": 3]).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5)), half) }
        let input = smooth.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5)).cropped(to: half)
        for f in [SmartFilter(.boxBlur, ["radius": 5]), SmartFilter(.motionBlur, ["distance": 15, "angle": 30])] {
            let a = small(SmartFilterEngine.run(f, smooth, SmartFilterContext(scale: 1, extent: Self.extent, bounds: Self.extent)).cropped(to: Self.extent))
            let b = Self.read(SmartFilterEngine.run(f, input, SmartFilterContext(scale: 0.5, extent: half, bounds: half)).cropped(to: half), half)
            var worst: Float = 0, at = ""
            for y in 6..<29 { for x in 6..<42 { for c in 0..<3 { let i = (y * 48 + x) * 4 + c, d = abs(a[i] - b[i]); if d > worst { worst = d; at = "\(x),\(y): \(a[i]) and \(b[i])" } } } }
            #expect(worst < 0.02, "\(f.kind.label): \(worst) at \(at)")
        }
    }

    @Test func aFilterSavedBeforeKeepsItsLook() throws {
        for (kind, v) in [(SmartFilterKind.boxBlur, ["radius": 9.0]), (.mosaic, ["cell": 12]), (.motionBlur, ["distance": 20, "angle": 15])] {
            let new = SmartFilter(kind, v)
            // as it was written then: without a version
            var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(new)) as? [String: Any])
            #expect(json.removeValue(forKey: "version") as? Int == SmartFilter.currentVersion)
            let old = try JSONDecoder().decode(SmartFilter.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(old.hasOldLook && !new.hasOldLook && old.values == new.values)
            let was: CIImage = {
                let c = SmartFilterEngine.edge(Self.image, Self.extent)
                switch kind {
                case .boxBlur: return c.applyingFilter("CIBoxBlur", parameters: ["inputRadius": 9])
                case .motionBlur: return c.applyingFilter("CIMotionBlur", parameters: ["inputRadius": 10, "inputAngle": 15 * Double.pi / 180])
                default: return c.applyingFilter("CIBoxBlur", parameters: ["inputRadius": 6]).applyingFilter("CIPixellate", parameters: ["inputCenter": CIVector(x: 0, y: CGFloat(Self.h)), "inputScale": 12])
                }
            }()
            #expect(run(old) == Self.read(was.cropped(to: Self.extent)), "\(kind.label) as it was")
            #expect(run(old) != run(new))
            // saved again it stays old; updating it makes it today's
            let again = try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(old))
            #expect(again == old && again.hasOldLook)
            #expect(try run(SmartFilterParams.apply([("exact", "on")], to: old)) == run(new))
        }
        // the others work as they did: nothing to keep
        #expect(!(try JSONDecoder().decode(SmartFilter.self, from: Data(#"{"kind":"gaussianBlur"}"#.utf8))).hasOldLook)
    }
}
