import CoreImage
import Foundation
import Testing
@testable import PhotonCore

// AI masks on synthetic pictures. Vision is real here, so tests that depend on what it detects
// (people, subjects) check consistency rather than exact shapes, and skip when it finds nothing.

/// A test picture from a per-pixel closure (top-left origin, 0…255 sRGB).
private func picture(_ w: Int, _ h: Int, _ px: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CIImage {
    CIImage(cgImage: TestImages.cgImage(w, h, px))
}

/// The mask's value (red channel) per pixel, row 0 = top.
private func values(_ m: CIImage) -> (w: Int, h: Int, v: [Float]) {
    let p = TestImages.pixels(m)
    return (p.w, p.h, (0..<(p.w * p.h)).map { p.p[$0 * 4] })
}

/// Mean of the mask over a normalised rect (top-left origin).
private func mean(_ m: (w: Int, h: Int, v: [Float]), x0: Double, y0: Double, x1: Double, y1: Double) -> Float {
    var s: Float = 0, n = 0
    for y in Int(y0 * Double(m.h))..<Int(y1 * Double(m.h)) { for x in Int(x0 * Double(m.w))..<Int(x1 * Double(m.w)) { s += m.v[y * m.w + x]; n += 1 } }
    return n > 0 ? s / Float(n) : 0
}

/// Repeatable noise.
private struct Noise {
    var s: UInt64
    mutating func next() -> Int { s = s &* 6364136223846793005 &+ 1442695040888963407; return Int((s >> 33) % 256) }
}

/// Blue sky on the top 55%, darkening towards the zenith, over rough textured ground.
private func skyScene(_ w: Int, _ h: Int) -> CIImage {
    var noise = Noise(s: 7)
    var ground = [[UInt8]](repeating: [], count: w * h)
    for i in 0..<(w * h) { let n = noise.next(); ground[i] = [UInt8(60 + n / 4), UInt8(80 + n / 3), UInt8(30 + n / 6)] }
    return picture(w, h) { x, y in
        let t = Double(y) / Double(h)
        if t < 0.55 {
            let k = t / 0.55
            return (UInt8(70 + 90 * k), UInt8(130 + 70 * k), UInt8(220 + 25 * k))
        }
        let g = ground[y * w + x]
        return (g[0], g[1], g[2])
    }
}

@Suite(.serialized) struct AIMaskTests {
    @Test func skyIsTheTopNotTheGround() {
        AIMasks.skyClassifierGate = false                 // the classifier needn't take a drawing for sky
        defer { AIMasks.skyClassifierGate = true }
        let base = skyScene(400, 300)
        let m = AIMasks.render(.sky, base: base, key: "test-sky-\(UUID())")
        #expect(m.extent == base.extent)
        let v = values(m)
        #expect(mean(v, x0: 0, y0: 0, x1: 1, y1: 0.45) > 0.9)
        #expect(mean(v, x0: 0, y0: 0.65, x1: 1, y1: 1) < 0.05)
    }

    @Test func skyLinesUpAtEveryScale() {
        AIMasks.skyClassifierGate = false
        defer { AIMasks.skyClassifierGate = true }
        let key = "test-sky-scale-\(UUID())"
        let big = skyScene(1600, 1200)
        let small = big.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        let mBig = AIMasks.render(.sky, base: big, key: key)
        #expect(AIMasks.isCached(key, "sky"))
        let mSmall = AIMasks.render(.sky, base: small, key: key)        // reuses the detection
        #expect(mBig.extent == big.extent && mSmall.extent == small.extent)
        // the edge (55% down) sits at the same place in both
        let a = values(mBig.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))), b = values(mSmall)
        func edgeRow(_ m: (w: Int, h: Int, v: [Float])) -> Double {
            let x = m.w / 2
            for y in 0..<m.h where m.v[y * m.w + x] < 0.5 { return Double(y) / Double(m.h) }
            return 1
        }
        #expect(abs(edgeRow(a) - 0.55) < 0.03)
        #expect(abs(edgeRow(a) - edgeRow(b)) < 0.015)
    }

    @Test func noSkyOnAPlainBackdrop() {
        let base = picture(300, 300) { _, _ in (230, 120, 140) }
        let v = values(AIMasks.render(.sky, base: base, key: "test-backdrop-\(UUID())"))
        #expect(v.v.max() ?? 1 < 0.01)
    }

    @Test func backgroundIsTheInverseOfTheSubject() {
        // a bright orange ball on a plain grey-green wall
        let base = picture(320, 240) { x, y in
            let dx = Double(x - 160), dy = Double(y - 130)
            return dx * dx + dy * dy < 70 * 70 ? (240, 120, 30) : (90, 100, 95)
        }
        let key = "test-bg-\(UUID())"
        let bg = AIMasks.render(.background, base: base, key: key)
        #expect(bg.extent == base.extent)
        let b = values(bg)
        if let s = SubjectMasker.mask(for: base, key: key) {
            let sv = values(s)
            var worst: Float = 0
            for i in 0..<b.v.count { worst = max(worst, abs(b.v[i] + sv.v[i] - 1)) }
            #expect(worst < 0.02)
            // and it does leave the ball out when Vision finds it
            if mean(sv, x0: 0.45, y0: 0.5, x1: 0.55, y1: 0.6) > 0.5 { #expect(mean(b, x0: 0.45, y0: 0.5, x1: 0.55, y1: 0.6) < 0.5) }
        } else {
            #expect(b.v.min() ?? 0 > 0.99)                 // no subject: everything is background
        }
    }

    @Test func objectInsideTheBox() {
        // a rounded orange block on a dark, slightly noisy floor; the box is drawn loosely around it
        var noise = Noise(s: 3)
        var n = [Int](repeating: 0, count: 480 * 360)
        for i in 0..<n.count { n[i] = noise.next() / 16 }
        let base = picture(480, 360) { x, y in
            let inside = x >= 200 && x < 320 && y >= 140 && y < 240
            return inside ? (230, 130, 40) : (UInt8(40 + n[y * 480 + x]), UInt8(45 + n[y * 480 + x]), UInt8(55 + n[y * 480 + x]))
        }
        let key = "test-object-\(UUID())"
        let shape = MaskShape.object(x: 170.0 / 480, y: 115.0 / 360, w: 180.0 / 480, h: 150.0 / 360)
        let m = AIMasks.render(shape, base: base, key: key)
        #expect(m.extent == base.extent)
        let v = values(m)
        #expect(mean(v, x0: 220.0 / 480, y0: 160.0 / 360, x1: 300.0 / 480, y1: 220.0 / 360) > 0.7)   // the block
        #expect(mean(v, x0: 0, y0: 0, x1: 0.3, y1: 0.25) < 0.02)                                     // far outside the box
        #expect(mean(v, x0: 175.0 / 480, y0: 120.0 / 360, x1: 195.0 / 480, y1: 135.0 / 360) < 0.35)   // the floor inside the box
        #expect(AIMasks.isCached(key, String(format: "object|%.4f,%.4f,%.4f,%.4f", 170.0 / 480, 115.0 / 360, 180.0 / 480, 150.0 / 360)))
    }

    @Test func objectFallbackFillsAPlainBox() {
        // nothing for Vision to find: the edge-aware fill still selects within the box only
        let base = picture(300, 200) { x, _ in x < 150 ? (200, 200, 200) : (60, 60, 60) }
        let m = values(AIMasks.render(.object(x: 0.1, y: 0.2, w: 0.3, h: 0.5), base: base, key: "test-fill-\(UUID())"))
        #expect(mean(m, x0: 0.15, y0: 0.3, x1: 0.35, y1: 0.6) > 0.5)
        #expect(mean(m, x0: 0.6, y0: 0, x1: 1, y1: 1) < 0.02)
    }

    @Test func degenerateBoxesGiveAnEmptyMask() {
        let base = skyScene(200, 150)
        for shape in [MaskShape.object(x: 1.2, y: 0.5, w: 0.3, h: 0.3), .object(x: 0.5, y: 0.5, w: 0, h: 0.2)] {
            let m = AIMasks.render(shape, base: base, key: "test-degenerate")
            #expect(m.extent == base.extent)
            #expect(values(m).v.max() ?? 1 == 0)
        }
    }

    @Test func peopleWithoutPeople() {
        let base = skyScene(320, 240)
        let key = "test-people-\(UUID())"
        let found = AIMasks.detectPeople(in: base, key: key)
        guard found.isEmpty else { return }                   // Vision saw a person in the drawing: nothing to check
        let m = AIMasks.render(.people(PeopleSelection(parts: [.body, .face, .hair])), base: base, key: key)
        #expect(m.extent == base.extent)
        #expect(values(m).v.max() ?? 1 == 0)
        #expect(AIMasks.isCached(key, "peopleScene"))           // Vision ran once for the sheet and the mask
    }

    @Test func masksKeepAnOffsetExtent() {
        AIMasks.skyClassifierGate = false
        defer { AIMasks.skyClassifierGate = true }
        let base = skyScene(300, 200).transformed(by: CGAffineTransform(translationX: 40, y: 25))
        for shape in [MaskShape.sky, .object(x: 0.2, y: 0.2, w: 0.5, h: 0.5), .background] {
            #expect(AIMasks.render(shape, base: base, key: "test-offset-\(UUID())").extent == base.extent)
        }
    }

    @Test func peopleSelectionRoundTrips() throws {
        let s = PeopleSelection(people: [0, 2], parts: [.face, .teeth])
        let back = try JSONDecoder().decode(PeopleSelection.self, from: JSONEncoder().encode(s))
        #expect(back == s)
        #expect(PersonPart.allCases.map(\.label).count == Set(PersonPart.allCases.map(\.label)).count)
    }
}

@Test func rasterHelpers() {
    var p = MaskPlane(w: 20, h: 10, fill: 0.5)
    #expect(p.boxBlur(3).v.allSatisfy { abs($0 - 0.5) < 1e-5 })
    p.v = (0..<200).map { $0 % 20 < 10 ? 0 : 1 }
    let g = p.guided(by: p, r: 2, eps: 1e-4)
    #expect(g.v.allSatisfy { $0 >= 0 && $0 <= 1 })
    #expect(abs(g[2, 5] - 0) < 0.05 && abs(g[17, 5] - 1) < 0.05)          // a sharp guide keeps the edge
    let c = MaskPlane.components(p.v.map { $0 > 0.5 }, 20, 10)
    #expect(c.size == [100] && c.touchesTop == [true])
    #expect(p.dilated(1)[9, 5] == 1 && p.eroded(1)[10, 5] == 0)
    let poly = MaskPlane.polygons([[CGPoint(x: 2, y: 2), CGPoint(x: 8, y: 2), CGPoint(x: 8, y: 8), CGPoint(x: 2, y: 8)]], w: 20, h: 10)
    #expect(poly[5, 5] == 1 && poly[15, 5] == 0 && poly[5, 1] == 0)        // row 0 = top
}
