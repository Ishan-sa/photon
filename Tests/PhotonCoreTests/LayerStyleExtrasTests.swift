import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Satin, Pattern Overlay, contours, stroke fill types, Stroke Emboss, Blend If and styles and the
/// Gradient Editor's midpoints. The subject is a square over white, as in LayerStyleRenderTests.
struct LayerStyleExtrasTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("StyleExtras.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func white() -> DocLayer { DocLayer(.fill(FillContent(.solid(RGB(1, 1, 1))))) }

    func square(_ rgb: (UInt8, UInt8, UInt8) = (0, 0, 0), size: Int = 10, at c: Double = 20) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(size, size) { _, _ in rgb }, format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: size, pixelHeight: size, transform: LayerTransform(x: c, y: c))))
    }

    func render(_ l: DocLayer, _ w: Int = 40, _ h: Int = 40) -> CIImage {
        renderer.render(PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: [white(), l]), scale: 1)
    }

    /// 8-bit sRGB (r, g, b, a) at (x, y), top-left origin.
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

    // MARK: Contours

    @Test func contourCurvesAndPresets() {
        let lin = StyleContour.linear
        #expect(lin.isLinear)
        #expect(abs(lin.value(0.3) - 0.3) < 1e-9)
        #expect(abs(StyleContour.cone.value(0.5) - 1) < 1e-9 && StyleContour.cone.value(0) < 1e-9 && StyleContour.cone.value(1) < 1e-9)
        #expect(abs(StyleContour.cone.value(0.25) - 0.5) < 1e-9, "corner points: straight segments")
        #expect(StyleContour.ring.value(0.5) > 0.99 && StyleContour.ring.value(0.25) > 0.5, "smooth hump")
        #expect(StyleContour.ringDouble.value(0.5) < 0.05)
        #expect(StyleContour.named("ring-double") == .ringDouble)
        #expect(StyleContour.named("Cone - Inverted") == .coneInverted)
        #expect(StyleContour.coneInverted.cliName == "cone-inverted")
        // a missing end point copies its neighbour
        let c = StyleContour("Custom", [ContourPoint(0.5, 0.7)])
        #expect(c.points.count == 3 && abs(c.value(0) - 0.7) < 1e-9 && abs(c.value(1) - 0.7) < 1e-9)
        let t = StyleContour.sawtooth.table(256, antiAlias: true)
        #expect(t.count == 256 && t[128] < 0.9, "anti-aliasing softens the drop")
    }

    @Test func coneContourTurnsTheDropShadowIntoARing() throws {
        var sq = try square(size: 20)                       // covers 10…30
        sq.fill = 0
        var d = StyleShadow()
        d.distance = 0; d.size = 6; d.opacity = 1; d.blend = .normal; d.knocksOut = false
        sq.styles = [.dropShadow(d)]
        let lin = render(sq)
        #expect(px(lin, 20, 20).0 < 20, "linear: solid under the middle \(px(lin, 20, 20))")
        let edgeLin = px(lin, 30, 20).0
        d.contour = .cone
        sq.styles = [.dropShadow(d)]
        let cone = render(sq)
        #expect(px(cone, 20, 20).0 > 230, "cone: clear where the shadow was full \(px(cone, 20, 20))")
        #expect(px(cone, 30, 20).0 < edgeLin - 60, "cone: darkest at the half-way edge \(px(cone, 30, 20)) vs \(edgeLin)")
    }

    @Test func contourShapesTheOuterGlow() throws {
        var sq = try square()
        var g = StyleGlow()
        g.color = RGB(0, 0, 0); g.blend = .normal; g.opacity = 1; g.size = 8
        sq.styles = [.outerGlow(g)]
        let lin = px(render(sq), 26, 20).0
        g.contour = .coneInverted
        sq.styles = [.outerGlow(g)]
        let inv = px(render(sq), 26, 20).0
        #expect(inv > lin + 60, "inverted cone fades the glow at the edge: \(inv) vs \(lin)")
    }

    // MARK: Satin

    @Test func satinShadesTheInterior() throws {
        var sq = try square((255, 0, 0), size: 20)
        var x = StyleSatin()
        x.blend = .normal; x.opacity = 1; x.distance = 0
        sq.styles = [.satin(x)]
        // no offset: the two copies cancel, the contour gives 0, Invert makes it full
        #expect(px(render(sq), 20, 20).0 < 10, "\(px(render(sq), 20, 20))")
        #expect(px(render(sq), 5, 20) == (255, 255, 255, 255), "only inside the shape")
        x.invert = false
        sq.styles = [.satin(x)]
        let plain = px(render(sq), 20, 20)
        #expect(plain.0 >= 254 && plain.1 == 0 && plain.2 == 0, "not inverted: nothing \(plain)")
        x.invert = true; x.distance = 6; x.size = 6; x.angle = 0; x.contour = .linear
        sq.styles = [.satin(x)]
        let out = render(sq)
        // offset copies along x: the middle of the shape is where they agree (dark with Invert),
        // the left and right edges where they differ most (light)
        #expect(px(out, 20, 20).0 < px(out, 12, 20).0 - 40, "middle \(px(out, 20, 20)) vs edge \(px(out, 12, 20))")
        let dec = try JSONDecoder().decode(LayerStyle.self, from: JSONEncoder().encode(LayerStyle.satin(x)))
        #expect(dec == .satin(x))
    }

    // MARK: Pattern Overlay

    @Test func patternOverlayTilesFromTheLayerOrTheCanvas() throws {
        // the checkerboard: 32 px, 16 px cells, grey (204) at its top-left
        var sq = try square((255, 0, 0), size: 32, at: 26)               // covers 10…42
        sq.styles = [.patternOverlay(StylePatternOverlay(PatternFill(.checker)))]
        let a = render(sq, 60, 60)
        #expect(abs(px(a, 11, 11).0 - 204) <= 2, "linked: a grey cell at the layer's corner \(px(a, 11, 11))")
        #expect(px(a, 27, 11).0 > 250, "next cell white \(px(a, 27, 11))")
        #expect(px(a, 5, 5) == (255, 255, 255, 255), "only inside")
        var p = PatternFill(.checker); p.linked = false
        sq.styles = [.patternOverlay(StylePatternOverlay(p))]
        let b = render(sq, 60, 60)
        #expect(abs(px(b, 11, 11).0 - 204) <= 2 && px(b, 17, 11).0 > 250, "from the canvas: cells at 0, 16, 32… \(px(b, 17, 11))")
        p.scale = 50
        sq.styles = [.patternOverlay(StylePatternOverlay(p))]
        let c = render(sq, 60, 60)
        #expect(abs(px(c, 17, 17).0 - 204) <= 2 && px(c, 17, 11).0 > 250, "half scale: 8 px cells \(px(c, 17, 17)) \(px(c, 17, 11))")
        #expect(LayerStyle.patternOverlay(StylePatternOverlay(p)).patterns == [p])
    }

    // MARK: Stroke fill types

    @Test func shapeBurstStrokeRunsAcrossTheStroke() throws {
        var sq = try square()
        var st = StyleStroke()
        st.width = 8; st.position = .outside; st.shapeBurst = true; st.gradient = GradientFill()   // black → white
        #expect(st.fillType == .gradient)
        sq.styles = [.stroke(st)]
        let out = render(sq)
        let near = px(out, 26, 20).0, far = px(out, 32, 20).0
        #expect(near < 80 && far > 170, "dark at the shape, light at the stroke's outer edge: \(near) \(far)")
        // the same along any side: it follows the shape, not a direction
        #expect(abs(px(out, 20, 26).0 - near) < 20 && abs(px(out, 13, 20).0 - near) < 25, "\(px(out, 20, 26)) \(px(out, 13, 20))")
    }

    @Test func patternStrokeUsesThePattern() throws {
        var sq = try square((255, 0, 0))
        var st = StyleStroke()
        st.width = 6; st.fillType = .pattern; st.pattern = PatternFill(.checker)
        sq.styles = [.stroke(st)]
        let v = px(render(sq), 12, 20)
        #expect(v.0 == v.1 && v.1 == v.2 && v.0 > 150, "grey or white from the checkerboard, not the colour: \(v)")
        // older documents: a gradient meant Fill Type Gradient
        let json = #"{"enabled":true,"width":3,"gradient":{"stops":[{"location":0,"color":{"r":0,"g":0,"b":0}},{"location":1,"color":{"r":1,"g":1,"b":1}}]}}"#
        let old = try JSONDecoder().decode(StyleStroke.self, from: Data(json.utf8))
        #expect(old.fillType == .gradient && old.gradient != nil)
    }

    // MARK: Bevel extras

    @Test func strokeEmbossNeedsAStrokeAndShadesIt() throws {
        var sq = try square((128, 128, 128))
        var b = StyleBevel(); b.style = .strokeEmboss; b.size = 4; b.highlightOpacity = 1; b.shadowOpacity = 1
        sq.styles = [.bevel(b)]
        let alone = render(sq)
        #expect(px(alone, 12, 20) == (255, 255, 255, 255) && abs(px(alone, 20, 20).0 - 128) <= 2, "nothing without a stroke")
        var st = StyleStroke(); st.width = 6; st.color = RGB(0.5, 0.5, 0.5)
        sq.styles = [.stroke(st)]
        let plain = render(sq)
        sq.styles = [.stroke(st), .bevel(b)]
        let embossed = render(sq)
        // light from the top left: the stroke's outer left side lights up, its outer right darkens
        #expect(px(embossed, 10, 20).0 > px(plain, 10, 20).0 + 20, "\(px(embossed, 10, 20)) vs \(px(plain, 10, 20))")
        #expect(px(embossed, 30, 20).0 < px(plain, 30, 20).0 - 20, "\(px(embossed, 30, 20)) vs \(px(plain, 30, 20))")
        #expect(abs(px(embossed, 20, 20).0 - 128) <= 2, "the layer itself isn't embossed")
    }

    @Test func glossContourAndTextureChangeTheBevel() throws {
        var sq = try square((128, 128, 128), size: 24)
        var b = StyleBevel(); b.size = 6
        sq.styles = [.bevel(b)]
        let base = TestImages.pixels(render(sq)).p
        b.glossContour = .ringDouble
        sq.styles = [.bevel(b)]
        let gloss = TestImages.pixels(render(sq)).p
        #expect(zip(base, gloss).map { abs($0 - $1) }.max()! > 0.05, "gloss contour reshapes the lighting")
        b.glossContour = .linear; b.textureEnabled = true; b.texture = PatternFill(.dots); b.textureDepth = 300
        sq.styles = [.bevel(b)]
        let tex = render(sq)
        // the flat middle of the layer now has bumps
        var values = Set<Int>()
        for x in 12...28 { values.insert(px(tex, x, 20).0) }
        #expect(values.count > 3, "texture bumps the flat area: \(values.sorted())")
    }

    // MARK: Blend If

    /// Photoshop: Blend If belongs to the blend of the layer's own pixels. Interior effects follow
    /// it only with Blend Interior Effects as Group; exterior ones never do.
    @Test func blendIfReachesInteriorStylesOnlyWhenGrouped() throws {
        var sq = try square()
        sq.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0)))]
        #expect(px(render(sq), 20, 20) == (255, 0, 0, 255))
        var b = BlendIf(); b.gray.this = BlendIfRange(20, 20, 255, 255)     // the black content drops out
        sq.blendIf = b
        #expect(px(render(sq), 20, 20) == (255, 0, 0, 255), "the overlay paints after the blend: \(px(render(sq), 20, 20))")
        sq.blending.blendInteriorAsGroup = true
        #expect(px(render(sq), 20, 20) == (255, 255, 255, 255), "the overlay goes with it: \(px(render(sq), 20, 20))")
        // the underlying range on a white backdrop leaves a drop shadow alone
        var d = StyleShadow(); d.distance = 6; d.size = 0; d.opacity = 1; d.blend = .normal
        sq.styles = [.dropShadow(d)]
        sq.blendIf = nil
        #expect(px(render(sq), 23, 28).0 < 20, "the shadow")
        var u = BlendIf(); u.gray.underlying = BlendIfRange(0, 0, 200, 200)
        sq.blendIf = u
        #expect(px(render(sq), 23, 28).0 < 20, "still there over white: \(px(render(sq), 23, 28))")
    }

    // MARK: Gradient Editor

    @Test func gradientMidpointsAndOpacityStops() {
        var g = GradientFill()                                 // black → white
        #expect(abs(g.color(at: 0.25).r - 0.25) < 1e-9)
        g.setMidpoint(0, 0.25)
        #expect(abs(g.color(at: 0.25).r - 0.5) < 1e-6, "the midpoint is where the ends mix 50/50")
        #expect(g.color(at: 0.6).r > 0.6)
        g.opacityStops = [GradientOpacityStop(0, 1), GradientOpacityStop(0.5, 0, midpoint: 0.5), GradientOpacityStop(1, 1)]
        #expect(abs(g.opacity(at: 0.5)) < 1e-9 && abs(g.opacity(at: 0.25) - 0.5) < 1e-9 && !g.isOpaque)
        let i = g.addColorStop(at: 0.5)
        #expect(g.stops.count == 3 && g.sortedStops[i].location == 0.5 && g.midpoints.count == 2)
        g.removeColorStop(i)
        #expect(g.stops.count == 2)
        // round trip, and documents from before midpoints decode with defaults
        let back = try! JSONDecoder().decode(GradientFill.self, from: JSONEncoder().encode(g))
        #expect(back == g)
        let old = try! JSONDecoder().decode(GradientFill.self, from: Data(#"{"stops":[{"location":0,"color":{"r":1,"g":0,"b":0}}],"style":"radial"}"#.utf8))
        #expect(old.style == .radial && old.midpoints.isEmpty && old.scale == 100)
    }

    @Test func paramsCoverTheNewStyles() throws {
        let s = try LayerStyleParams.make(.satin, try LayerStyleParams.pairs(["distance=4,contour=ring,invert=off,color=#ff0000"]))
        guard case .satin(let x) = s else { Issue.record("not satin"); return }
        #expect(x.distance == 4 && x.contour == .ring && !x.invert && x.color == RGB(1, 0, 0))
        let p = try LayerStyleParams.make(.patternOverlay, try LayerStyleParams.pairs(["pattern=dots,scale=50,link=off"]))
        guard case .patternOverlay(let o) = p else { Issue.record("not pattern"); return }
        #expect(o.pattern.patternID == BuiltInPattern.dots.id && o.pattern.scale == 50 && !o.pattern.linked)
        let st = try LayerStyleParams.make(.stroke, try LayerStyleParams.pairs(["gradient-style=shape-burst"]))
        guard case .stroke(let k) = st else { Issue.record("not stroke"); return }
        #expect(k.shapeBurst && k.fillType == .gradient)
        let bv = try LayerStyleParams.make(.bevel, try LayerStyleParams.pairs(["style=stroke,gloss-contour=cone,texture=noise,texture-depth=-200"]))
        guard case .bevel(let bb) = bv else { Issue.record("not bevel"); return }
        #expect(bb.style == .strokeEmboss && bb.glossContour == .cone && bb.textureEnabled && bb.textureDepth == -200)
        #expect(LayerStyleKind.named("pattern-overlay") == .patternOverlay && LayerStyleKind.named("satin") == .satin)
        #expect(LayerStyleParams.describe(p).contains { $0 == ("pattern", "dots") })
    }

    // MARK: Style presets and Create Layers

    @Test func stylePresetsApplyAndSave() throws {
        var l = try square()
        l.styles = [.stroke(StyleStroke())]
        let neon = try #require(StylePreset.builtIn.first { $0.name == "Neon Glow" })
        neon.apply(to: &l)
        #expect(l.styles.map(\.kind) == [.colorOverlay, .innerGlow, .outerGlow], "replaces")
        StylePreset.builtIn[3].apply(to: &l, add: true)
        #expect(l.styles.count == 4, "⇧ adds")
        let glass = try #require(StylePreset.builtIn.first { $0.name == "Glass Button" })
        glass.apply(to: &l)
        #expect(l.fill == 0.6)
        let lib = StylePresetLibrary(file: TestImages.dir().appendingPathComponent("styles-\(UUID().uuidString).json"))
        var mine = l
        mine.blend = .multiply
        let p = try lib.add(StylePreset(name: "Mine", from: mine))
        #expect(lib.saved.map(\.name) == ["Mine"] && lib.find("mine")?.id == p.id && lib.find("neon glow") != nil)
        #expect(lib.saved[0].blend == .multiply && lib.saved[0].styles == mine.styles)
        try lib.rename(p.id, to: "Ours"); #expect(lib.saved[0].name == "Ours")
        try lib.remove(p.id); #expect(lib.saved.isEmpty)
        // every built-in renders
        for b in StylePreset.builtIn where !b.styles.isEmpty {
            var sq = try square((128, 128, 128), size: 20)
            b.apply(to: &sq)
            _ = TestImages.pixels(render(sq))
        }
    }

    // This one found the misplaced blur on macOS 26 (LayerStyleRender's `blur`): 0.87 apart there, 0.003 here.
    @Test
    func createLayersSplitsTheEffectsAndLooksTheSame() throws {
        var sq = try square((0, 0, 255), size: 16)
        sq.name = "Box"
        var d = StyleShadow(); d.distance = 4; d.size = 3; d.opacity = 0.6
        var ov = StyleColorOverlay(color: RGB(1, 0, 0)); ov.opacity = 0.5
        var b = StyleBevel(); b.size = 3
        sq.styles = [.dropShadow(d), .colorOverlay(ov), .stroke(StyleStroke()), .bevel(b)]
        var doc = PhotonDocument(canvas: DocCanvas(width: 40, height: 40), layers: [white(), sq])
        let before = TestImages.pixels(renderer.render(doc, scale: 1)).p
        let made = try LayerStyleLayers.createLayers(sq.id, in: &doc, renderer: renderer)
        #expect(made.count == 5)
        #expect(doc.layers.map(\.name) == ["", "Box's Drop Shadow", "Box", "Box's Color Overlay", "Box's Stroke",
                                            "Box's Inner Bevel Highlights", "Box's Inner Bevel Shadows"].enumerated().map { i, n in i == 0 ? doc.layers[0].name : n })
        #expect(doc.layers[2].styles.isEmpty)
        #expect(doc.layers[3].clipped && !doc.layers[4].clipped && !doc.layers[1].clipped)
        #expect(doc.layers[1].blend == .multiply && abs(doc.layers[1].opacity - 0.6) < 1e-9 && abs(doc.layers[3].opacity - 0.5) < 1e-9)
        let after = TestImages.pixels(renderer.render(doc, scale: 1)).p
        let diff = zip(before, after).map { abs($0 - $1) }
        #expect(diff.max()! < 0.03, "max \(diff.max()!)")
    }

    /// The effects macOS 26 put a few pixels off, at a small size on a half-filled layer: colour and opacity
    /// added up down each column and along each row, as macOS 27 draws them.
    @Test func smallEffectsSitWhereTheyShould() throws {
        var d = StyleShadow(); d.distance = 4; d.size = 3; d.spread = 0; d.opacity = 1; d.blend = .normal
        var g = StyleGlow(); g.size = 3; g.spread = 0; g.technique = .softer; g.opacity = 1; g.blend = .normal
        var b = StyleBevel(); b.style = .outerBevel; b.technique = .smooth; b.size = 3; b.soften = 1
        let cases: [(String, LayerStyle, [Float], [Float])] = [
            ("Drop Shadow", .dropShadow(d),
             [0, 0, 0, 0, 0, 0, 0, 0, 0, 0.02, 0.16, 0.76, 16.55, 17.28, 18.19, 18.93, 19.31, 19.44, 19.47, 19.48, 19.48, 19.48, 19.48, 19.48, 19.48, 19.47, 19.44, 19.31, 13.46, 10.08, 5.91, 2.53, 0.76, 0.16, 0.02, 0, 0, 0, 0, 0],
             [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0.01, 0.09, 16.06, 16.23, 16.57, 17.08, 17.57, 17.91, 18.06, 18.11, 18.12, 18.12, 18.12, 18.12, 18.12, 18.12, 18.12, 18.1, 15.51, 14.28, 11.65, 7.85, 4.1, 1.58, 0.44, 0.08, 0.01, 0, 0, 0]),
            ("Outer Glow, Softer", .outerGlow(g),
             [0, 0, 0, 0, 0, 0, 0, 0.14, 1.1, 5.37, 17.79, 41.53, 21.2, 22.93, 23.84, 24.16, 24.23, 24.25, 24.25, 24.25, 24.25, 24.25, 24.25, 24.23, 24.16, 23.84, 22.93, 21.2, 41.53, 17.79, 5.37, 1.1, 0.14, 0, 0, 0, 0, 0, 0, 0],
             [0, 0, 0, 0, 0, 0, 0, 0.14, 1.1, 5.37, 17.79, 41.54, 21.2, 22.93, 23.84, 24.16, 24.23, 24.25, 24.25, 24.25, 24.25, 24.25, 24.25, 24.23, 24.16, 23.84, 22.93, 21.2, 41.54, 17.79, 5.37, 1.1, 0.14, 0, 0, 0, 0, 0, 0, 0]),
            ("Outer Bevel, Smooth", .bevel(b),
             [0, 0, 0, 0, 0, 0.03, 0.31, 1.71, 5.97, 12.92, 18.13, 21.52, 24.28, 25.19, 25.22, 25.07, 24.97, 24.95, 24.94, 24.94, 24.94, 24.94, 24.93, 24.9, 24.73, 24.27, 23.21, 21.41, 12.76, 10.73, 5.68, 1.96, 0.47, 0.08, 0.01, 0, 0, 0, 0, 0],
             [0, 0, 0, 0, 0, 0.04, 0.52, 3.01, 10.96, 25.42, 37.43, 38.77, 21.78, 21.76, 21.35, 21.03, 20.89, 20.84, 20.83, 20.83, 20.83, 20.83, 20.82, 20.77, 20.57, 20.01, 19.12, 18.52, 13.32, 12.55, 8.22, 3.19, 0.79, 0.13, 0.01, 0, 0, 0, 0, 0]),
        ]
        for (name, style, columns, rows) in cases {
            var l = try square((0, 0, 255), size: 16, at: 20)
            l.styles = [style]; l.fill = 0.5
            var px = [Float](repeating: 0, count: 6400)
            DocumentRenderer.context.render(renderer.render(PhotonDocument(canvas: DocCanvas(width: 40, height: 40), layers: [l]), scale: 1), toBitmap: &px,
                                            rowBytes: 640, bounds: CGRect(x: 0, y: 0, width: 40, height: 40), format: .RGBAf, colorSpace: nil)
            var c = [Float](repeating: 0, count: 40), r = c
            for y in 0..<40 { for x in 0..<40 { let i = (y * 40 + x) * 4, v = px[i] + px[i + 1] + px[i + 2] + px[i + 3]; c[x] += v; r[y] += v } }
            let off = zip(c + r, columns + rows).map { abs($0 - $1) }.max()!
            #expect(off < 0.3, "\(name): \(off)")
        }
    }
}
