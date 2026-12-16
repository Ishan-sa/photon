import Testing
import CoreImage
import Foundation
@testable import PhotonCore

/// White 3×3 dot at (dx, dy) of a w×h black PNG.
private func dotSource(_ w: Int, _ h: Int, _ dx: Int, _ dy: Int) throws -> SourceImage {
    let url = TestImages.dir().appendingPathComponent("dot.png")
    TestImages.write(TestImages.cgImage(w, h) { x, y in abs(x - dx) <= 1 && abs(y - dy) <= 1 ? (255, 255, 255) : (0, 0, 0) }, to: url)
    return try SourceImage(url: url, isRAW: false)
}

/// Top-left coordinates of the brightest pixel.
private func brightest(_ img: CIImage) -> (x: Int, y: Int) {
    let px = TestImages.srgb8(img)
    var best = (0, 0, -1)
    for y in 0..<px.h { for x in 0..<px.w where Int(px.p[(y * px.w + x) * 4]) > best.2 { best = (x, y, Int(px.p[(y * px.w + x) * 4])) } }
    return (best.0, best.1)
}

@Test func rotateClockwiseMovesTopLeftToTopRight() throws {
    let src = try dotSource(400, 300, 50, 40)
    var e = EditSettings(); e.quarterTurns = 1
    let out = Pipeline.render(src, e, maxDimension: nil)
    #expect(out.extent == CGRect(x: 0, y: 0, width: 300, height: 400))
    let p = brightest(out)
    // (x, y) in W×H → (H − 1 − y, x) after a clockwise turn
    #expect(abs(p.x - (300 - 1 - 40)) <= 1 && abs(p.y - 50) <= 1, "got \(p)")
    #expect(Pipeline.outputSize(src, e) == CGSize(width: 300, height: 400))
}

@Test func fourTurnsAreIdentityAndLeftUndoesRight() throws {
    let size = CGSize(width: 400, height: 300)
    var e = EditSettings()
    e.guides = [Guide(x1: 10, y1: 20, x2: 30, y2: 250)]
    var r = e
    for _ in 0..<4 { r = r.rotated(clockwise: true, sourceSize: size) }
    #expect(r.quarterTurns == 0 && r.guides == e.guides)
    let back = e.rotated(clockwise: true, sourceSize: size).rotated(clockwise: false, sourceSize: size)
    #expect(back.quarterTurns == 0 && back.guides == e.guides)
    #expect(e.rotated(clockwise: false, sourceSize: size).quarterTurns == 3)
}

@Test func guidesTurnWithThePhoto() throws {
    let src = try dotSource(400, 300, 50, 40)
    var e = EditSettings()
    e.guides = [Guide(x1: 50, y1: 40, x2: 50, y2: 200)]
    for cw in [true, false] {
        let r = e.rotated(clockwise: cw, sourceSize: src.size)
        let p = brightest(Pipeline.render(src, r, maxDimension: nil))
        // the guide's first endpoint still sits on the dot (within pixel-centre rounding)
        #expect(abs(Double(p.x) + 0.5 - r.guides[0].x1) <= 1.5 && abs(Double(p.y) + 0.5 - r.guides[0].y1) <= 1.5,
                "cw \(cw): dot \(p), guide \(r.guides[0])")
        #expect(r.guides[0].isVertical == false)
    }
}

@Test func rotationSurvivesSidecarAndCountsAsEdit() throws {
    var e = EditSettings(); e.quarterTurns = 3
    #expect(!e.isDefault)
    let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(back.quarterTurns == 3)
    let old = try JSONDecoder().decode(EditSettings.self, from: Data(#"{"version":1}"#.utf8))
    #expect(old.quarterTurns == 0)
}
