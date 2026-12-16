import Testing
import CoreImage
import Foundation
@testable import PhotonCore

private func stripes(_ w: Int, _ h: Int, hole: CGRect?) -> CGImage {
    TestImages.cgImage(w, h) { x, y in
        if let hole, hole.contains(CGPoint(x: x, y: y)) { return (255, 0, 0) }      // the "object"
        let v: UInt8 = (x / 6) % 2 == 0 ? 40 : 200
        return (v, v, UInt8(120))
    }
}

private func maskImage(_ w: Int, _ h: Int, _ r: CGRect) -> CGImage {
    TestImages.cgImage(w, h) { x, y in r.contains(CGPoint(x: x, y: y)) ? (255, 255, 255) : (0, 0, 0) }
}

private func rgb(_ cg: CGImage) -> [UInt8] {
    let w = cg.width, h = cg.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return buf
}

@Test func contentAwareContinuesTheTexture() async throws {
    let w = 128, h = 96
    let hole = CGRect(x: 50, y: 30, width: 24, height: 30)
    let input = stripes(w, h, hole: hole)
    let truth = rgb(stripes(w, h, hole: nil))
    let t0 = Date()
    let out = rgb(try await ContentAwareEngine(workingSize: 128).inpaint(image: input, mask: maskImage(w, h, hole.insetBy(dx: -1, dy: -1)), prompt: nil))
    let secs = Date().timeIntervalSince(t0)
    var err = 0.0, red = 0, n = 0
    for y in Int(hole.minY)..<Int(hole.maxY) { for x in Int(hole.minX)..<Int(hole.maxX) {
        let i = (y * w + x) * 4
        err += abs(Double(out[i]) - Double(truth[i])); n += 1
        if out[i] > 200 && out[i + 1] < 60 { red += 1 }
    } }
    err /= Double(n)
    #expect(red == 0, "object still visible")
    #expect(err < 45, "mean error \(err) (flat average would be ~80)")
    // outside the hole nothing changes
    let i = (5 * w + 5) * 4
    #expect(out[i] == truth[i])
    print("content-aware 128×96: \(String(format: "%.2f", secs)) s, error \(err)")
}

/// An engine that paints the hole solid green: checks the plumbing, not the fill.
private struct GreenEngine: InpaintEngine {
    let id = "green", name = "Green", acceptsPrompt = false, workingSize = 64, needsExactSize = false
    func inpaint(image: CGImage, mask: CGImage, prompt: String?) async throws -> CGImage {
        let w = image.width, h = image.height
        let m = rgb(mask), src = rgb(image)
        return TestImages.cgImage(w, h) { x, y in
            let i = (y * w + x) * 4
            return m[i] > 127 ? (0, 255, 0) : (src[i], src[i + 1], src[i + 2])
        }
    }
}

@Test func removePatchLandsOnTheSelection() async throws {
    let dir = TestImages.dir()
    let photo = dir.appendingPathComponent("p.png")
    TestImages.write(TestImages.cgImage(400, 200) { _, _ in (128, 128, 128) }, to: photo)
    let src = try SourceImage(url: photo, isRAW: false)
    let base = Pipeline.render(src, EditSettings(), maxDimension: nil, crop: false)
    let stroke = BrushStroke(points: [CurvePoint(0.25, 0.5), CurvePoint(0.3, 0.5)], size: 0.05, hardness: 1)
    let patch = try await Remover.run(engine: GreenEngine(), composite: base, strokes: [stroke], prompt: nil, photo: photo)
    #expect(FileManager.default.fileExists(atPath: FillStore.folder(for: photo).appendingPathComponent(patch.file).path))
    var e = EditSettings()
    e.layers = [Layer(.retouch(Retouch(strokes: [], fills: [patch])))]
    let out = TestImages.srgb8(Pipeline.render(src, e, maxDimension: nil))
    func g(_ x: Int, _ y: Int) -> (UInt8, UInt8) { let i = (y * out.w + x) * 4; return (out.p[i], out.p[i + 1]) }
    #expect(g(110, 100).1 > 200 && g(110, 100).0 < 60, "inside the stroke is filled")
    #expect(g(300, 100) == (128, 128), "far away is untouched")
    #expect(g(110, 20) == (128, 128), "above the stroke is untouched")
    // the hidden fill folder is skipped by the photo scanner
    #expect(try PhotoScanner.scan(dir).map(\.master.lastPathComponent) == ["p.png"])
}
