import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

struct RefineEdgeTests {
    static let fg = SIMD3<Float>(0.80, 0.25, 0.15)    // subject
    static let bg = SIMD3<Float>(0.20, 0.45, 0.85)    // background

    /// A picture made from a true alpha: αF + (1 − α)B per pixel.
    func picture(_ alpha: SelectionMatte, fg: SIMD3<Float> = fg, bg: SIMD3<Float> = bg) -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: alpha.width * alpha.height * 4)
        for i in 0..<(alpha.width * alpha.height) {
            let a = alpha.values[i], c = a * fg + (1 - a) * bg
            px[i * 4] = UInt8((c.x * 255).rounded()); px[i * 4 + 1] = UInt8((c.y * 255).rounded()); px[i * 4 + 2] = UInt8((c.z * 255).rounded())
        }
        return RGBABitmap(width: alpha.width, height: alpha.height, pixels: px)
    }

    /// Selected left of `edge` with a linear ramp `soft` px wide.
    func softEdge(_ w: Int = 120, _ h: Int = 40, edge: Double = 60, soft: Double = 6) -> SelectionMatte {
        var m = SelectionMatte(width: w, height: h)
        for y in 0..<h { for x in 0..<w { m[x, y] = Float(min(1, max(0, (edge - (Double(x) + 0.5)) / soft + 0.5))) } }
        return m
    }

    /// Pixels a row's transition covers (0.05 < α < 0.95).
    func transition(_ m: SelectionMatte, row y: Int) -> Int {
        (0..<m.width).filter { m[$0, y] > 0.05 && m[$0, y] < 0.95 }.count
    }

    /// Where a row's edge is: its total alpha (selected from the left).
    func edgePosition(_ m: SelectionMatte, row y: Int) -> Double {
        (0..<m.width).reduce(0) { $0 + Double(m[$1, y]) }
    }

    func meanError(_ a: SelectionMatte, _ b: SelectionMatte, region: Range<Int>? = nil) -> Double {
        var s = 0.0, n = 0
        for y in 0..<a.height {
            for x in region ?? 0..<a.width { s += Double(abs(a[x, y] - b[x, y])); n += 1 }
        }
        return s / Double(max(1, n))
    }

    // MARK: Global refinements

    @Test func neutralSettingsLeaveTheMatteAlone() {
        let m = softEdge()
        let out = RefineEdge.refine(image: picture(m), matte: m, settings: RefineEdgeSettings())
        #expect(meanError(out, m) < 1e-6)
        #expect(RefineEdgeSettings().changesNothing)
    }

    @Test func featherWidensTheEdge() {
        let m = softEdge()
        let a = RefineEdge.globalRefinements(m, settings: RefineEdgeSettings(feather: 4))
        let b = RefineEdge.globalRefinements(m, settings: RefineEdgeSettings(feather: 10))
        #expect(transition(a, row: 20) > transition(m, row: 20))
        #expect(transition(b, row: 20) > transition(a, row: 20))
        // a symmetric blur keeps the edge where it was
        #expect(abs(edgePosition(b, row: 20) - edgePosition(m, row: 20)) < 0.5)
    }

    @Test func contrastHardensTheEdge() {
        let m = softEdge(soft: 12)
        let half = RefineEdge.globalRefinements(m, settings: RefineEdgeSettings(contrast: 50))
        let full = RefineEdge.globalRefinements(m, settings: RefineEdgeSettings(contrast: 100))
        #expect(transition(half, row: 5) < transition(m, row: 5))
        #expect(transition(full, row: 5) <= 1)
        #expect(abs(edgePosition(half, row: 5) - edgePosition(m, row: 5)) < 0.5)
    }

    @Test func shiftEdgeMovesTheEdgeOutAndIn() {
        let m = softEdge()
        let s = RefineEdgeSettings(radius: 10, shiftEdge: 50)
        #expect(s.shiftDistance == 5)
        let out = RefineEdge.globalRefinements(m, settings: s)
        var inS = s; inS.shiftEdge = -50
        let inn = RefineEdge.globalRefinements(m, settings: inS)
        let e = edgePosition(m, row: 20)
        #expect(abs(edgePosition(out, row: 20) - (e + 5)) < 0.6)
        #expect(abs(edgePosition(inn, row: 20) - (e - 5)) < 0.6)
        // the profile moves, it isn't blurred
        #expect(transition(out, row: 20) == transition(m, row: 20))
    }

    @Test func shiftEdgeIsInBitmapPixelsTimesScale() {
        let m = softEdge(240, 20, edge: 120, soft: 4)
        let out = RefineEdge.globalRefinements(m, settings: RefineEdgeSettings(shiftEdge: 100), scale: 2)   // 3 canvas px = 6 bitmap px
        #expect(abs(edgePosition(out, row: 10) - (edgePosition(m, row: 10) + 6)) < 0.6)
    }

    @Test func smoothStraightensAJaggedEdge() {
        // a hard edge that zig-zags ±3 px from row to row
        var m = SelectionMatte(width: 100, height: 60)
        for y in 0..<60 { for x in 0..<(50 + (y % 4 < 2 ? 3 : -3)) { m[x, y] = 1 } }
        func jaggedness(_ s: SelectionMatte) -> Double {
            (10..<49).reduce(0) { $0 + abs(edgePosition(s, row: $1 + 1) - edgePosition(s, row: $1)) }
        }
        let out = RefineEdge.globalRefinements(m, settings: RefineEdgeSettings(smooth: 12))
        #expect(jaggedness(out) < jaggedness(m) * 0.35)
        // still a hard edge, about where it was
        #expect(transition(out, row: 30) <= 3)
        #expect(abs(edgePosition(out, row: 30) - 50) < 3.5)
    }

    // MARK: Edge detection

    @Test func radiusMovesAWrongEdgeOntoThePicturesEdge() {
        // the picture's edge is soft at x = 60; the selection is hard at x = 54
        let truth = softEdge(edge: 60, soft: 4)
        var sel = SelectionMatte(width: 120, height: 40)
        for y in 0..<40 { for x in 0..<54 { sel[x, y] = 1 } }
        let img = picture(truth)
        let out = RefineEdge.refine(image: img, matte: sel, settings: RefineEdgeSettings(radius: 12))
        #expect(meanError(out, truth) < meanError(sel, truth) * 0.25)
        #expect(abs(edgePosition(out, row: 20) - 60) < 1)
        // far from the edge nothing changes
        #expect(out[5, 20] == 1 && out[115, 20] == 0)
    }

    @Test func bandFollowsTheRadiusAndTheZone() {
        let m = softEdge(soft: 1)
        let img = picture(m)
        let band = RefineEdge.edgeBand(image: img, matte: m, zone: nil, radius: 8, smart: false)
        #expect(band[60, 10] == 1 && band[54, 10] == 1 && band[66, 10] == 1)
        #expect(band[40, 10] == 0 && band[80, 10] == 0)
        var zone = SelectionMatte(width: 120, height: 40)
        zone[10, 10] = 1
        let withZone = RefineEdge.edgeBand(image: img, matte: m, zone: zone, radius: 8, smart: false)
        #expect(withZone[10, 10] == 1)
        let none = RefineEdge.edgeBand(image: img, matte: m, zone: nil, radius: 0, smart: false)
        #expect(none.isEmpty)
    }

    @Test func smartRadiusNarrowsTheBandOnACrispEdge() {
        // a crisp straight edge: smart radius uses a fraction of the band
        let m = softEdge(soft: 1)
        let img = picture(m)
        let plain = RefineEdge.edgeBand(image: img, matte: m, zone: nil, radius: 12, smart: false)
        let smart = RefineEdge.edgeBand(image: img, matte: m, zone: nil, radius: 12, smart: true)
        let a = plain.values.filter { $0 > 0.5 }.count, b = smart.values.filter { $0 > 0.5 }.count
        #expect(b < a * 6 / 10)
        #expect(b > 0)
    }

    /// Dark hair against a pale sky: the body is solid on the left and strands of partial coverage
    /// run out to the right. Refining a hard selection (the body only) should find the strands.
    @Test func refineFindsHairAHardSelectionMissed() {
        let w = 200, h = 120
        var truth = SelectionMatte(width: w, height: h)
        for y in 0..<h { for x in 0..<90 { truth[x, y] = 1 } }
        // strands: wavy one-pixel lines with antialiased coverage, every 6 rows, 40–60 px long
        for k in 0..<(h / 6) {
            let y0 = Double(k * 6) + 3, len = 40 + Double((k * 7) % 21)
            var x = 90.0
            while x < 90 + len {
                let yc = y0 + 1.5 * sin(x / 7 + Double(k))
                let iy = Int(yc.rounded(.down)), f = Float(yc - Double(iy))
                let cover: Float = 0.85 * Float(1 - (x - 90) / len * 0.5)
                let ix = Int(x)
                if iy >= 0, iy < h { truth[ix, iy] = max(truth[ix, iy], cover * (1 - f)) }
                if iy + 1 >= 0, iy + 1 < h { truth[ix, iy + 1] = max(truth[ix, iy + 1], cover * f) }
                x += 1
            }
        }
        let img = picture(truth, fg: SIMD3(0.18, 0.12, 0.08), bg: SIMD3(0.85, 0.90, 0.97))
        var hard = SelectionMatte(width: w, height: h)
        for y in 0..<h { for x in 0..<92 { hard[x, y] = 1 } }
        let out = RefineEdge.refine(image: img, matte: hard, settings: RefineEdgeSettings(radius: 60))
        let region = 80..<160
        let before = meanError(hard, truth, region: region), after = meanError(out, truth, region: region)
        #expect(after < before * 0.4, "refined error \(after) vs hard \(before)")
        // a strand that the hard selection cut off is found
        let strandRow = 3 + 6 * 4
        let found = (110..<125).map { x in (strandRow - 2...strandRow + 2).map { out[x, $0] }.max() ?? 0 }.max() ?? 0
        #expect(found > 0.4)
        // the sky between strands stays out
        #expect(out[190, 0] < 0.05)
    }

    @Test func refineEdgeBrushZoneRefinesOnlyWherePainted() {
        let truth = softEdge(edge: 60, soft: 4)
        var sel = SelectionMatte(width: 120, height: 40)
        for y in 0..<40 { for x in 0..<54 { sel[x, y] = 1 } }
        var zone = SelectionMatte(width: 120, height: 40)
        for y in 0..<20 { for x in 46..<70 { zone[x, y] = 1 } }    // the top half only
        let out = RefineEdge.refine(image: picture(truth), matte: sel, zone: zone, settings: RefineEdgeSettings())
        #expect(abs(edgePosition(out, row: 10) - 60) < 1.5)
        #expect(abs(edgePosition(out, row: 30) - 54) < 0.01)
    }

    // MARK: Decontaminate

    @Test func decontaminateTakesTheBackgroundOutOfTheFringe() {
        let truth = softEdge(edge: 60, soft: 8)
        let img = picture(truth)
        let out = RefineEdge.decontaminate(image: img, alpha: truth, amount: 1)
        // a half-covered pixel was half blue; now it's the subject's red
        let i = (20 * 120 + 60) * 4
        let before = SIMD3<Float>(Float(img.pixels[i]), Float(img.pixels[i + 1]), Float(img.pixels[i + 2])) / 255
        let after = SIMD3<Float>(Float(out.pixels[i]), Float(out.pixels[i + 1]), Float(out.pixels[i + 2])) / 255
        func dist(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { ((a - b) * (a - b)).sum().squareRoot() }
        #expect(dist(after, Self.fg) < 0.06)
        #expect(dist(before, Self.fg) > 0.3)
        // fully selected and fully unselected pixels keep their colours
        #expect(out.pixels[(20 * 120 + 10) * 4] == img.pixels[(20 * 120 + 10) * 4])
        #expect(out.pixels[(20 * 120 + 110) * 4 + 2] == img.pixels[(20 * 120 + 110) * 4 + 2])
        let none = RefineEdge.decontaminate(image: img, alpha: truth, amount: 0)
        #expect(none.pixels == img.pixels)
    }

    // MARK: Settings

    @Test func settingsDecodeLenientlyAndClamp() throws {
        let s = try JSONDecoder().decode(RefineEdgeSettings.self, from: Data(#"{"radius": 12, "output": "layerMask", "smooth": "x"}"#.utf8))
        #expect(s.radius == 12 && s.output == .layerMask && s.smooth == 0 && s.decontaminateAmount == 50)
        var t = RefineEdgeSettings(radius: 900, smooth: -3, contrast: 140, shiftEdge: -300)
        t = t.clamped
        #expect(t.radius == 250 && t.smooth == 0 && t.contrast == 100 && t.shiftEdge == -100)
        let back = try JSONDecoder().decode(RefineEdgeSettings.self, from: JSONEncoder().encode(t))
        #expect(back == t)
        #expect(RefineOutput.newLayerWithMask.allowsDecontaminate && !RefineOutput.selection.allowsDecontaminate)
    }
}
