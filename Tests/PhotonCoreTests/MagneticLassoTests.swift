import CoreGraphics
import Foundation
import Testing
@testable import PhotonCore

/// The Magnetic Lasso's edge finding: Sobel edges, snapping within Width above Contrast, the live
/// wire following edges, and the trace's fastening points.
struct MagneticLassoTests {
    /// A `w`×`h` picture: white, with a black square from (x0,y0) to (x1,y1) (exclusive).
    static func square(_ w: Int, _ h: Int, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, grey: UInt8 = 0) -> RGBABitmap {
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in y0..<y1 { for x in x0..<x1 { let i = (y * w + x) * 4; px[i] = grey; px[i + 1] = grey; px[i + 2] = grey } }
        return RGBABitmap(width: w, height: h, pixels: px)
    }

    @Test func sobelReadsAStepAsItsHeight() {
        let map = EdgeMap(rgba: Self.square(40, 40, 10, 10, 30, 30))
        // on the square's left side, halfway down: a full black/white step
        #expect(map.value(10, 20) > 0.45)
        #expect(map.value(9, 20) > 0.45)
        // flat areas: nothing
        #expect(map.value(20, 20) < 0.01)
        #expect(map.value(2, 2) < 0.01)
        // a half-grey square: half the edge
        let grey = EdgeMap(rgba: Self.square(40, 40, 10, 10, 30, 30, grey: 128))
        #expect(abs(grey.value(9, 20) * 2 - map.value(9, 20)) < 0.05)
    }

    @Test func snapFindsTheEdgeWithinWidthOnly() {
        let map = EdgeMap(rgba: Self.square(60, 60, 20, 20, 40, 40))
        // 5 px left of the square's left side, Width 10: onto the edge
        let s = MagneticLasso.snap(CGPoint(x: 15, y: 30), map: map, width: 10, contrast: 10)
        #expect(s != nil)
        if let s { #expect(abs(s.x - 20) <= 1.5 && abs(s.y - 30) <= 1.5, "\(s)") }
        // Width 3: too far, no snap
        #expect(MagneticLasso.snap(CGPoint(x: 13, y: 30), map: map, width: 3, contrast: 10) == nil)
        // Contrast above the edge's: ignored
        let faint = EdgeMap(rgba: Self.square(60, 60, 20, 20, 40, 40, grey: 230))      // a 10% step
        #expect(MagneticLasso.snap(CGPoint(x: 17, y: 30), map: faint, width: 10, contrast: 5) != nil)
        #expect(MagneticLasso.snap(CGPoint(x: 17, y: 30), map: faint, width: 10, contrast: 40) == nil)
    }

    @Test func theLiveWireFollowsTheEdgeAroundACorner() {
        let map = EdgeMap(rgba: Self.square(80, 80, 20, 20, 60, 60))
        // from the top side to the right side: the straight line cuts the corner, the wire goes round it
        let a = CGPoint(x: 30, y: 20), b = CGPoint(x: 60, y: 50)
        let p = MagneticLasso.path(from: a, to: b, map: map, contrast: 10, margin: 10)
        #expect(p.first == a && p.last == b)
        // every point sits on the square's outline (within a pixel or so)
        for q in p.dropFirst().dropLast() {
            let onTop = abs(q.y - 20) <= 1.6 && q.x >= 28 && q.x <= 62
            let onRight = abs(q.x - 60) <= 1.6 && q.y >= 18 && q.y <= 52
            #expect(onTop || onRight, "\(q) is off the edge")
        }
        // it reaches the corner
        #expect(p.contains { abs($0.x - 60) <= 1.6 && abs($0.y - 20) <= 1.6 })
    }

    @Test func noEdgesMeansAStraightishWire() {
        let map = EdgeMap(rgba: Self.square(50, 50, 0, 0, 0, 0))     // all white
        let p = MagneticLasso.path(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 40, y: 5), map: map, contrast: 10, margin: 10)
        #expect(p.allSatisfy { abs($0.y - 5) <= 1 })
        #expect(MagneticLasso.length(p) < 37)
    }

    @Test func tooBigABoxFallsBackToTheStraightLine() {
        let map = EdgeMap(rgba: Self.square(100, 100, 20, 20, 60, 60))
        let p = MagneticLasso.path(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 98, y: 98), map: map, contrast: 10, margin: 0, maxNodes: 100)
        #expect(p == [CGPoint(x: 1, y: 1), CGPoint(x: 98, y: 98)])
    }

    @Test func mapsSmallerThanTheCanvasScalePoints() {
        // a 2× smaller map: canvas px in and out
        let map = EdgeMap(width: 50, height: 50, scale: 0.5,
                          magnitude: EdgeMap(rgba: Self.square(50, 50, 10, 10, 30, 30)).magnitude)
        let s = MagneticLasso.snap(CGPoint(x: 14, y: 40), map: map, width: 10, contrast: 10)
        #expect(s.map { abs($0.x - 20) <= 3 } == true)
    }

    @Test func fasteningPointsComeAndGo() {
        var t = MagneticLassoTrace(start: CGPoint(x: 0, y: 0))
        #expect(t.anchors == [0])
        t.live = (0...10).map { CGPoint(x: Double($0) * 10, y: 0) }     // 100 px of live wire
        let fastened = t.autoFasten(spacing: 35)
        #expect(fastened)
        #expect(t.anchors.count == 2)
        #expect(t.lastAnchor == CGPoint(x: 40, y: 0))                     // the first point past 35 px
        #expect(t.live.first == CGPoint(x: 40, y: 0) && t.live.last == CGPoint(x: 100, y: 0))
        #expect(t.outline.count == t.points.count + t.live.count - 1)
        // view scale: 2 view px per canvas px fastens twice as soon
        var u = MagneticLassoTrace(start: .zero)
        u.live = (0...10).map { CGPoint(x: Double($0) * 10, y: 0) }
        u.autoFasten(spacing: 35, k: 2)
        #expect(u.lastAnchor == CGPoint(x: 20, y: 0))
        // a click fastens where the live wire ends
        t.fasten(t.live)
        #expect(t.lastAnchor == CGPoint(x: 100, y: 0) && t.anchors.count == 3)
        // Delete takes them back one at a time, then says there's nothing left
        var removed = t.removeLastAnchor()
        #expect(removed)
        #expect(t.lastAnchor == CGPoint(x: 40, y: 0) && t.points.last == CGPoint(x: 40, y: 0))
        removed = t.removeLastAnchor()
        #expect(removed)
        removed = t.removeLastAnchor()
        #expect(t.points == [.zero] && !removed)
    }

    @Test func frequencyAndPressure() {
        var o = MagneticLassoOptions()
        #expect(o.width == 10 && o.contrast == 10 && o.frequency == 57)       // Photoshop's defaults
        o.frequency = 100
        let often = o.fastenSpacing
        o.frequency = 0
        #expect(o.fastenSpacing > often)
        #expect(o.width(pressure: 0.5) == 10)                                 // off: no change
        o.tabletPressure = true
        #expect(o.width(pressure: 1) == 10)                                   // a mouse
        #expect(o.width(pressure: 0.8) < o.width(pressure: 0.2))              // more pressure, narrower
    }

    @Test func simplifyKeepsCorners() {
        let pts = (0...20).map { CGPoint(x: Double($0), y: 0) } + (1...20).map { CGPoint(x: 20, y: Double($0)) }
        let s = MagneticLasso.simplify(pts, tolerance: 0.5)
        #expect(s == [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20)])
        // a closed outline (back at the start) keeps its corners too
        let closed = pts + (0...19).reversed().map { CGPoint(x: Double($0), y: 20) } + (0...19).reversed().map { CGPoint(x: 0, y: Double($0)) }
        let c = MagneticLasso.simplify(closed, tolerance: 0.5)
        #expect(c.count == 5 && c.first == c.last, "\(c)")
    }
}
