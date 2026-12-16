import Testing
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Foundation
@testable import StudioCore

@Test func toneKernelZeroIsIdentity() {
    let cg = TestImages.cgImage(64, 64) { x, y in (UInt8(x * 4), UInt8(y * 4), UInt8((x + y) * 2)) }
    let img = CIImage(cgImage: cg)
    let k = Kernels.tone.apply(extent: img.extent, arguments: [img, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0])!
    let a = TestImages.srgb8(img).p, b = TestImages.srgb8(k).p
    let maxDiff = zip(a, b).map { abs(Int($0) - Int($1)) }.max()!
    #expect(maxDiff <= 1)
}

@Test func toneKernelExposure() {
    let img = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!)
        .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    var l = LightParams(); l.exposure = 1
    let out = Pipeline.tone(img, l, exposureInKernel: true)
    let v = TestImages.pixels(out).p[0]
    #expect(abs(v - 0.36) / 0.36 < 0.02, "got \(v)")
}

@Test func warmerIsWarmer() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("gray.png")
    TestImages.write(TestImages.cgImage(40, 40) { _, _ in (128, 128, 128) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var l = LightParams(); l.temperature = 50
    let p = TestImages.pixels(src.image(light: l, maxDimension: nil)).p
    #expect(p[0] / p[2] > 1.05, "R/B = \(p[0] / p[2])")
}

@Test func warpMatchesHomography() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("dot.png")
    // white 3×3 dot centred on pixel (150,100) of a 400×300 black image
    TestImages.write(TestImages.cgImage(400, 300) { x, y in abs(x - 150) <= 1 && abs(y - 100) <= 1 ? (255, 255, 255) : (0, 0, 0) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var e = EditSettings(); e.transform.rotate = 5; e.transform.vertical = 40
    let out = Pipeline.render(src, e, maxDimension: nil)
    let (w, h, p) = TestImages.pixels(out)
    var sx = 0.0, sy = 0.0, sum = 0.0
    for y in 0..<h { for x in 0..<w {
        let v = Double(p[(y * w + x) * 4])
        if v > 0.05 { sx += (Double(x) + 0.5) * v; sy += (Double(y) + 0.5) * v; sum += v }
    } }
    let M = Geometry.outputMatrix(e.transform, width: 400, height: 300)
    let want = M.apply(150.5, 100.5)
    #expect(sum > 0)
    #expect(abs(sx / sum - want.x) < 1.5 && abs(sy / sum - want.y) < 1.5, "got (\(sx / sum), \(sy / sum)) want (\(want.x), \(want.y))")
}

@Test func orientedSourceSize() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("rot.jpg")
    TestImages.write(TestImages.cgImage(300, 200) { _, _ in (10, 20, 30) }, to: url, type: .jpeg,
                     props: [kCGImagePropertyOrientation: 6])
    let src = try SourceImage(url: url, isRAW: false)
    #expect(src.size == CGSize(width: 200, height: 300))
    let img = Pipeline.render(src, EditSettings(), maxDimension: nil)
    #expect(img.extent.size == CGSize(width: 200, height: 300))
}

@Test func cropUsesTopLeftCoordinates() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("half.png")
    // top half red, bottom half blue
    TestImages.write(TestImages.cgImage(100, 100) { _, y in y < 50 ? (255, 0, 0) : (0, 0, 255) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var e = EditSettings(); e.crop = CropRect(x: 0, y: 0, w: 1, h: 0.4)
    let out = Pipeline.render(src, e, maxDimension: nil)
    #expect(out.extent.size == CGSize(width: 100, height: 40))
    let p = TestImages.srgb8(out).p
    #expect(p[0] > 200 && p[2] < 50)   // red
}

@Test func positiveTintIsMagenta() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("gray.png")
    TestImages.write(TestImages.cgImage(40, 40) { _, _ in (128, 128, 128) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var l = LightParams(); l.tint = 50
    let p = TestImages.pixels(src.image(light: l, maxDimension: nil)).p
    #expect((p[0] + p[2]) / 2 / p[1] > 1.03, "magenta ratio \((p[0] + p[2]) / 2 / p[1])")
}
