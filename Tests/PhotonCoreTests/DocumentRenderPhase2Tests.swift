import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Compositor rules added in phase 2: adjustment and fill layers as clipping bases, Pass Through
/// groups with Fill and styles, masks on groups, and vector-mask caching on heavy documents.
struct DocumentRenderPhase2Tests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Phase2.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func solid(_ r: Double, _ g: Double, _ b: Double, _ name: String = "Fill") -> DocLayer {
        DocLayer(.fill(FillContent(.solid(RGB(r, g, b)))), name: name)
    }

    func doc(_ w: Int, _ h: Int, _ layers: [DocLayer]) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: layers)
    }

    func image(_ w: Int, _ h: Int, _ rgb: (UInt8, UInt8, UInt8), at t: LayerTransform) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(w, h) { _, _ in rgb }, format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: w, pixelHeight: h, transform: t)))
    }

    /// Reveals the left half of whatever space it lives in.
    var leftHalf: Mask { Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]) }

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

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ tol: Int = 2) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && abs(a.3 - b.3) <= tol
    }

    // MARK: Clipping bases without pixels of their own

    @Test func clippedToAnAdjustmentLayerShowsOnlyWhereItsMaskReveals() {
        var inv = DocLayer(.adjustment(.invert), name: "Invert")
        inv.mask = LayerMask(leftHalf)
        var red = solid(1, 0, 0, "Clipped"); red.clipped = true; red.opacity = 0.5
        let out = renderer.render(doc(20, 10, [solid(1, 1, 1), inv, red]), scale: 1)
        // left: white inverted to black, then 50% red on it; right: untouched white, no red
        #expect(near(px(out, 4, 5), (128, 0, 0, 255)), "\(px(out, 4, 5))")
        #expect(near(px(out, 15, 5), (255, 255, 255, 255)), "clipped layer hidden outside the mask: \(px(out, 15, 5))")

        // the base's Opacity fades the clipped layers too
        var faded = inv; faded.opacity = 0.5
        var opaque = red; opaque.opacity = 1
        let half = renderer.render(doc(20, 10, [solid(1, 1, 1), faded, opaque]), scale: 1)
        // left: white inverted at 50% = 128 grey, then red at 50% over it → (191, 64, 64)
        #expect(near(px(half, 4, 5), (191, 64, 64, 255), 3), "\(px(half, 4, 5))")
        #expect(near(px(half, 15, 5), (255, 255, 255, 255)), "\(px(half, 15, 5))")

        // a disabled mask reveals everything, so the clipped layer covers the canvas
        var off = inv; off.mask?.enabled = false
        let all = renderer.render(doc(20, 10, [solid(1, 1, 1), off, red]), scale: 1)
        #expect(near(px(all, 15, 5), (128, 0, 0, 255)), "\(px(all, 15, 5))")

        // a vector mask counts as the base's shape too
        var vec = DocLayer(.adjustment(.invert))
        var vm = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 5))); vm.linked = false
        vec.vectorMask = vm
        let top = renderer.render(doc(20, 10, [solid(1, 1, 1), vec, red]), scale: 1)
        #expect(near(px(top, 10, 2), (128, 0, 0, 255)), "\(px(top, 10, 2))")
        #expect(near(px(top, 10, 8), (255, 255, 255, 255)), "\(px(top, 10, 8))")

        // hiding the base hides the set
        var hidden = inv; hidden.visible = false
        let none = renderer.render(doc(20, 10, [solid(1, 1, 1), hidden, red]), scale: 1)
        #expect(near(px(none, 4, 5), (255, 255, 255, 255)))
    }

    @Test func clippedToAFillLayerFollowsItsMask() {
        var blue = solid(0, 0, 1, "Blue")
        blue.mask = LayerMask(leftHalf)
        var red = solid(1, 0, 0, "Clipped"); red.clipped = true
        let out = renderer.render(doc(20, 10, [solid(1, 1, 1), blue, red]), scale: 1)
        #expect(near(px(out, 4, 5), (255, 0, 0, 255)), "\(px(out, 4, 5))")
        #expect(near(px(out, 15, 5), (255, 255, 255, 255)), "\(px(out, 15, 5))")
    }

    @Test func maskProbesReachLayersClippedToAnAdjustment() {
        var inv = DocLayer(.adjustment(.invert)); inv.mask = LayerMask(leftHalf)
        var red = solid(1, 0, 0, "Clipped"); red.clipped = true; red.mask = LayerMask(Mask(base: 0))
        let d = doc(20, 10, [solid(1, 1, 1), inv, red])
        let m = renderer.maskImage(red.id, in: d, scale: 1)
        #expect(m != nil)
        if let m { #expect(px(m, 15, 5).0 < 5) }
        let b = renderer.maskImage(inv.id, in: d, scale: 1)
        if let b { #expect(px(b, 4, 5).0 > 250 && px(b, 15, 5).0 < 5) } else { Issue.record("no base mask") }
    }

    // MARK: Groups

    @Test func passThroughGroupHonoursFillAndKeepsItsStyles() throws {
        let square = try image(10, 10, (0, 0, 0), at: LayerTransform(x: 20, y: 20))   // covers 15…25
        var shadow = StyleShadow()
        shadow.blend = .normal; shadow.opacity = 1; shadow.angle = 90; shadow.distance = 10; shadow.size = 0
        var group = DocLayer(.group(GroupContent(children: [square])), name: "Group")
        group.styles = [.dropShadow(shadow)]                                          // falls to 25…35

        let normal = renderer.render(doc(40, 40, [solid(1, 1, 1), group]), scale: 1)
        #expect(near(px(normal, 20, 18), (0, 0, 0, 255)), "content: \(px(normal, 20, 18))")
        #expect(near(px(normal, 20, 30), (0, 0, 0, 255)), "group's shadow: \(px(normal, 20, 30))")

        group.fill = 0
        let filled0 = renderer.render(doc(40, 40, [solid(1, 1, 1), group]), scale: 1)
        #expect(near(px(filled0, 20, 18), (255, 255, 255, 255)), "Fill 0 hides the content: \(px(filled0, 20, 18))")
        #expect(near(px(filled0, 20, 30), (0, 0, 0, 255)), "but keeps the shadow: \(px(filled0, 20, 30))")

        group.fill = 0.5
        let half = renderer.render(doc(40, 40, [solid(1, 1, 1), group]), scale: 1)
        #expect(near(px(half, 20, 18), (128, 128, 128, 255), 2), "\(px(half, 20, 18))")
    }

    @Test func groupLayerAndVectorMasks() {
        for passThrough in [true, false] {
            var g = GroupContent(children: [solid(0, 0, 0, "Black")])
            g.passThrough = passThrough
            var group = DocLayer(.group(g), name: "Group")
            group.mask = LayerMask(leftHalf)                                           // left half of the canvas
            var vm = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 10))); vm.linked = false
            group.vectorMask = vm                                                      // top half
            let d = doc(20, 20, [solid(1, 1, 1), group])
            let out = renderer.render(d, scale: 1)
            #expect(near(px(out, 4, 4), (0, 0, 0, 255)), "\(passThrough): \(px(out, 4, 4))")
            #expect(near(px(out, 15, 4), (255, 255, 255, 255)), "\(passThrough): \(px(out, 15, 4))")
            #expect(near(px(out, 4, 15), (255, 255, 255, 255)), "\(passThrough): \(px(out, 4, 15))")

            // disabled: no effect on the render, still there for the panel
            group.mask?.enabled = false; group.vectorMask?.enabled = false
            let d2 = doc(20, 20, [solid(1, 1, 1), group])
            #expect(near(px(renderer.render(d2, scale: 1), 15, 15), (0, 0, 0, 255)))
            let m = renderer.maskImage(group.id, in: d2, scale: 1), v = renderer.vectorMaskImage(group.id, in: d2, scale: 1)
            #expect(m.map { px($0, 4, 4).0 > 250 && px($0, 15, 4).0 < 5 } == true)
            #expect(v.map { px($0, 4, 4).0 > 250 && px($0, 4, 15).0 < 5 } == true)
        }
    }

    // MARK: Vector masks on heavy documents

    /// A wobbly closed curve around `c` (canvas px), many Bézier segments.
    func blob(_ c: CGPoint, _ r: CGFloat, points n: Int) -> VectorPath {
        var nodes: [PathNode] = []
        for i in 0..<n {
            let a = CGFloat(i) / CGFloat(n) * 2 * .pi
            let rr = r * (1 + 0.2 * sin(5 * a))
            let p = CGPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
            let t = CGPoint(x: -sin(a) * rr * 0.1, y: cos(a) * rr * 0.1)
            nodes.append(PathNode(p, in: CGPoint(x: p.x - t.x, y: p.y - t.y), out: CGPoint(x: p.x + t.x, y: p.y + t.y), kind: .smooth))
        }
        return VectorPath(subpaths: [.init(nodes: nodes, closed: true)])
    }

    @Test(.disabled(if: ContinuousIntegration.isRunning, "counts vector-mask draws in a cache that parallel suites also use; flaky on a loaded machine, and CI runners are small shared VMs (rerun it alone locally)"))
    func vectorMasksAreDrawnOnceAndOnlyOverTheirBounds() throws {
        let W = 2000, H = 1500
        var layers = [solid(1, 1, 1, "Paper")]
        for i in 0..<60 {
            var l = solid(Double(i % 3) / 2, Double(i % 5) / 4, Double(i % 7) / 6, "Shape \(i)")
            let c = CGPoint(x: CGFloat(100 + (i * 157) % (W - 200)), y: CGFloat(100 + (i * 89) % (H - 200)))
            var vm = VectorMask(path: blob(c, 80, points: 48)); vm.linked = false
            l.vectorMask = vm
            // selection-made layer masks: a stack of lasso paths, alternating add and subtract
            var m = Mask(base: 0)
            for k in 0..<12 {
                let p = blob(CGPoint(x: c.x / CGFloat(W), y: c.y / CGFloat(H)), 0.05 + CGFloat(k) * 0.002, points: 24)
                m.items.append(MaskItem(k % 2 == 0 ? .add : .subtract, .path(p)))
            }
            l.mask = LayerMask(m, linked: false)
            layers.append(l)
        }
        let d = doc(W, H, layers)
        let r = DocumentRenderer(package: package)
        func timed(_ d: PhotonDocument) -> Double {
            let t0 = Date()
            let img = r.render(d, scale: 0.5)
            _ = TestImages.pixels(img.cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64)))   // force a render
            _ = r.cgImage(img, colorSpace: .sRGB)
            return Date().timeIntervalSince(t0)
        }
        let first = timed(d)
        let drawsAfterFirst = r.cache.drawRuns
        #expect(drawsAfterFirst == 60, "one tile per vector mask: \(drawsAfterFirst)")

        // an edit in the middle of the stack redraws no vector mask
        var d2 = d
        d2.layers[30].opacity = 0.5
        let second = timed(d2)
        #expect(r.cache.drawRuns == drawsAfterFirst)
        print("vector-mask-heavy document (60 layers, 2000×1500 at 50%): first \(String(format: "%.2f", first)) s, after an edit \(String(format: "%.2f", second)) s")
        #expect(second < 20)

        // the tile lands where the path is (canvas px → CI y up)
        var one = solid(0, 0, 0)
        var vm = VectorMask(path: .rectangle(CGRect(x: 30, y: 10, width: 20, height: 10))); vm.linked = false
        one.vectorMask = vm
        let out = renderer.render(doc(80, 40, [solid(1, 1, 1), one]), scale: 1)
        #expect(near(px(out, 40, 15), (0, 0, 0, 255)))
        #expect(near(px(out, 25, 15), (255, 255, 255, 255)) && near(px(out, 55, 15), (255, 255, 255, 255)))
        #expect(near(px(out, 40, 5), (255, 255, 255, 255)) && near(px(out, 40, 25), (255, 255, 255, 255)))
        let half = renderer.render(doc(80, 40, [solid(1, 1, 1), one]), scale: 0.5)
        #expect(near(px(half, 20, 7), (0, 0, 0, 255)) && near(px(half, 10, 7), (255, 255, 255, 255)))
        // a path off the canvas hides everything, an inverted one reveals everything
        one.vectorMask?.path = .rectangle(CGRect(x: 200, y: 200, width: 10, height: 10))
        #expect(near(px(renderer.render(doc(80, 40, [solid(1, 1, 1), one]), scale: 1), 40, 15), (255, 255, 255, 255)))
        one.vectorMask?.invert = true
        #expect(near(px(renderer.render(doc(80, 40, [solid(1, 1, 1), one]), scale: 1), 40, 15), (0, 0, 0, 255)))
    }
}
