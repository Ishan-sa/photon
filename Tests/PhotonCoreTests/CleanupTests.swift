import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// The People and Reflections parts of Distraction Removal, and Visualize Spots.
@Suite("Distraction Removal")
struct CleanupTests {
    static func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func seen(_ x: Double, height: Double, width: Double = 0.1, sharpness: Double = 0.05, faces: Int = 0) -> PeopleCleanup.Seen {
        .init(mask: MaskPlane(w: 1, h: 1), box: CGRect(x: x - width / 2, y: 1 - height, width: width, height: height), area: width * height * 0.6, sharpness: sharpness, faces: faces)
    }

    @Test("who the photo is of stays out of it")
    func subjects() {
        // a portrait with two passers-by
        #expect(PeopleCleanup.subjects([seen(0.1, height: 0.2, width: 0.05), seen(0.5, height: 0.8, width: 0.4, faces: 1), seen(0.9, height: 0.25, width: 0.06)]) == [1])
        // a couple
        #expect(PeopleCleanup.subjects([seen(0.35, height: 0.8, width: 0.3, faces: 1), seen(0.65, height: 0.72, width: 0.3, faces: 1), seen(0.95, height: 0.3, width: 0.08)]) == [0, 1])
        // someone as tall but far out of focus isn't with them
        #expect(PeopleCleanup.subjects([seen(0.4, height: 0.8, width: 0.3), seen(0.85, height: 0.7, width: 0.25, sharpness: 0.005)]) == [0])
        // people on the pavement in front of a house: it's a photo of the house
        #expect(PeopleCleanup.subjects([seen(0.2, height: 0.15, width: 0.04), seen(0.6, height: 0.18, width: 0.05)]).isEmpty)
        #expect(PeopleCleanup.subjects([]).isEmpty)
    }

    /// A striped wall with a dark figure on it, and a red one beside it.
    private func wall(_ figures: Bool) -> CIImage {
        CIImage(cgImage: TestImages.cgImage(600, 400) { x, y in
            if figures, (280..<320).contains(x), (150..<300).contains(y) { return (30, 30, 40) }
            if figures, (340..<380).contains(x), (150..<300).contains(y) { return (220, 20, 20) }
            let v = UInt8(170 + 25 * sin(Double(x) / 6))
            return (v, v, UInt8(Double(v) * 0.9))
        })
    }

    private func person(_ id: Int, _ r: CGRect) -> FoundPerson {
        var m = MaskPlane(w: 300, h: 200)
        for y in 0..<200 { for x in 0..<300 where r.contains(CGPoint(x: x * 2 + 1, y: y * 2 + 1)) { m.v[y * 300 + x] = 1 } }
        return FoundPerson(id: id, box: CGRect(x: r.minX / 600, y: r.minY / 400, width: r.width / 600, height: r.height / 400), area: 0.02, isSubject: false, mask: m)
    }

    @Test("someone taken out leaves the wall, and nobody else is copied into the gap")
    func removes() async throws {
        let dark = person(0, CGRect(x: 280, y: 150, width: 40, height: 150)), red = person(1, CGRect(x: 340, y: 150, width: 40, height: 150))
        let (patch, at) = try await PeopleCleanup.fill(dark, others: [red], on: wall(true), engine: ContentAwareEngine())
        let whole = CGRect(x: 0, y: 0, width: 600, height: 400)
        let r = CGRect(x: at.minX * 600, y: (1 - at.maxY) * 400, width: at.width * 600, height: at.height * 400)
        let placed = CIImage(cgImage: patch).transformed(by: CGAffineTransform(scaleX: r.width / CGFloat(patch.width), y: r.height / CGFloat(patch.height))).transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY))
        let out = TestImages.srgb8(placed.composited(over: wall(true)).cropped(to: whole)), want = TestImages.srgb8(wall(false))
        var off = 0.0, reds = 0
        for y in 150..<300 { for x in 280..<320 {
            let i = (y * 600 + x) * 4
            off += abs(Double(out.p[i]) - Double(want.p[i]))
            if Int(out.p[i]) - Int(out.p[i + 1]) > 60 { reds += 1 }
        } }
        #expect(off / 6000 < 25, "off by \(off / 6000)")
        #expect(reds == 0)
        let i = (220 * 600 + 360) * 4                               // the other one is still there
        #expect(out.p[i] > 200 && out.p[i + 1] < 40)
    }

    @Test("the same person outlined twice, or in pieces, is one person")
    func twice() {
        func box(_ x: Range<Int>, _ y: Range<Int>) -> MaskPlane { MaskPlane(w: 40, h: 40, v: (0..<1600).map { x.contains($0 % 40) && y.contains($0 / 40) ? 1 : 0 }) }
        let (m, f) = PeopleCleanup.merged([box(5..<12, 5..<20), box(4..<14, 4..<36), box(25..<33, 5..<30)], [1, 0, 2])
        #expect(m.count == 2 && f == [1, 2] && m[0].sum == 320 && m[1].sum == 200)
        // side by side, a little over each other
        #expect(PeopleCleanup.merged([box(5..<15, 5..<30), box(13..<25, 5..<30)], [1, 1]).0.count == 2)
    }

    @Test("an empty wall has nobody on it")
    func nobody() {
        let c = CGColorSpace(name: CGColorSpace.sRGB)!
        for (a, b) in [(0.7, 0.8), (0.35, 0.5), (0.9, 0.95)] {
            let wall = CIFilter(name: "CILinearGradient", parameters: ["inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 1500, y: 700),
                                                                         "inputColor0": CIColor(red: a, green: a, blue: a * 0.97, colorSpace: c)!, "inputColor1": CIColor(red: b, green: b, blue: b * 0.97, colorSpace: c)!])!
                .outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 1500, height: 1000))
            #expect(PeopleCleanup.find(in: wall).isEmpty)
            #expect(DustDetector.people(in: wall).isEmpty)
        }
    }

    @Test("an outline goes round the shape")
    func outline() {
        let p = person(0, CGRect(x: 100, y: 100, width: 200, height: 100)).outline()
        let b = p.boundingBoxOfPath
        #expect(abs(b.minX - 1.0 / 6) < 0.005 && abs(b.maxX - 0.5) < 0.005 && abs(b.minY - 0.25) < 0.005 && abs(b.maxY - 0.5) < 0.005)
    }

    struct Darken: ReflectionEngine {
        let id = "test", name = "Test", workingSize = 300
        func separate(_ image: CGImage) async throws -> CGImage {
            // takes a third of the light off the left half
            let w = image.width, h = image.height
            var p = [UInt8](repeating: 0, count: w * h * 4)
            let g = CGContext(data: &p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            g.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            for y in 0..<h { for x in 0..<w / 2 { for c in 0..<3 { let i = (y * w + x) * 4 + c; p[i] = UInt8(Double(p[i]) * 0.8) } } }
            return p.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()! }
        }
    }

    @Test("a reflection engine's answer goes on a layer of its own, at the photo's own size; none comes with Photon")
    func reflections() async throws {
        #expect(ReflectionEngines.available().isEmpty)
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var scene = CleanupScenes.Scene(kind: .office, width: 600, height: 400, pixels: [Float](repeating: 0.5, count: 600 * 400 * 4), things: [], plain: [])
        for y in 0..<400 { for x in 0..<600 { let i = (y * 600 + x) * 4; let v: Float = (x / 2 + y / 2) % 2 == 0 ? 0.55 : 0.45; for c in 0..<3 { scene.pixels[i + c] = v }; scene.pixels[i + 3] = 1 } }
        let url = dir.appendingPathComponent("a.jpg")
        try scene.write(to: url, quality: 1)
        let src = try SourceImage(url: url, isRAW: false)
        let e = try await ReflectionCleanup.remove(from: src, EditSettings(), photo: url, engine: Darken())
        #expect(e.layers.map(\.name) == ["Reflections"])
        let a = DustTests.light(Pipeline.render(src, e, maxDimension: nil)), b = DustTests.light(Pipeline.render(src, EditSettings(), maxDimension: nil))
        func mean(_ p: [Float], _ x: Int) -> Float { var s: Float = 0; for y in 180..<220 { for i in x..<x + 40 { s += p[y * 600 + i] } }; return s / 1600 }
        #expect(mean(a, 100) < mean(b, 100) * 0.75 && abs(mean(a, 450) - mean(b, 450)) < 0.01)
        // the photo's own fine pattern is still there where the engine only worked at half the size
        func ripple(_ p: [Float]) -> Float { var s: Float = 0; for i in 440..<480 { s += abs(p[200 * 600 + i] - p[202 * 600 + i]) }; return s / 40 }
        #expect(ripple(a) > ripple(b) * 0.9 && ripple(b) > 0.03)
    }

    @Test("Visualize Spots draws a speck and not a plain wall; a higher threshold shows a fainter one")
    func visualize() {
        var scene = CleanupScenes.Scene(kind: .office, width: 900, height: 600, pixels: [Float](repeating: 0.8, count: 900 * 600 * 4), things: [], plain: [])
        for i in stride(from: 3, to: scene.pixels.count, by: 4) { scene.pixels[i] = 1 }
        scene.add([.init(x: 0.25, y: 0.5, radius: 0.004, blur: 0.003, depth: 0.3), .init(x: 0.75, y: 0.5, radius: 0.004, blur: 0.003, depth: 0.02)])
        func lit(_ t: Double, _ x: Double) -> Float {
            let p = DustTests.light(VisualizeSpots.apply(scene.image, threshold: t))
            var m: Float = 0
            for y in 280..<320 { for i in Int(x * 900) - 15..<Int(x * 900) + 15 { m = max(m, p[y * 900 + i]) } }
            return m
        }
        #expect(lit(50, 0.25) > 0.9 && lit(50, 0.75) < 0.1 && lit(50, 0.5) < 0.05)
        #expect(lit(85, 0.75) > 0.9 && lit(85, 0.5) < 0.05)
        #expect(lit(5, 0.25) < 0.5)
    }
}
