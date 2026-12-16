import Testing
import CoreImage
import Foundation
@testable import PhotonCore

/// 200×100 image: left half dark grey (0.2), right half light (0.8), with a black dot at (150, 50).
private func scene() -> CIImage {
    let cg = TestImages.cgImage(200, 100) { x, y in
        if abs(x - 150) <= 4 && abs(y - 50) <= 4 { return (0, 0, 0) }
        return x < 100 ? (51, 51, 51) : (204, 204, 204)
    }
    return CIImage(cgImage: cg)
}

private func px(_ img: CIImage, _ x: Int, _ y: Int) -> UInt8 {
    let p = TestImages.srgb8(img)
    return p.p[(y * p.w + x) * 4]
}

@Test func cloneCopiesFromTheOffset() {
    // paint over the dot, sampling 30 px to the right (still light grey)
    let stroke = BrushStroke(points: [CurvePoint(0.75, 0.5)], size: 0.1, hardness: 1)
    let r = Retouch(strokes: [RetouchStroke(heal: false, stroke: stroke, dx: 0.15, dy: 0)])
    let out = r.apply(to: scene())
    #expect(px(scene(), 150, 50) < 10)
    #expect(abs(Int(px(out, 150, 50)) - 204) <= 3)
    #expect(px(out, 50, 50) == px(scene(), 50, 50))      // untouched elsewhere
    #expect(out.extent == scene().extent)
}

@Test func healMatchesTheSurroundings() {
    // source is the DARK half: a clone would paste dark grey, a heal should come out light
    let stroke = BrushStroke(points: [CurvePoint(0.75, 0.5)], size: 0.1, hardness: 0.9)
    let clone = Retouch(strokes: [RetouchStroke(heal: false, stroke: stroke, dx: -0.5, dy: 0)]).apply(to: scene())
    let heal = Retouch(strokes: [RetouchStroke(heal: true, stroke: stroke, dx: -0.5, dy: 0)]).apply(to: scene())
    #expect(px(clone, 150, 50) < 70)
    #expect(abs(Int(px(heal, 150, 50)) - 204) <= 12, "healed \(px(heal, 150, 50))")
}

@Test func retouchLayerRoundTrips() throws {
    var e = EditSettings()
    e.layers = [Layer(.retouch(Retouch(strokes: [RetouchStroke(heal: true, stroke: BrushStroke(points: [CurvePoint(0.1, 0.2)], size: 0.02), dx: 0.05, dy: -0.01)])))]
    let back = try JSONDecoder().decode(EditSettings.self, from: JSONEncoder().encode(e))
    #expect(back == e)
}

@Test func spotHealPicksMatchingSurroundings() {
    // dark dot on the light half, close to the dark/light border: the source must stay light
    let cg = TestImages.cgImage(400, 200) { x, y in
        if abs(x - 230) <= 5 && abs(y - 100) <= 5 { return (0, 0, 0) }
        return x < 200 ? (40, 40, 40) : (210, 210, 210)
    }
    let img = CIImage(cgImage: cg)
    let stroke = BrushStroke(points: [CurvePoint(230.0 / 400, 0.5)], size: 0.04, hardness: 0.8)
    let off = SpotHeal.bestOffset(for: stroke, in: img)
    let srcX = 230.0 + off.x * 400, srcY = 100.0 + off.y * 200
    #expect(srcX > 215, "source at \(srcX), \(srcY)")
    #expect(hypot(off.x * 400, off.y * 200) > 12)   // not on top of the dot
    let healed = Retouch(strokes: [RetouchStroke(heal: true, stroke: stroke, dx: off.x, dy: off.y)]).apply(to: img)
    let p = TestImages.srgb8(healed)
    #expect(abs(Int(p.p[(100 * p.w + 230) * 4]) - 210) <= 12)
}
