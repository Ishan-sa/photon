import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Shape layers: live shapes → paths, placement round trips, stroke reach and rendering.
struct ShapeGeometryTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Shapes.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func near(_ a: CGPoint, _ b: CGPoint, _ tol: CGFloat = 1e-6) -> Bool { abs(a.x - b.x) <= tol && abs(a.y - b.y) <= tol }

    /// 8-bit (r, g, b, a) at (x, y) of a render, top-left origin, colour unpremultiplied and
    /// encoded as sRGB.
    func px(_ img: CIImage, _ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
        let p = TestImages.pixels(img)
        let i = (y * p.w + x) * 4
        let a = Double(p.p[i + 3])
        func e(_ v: Float) -> Int {
            let c = a > 0 ? Double(v) / a : 0
            let s = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
            return Int((min(max(s, 0), 1) * 255).rounded())
        }
        return (e(p.p[i]), e(p.p[i + 1]), e(p.p[i + 2]), Int((a * 255).rounded()))
    }

    // MARK: Live shapes → paths

    @Test func roundedRectangleRadii() {
        let p = ShapeGeometry.path(for: .rectangle(width: 100, height: 60, radii: [10, 20, 0, 5]))
        #expect(p.bounds.origin == .zero)
        #expect(abs(p.bounds.width - 100) < 1e-6 && abs(p.bounds.height - 60) < 1e-6)
        let a = p.subpaths[0].nodes.map(\.anchor)
        #expect(a.count == 8)
        #expect(near(a[0], CGPoint(x: 10, y: 0)), "top-left radius starts 10 in: \(a[0])")
        #expect(near(a[1], CGPoint(x: 80, y: 0)), "top-right radius 20: \(a[1])")
        #expect(near(a[2], CGPoint(x: 100, y: 20)))
        #expect(near(a[3], CGPoint(x: 100, y: 60)), "square bottom-right: \(a[3])")
        #expect(near(a[6], CGPoint(x: 0, y: 55)), "bottom-left radius 5: \(a[6])")
        // radii larger than half the short side are clamped
        let big = ShapeGeometry.path(for: .rectangle(width: 40, height: 20, radii: [50, 50, 50, 50]))
        #expect(near(big.subpaths[0].nodes[0].anchor, CGPoint(x: 10, y: 0)))
    }

    @Test func plainRectangleAndEllipse() {
        let r = ShapeGeometry.path(for: .rectangle(width: 30, height: 20, radii: [0, 0, 0, 0]))
        #expect(r.subpaths[0].nodes.count == 4)
        let e = ShapeGeometry.path(for: .ellipse(width: 30, height: 20))
        #expect(abs(e.bounds.width - 30) < 0.01 && abs(e.bounds.height - 20) < 0.01)
        #expect(near(e.subpaths[0].nodes[0].anchor, CGPoint(x: 15, y: 0), 1e-4))
    }

    @Test func polygonAndStarPoints() {
        let hex = ShapeGeometry.polygonPoints(radius: 50, sides: 6)
        #expect(hex.count == 6)
        #expect(near(hex[0], CGPoint(x: 0, y: -50), 1e-9), "first corner points up")
        for p in hex { #expect(abs(hypot(p.x, p.y) - 50) < 1e-9) }
        let star = ShapeGeometry.polygonPoints(radius: 50, sides: 5, starRatio: 0.4)
        #expect(star.count == 10)
        for (i, p) in star.enumerated() { #expect(abs(hypot(p.x, p.y) - (i % 2 == 0 ? 50 : 20)) < 1e-9) }
        // inner corners sit halfway between outer ones
        let a0 = atan2(star[0].y, star[0].x), a1 = atan2(star[1].y, star[1].x)
        #expect(abs((a1 - a0) - .pi / 5) < 1e-9)
        // the live path: 10 straight corners, centre kept in content space
        let path = ShapeGeometry.path(for: .polygon(radius: 50, sides: 5, starRatio: 0.4, cornerRadius: 0))
        #expect(path.subpaths[0].nodes.count == 10)
        let c = ShapeGeometry.centreInContent(.polygon(radius: 50, sides: 5, starRatio: 0.4, cornerRadius: 0))
        #expect(abs(c.y - 50) < 1e-9, "top corner at y = 0, centre 50 below: \(c)")
    }

    @Test func roundedPolygonCorners() {
        let p = ShapeGeometry.path(for: .polygon(radius: 40, sides: 4, starRatio: 1, cornerRadius: 6))
        let nodes = p.subpaths[0].nodes
        #expect(nodes.count == 8, "two nodes per rounded corner")
        // every rounded corner has curve handles; the path stays inside the sharp one
        #expect(nodes.allSatisfy { $0.inHandle != $0.anchor || $0.outHandle != $0.anchor })
        let sharp = ShapeGeometry.path(for: .polygon(radius: 40, sides: 4, starRatio: 1, cornerRadius: 0))
        #expect(p.bounds.width < sharp.bounds.width)
    }

    @Test func lineWithArrowhead() {
        let plain = ShapeGeometry.path(for: .line(length: 200, weight: 4))
        #expect(abs(plain.bounds.width - 200) < 1e-6 && abs(plain.bounds.height - 4) < 1e-6)
        let arrow = ShapeGeometry.path(for: .line(length: 200, weight: 4), arrows: LineArrows(start: false, end: true))
        #expect(abs(arrow.bounds.width - 200) < 1e-6, "the head ends at the line's end")
        #expect(abs(arrow.bounds.height - 20) < 1e-6, "500% of the weight wide")
    }

    // MARK: Placement

    @Test func makePlacesTheCentre() {
        let s = ShapeGeometry.make(.rectangle(width: 40, height: 20, radii: [0, 0, 0, 0]), centre: CGPoint(x: 100, y: 50),
                                   fill: FillContent(.solid(.black)), stroke: nil)
        let b = ShapeGeometry.canvasPath(s).bounds
        #expect(abs(b.minX - 80) < 1e-6 && abs(b.minY - 40) < 1e-6 && abs(b.width - 40) < 1e-6)
        // a polygon's centre (not its bounds' centre) lands on the point
        let star = ShapeGeometry.make(.polygon(radius: 30, sides: 5, starRatio: 0.5, cornerRadius: 0), centre: CGPoint(x: 60, y: 60),
                                      fill: nil, stroke: nil)
        let top = ShapeGeometry.canvasPath(star).subpaths[0].nodes[0].anchor
        #expect(near(top, CGPoint(x: 60, y: 30), 1e-6), "\(top)")
    }

    @Test func canvasPathRoundTripsAndStaysLiveWhenMoved() {
        var s = ShapeGeometry.make(.ellipse(width: 50, height: 30), centre: CGPoint(x: 70, y: 40), rotation: 30,
                                   fill: FillContent(.solid(.black)), stroke: nil)
        let p = ShapeGeometry.canvasPath(s)
        let moved = p.applying(CGAffineTransform(translationX: 12, y: -5))
        #expect(ShapeGeometry.setCanvasPath(moved, on: &s), "a move keeps it live")
        #expect(s.live != nil)
        #expect(ShapeGeometry.same(ShapeGeometry.canvasPath(s), moved))
        #expect(s.path.bounds.minX.magnitude < 1e-6 && s.path.bounds.minY.magnitude < 1e-6)
        // moving one anchor makes it a regular path, still where it was drawn
        var edited = moved
        edited.subpaths[0].nodes[0].anchor.x += 9
        #expect(!ShapeGeometry.setCanvasPath(edited, on: &s))
        #expect(s.live == nil)
        #expect(ShapeGeometry.same(ShapeGeometry.canvasPath(s), edited))
    }

    @Test func setLiveKeepsTheCentre() {
        var s = ShapeGeometry.make(.polygon(radius: 30, sides: 5, starRatio: 1, cornerRadius: 0), centre: CGPoint(x: 100, y: 100),
                                   rotation: 15, fill: nil, stroke: nil)
        ShapeGeometry.setLive(.polygon(radius: 30, sides: 8, starRatio: 0.5, cornerRadius: 0), on: &s)
        let pts = ShapeGeometry.canvasPath(s).subpaths[0].nodes.map(\.anchor)
        #expect(pts.count == 16)
        let outer = stride(from: 0, to: 16, by: 2).map { hypot(pts[$0].x - 100, pts[$0].y - 100) }
        for d in outer { #expect(abs(d - 30) < 1e-6, "outer corners 30 from the same centre: \(d)") }
        var r = ShapeGeometry.make(.rectangle(width: 40, height: 40, radii: [0, 0, 0, 0]), centre: CGPoint(x: 50, y: 50),
                                   fill: nil, stroke: nil)
        ShapeGeometry.setLive(.rectangle(width: 80, height: 20, radii: [4, 4, 4, 4]), on: &r)
        let b = ShapeGeometry.canvasPath(r).bounds
        #expect(abs(b.midX - 50) < 1e-6 && abs(b.midY - 50) < 1e-6 && abs(b.width - 80) < 1e-6)
    }

    // MARK: Strokes

    @Test func strokeAlignmentBounds() {
        var st = ShapeStroke(); st.width = 10; st.join = .round
        st.alignment = .inside
        #expect(ShapeGeometry.strokeOutset(st) == 0)
        st.alignment = .center
        #expect(ShapeGeometry.strokeOutset(st) == 5)
        st.alignment = .outside
        #expect(ShapeGeometry.strokeOutset(st) == 10)
        st.join = .miter
        #expect(ShapeGeometry.strokeOutset(st) == 10 * ShapeGeometry.miterLimit, "miters can reach further")
        var s = ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 10)), transform: LayerTransform(x: 0, y: 0))
        st.alignment = .center; s.stroke = st
        #expect(ShapeGeometry.visualBounds(s) == CGRect(x: -5, y: -5, width: 30, height: 20))
        st.alignment = .inside; s.stroke = st
        #expect(ShapeGeometry.visualBounds(s) == CGRect(x: 0, y: 0, width: 20, height: 10))
    }

    @Test func strokeAlignmentRenders() {
        func render(_ a: StrokeAlignment) -> CIImage {
            var st = ShapeStroke(); st.color = RGB(1, 0, 0); st.width = 6; st.alignment = a
            let s = ShapeGeometry.make(.rectangle(width: 40, height: 40, radii: [0, 0, 0, 0]), centre: CGPoint(x: 40, y: 40),
                                       fill: FillContent(.solid(RGB(0, 0, 1))), stroke: st)
            return renderer.render(PhotonDocument(canvas: DocCanvas(width: 80, height: 80), layers: [DocLayer(.shape(s))]), scale: 1)
        }
        // the edge is at x = 20 (inside: 20…26, centre: 17…23, outside: 14…20)
        let inside = render(.inside), centre = render(.center), outside = render(.outside)
        #expect(px(inside, 22, 40) == (255, 0, 0, 255) && px(inside, 18, 40).3 == 0 && px(inside, 28, 40).2 == 255)
        #expect(px(centre, 18, 40) == (255, 0, 0, 255) && px(centre, 21, 40).0 == 255 && px(centre, 15, 40).3 == 0)
        #expect(px(outside, 16, 40) == (255, 0, 0, 255) && px(outside, 21, 40).2 == 255 && px(outside, 12, 40).3 == 0)
    }

    @Test func dashedStrokeHasGaps() {
        var st = ShapeStroke(); st.color = RGB(0, 0, 0); st.width = 4; st.alignment = .center; st.dash = ShapeGeometry.dashed
        var shape = ShapeContent(path: VectorPath(subpaths: [.init(nodes: [PathNode(CGPoint(x: 0, y: 0)), PathNode(CGPoint(x: 96, y: 0))], closed: false)]),
                                 fill: nil, stroke: st, transform: LayerTransform(x: 0, y: 0))
        ShapeGeometry.place(&shape, contentPoint: CGPoint(x: 0, y: 0), at: CGPoint(x: 2, y: 10))
        let out = renderer.render(PhotonDocument(canvas: DocCanvas(width: 100, height: 20), layers: [DocLayer(.shape(shape))]), scale: 1)
        // dash 16 px, gap 8 px along the line at y = 10
        #expect(px(out, 10, 10).3 == 255, "in a dash")
        #expect(px(out, 22, 10).3 == 0, "in a gap")
        #expect(px(out, 30, 10).3 == 255, "the next dash")
    }

    @Test func subtractedComponentLeavesAHoleAndNoStrayStroke() {
        var path = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 60, height: 60))
        var hole = VectorPath.rectangle(CGRect(x: 40, y: 20, width: 40, height: 20)).subpaths[0]   // pokes out to the right
        hole.operation = .subtract
        path.subpaths.append(hole)
        var st = ShapeStroke(); st.color = RGB(1, 0, 0); st.width = 4; st.alignment = .center; st.join = .round
        var s = ShapeContent(path: path, fill: FillContent(.solid(RGB(0, 0, 1))), stroke: st, transform: LayerTransform(x: 0, y: 0))
        ShapeGeometry.place(&s, contentPoint: .zero, at: CGPoint(x: 10, y: 10))
        let out = renderer.render(PhotonDocument(canvas: DocCanvas(width: 100, height: 80), layers: [DocLayer(.shape(s))]), scale: 1)
        #expect(px(out, 30, 30) == (0, 0, 255, 255), "inside")
        #expect(px(out, 60, 40).3 == 0, "the subtracted part is empty")
        #expect(px(out, 50, 30).0 == 255, "the hole's edge inside the shape is stroked")
        #expect(px(out, 80, 40).3 == 0, "the hole's outline outside the shape isn't")
    }

    // MARK: Rendering

    @Test func filledRectangleAtItsPlace() {
        let s = ShapeGeometry.make(.rectangle(width: 30, height: 20, radii: [0, 0, 0, 0]), centre: CGPoint(x: 45, y: 30),
                                   fill: FillContent(.solid(RGB(1, 0.5, 0))), stroke: nil)
        let d = PhotonDocument(canvas: DocCanvas(width: 100, height: 60), layers: [DocLayer(.shape(s))])
        let out = renderer.render(d, scale: 1)
        // 0.5 lands on 127 or 128 depending on the GPU's rounding (CI's virtual GPU gives 127)
        func orange(_ p: (Int, Int, Int, Int)) -> Bool { p.0 == 255 && abs(p.1 - 128) <= 1 && p.2 == 0 && p.3 == 255 }
        #expect(orange(px(out, 45, 30)), "\(px(out, 45, 30))")
        #expect(orange(px(out, 31, 21)), "just inside the top-left corner (30, 20)")
        #expect(px(out, 29, 30).3 == 0, "left of the box")
        #expect(px(out, 45, 41).3 == 0, "below the box")
        #expect(px(out, 59, 39).3 == 255 && px(out, 60, 39).3 == 0, "right edge at 60")
    }

    @Test func gradientFillSpansTheShape() {
        var g = GradientFill(); g.stops = [GradientStop(0, RGB(0, 0, 0)), GradientStop(1, RGB(1, 1, 1))]; g.angle = 0
        let s = ShapeGeometry.make(.rectangle(width: 100, height: 20, radii: [0, 0, 0, 0]), centre: CGPoint(x: 60, y: 20),
                                   fill: FillContent(.gradient(g)), stroke: nil)
        let out = renderer.render(PhotonDocument(canvas: DocCanvas(width: 120, height: 40), layers: [DocLayer(.shape(s))]), scale: 1)
        let l = px(out, 12, 20).0, m = px(out, 60, 20).0, r = px(out, 108, 20).0
        #expect(l < 40 && r > 215 && m > l && m < r, "\(l) \(m) \(r)")
    }

    @Test func scaledUpShapeStaysSharp() {
        var s = ShapeGeometry.make(.rectangle(width: 10, height: 10, radii: [0, 0, 0, 0]), centre: CGPoint(x: 50, y: 50),
                                   fill: FillContent(.solid(RGB(0, 0, 0))), stroke: nil)
        s.transform.scaleX = 6; s.transform.scaleY = 6            // 60 × 60, edges at 20 and 80
        let out = renderer.render(PhotonDocument(canvas: DocCanvas(width: 100, height: 100), layers: [DocLayer(.shape(s))]), scale: 1)
        #expect(px(out, 20, 50).3 == 255 && px(out, 19, 50).3 == 0, "one-pixel edge: \(px(out, 19, 50)) \(px(out, 20, 50))")
    }

    @Test func rasterizeShapeKeepsItsLook() throws {
        var st = ShapeStroke(); st.color = RGB(1, 0, 0); st.width = 4; st.alignment = .outside
        let s = ShapeGeometry.make(.ellipse(width: 40, height: 30), centre: CGPoint(x: 40, y: 30),
                                   fill: FillContent(.solid(RGB(0, 0, 1))), stroke: st)
        var l = DocLayer(.shape(s), name: "Ellipse 1")
        l.opacity = 0.5
        var d = PhotonDocument(canvas: DocCanvas(width: 80, height: 60), layers: [l])
        let before = renderer.render(d, scale: 1)
        #expect(try ShapeGeometry.rasterize(l.id, in: &d, renderer: renderer))
        guard case .paint(let p) = d.layers[0].content else { Issue.record("not a pixel layer"); return }
        #expect(p.bitmapAssetID != nil && d.layers[0].name == "Ellipse 1" && d.layers[0].opacity == 0.5)
        let after = renderer.render(d, scale: 1)
        for (x, y) in [(40, 30), (19, 30), (5, 5), (40, 13)] {
            let a = px(before, x, y), b = px(after, x, y)
            #expect(abs(a.0 - b.0) <= 3 && abs(a.2 - b.2) <= 3 && abs(a.3 - b.3) <= 3, "(\(x), \(y)): \(a) vs \(b)")
        }
    }

    @Test func updateKeepsALinkedVectorMaskInPlace() {
        var s = ShapeGeometry.make(.rectangle(width: 40, height: 40, radii: [0, 0, 0, 0]), centre: CGPoint(x: 50, y: 50), fill: nil, stroke: nil)
        s.fill = FillContent(.solid(.black))
        var l = DocLayer(.shape(s))
        var d = PhotonDocument(canvas: DocCanvas(width: 100, height: 100), layers: [l])
        l.vectorMask = PathEditing.vectorMask(canvasPath: .rectangle(CGRect(x: 40, y: 40, width: 10, height: 10)), for: l, in: d)
        d.layers[0] = l
        ShapeGeometry.update(l.id, in: &d) { ShapeGeometry.setLive(.rectangle(width: 80, height: 60, radii: [0, 0, 0, 0]), on: &$0) }
        let p = PathEditing.canvasPath(ofVectorMaskOf: d.layers[0], in: d)!
        #expect(abs(p.bounds.minX - 40) < 1e-6 && abs(p.bounds.minY - 40) < 1e-6 && abs(p.bounds.width - 10) < 1e-6)
    }
}
