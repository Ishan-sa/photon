import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

struct FocusAreaTests {
    /// Sharp checks in a circle (centre 180, 120, radius 66) on soft shapes, 360 × 240.
    static func scene(grain: Double = 0, sharpAll: Bool = false) -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: 360 * 240 * 4), seed: UInt64 = 7
        func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) * 2 - 1 }
        for y in 0..<240 { for x in 0..<360 {
            let X = Double(x), Y = Double(y), i = (y * 360 + x) * 4
            var c = 110 + 50 * sin(X / 21) * cos(Y / 23)
            if sharpAll || hypot(X - 180, Y - 120) < 66 { c = (x / 11 + y / 11) % 2 == 0 ? 205 : 60 }
            let e = grain > 0 ? (random() + random() + random()) * grain * 255 : 0
            for k in 0..<3 { px[i + k] = UInt8(max(0, min(255, c + e))) }
        } }
        return RGBABitmap(width: 360, height: 240, pixels: px)
    }

    static func overlap(_ m: SelectionMatte) -> Double {
        var both = 0, any = 0
        for y in 0..<m.height { for x in 0..<m.width {
            let a = m[x, y] > 0.5, b = hypot(Double(x) - 180, Double(y) - 120) < 66
            if a && b { both += 1 }
            if a || b { any += 1 }
        } }
        return Double(both) / Double(max(1, any))
    }

    @Test func autoFindsTheSharpPart() {
        let p = Self.scene()
        #expect(Self.overlap(FocusArea(p).select(FocusAreaSettings(), picture: p, canvasWidth: 360)) > 0.9)
    }

    /// Grain hides how soft the surroundings are, so the edge spreads a little; it isn't detail itself,
    /// and dark patches far off aren't taken for the dark checks.
    @Test func grainIsNotDetail() {
        let p = Self.scene(grain: 0.03), m = FocusArea(p).select(FocusAreaSettings(), picture: p, canvasWidth: 360)
        #expect(Self.overlap(m) > 0.8)
        #expect(m[180, 120] > 0.9)
        #expect([m[20, 20], m[340, 20], m[20, 220], m[340, 220]].allSatisfy { $0 < 0.1 })
    }

    /// An edge blurred by a known amount reads as that amount.
    @Test(arguments: [1.5, 3.0]) func measuresTheBlur(sigma: Double) {
        var l = Plane(w: 200, h: 100)
        for y in 0..<100 { for x in 100..<200 { l.v[y * 200 + x] = 1 } }
        let e = FocusArea.edges(FocusArea.gaussian(l, sigma), cell: 4, gridWidth: 50, by: 1).map { Double($0.sigma) }.sorted()
        #expect(!e.isEmpty)
        #expect(abs(e[e.count / 2] - sigma) < 0.35)
    }

    @Test func measuresGrain() {
        // soft shading isn't grain
        func l(_ g: Double) -> Double {
            let p = Self.scene(grain: g)
            var l = Plane(w: p.width, h: p.height)
            for i in l.v.indices { l.v[i] = Float(p.pixels[i * 4]) / 255 }
            return FocusArea.measureNoise(l)
        }
        #expect(l(0) < 0.006)
        #expect(abs(l(0.03) - 0.03) < 0.008)
    }

    @Test func aHigherRangeSelectsMore() {
        let p = Self.scene(), f = FocusArea(p)
        let n = [0.0, 2, 7.5].map { f.select(FocusAreaSettings(range: $0), picture: p, canvasWidth: 360).selectedCount }
        #expect(n[0] <= n[1] && n[1] <= n[2])
        #expect(n[0] < n[2])
    }

    @Test func allSharpIsAllSelectedAndPlainIsNot() {
        let p = Self.scene(sharpAll: true)
        #expect(FocusArea(p).select(FocusAreaSettings(), picture: p, canvasWidth: 360).selectedCount > 360 * 240 * 95 / 100)
        let plain = RGBABitmap(width: 120, height: 80, pixels: [UInt8](repeating: 128, count: 120 * 80 * 4))
        #expect(FocusArea(plain).select(FocusAreaSettings(), picture: plain, canvasWidth: 120).isEmpty)
    }

    /// Strokes are canvas px, whatever size the picture is worked at; later ones win.
    @Test func strokesDecide() {
        let p = Self.scene(), f = FocusArea(p)
        let add = FocusAreaStroke(points: [CGPoint(x: 60, y: 60), CGPoint(x: 120, y: 60)], radius: 30)
        let cut = FocusAreaStroke(points: [CGPoint(x: 360, y: 240)], radius: 60, subtract: true)
        let m = f.select(FocusAreaSettings(), picture: p, canvasWidth: 720, strokes: [add, cut])
        #expect(m[45, 30] == 1 && m[180, 120] == 0)
        let back = FocusAreaStroke(points: [CGPoint(x: 360, y: 240)], radius: 60)
        #expect(f.select(FocusAreaSettings(), picture: p, canvasWidth: 720, strokes: [cut, back])[180, 120] == 1)
    }

    @Test func softenEdgeWidensTheEdge() {
        let p = Self.scene(), f = FocusArea(p)
        func partly(_ soft: Bool) -> Int { f.select(FocusAreaSettings(softenEdge: soft), picture: p, canvasWidth: 360).values.filter { $0 > 0.02 && $0 < 0.98 }.count }
        #expect(partly(true) > partly(false))
    }

    @Test func tinyPicturesAreFine() {
        for (w, h) in [(1, 1), (3, 2), (1, 40), (60, 5)] {
            let p = RGBABitmap(width: w, height: h, pixels: (0..<(w * h * 4)).map { UInt8($0 * 37 % 256) })
            #expect(FocusArea(p).select(FocusAreaSettings(), picture: p, canvasWidth: w).values.count == w * h)
        }
    }
}
