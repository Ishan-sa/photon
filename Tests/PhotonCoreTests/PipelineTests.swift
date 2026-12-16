import Testing
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Foundation
@testable import PhotonCore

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

@Test func autoWBNeutralises() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("blue.png")
    TestImages.write(TestImages.cgImage(64, 64) { x, y in (UInt8(80 + x), UInt8(100 + y), UInt8(170)) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    let (t, tint) = AutoWhiteBalance.estimate(src, light: LightParams())
    var l = LightParams(); l.temperature = t; l.tint = tint
    let m = AutoWhiteBalance.meanRGB(src.image(light: l, maxDimension: 256))
    #expect(t > 0, "blue cast needs warming, got \(t)")
    #expect(abs(log(m.2 / m.0)) < 0.05, "log(B/R) = \(log(m.2 / m.0)), t \(t) tint \(tint)")
}

/// Scaling a warped image afterwards (preview fit, export downsizing) must scale the result,
/// not re-run the warp in the new coordinate space.
@Test func warpThenScaleKeepsGeometry() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("dot2.png")
    TestImages.write(TestImages.cgImage(400, 300) { x, y in abs(x - 150) <= 2 && abs(y - 100) <= 2 ? (255, 255, 255) : (0, 0, 0) }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var e = EditSettings(); e.transform.rotate = 5; e.transform.vertical = 40
    let out = Pipeline.render(src, e, maxDimension: nil).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
    let (w, h, p) = TestImages.pixels(out)
    #expect(w == 200 && h == 150)
    var sx = 0.0, sy = 0.0, sum = 0.0
    for y in 0..<h { for x in 0..<w {
        let v = Double(p[(y * w + x) * 4]); if v > 0.05 { sx += (Double(x) + 0.5) * v; sy += (Double(y) + 0.5) * v; sum += v }
    } }
    let want = Geometry.outputMatrix(e.transform, width: 400, height: 300).apply(150.5, 100.5)
    #expect(sum > 0)
    #expect(abs(sx / sum - want.x / 2) < 1.5 && abs(sy / sum - want.y / 2) < 1.5, "got (\(sx / sum), \(sy / sum)) want (\(want.x / 2), \(want.y / 2))")
}

/// Same as the preview does: scale, move, composite over a backdrop, crop.
@Test func warpThenPlaceKeepsGeometry() throws {
    let d = TestImages.dir()
    let url = d.appendingPathComponent("dot3.png")
    TestImages.write(TestImages.cgImage(400, 300) { x, y in
        (abs(x - 150) <= 2 && abs(y - 100) <= 2) || x < 3 ? (255, 255, 255) : (0, 0, 0)   // dot + white left column
    }, to: url)
    let src = try SourceImage(url: url, isRAW: false)
    var e = EditSettings(); e.transform.vertical = -40
    let img = Pipeline.render(src, e, maxDimension: nil)
    let s = 0.8, tx = 30.0, ty = 20.0
    let bg = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
    let placed = img.transformed(by: CGAffineTransform(scaleX: s, y: s).concatenating(CGAffineTransform(translationX: tx, y: ty)))
        .composited(over: bg).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
    let (w, h, p) = TestImages.pixels(placed)
    // image occupies x 30…350, CI y 20…260 → top-left rows 40…280
    func px(_ x: Int, _ y: Int) -> (Float, Float, Float) { let i = (y * w + x) * 4; return (p[i], p[i + 1], p[i + 2]) }
    #expect(px(10, 150).2 > 0.9 && px(10, 150).0 < 0.1, "left margin should be backdrop: \(px(10, 150))")
    #expect(px(380, 150).2 > 0.9 && px(380, 150).0 < 0.1, "right margin should be backdrop: \(px(380, 150))")
    let M = Geometry.outputMatrix(e.transform, width: 400, height: 300)
    let want = M.apply(150.5, 100.5)
    var sx = 0.0, sy = 0.0, sum = 0.0
    for y in 40..<280 { for x in 60..<350 {
        let v = Double(px(x, y).0); if v > 0.3 { sx += (Double(x) + 0.5) * v; sy += (Double(y) + 0.5) * v; sum += v }
    } }
    #expect(abs(sx / sum - (30 + want.x * s)) < 2 && abs(sy / sum - (40 + want.y * s)) < 2,
            "got (\(sx / sum), \(sy / sum)) want (\(30 + want.x * s), \(40 + want.y * s))")
    #expect(px(200, 295).2 > 0.9, "bottom margin should be backdrop")
    _ = h
}
