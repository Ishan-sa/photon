import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Select ▸ Grow and Similar, Layer ▸ Matting, Layer Mask ▸ From Transparency, Combine Shapes,
/// Arrange ▸ Reverse, Delete ▸ Hidden Layers and the Layers panel's filters.
struct LayerMenuOpsTests {
    typealias Ops = DocumentLayerOps
    let kit: PixelAdjustTests
    init() throws { kit = try PixelAdjustTests() }

    // MARK: Grow and Similar

    /// Greys: 100 | 110 | 120 | 200 | 100, eight columns each.
    let strips: RGBABitmap = {
        var px = [UInt8](repeating: 255, count: 40 * 10 * 4)
        for i in 0..<400 { for c in 0..<3 { px[i * 4 + c] = [100, 110, 120, 200, 100][(i % 40) / 8] } }
        return RGBABitmap(width: 40, height: 10, pixels: px)
    }()

    func strip(_ n: Int, soft: Float = 1) -> SelectionMatte {
        var s = SelectionMatte(width: 40, height: 10)
        for i in 0..<400 where (i % 40) / 8 == n { s.values[i] = soft }
        return s
    }
    func picked(_ s: SelectionMatte) -> [Int] { (0..<5).filter { s.values[5 * 40 + $0 * 8 + 4] == 1 } }

    @Test func growTakesConnectedPixelsNearASelectedColour() {
        #expect(picked(SelectionGrow.pixels(strips, strip(0), tolerance: 10, contiguous: true)) == [0, 1])
        #expect(picked(SelectionGrow.pixels(strips, strip(0), tolerance: 9, contiguous: true)) == [0])
        // the next Grow goes on from the colours selected by then
        #expect(picked(SelectionGrow.pixels(strips, SelectionGrow.pixels(strips, strip(0), tolerance: 10, contiguous: true), tolerance: 10, contiguous: true)) == [0, 1, 2])
    }

    @Test func similarTakesThemAnywhere() {
        #expect(picked(SelectionGrow.pixels(strips, strip(0), tolerance: 10, contiguous: false)) == [0, 1, 4])
        #expect(picked(SelectionGrow.pixels(strips, strip(3), tolerance: 32, contiguous: false)) == [3])
        #expect(picked(SelectionGrow.pixels(strips, strip(1), tolerance: 0, contiguous: false)) == [1])
        // half selected doesn't count as a selected colour
        #expect(picked(SelectionGrow.pixels(strips, strip(0, soft: 0.4), tolerance: 10, contiguous: false)).isEmpty)
    }

    @Test func aColourBetweenTwoSelectedOnesIsNotNear() {
        var both = strip(0); for (i, v) in strip(3).values.enumerated() { both.values[i] = max(both.values[i], v) }
        #expect(picked(SelectionGrow.pixels(strips, both, tolerance: 5, contiguous: false)) == [0, 3, 4])
    }

    @Test func seeThroughPixelsOnlyJoinSeeThroughOnes() {
        var img = strips
        for i in 0..<400 where (i % 40) / 8 == 4 { for c in 0..<4 { img.pixels[i * 4 + c] = 0 } }
        #expect(picked(SelectionGrow.pixels(img, strip(0), tolerance: 120, contiguous: false)) == [0, 1, 2, 3])
    }

    // MARK: Matting

    /// A disc of (0.8, 0.2, 0.2) with a soft edge from 12 to 16 px out, mixed with `matte` there.
    func disc(_ matte: Float?, edge: (Float, Float, Float)? = nil, space: DocColorSpace = .sRGB) throws -> PhotonDocument {
        func alpha(_ x: Int, _ y: Int) -> Float {
            let d = hypotf(Float(x) - 24, Float(y) - 24)
            return min(max((16 - d) / 4, 0), 1)
        }
        return try kit.document(48, 48, space: space, bits: 16, alpha: alpha) { x, y in
            let a = alpha(x, y)
            if let e = edge, a < 1 { return e }
            guard let m = matte else { return (0.8, 0.2, 0.2) }
            return (0.8 * a + m * (1 - a), 0.2 * a + m * (1 - a), 0.2 * a + m * (1 - a))
        }
    }
    func pixels(_ d: PhotonDocument) -> PixelAdjust.Pixels { PixelAdjust.read(d.layers[0], in: d, renderer: kit.renderer) }
    func colour(_ p: PixelAdjust.Pixels, _ x: Int, _ y: Int) -> SIMD3<Float> {
        let c = p.rgb(y * p.width + x)
        return SIMD3(PixelAdjust.encode(c.x), PixelAdjust.encode(c.y), PixelAdjust.encode(c.z))
    }
    func isRed(_ c: SIMD3<Float>, _ t: Float = 0.02) -> Bool { abs(c.x - 0.8) < t && abs(c.y - 0.2) < t && abs(c.z - 0.2) < t }

    @Test func theMatteColourComesOut() throws {
        for (matte, m) in [(Float(0), Matting.removeBlackMatte), (1, .removeWhiteMatte)] {
            let d = try disc(matte), before = pixels(d), after = pixels(try kit.run(.matting(m), d))
            #expect(!isRed(colour(before, 38, 24)))
            for x in 25..<39 { #expect(isRed(colour(after, x, 24)), "x \(x), \(m.label)") }
            #expect((0..<before.count).allSatisfy { abs(before.px[$0 * 4 + 3] - after.px[$0 * 4 + 3]) < 0.001 })
        }
    }

    @Test func defringeTakesTheColourFurtherIn() throws {
        // the soft edge is blue, and so is one solid ring inside it
        let d = try disc(nil, edge: (0.1, 0.2, 0.9))
        let after = pixels(try kit.run(.matting(.defringe(1)), d))
        for x in 25..<39 { #expect(isRed(colour(after, x, 24)), "x \(x)") }
        #expect(isRed(colour(after, 34, 34)))
    }

    @Test func decontaminateGoesByItsAmount() throws {
        let d = try disc(nil, edge: (0.4, 0.2, 0.2))
        #expect(abs(colour(pixels(try kit.run(.matting(.decontaminate(0.5)), d)), 38, 24).x - 0.6) < 0.02)
        #expect(isRed(colour(pixels(try kit.run(.matting(.decontaminate(1)), d)), 38, 24)))
        #expect(abs(colour(pixels(try kit.run(.matting(.decontaminate(0)), d)), 38, 24).x - 0.4) < 0.02)
    }

    @Test func theNearestSiteIsTheNearest() {
        let w = 23, h = 17, sites = Set([(3, 4), (20, 2), (11, 16), (12, 9)].map { $0.1 * w + $0.0 })
        let (site, dist) = Matting.nearest(w, h) { sites.contains($0) }
        for i in 0..<(w * h) {
            let best = sites.map { hypotf(Float($0 % w - i % w), Float($0 / w - i / w)) }.min()!
            #expect(abs(dist[i] - best) < 1e-3 && sites.contains(Int(site[i])))
        }
        #expect(Matting.nearest(4, 4) { _ in false }.site.allSatisfy { $0 == -1 })
    }

    // MARK: From Transparency

    @Test(arguments: [DocColorSpace.sRGB, .lab]) func transparencyBecomesTheMask(_ space: DocColorSpace) throws {
        var d = try disc(nil, space: space)
        let before = kit.renderer.render(d, scale: 1), was = pixels(d)
        try PixelAdjust.maskFromTransparency(d.layers[0].id, in: &d, renderer: kit.renderer)
        #expect(d.layers[0].mask != nil)
        let p = pixels(d)
        #expect((0..<p.count).allSatisfy { p.px[$0 * 4 + 3] > 0.999 })
        // the corner has the disc's colour under the mask
        #expect(abs(colour(p, 0, 0).x - colour(was, 24, 24).x) < 0.03)
        let a = CAImage(ciImage: before, rect: before.extent, format: DocPixelFormat(space: .sRGB, bits: 16))
        let now = kit.renderer.render(d, scale: 1), b = CAImage(ciImage: now, rect: now.extent, format: DocPixelFormat(space: .sRGB, bits: 16))
        #expect(zip(a.alpha, b.alpha).allSatisfy { abs($0 - $1) < 0.01 })
        #expect(throws: PixelAdjustError.self) { try PixelAdjust.maskFromTransparency(d.layers[0].id, in: &d, renderer: kit.renderer) }
    }

    // MARK: Layers

    func shape(_ r: CGRect, _ name: String, _ canvas: DocCanvas) -> DocLayer {
        let path = VectorPath.rectangle(CGRect(origin: .zero, size: r.size))
        return DocLayer(.shape(ShapeContent(path: path, transform: LayerTransform(x: r.midX, y: r.midY))), name: name)
    }

    @Test func combineShapesKeepsEveryComponent() throws {
        let canvas = DocCanvas(width: 100, height: 100)
        let doc = PhotonDocument(canvas: canvas, layers: [shape(CGRect(x: 10, y: 10, width: 40, height: 40), "Back", canvas), shape(CGRect(x: 30, y: 30, width: 40, height: 40), "Front", canvas)])
        let ids = doc.layers.map(\.id)
        // inside the back one, both, the front one
        let at = [CGPoint(x: 20, y: 20), CGPoint(x: 40, y: 40), CGPoint(x: 60, y: 60)]
        for (op, want) in [(PathOperation.combine, [true, true, true]), (.subtract, [true, false, false]), (.intersect, [false, true, false]), (.exclude, [true, false, true])] {
            var d = doc
            let id = try #require(Ops.combineShapes(ids, op, in: &d))
            #expect(d.layers.map(\.name) == ["Front"] && d.layers[0].id == id)
            guard case .shape(let s) = d.layers[0].content else { Issue.record("not a shape"); return }
            let p = ShapeGeometry.canvasPath(s)
            #expect(p.subpaths.count == 2)
            #expect(at.map { p.outline.contains($0) } == want, "\(op)")
            // and it draws that way
            let img = kit.renderer.render(d, scale: 1), c = CAImage(ciImage: img, rect: img.extent, format: DocPixelFormat(space: .sRGB, bits: 8))
            #expect(at.map { c.alpha[Int($0.y) * 100 + Int($0.x)] > 0.5 } == want, "\(op)")
        }
        #expect(Ops.combinableShapes([ids[0]], in: doc) == nil)
    }

    @Test func aFrontShapeWithAHoleKeepsItWhenCombined() {
        // a ring in front of a square: its hole must not cut the square
        let square = VectorPath.rectangle(CGRect(x: 0, y: 0, width: 50, height: 50))
        var ring = VectorPath.rectangle(CGRect(x: 20, y: 20, width: 60, height: 60))
        var hole = VectorPath.rectangle(CGRect(x: 30, y: 30, width: 40, height: 40)).subpaths[0]
        hole.operation = .subtract
        ring.subpaths.append(hole)
        let u = Ops.combined([square, ring], .combine).outline
        #expect(u.contains(CGPoint(x: 40, y: 40)) && !u.contains(CGPoint(x: 60, y: 60)) && u.contains(CGPoint(x: 75, y: 75)))
        let s = Ops.combined([square, ring], .subtract).outline
        #expect(s.contains(CGPoint(x: 40, y: 40)) && !s.contains(CGPoint(x: 25, y: 25)) && s.contains(CGPoint(x: 5, y: 5)))
    }

    func five() -> PhotonDocument {
        let canvas = DocCanvas(width: 60, height: 60)
        var doc = PhotonDocument(canvas: canvas, layers: ["A", "B", "C", "D", "E"].map { DocLayer(.paint(PaintContent(width: 60, height: 60, transform: .centred(in: canvas))), name: $0) })
        doc.layers[0].isBackground = true
        return doc
    }

    @Test func reverseSwapsTheSelectedLayersAmongThemselves() {
        var d = five()
        let ids = Dictionary(uniqueKeysWithValues: d.layers.map { ($0.name, $0.id) })
        #expect(!Ops.canReverse([ids["B"]!], in: d) && !Ops.canReverse([ids["A"]!, ids["B"]!], in: d))
        #expect(Ops.canReverse([ids["B"]!, ids["E"]!], in: d))
        Ops.arrange([ids["B"]!, ids["D"]!, ids["E"]!], .reverse, in: &d)
        #expect(d.layers.map(\.name) == ["A", "E", "C", "D", "B"])
        Ops.arrange([ids["A"]!, ids["B"]!, ids["E"]!], .reverse, in: &d)
        #expect(d.layers.map(\.name) == ["A", "B", "C", "D", "E"])
    }

    @Test func hiddenLayersCountAGroupOnce() {
        var d = five()
        d.layers[1].visible = false
        var inside = d.layers[2]; inside.visible = false
        var g = DocLayer(.group(GroupContent(children: [inside])), name: "G"); g.visible = false
        d.layers[2] = g
        #expect(Set(Ops.hiddenLayers(in: d)) == [d.layers[1].id, g.id])
    }

    // MARK: Filters

    @Test func filtersPickTheirLayers() throws {
        var d = five()
        d.layers[1].name = "Été sky"; d.layers[1].blend = .multiply; d.layers[1].colorLabel = .red
        d.layers[2].styles = [.dropShadow(StyleShadow())]; d.layers[2].clipped = true
        d.layers[3].mask = LayerMask(Mask(base: 1)); d.layers[3].visible = false
        d.layers.append(DocLayer(.text(TextContent(runs: [TextRun("Hello")], transform: .centred(in: d.canvas))), name: "Hello"))
        func names(_ s: String) throws -> [String] { try #require(LayerFilter(s), "\(s)").layers(in: d, package: kit.package).map(\.name) }
        #expect(try names("kind:type") == ["Hello"])
        #expect(try names("name:ETE") == ["Été sky"])
        #expect(try names("mode:multiply") == ["Été sky"])
        #expect(try names("color:red") == ["Été sky"])
        #expect(try names("effect:drop-shadow") == ["C"])
        #expect(try names("attribute:clipped") == ["C"])
        #expect(try names("attribute:layerMask") == ["D"])
        #expect(try names("attribute:not:visible") == ["D"])
        #expect(try names("attribute:locked") == ["A"])
        #expect(Set(try names("attribute:empty")) == ["A", "Été sky", "C", "D", "E"])
        for bad in ["", "kind", "kind:nonsense", "color:pink", "attribute:not:", "what:ever"] { #expect(LayerFilter(bad) == nil, "\(bad)") }
        #expect(!LayerFilter.kind([]).narrows && !LayerFilter.name(" ").narrows && LayerFilter.color(.none).narrows)
        #expect(LayerFilter.selected([d.layers[4].id]).layers(in: d, package: kit.package).map(\.name) == ["E"])
    }
}
