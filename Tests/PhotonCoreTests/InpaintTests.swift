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

// MARK: - Review fixes

private func greyPhoto(_ name: String, _ w: Int = 400, _ h: Int = 200) throws -> (URL, SourceImage) {
    let dir = TestImages.dir()
    let photo = dir.appendingPathComponent(name)
    TestImages.write(TestImages.cgImage(w, h) { _, _ in (128, 128, 128) }, to: photo)
    return (photo, try SourceImage(url: photo, isRAW: false))
}

private func greenAt(_ img: CIImage, _ x: Int, _ y: Int) -> Bool {
    let p = TestImages.srgb8(img); let i = (y * p.w + x) * 4
    return p.p[i + 1] > 200 && p.p[i] < 80
}

@Test func fillsStayOnTheirOwnPhoto() async throws {
    let (a, srcA) = try greyPhoto("a.png")
    let (_, srcB) = try greyPhoto("b.png")
    let stroke = BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.1, hardness: 1)
    let patch = try await Remover.run(engine: GreenEngine(), composite: Pipeline.render(srcA, EditSettings(), maxDimension: nil, crop: false),
                                      strokes: [stroke], prompt: nil, photo: a)
    var e = EditSettings()
    e.layers = [Layer(.retouch(Retouch(strokes: [], fills: [patch])))]
    #expect(greenAt(Pipeline.render(srcA, e, maxDimension: nil), 200, 100))
    #expect(!greenAt(Pipeline.render(srcB, e, maxDimension: nil), 200, 100), "another photo must not show A's fill")
    // copy/paste: fills don't travel, and an emptied Retouch layer is dropped
    #expect(e.pasting(onto: EditSettings()).layers.isEmpty)
}

@Test func fillCoversTheSoftEdgeOfTheBrush() async throws {
    let (a, src) = try greyPhoto("c.png", 1200, 800)
    // big soft brush, engine working much smaller than the area: the rim must still be filled
    let stroke = BrushStroke(points: [CurvePoint(0.5, 0.5)], size: 0.4, hardness: 0.5)
    let patch = try await Remover.run(engine: GreenEngine(), composite: Pipeline.render(src, EditSettings(), maxDimension: nil, crop: false),
                                      strokes: [stroke], prompt: nil, photo: a)
    var e = EditSettings()
    e.layers = [Layer(.retouch(Retouch(strokes: [], fills: [patch])))]
    let out = TestImages.srgb8(Pipeline.render(src, e, maxDimension: nil))
    let r = 0.2 * 1200.0
    for f in [0.5, 0.85, 0.95] {
        let x = Int(600 + r * f), i = (400 * out.w + x) * 4
        // wherever the patch shows, it shows the engine's fill (green), never stretched original grey
        let g = Int(out.p[i + 1]), red = Int(out.p[i])
        #expect(g >= red, "at \(f) of the radius: r \(red) g \(g)")
    }
}

@Test func rotatingTurnsMasksAndFills() async throws {
    let (a, src) = try greyPhoto("d.png", 400, 200)
    let stroke = BrushStroke(points: [CurvePoint(0.2, 0.3)], size: 0.06, hardness: 1)   // near the top-left
    let patch = try await Remover.run(engine: GreenEngine(), composite: Pipeline.render(src, EditSettings(), maxDimension: nil, crop: false),
                                      strokes: [stroke], prompt: nil, photo: a)
    var e = EditSettings()
    var l = Layer(.retouch(Retouch(strokes: [], fills: [patch])))
    l.mask = Mask(base: 0, items: [MaskItem(.add, .radial(cx: 0.2, cy: 0.3, rx: 0.1, ry: 0.2, feather: 0))])
    e.layers = [l]
    let r = e.rotated(clockwise: true, sourceSize: src.size)
    // (x, y) → (1 − y, x): the spot moves to the top-right of the 200×400 portrait
    let out = Pipeline.render(src, r, maxDimension: nil)
    #expect(out.extent.size == CGSize(width: 200, height: 400))
    #expect(greenAt(out, Int((1 - 0.3) * 200), Int(0.2 * 400)), "fill follows the turn")
    #expect(!greenAt(out, Int(0.2 * 200), Int(0.3 * 400)))
    if case .radial(let cx, let cy, let rx, let ry, _) = r.layers[0].mask!.items[0].shape {
        #expect(abs(cx - 0.7) < 1e-9 && abs(cy - 0.2) < 1e-9 && rx == 0.2 && ry == 0.1)
    } else { Issue.record("mask shape changed kind") }
    // four turns bring everything back
    var back = e
    for _ in 0..<4 { back = back.rotated(clockwise: true, sourceSize: src.size) }
    if case .radial(let cx, let cy, let rx, let ry, _) = back.layers[0].mask!.items[0].shape {
        #expect(abs(cx - 0.2) < 1e-9 && abs(cy - 0.3) < 1e-9 && abs(rx - 0.1) < 1e-9 && abs(ry - 0.2) < 1e-9)
    }
}

@Test func oneBadRetouchEntryDoesNotDropTheRest() throws {
    let good = RetouchStroke(heal: true, stroke: BrushStroke(points: [CurvePoint(0.1, 0.1)], size: 0.02), dx: 0.1, dy: 0)
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Retouch(strokes: [good, good]))) as! [String: Any]
    var strokes = json["strokes"] as! [Any]
    strokes.insert(["nonsense": true], at: 1)
    json["strokes"] = strokes
    let back = try JSONDecoder().decode(Retouch.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(back.strokes.count == 2)
}
