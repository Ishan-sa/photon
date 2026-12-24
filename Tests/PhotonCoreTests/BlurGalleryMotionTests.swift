import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Filter ▸ Blur Gallery ▸ Spin Blur and Path Blur.
struct BlurGalleryMotionTests {
    typealias T = BlurGalleryTests
    static let W = T.W, H = T.H
    func at(_ p: [Float], _ x: Int, _ y: Int) -> Double { Double(p[(y * Self.W + x) * 4]) }
    static var noise: CIImage { T.image { x, y in Float((x * 7919 + y * 104729) % 97) / 96 } }
    /// A straight path across the middle, the same speed at both ends.
    static func across(_ speed: Double) -> BlurGallery { BlurGallery(paths: [.init(points: [.init(0.2, 0.5), .init(0.8, 0.5)], start: speed, end: speed)]) }

    /// Rings round the centre look the same after a turn; spokes don't; outside is exactly as it was.
    @Test func spinTurnsRoundItsCentre() {
        let g = BlurGallery(spins: [.init(spin: 60, rx: 0.3, ry: 0.3, inner: 0.9)])
        let rings = T.image { x, y in 0.5 + 0.4 * Float(cos(hypot(Double(x) - 119.5, Double(y) - 79.5) / 4)) }, was = T.pixels(rings), p = T.run(g, rings)
        let spokes = T.image { x, y in 0.5 + 0.4 * Float(cos(atan2(Double(y) - 79.5, Double(x) - 119.5) * 6)) }, q = T.run(g, spokes)
        var ring = 0.0, spoke = 0.0
        for y in stride(from: 40, to: 120, by: 3) { for x in stride(from: 80, to: 160, by: 3) where (8.0...60).contains(hypot(Double(x) - 119.5, Double(y) - 79.5)) {
            ring = max(ring, abs(at(p, x, y) - at(was, x, y))); spoke = max(spoke, abs(at(q, x, y) - 0.5))
        } }
        #expect(ring < 0.03, "rings changed by \(ring)")
        #expect(spoke < 0.03, "60° is one whole spoke and gap: even grey, not \(spoke) off it")        // cos 6a over 60° is nothing
        let n = T.pixels(Self.noise), r = T.run(g, Self.noise)
        var out = 0.0
        for y in 0..<Self.H { for x in 0..<Self.W where hypot(Double(x) - 119.5, Double(y) - 79.5) > 73 { out = max(out, abs(at(r, x, y) - at(n, x, y))) } }
        #expect(out < 0.001)
    }

    /// The ellipse's own rings stay, whichever way it lies, and with the centre moved the smear goes round that.
    @Test func spinFollowsTheEllipse() {
        let t = 30.0 * .pi / 180
        func e(_ x: Int, _ y: Int) -> (Double, Double) {
            let dx = (Double(x) - 119.5) / 240, dy = (Double(y) - 79.5) / 240
            return ((dx * cos(t) + dy * sin(t)) / 0.3, (-dx * sin(t) + dy * cos(t)) / 0.15)
        }
        let rings = T.image { x, y in let (u, v) = e(x, y); return 0.5 + 0.4 * Float(cos(hypot(u, v) * 18)) }, was = T.pixels(rings)
        let p = T.run(BlurGallery(spins: [.init(spin: 50, rx: 0.3, ry: 0.15, angle: 30)]), rings)
        let moved = T.run(BlurGallery(spins: [.init(spin: 50, rx: 0.3, ry: 0.15, angle: 30, cx: 0.5)]), rings)
        var kept = 0.0, off = 0.0
        for y in 40..<120 { for x in 60..<180 { let (u, v) = e(x, y); if hypot(u, v) < 0.95, hypot(u, v) > 0.15 {
            kept = max(kept, abs(at(p, x, y) - at(was, x, y))); off = max(off, abs(at(moved, x, y) - at(was, x, y)))
        } } }
        #expect(kept < 0.06 && off > 0.3, "kept within \(kept); round another centre \(off)")
        // the moved centre itself stands still
        let c = (Int((0.5 + 0.3 * 0.5 * cos(t)) * 240), Int(80 + 0.3 * 0.5 * sin(t) * 240))
        let dot = T.image { x, y in abs(x - c.0) <= 3 && abs(y - c.1) <= 3 ? 1 : 0 }
        let d = T.run(BlurGallery(spins: [.init(spin: 180, rx: 0.3, ry: 0.15, angle: 30, cx: 0.5)]), dot)
        #expect(at(d, c.0, c.1) > 0.9, "the centre moved: \(at(d, c.0, c.1))")
    }

    /// A dot on a path smears its speed long, evenly, along it only, and no light is lost.
    @Test(arguments: [20.0, 60, 120]) func aPathSmearsAlongItself(_ far: Double) {
        let dot = T.image { x, y in (118...121).contains(x) && (78...81).contains(y) ? 1 : 0 }
        let p = T.run(Self.across(far), dot, ["speed": 100])
        var sum = 0.0, beside = 0.0
        for y in 0..<Self.H { for x in 0..<Self.W { let v = at(p, x, y); sum += v; if abs(Double(y) - 79.5) > 4 { beside = max(beside, v) } } }
        let even = 4 / far, middle = (Int(120 - far * 0.35)...Int(120 + far * 0.35)).map { at(p, $0, 80) }
        #expect(abs(sum - 16) < 0.8, "light \(sum) of 16")
        #expect(beside < 0.01)
        #expect(middle.max()! < even * 1.15 && middle.min()! > even * 0.85, "uneven: \(middle.min()! / even) … \(middle.max()! / even)")
        #expect(at(p, Int(120 - far * 0.5 - 5), 80) < even * 0.05 && at(p, Int(120 + far * 0.5 + 5), 80) < even * 0.05)
    }

    /// Edit Blur Shapes: a quarter turn at both ends smears as a path that goes that way does; turned at
    /// one end only, the smear swings round between them.
    @Test func blurShapesTurnTheSmear() {
        let down = BlurGallery(paths: [.init(points: [.init(0.5, 0.2), .init(0.5, 0.8)], start: 40, end: 40)])
        var turned = Self.across(40)
        turned.paths[0].startTurn = 90; turned.paths[0].endTurn = 90
        for v in [["speed": 100.0], ["speed": 100, "centered": 0]] {
            let a = T.run(down, Self.noise, v), b = T.run(turned, Self.noise, v)
            #expect(zip(a, b).allSatisfy { abs($0 - $1) < 0.004 }, "\(zip(a, b).map { abs($0 - $1) }.max()!)")
        }
        // a dot at each end, not centred: the first goes right, the other down
        var one = Self.across(40)
        one.paths[0].endTurn = 90
        let dots = T.image { x, y in (46...49).contains(x) && (78...81).contains(y) || (190...193).contains(x) && (78...81).contains(y) ? 1 : 0 }
        let p = T.run(one, dots, ["speed": 100, "centered": 0])
        #expect(at(p, 62, 80) > 0.03 && at(p, 48, 96) < 0.01, "start \(at(p, 62, 80)) \(at(p, 48, 96))")
        #expect(at(p, 191, 96) > 0.03 && at(p, 207, 80) < 0.01, "end \(at(p, 191, 96)) \(at(p, 207, 80))")
        #expect([0, 90, -90, 180, 270, 450, -180, .nan].map(BlurGallery.Path.turn) == [0, 90, -90, 180, -90, 90, 180, 0])
    }

    /// Not centred it smears the way the path goes; Rear Sync Flash keeps the picture at that end; Taper thins the ends.
    @Test func pathSettings() {
        let dot = T.image { x, y in (118...121).contains(x) && (70...89).contains(y) ? 1 : 0 }, g = Self.across(60)
        func row(_ v: [String: Double]) -> [Double] { let p = T.run(g, dot, v.merging(["speed": 100]) { a, _ in a }); return (0..<Self.W).map { at(p, $0, 80) } }
        let one = row(["centered": 0]), sync = row(["flash": 1]), taper = row(["taper": 100]), plain = row([:])
        #expect(one[150] > 0.05 && one[100] < 0.002, "goes to the right: \(one[150]) \(one[100])")
        #expect(sync[120] > 0.5 && sync[150] > 0.02 && sync[100] < 0.002)
        #expect(taper[145] < plain[145] * 0.5 && taper[120] > plain[120] * 1.4)
        // half the speed, half as far
        let half = row(["speed": 50])
        #expect(half[142] < 0.005 && plain[142] > 0.05)
        // three flashes: three pictures of it, nothing between them
        let flashes = row(["strobe": 100, "flashes": 3])
        #expect(abs(flashes[120] - 1.0 / 3) < 0.05 && abs(flashes[100] - 1.0 / 3) < 0.05 && abs(flashes[140] - 1.0 / 3) < 0.05 && flashes[110] < 0.01, "\(flashes[100]) \(flashes[110]) \(flashes[120])")
    }

    /// A path standing still keeps its part of the picture; the speed runs from one end to the other.
    @Test func speedsAndStillPaths() {
        let g = BlurGallery(paths: [.init(points: [.init(0.1, 0.1), .init(0.9, 0.1)], start: 0, end: 0), .init(points: [.init(0.1, 0.9), .init(0.9, 0.9)], start: 0, end: 60)])
        let stripes = T.image { x, _ in x % 8 < 4 ? 1 : 0 }, p = T.run(g, stripes, ["speed": 100])
        func contrast(_ y: Int, _ xs: Range<Int>) -> Double { let v = xs.map { at(p, $0, y) }; return v.max()! - v.min()! }
        #expect(contrast(16, 60..<180) > 0.97, "still: \(contrast(16, 60..<180))")
        #expect(contrast(144, 25..<33) > 0.8 && contrast(144, 190..<215) < 0.25, "\(contrast(144, 25..<33)) then \(contrast(144, 190..<215))")
    }

    @Test(arguments: [0, 1]) func aFlatPictureStaysFlat(_ which: Int) {
        let g = which == 0 ? BlurGallery(spins: [.init(spin: 200, rx: 0.8, ry: 0.5, cx: 0.3, cy: -0.4)]) : Self.across(500)
        for v in [["speed": 500.0], ["speed": 500, "strobe": 60, "flashes": 7, "flashduration": 4, "taper": 50, "flash": 1]] {
            #expect(T.run(g, T.image { _, _ in 0.4 }, v).enumerated().allSatisfy { abs($1 - ($0 % 4 == 3 ? 1 : 0.4)) < 0.004 })
        }
    }

    /// A curve goes through its points, a corner turns at one.
    @Test func thePathGoesThroughItsPoints() {
        let curve = BlurGallery.Path(points: [.init(0.1, 0.5), .init(0.5, 0.1), .init(0.9, 0.5)]).pieces(aspect: 0.5)
        #expect(curve.count == 24 && curve.last!.b == CGPoint(x: 0.9, y: 0.25) && curve.contains { $0.b == CGPoint(x: 0.5, y: 0.05) })
        #expect(abs(curve[11].a.y - curve[11].b.y) < 0.01, "level where it turns over")
        let corner = BlurGallery.Path(points: [.init(0.1, 0.5), .init(0.5, 0.1, corner: true), .init(0.9, 0.5)]).pieces(aspect: 0.5)
        #expect(abs(corner[11].a.y - corner[11].b.y) > 0.015)
        #expect(BlurGallery.Path(points: [.init(0.1, 0.5)]).pieces(aspect: 1).isEmpty)
    }

    /// Files saved before these pins existed keep the ones they have.
    @Test func olderFilesKeepTheirPins() throws {
        let id = UUID().uuidString
        let old = #"{"kind":"blurGallery","version":2,"values":{"bokeh":10},"blurGallery":{"fields":[{"id":"\#(id)","x":0.2,"y":0.3,"blur":40}],"irises":[],"tilts":[]}}"#
        let f = try JSONDecoder().decode(SmartFilter.self, from: Data(old.utf8))
        #expect(f.blurGallery?.fields.first?.blur == 40 && f.blurGallery?.spins.isEmpty == true && f.value("speed") == 50)
        var n = SmartFilter(.blurGallery)
        n.blurGallery = BlurGallery(spins: [.init(cx: 0.2)], paths: [.init(points: [.init(0, 0), .init(0.5, 1, corner: true), .init(1, 0)])])
        #expect(try JSONDecoder().decode(SmartFilter.self, from: JSONEncoder().encode(n)) == n)
        // a path from before blur shapes; one with them
        let older = #"{"id":"\#(id)","points":[{"x":0,"y":0,"corner":false},{"x":1,"y":1,"corner":true}],"start":20,"end":30}"#
        let path = try JSONDecoder().decode(BlurGallery.Path.self, from: Data(older.utf8))
        #expect(path.id.uuidString == id && path.points[1].corner && path.start == 20 && path.end == 30 && path.startTurn == 0 && path.endTurn == 0)
        let shaped = BlurGallery.Path(start: 10, end: 20, startTurn: -30, endTurn: 45)
        #expect(try JSONDecoder().decode(BlurGallery.Path.self, from: JSONEncoder().encode(shaped)) == shaped)
        #expect(n.summary.hasPrefix("1 Spin Blur pin, 1 Path Blur path"))
    }

    @Test func pinsAsWords() throws {
        let f = try SmartFilterParams.apply([("spin", "40:60:90:30:20:15:50:10:-20"), ("path", "10:20:50:40c:90:20@30:200"), ("flash", "rear-sync-flash"), ("speed", "120%")], to: SmartFilter(.blurGallery))
        let g = try #require(f.blurGallery), s = g.spins[0], p = g.paths[0]
        #expect(s.x == 0.4 && s.spin == 90 && s.rx == 0.15 && s.ry == 0.1 && s.angle == 15 && s.inner == 0.5 && s.cx == 0.1 && s.cy == -0.2)
        #expect(p.points.map(\.corner) == [false, true, false] && p.points[1].x == 0.5 && p.start == 30 && p.end == 200 && f.value("flash") == 1 && f.value("speed") == 120)
        let d = SmartFilterParams.describe(f)
        #expect(d["spin"] == "40:60:90:30:20:15:50:10:-20" && d["path"] == "10:20:50:40c:90:20@30:200")
        #expect(try SmartFilterParams.apply([("spin", "::30:50")], to: SmartFilter(.blurGallery)).blurGallery?.spins[0].ry == 0.25, "one size: a circle")
        let shaped = try SmartFilterParams.apply([("path", "10:20:90:20@30:200:-45:90")], to: SmartFilter(.blurGallery))
        #expect(shaped.blurGallery?.paths[0].startTurn == -45 && shaped.blurGallery?.paths[0].endTurn == 90 && SmartFilterParams.describe(shaped)["path"] == "10:20:90:20@30:200:-45:90")
        for bad in ["10:20", "10:20:30", "a:b:c:d", "1:2:3:4@1:2:3", "1:2:3:4@"] {
            #expect(throws: SmartFilterParams.BadValue.self, "\(bad)") { try SmartFilterParams.apply([("path", bad)], to: SmartFilter(.blurGallery)) }
        }
        #expect(BlurGallery.starting("Spin Blur…").spins.count == 1 && BlurGallery.starting("path-blur").paths.count == 1)
        // Radial Blur's own “spin” still means its method
        #expect(try SmartFilterParams.apply([("spin", "zoom")], to: SmartFilter(.radialBlur)).value("method") == 1)
    }
}
