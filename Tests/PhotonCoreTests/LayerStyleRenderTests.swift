import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Layer styles against hand-worked Photoshop results (8-bit sRGB numbers). The usual subject is a
/// 10×10 square covering 15…25 on a 40×40 canvas over white.
struct LayerStyleRenderTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("Styles.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func solid(_ r: Double, _ g: Double, _ b: Double) -> DocLayer { DocLayer(.fill(FillContent(.solid(RGB(r, g, b))))) }

    func doc(_ layers: [DocLayer], _ w: Int = 40, _ h: Int = 40) -> PhotonDocument {
        PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: layers)
    }

    func square(_ rgb: (UInt8, UInt8, UInt8) = (0, 0, 0), size: Int = 10, at c: Double = 20) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(size, size) { _, _ in rgb }, format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: size, pixelHeight: size, transform: LayerTransform(x: c, y: c))))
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

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ tol: Int = 3) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && abs(a.3 - b.3) <= tol
    }

    func render(_ l: DocLayer, under bg: DocLayer? = nil, _ change: (inout PhotonDocument) -> Void = { _ in }) -> CIImage {
        var d = doc([bg ?? solid(1, 1, 1), l])
        change(&d)
        return renderer.render(d, scale: 1)
    }

    // MARK: Overlays and Fill

    @Test func colorOverlayReplacesTheColourAndSurvivesFillZero() throws {
        var sq = try square()
        sq.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0)))]
        #expect(near(px(render(sq), 20, 20), (255, 0, 0, 255)))
        #expect(near(px(render(sq), 10, 20), (255, 255, 255, 255)), "only inside the shape")
        sq.fill = 0
        #expect(near(px(render(sq), 20, 20), (255, 0, 0, 255)), "Fill doesn't fade styles")
        sq.fill = 1; sq.opacity = 0.5
        #expect(near(px(render(sq), 20, 20), (255, 128, 128, 255), 2), "Opacity fades them: \(px(render(sq), 20, 20))")
    }

    @Test func multiplyOverlayMultipliesTheContent() throws {
        var sq = try square((128, 128, 128))
        sq.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0.5, 0), blend: .multiply))]
        // 128 × (255, 128, 0) / 255 = 128, 64, 0
        #expect(near(px(render(sq), 20, 20), (128, 64, 0, 255), 2), "\(px(render(sq), 20, 20))")
    }

    @Test func gradientOverlayRunsAcrossTheLayer() throws {
        var sq = try square((255, 0, 0))
        var o = StyleGradientOverlay()
        o.gradient.angle = 0                                      // left → right, black → white
        sq.styles = [.gradientOverlay(o)]
        let out = render(sq)
        #expect(px(out, 15, 20).0 < 30, "left edge dark: \(px(out, 15, 20))")
        #expect(px(out, 24, 20).0 > 220, "right edge light: \(px(out, 24, 20))")
        #expect(px(out, 20, 20).0 > 110 && px(out, 20, 20).0 < 150, "middle grey: \(px(out, 20, 20))")
        o.gradient.reverse = true
        sq.styles = [.gradientOverlay(o)]
        #expect(px(render(sq), 15, 20).0 > 220, "reversed")
    }

    // MARK: Stroke

    @Test func strokeOutsideInsideAndCentre() throws {
        var sq = try square()
        var st = StyleStroke(); st.width = 3; st.color = RGB(1, 0, 0)
        sq.styles = [.stroke(st)]
        var out = render(sq)
        #expect(near(px(out, 13, 20), (255, 0, 0, 255)), "outside, 2 px out: \(px(out, 13, 20))")
        #expect(near(px(out, 11, 20), (255, 255, 255, 255)), "4 px out is clear: \(px(out, 11, 20))")
        #expect(near(px(out, 16, 20), (0, 0, 0, 255)), "content untouched: \(px(out, 16, 20))")

        st.position = .inside; sq.styles = [.stroke(st)]
        out = render(sq)
        #expect(near(px(out, 16, 20), (255, 0, 0, 255)), "inside: \(px(out, 16, 20))")
        #expect(near(px(out, 20, 20), (0, 0, 0, 255)), "centre stays: \(px(out, 20, 20))")
        #expect(near(px(out, 13, 20), (255, 255, 255, 255)), "nothing outside: \(px(out, 13, 20))")

        st.position = .center; st.width = 4; sq.styles = [.stroke(st)]
        out = render(sq)
        #expect(near(px(out, 14, 20), (255, 0, 0, 255)), "centre, out: \(px(out, 14, 20))")
        #expect(near(px(out, 15, 20), (255, 0, 0, 255)), "centre, in: \(px(out, 15, 20))")
        #expect(near(px(out, 20, 20), (0, 0, 0, 255)))
    }

    @Test func strokeOnShapeAndTextLayers() throws {
        // a 20×20 shape layer (centre 30,30 → 20…40)
        var shape = DocLayer(.shape(ShapeContent(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 20)),
                                                 fill: FillContent(.solid(RGB(0, 0, 1))), transform: LayerTransform(x: 30, y: 30))))
        var st = StyleStroke(); st.width = 4; st.color = RGB(1, 0, 0)
        shape.styles = [.stroke(st)]
        var out = renderer.render(doc([solid(1, 1, 1), shape], 60, 60), scale: 1)
        #expect(near(px(out, 17, 30), (255, 0, 0, 255)), "outside the shape: \(px(out, 17, 30))")
        #expect(near(px(out, 30, 30), (0, 0, 255, 255)))
        #expect(near(px(out, 14, 30), (255, 255, 255, 255)))
        // corners round off, as in Photoshop: diagonal 3 px out is in, 4 px out of both edges isn't
        #expect(px(out, 18, 18).1 < 60, "\(px(out, 18, 18))")
        #expect(px(out, 16, 16).1 > 200, "\(px(out, 16, 16))")

        // a text layer: the stroke hugs the glyphs, outside their pixels
        var run = TextRun("IH"); run.font = "HelveticaNeue-Bold"; run.size = 40; run.color = .black
        var text = DocLayer(.text(TextContent(runs: [run], transform: LayerTransform(x: 100, y: 50))))
        func reds(_ img: CIImage) -> Int {
            let p = TestImages.pixels(img)
            return stride(from: 0, to: p.p.count, by: 4).filter { p.p[$0] > 0.8 && p.p[$0 + 1] < 0.1 && p.p[$0 + 3] > 0.9 }.count
        }
        let plain = renderer.render(PhotonDocument(canvas: DocCanvas(width: 200, height: 100, ppi: 72), layers: [solid(1, 1, 1), text]), scale: 1)
        text.styles = [.stroke(st)]
        out = renderer.render(PhotonDocument(canvas: DocCanvas(width: 200, height: 100, ppi: 72), layers: [solid(1, 1, 1), text]), scale: 1)
        #expect(reds(plain) == 0 && reds(out) > 300, "stroked text: \(reds(out)) red px")
        // black glyphs stay black inside
        let p0 = TestImages.pixels(plain).p, p1 = TestImages.pixels(out).p
        let dark = stride(from: 0, to: p0.count, by: 4).filter { p0[$0] < 0.02 && p0[$0 + 3] > 0.99 }
        #expect(!dark.isEmpty && dark.allSatisfy { p1[$0] < 0.05 })
    }

    @Test func outsideStrokeHasNoSeamAndHidesInsideAtFillZero() throws {
        var sq = try square((0, 0, 255))
        var st = StyleStroke(); st.width = 2; st.color = RGB(1, 0, 0)
        sq.styles = [.stroke(st)]
        // the stroke meets the content exactly: no white shows at the content's edge
        let out = render(sq)
        #expect(px(out, 14, 20).1 < 5 && px(out, 15, 20).1 < 5, "\(px(out, 14, 20)) \(px(out, 15, 20))")
        sq.fill = 0
        #expect(near(px(render(sq), 20, 20), (255, 255, 255, 255)), "Fill 0: the stroke stays outside")
        #expect(near(px(render(sq), 14, 20), (255, 0, 0, 255)))
    }

    // MARK: Shadows

    @Test func dropShadowSpreadAndDistance() throws {
        var sq = try square()
        var d = StyleShadow()
        d.blend = .normal; d.opacity = 1; d.distance = 0; d.size = 4; d.spread = 100   // a hard 4 px grow
        sq.styles = [.dropShadow(d)]
        var out = render(sq)
        #expect(near(px(out, 12, 20), (0, 0, 0, 255)), "\(px(out, 12, 20))")
        #expect(near(px(out, 9, 20), (255, 255, 255, 255)), "\(px(out, 9, 20))")

        d.spread = 0; d.size = 6
        sq.styles = [.dropShadow(d)]
        out = render(sq)
        let edge = px(out, 14, 20).0, far = px(out, 11, 20).0
        #expect(edge < far && far < 255, "soft fall-off: \(edge) then \(far)")
    }

    @Test func globalLightDrivesShadowsThatUseIt() throws {
        var sq = try square()
        var d = StyleShadow()
        d.blend = .normal; d.opacity = 1; d.distance = 8; d.size = 0; d.angle = 0; d.useGlobalLight = true
        sq.styles = [.dropShadow(d)]
        let down = render(sq) { $0.globalLightAngle = 90 }          // light from the top
        #expect(near(px(down, 20, 30), (0, 0, 0, 255)) && near(px(down, 30, 20), (255, 255, 255, 255)))
        let right = render(sq) { $0.globalLightAngle = 180 }        // light from the left
        #expect(near(px(right, 30, 20), (0, 0, 0, 255)) && near(px(right, 20, 30), (255, 255, 255, 255)))
        d.useGlobalLight = false; sq.styles = [.dropShadow(d)]       // its own angle: light from the right
        #expect(near(px(render(sq) { $0.globalLightAngle = 90 }, 10, 20), (0, 0, 0, 255)))
    }

    @Test func knockoutHidesTheShadowUnderALayerWithLowFill() throws {
        var sq = try square()
        var d = StyleShadow()
        d.blend = .normal; d.opacity = 1; d.distance = 3; d.size = 0; d.angle = 90
        sq.styles = [.dropShadow(d)]
        sq.fill = 0
        #expect(near(px(render(sq), 20, 20), (255, 255, 255, 255)), "knocked out: \(px(render(sq), 20, 20))")
        #expect(near(px(render(sq), 20, 26), (0, 0, 0, 255)))
        d.knocksOut = false; sq.styles = [.dropShadow(d)]
        #expect(near(px(render(sq), 20, 20), (0, 0, 0, 255)), "shows through")
    }

    @Test func innerShadowFallsInsideTheLitEdge() throws {
        var sq = try square((0, 0, 255))
        var d = StyleShadow()
        d.blend = .normal; d.opacity = 1; d.distance = 3; d.size = 0; d.angle = 90   // light from the top
        sq.styles = [.innerShadow(d)]
        let out = render(sq)
        #expect(near(px(out, 20, 16), (0, 0, 0, 255)), "top rows: \(px(out, 20, 16))")
        #expect(near(px(out, 20, 20), (0, 0, 255, 255)), "middle: \(px(out, 20, 20))")
        #expect(near(px(out, 20, 24), (0, 0, 255, 255)), "bottom: \(px(out, 20, 24))")
        #expect(near(px(out, 20, 12), (255, 255, 255, 255)), "never outside")
    }

    // MARK: Glows

    @Test func outerGlowPreciseFallsLinearly() throws {
        var sq = try square()
        var g = StyleGlow()
        g.blend = .normal; g.opacity = 1; g.color = RGB(1, 0, 0); g.size = 8; g.technique = .precise
        sq.styles = [.outerGlow(g)]
        let out = render(sq)
        let at1 = px(out, 14, 20), at5 = px(out, 10, 20), at10 = px(out, 5, 20)
        #expect(at1.1 < 70, "strong next to the edge: \(at1)")
        #expect(at5.1 > at1.1 && at5.1 < 230, "weaker further out: \(at5)")
        #expect(near(at10, (255, 255, 255, 255), 6), "gone past its size: \(at10)")
        #expect(near(px(out, 20, 20), (0, 0, 0, 255)), "not over the content")
    }

    @Test func wideGlowFallsToNothingAtItsSize() throws {
        // a glow wider than the flood's first step, its region well inside the canvas
        var sq = try square(size: 20, at: 100)                          // 90…110 on 200×200
        var g = StyleGlow()
        g.blend = .normal; g.opacity = 1; g.color = RGB(0, 0, 0); g.size = 40; g.technique = .precise
        sq.styles = [.outerGlow(g)]
        let out = renderer.render(doc([solid(1, 1, 1), sq], 200, 200), scale: 1)
        // 20 px out: about half; 36 px out: almost nothing; 45 px out: nothing
        #expect(abs(px(out, 100, 69).0 - 128) < 30, "\(px(out, 100, 69))")
        #expect(px(out, 100, 53).0 > 225, "\(px(out, 100, 53))")
        #expect(near(px(out, 100, 44), (255, 255, 255, 255)), "\(px(out, 100, 44))")
    }

    @Test func innerGlowFromTheEdgeOrTheCentre() throws {
        var sq = try square(size: 20)                                   // 10…30
        var g = StyleGlow()
        g.blend = .normal; g.opacity = 1; g.color = RGB(1, 0, 0); g.size = 4; g.technique = .precise
        sq.styles = [.innerGlow(g)]
        var out = render(sq)
        #expect(px(out, 10, 20).0 > 200, "edge glows: \(px(out, 10, 20))")
        #expect(near(px(out, 20, 20), (0, 0, 0, 255)), "centre doesn't: \(px(out, 20, 20))")
        g.source = .center; sq.styles = [.innerGlow(g)]
        out = render(sq)
        #expect(near(px(out, 20, 20), (255, 0, 0, 255)), "centre glows: \(px(out, 20, 20))")
        #expect(px(out, 10, 20).0 < 60, "edge doesn't: \(px(out, 10, 20))")
    }

    @Test func gradientGlowTakesItsColourFromTheGradient() throws {
        var sq = try square()
        var g = StyleGlow()
        g.blend = .normal; g.opacity = 1; g.size = 8; g.technique = .precise
        var grad = GradientFill(); grad.stops = [GradientStop(0, RGB(0, 0, 1)), GradientStop(1, RGB(0, 1, 0))]
        g.gradient = grad
        sq.styles = [.outerGlow(g)]
        let near1 = px(render(sq), 14, 20)
        #expect(near1.2 > near1.1, "blue at the edge: \(near1)")
    }

    // MARK: Bevel

    @Test func innerBevelLightsTheEdgeFacingTheLight() throws {
        var sq = try square((128, 128, 128), size: 20)                    // 10…30
        var b = StyleBevel(); b.size = 5; b.angle = 120; b.altitude = 30; b.highlightOpacity = 1; b.shadowOpacity = 1
        sq.styles = [.bevel(b)]
        let out = render(sq)
        let tl = px(out, 12, 12), br = px(out, 27, 27), mid = px(out, 20, 20)
        #expect(tl.0 > 160, "top-left lit: \(tl)")
        #expect(br.0 < 90, "bottom-right shaded: \(br)")
        #expect(abs(mid.0 - 128) <= 3, "flat middle unchanged: \(mid)")
        #expect(near(px(out, 6, 6), (255, 255, 255, 255)), "inner bevel stays inside")

        b.up = false; sq.styles = [.bevel(b)]
        let down = render(sq)
        #expect(px(down, 12, 12).0 < 90 && px(down, 27, 27).0 > 160, "Down swaps them")

        b.up = true; b.style = .outerBevel; sq.styles = [.bevel(b)]
        let outer = render(sq, under: solid(0.5, 0.5, 0.5))
        #expect(px(outer, 8, 15).0 > 140, "outer bevel lights outside: \(px(outer, 8, 15))")
        #expect(abs(px(outer, 13, 20).0 - 128) <= 3, "not inside: \(px(outer, 13, 20))")

        for technique in [BevelTechnique.chiselHard, .chiselSoft] {
            b.style = .innerBevel; b.technique = technique; sq.styles = [.bevel(b)]
            let c = render(sq)
            #expect(px(c, 12, 12).0 > 160 && px(c, 27, 27).0 < 90, "\(technique): \(px(c, 12, 12)) \(px(c, 27, 27))")
        }
        b.technique = .smooth
        for style in [BevelStyle.emboss, .pillowEmboss] {
            b.style = style; sq.styles = [.bevel(b)]
            let e = render(sq, under: solid(0.5, 0.5, 0.5))
            #expect(px(e, 10, 20).0 != 128 || px(e, 20, 10).0 != 128, "\(style) shades the edge")
        }
    }

    // MARK: Order, disabling, groups

    @Test func stylesCompositeInPhotoshopsOrder() throws {
        var sq = try square()
        var st = StyleStroke(); st.width = 2; st.position = .inside; st.color = RGB(0, 1, 0)
        // listed out of order: the stroke still goes over the colour overlay
        sq.styles = [.stroke(st), .colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0)))]
        let out = render(sq)
        #expect(near(px(out, 15, 20), (0, 255, 0, 255)), "stroke on top: \(px(out, 15, 20))")
        #expect(near(px(out, 20, 20), (255, 0, 0, 255)))
    }

    @Test func disabledStylesDontRender() throws {
        var sq = try square()
        var o = StyleColorOverlay(color: RGB(1, 0, 0)); o.enabled = false
        sq.styles = [.colorOverlay(o)]
        #expect(near(px(render(sq), 20, 20), (0, 0, 0, 255)))
    }

    @Test func passThroughGroupOverlayGoesOverItsChildren() throws {
        let sq = try square()
        var group = DocLayer(.group(GroupContent(children: [sq])), name: "Group")
        var st = StyleStroke(); st.width = 2; st.position = .inside; st.color = RGB(1, 0, 0)
        group.styles = [.stroke(st)]
        let out = renderer.render(doc([solid(1, 1, 1), group]), scale: 1)
        #expect(near(px(out, 15, 20), (255, 0, 0, 255)), "\(px(out, 15, 20))")
        #expect(near(px(out, 20, 20), (0, 0, 0, 255)))
    }

    /// As in Photoshop: the base's overlay hides what's clipped to it, unless Blend Interior Effects
    /// as Group is on.
    @Test func theBasesOverlayCoversItsClippedLayersUnlessGrouped() throws {
        var base = try square()
        var st = StyleStroke(); st.width = 2; st.position = .inside; st.color = RGB(0, 1, 0)
        base.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0))), .stroke(st)]
        var clip = try square((0, 0, 255), size: 4, at: 22)                    // 20…24
        clip.clipped = true
        for grouped in [false, true] {
            base.blending.blendInteriorAsGroup = grouped
            let out = renderer.render(doc([solid(1, 1, 1), base, clip]), scale: 1)
            #expect(near(px(out, 18, 18), (255, 0, 0, 255)), "base overlay: \(px(out, 18, 18))")
            #expect(near(px(out, 22, 22), grouped ? (0, 0, 255, 255) : (255, 0, 0, 255)), "clipped layer: \(px(out, 22, 22))")
            #expect(near(px(out, 15, 20), (0, 255, 0, 255)), "stroke on top: \(px(out, 15, 20))")
        }
    }

    @Test func stylesScaleWithTheRender() throws {
        var sq = try square()
        var st = StyleStroke(); st.width = 4; st.color = RGB(1, 0, 0)
        sq.styles = [.stroke(st)]
        let half = renderer.render(doc([solid(1, 1, 1), sq]), scale: 0.5)   // square 7.5…12.5, stroke 2 px
        #expect(near(px(half, 6, 10), (255, 0, 0, 255)), "\(px(half, 6, 10))")
        #expect(near(px(half, 4, 10), (255, 255, 255, 255)), "\(px(half, 4, 10))")
    }

    // MARK: Cache

    @Test func styleRendersAreCachedAndOpacityDoesntRedrawThem() throws {
        let r = DocumentRenderer(package: package)
        var sq = try square()
        var d = StyleShadow(); d.size = 4
        sq.styles = [.dropShadow(d), .stroke(StyleStroke())]
        var dd = doc([solid(1, 1, 1), sq])
        _ = TestImages.pixels(r.render(dd, scale: 1))
        let draws = r.cache.drawRuns
        #expect(draws == 2)
        dd.layers[1].opacity = 0.4
        dd.layers[1].blend = .multiply
        _ = TestImages.pixels(r.render(dd, scale: 1))
        #expect(r.cache.drawRuns == draws, "Opacity, blend: no style redraw")
        var st = StyleStroke(); st.width = 6
        dd.layers[1].styles[1] = .stroke(st)
        _ = TestImages.pixels(r.render(dd, scale: 1))
        #expect(r.cache.drawRuns == draws + 1, "one changed style, one redraw")
    }

    // MARK: Blend If

    @Test func blendIfUnderlyingHidesTheLayerOverDarkPixels() throws {
        let id = try package.addAsset(image: TestImages.cgImage(20, 10) { x, _ in x < 10 ? (50, 50, 50) : (200, 200, 200) }, format: .legacy)
        let bg = DocLayer(.image(ImageContent(assetID: id, pixelWidth: 20, pixelHeight: 10, transform: LayerTransform(x: 10, y: 5))))
        var red = solid(1, 0, 0)
        var b = BlendIf(); b.gray.underlying = BlendIfRange(128, 128, 255, 255)
        red.blendIf = b
        let out = renderer.render(doc([bg, red], 20, 10), scale: 1)
        #expect(near(px(out, 4, 5), (50, 50, 50, 255)), "dark below: hidden \(px(out, 4, 5))")
        #expect(near(px(out, 15, 5), (255, 0, 0, 255)), "light below: shows \(px(out, 15, 5))")

        var th = BlendIf(); th.red.this = BlendIfRange(0, 0, 100, 100)        // this layer's red 255 > 100: drops out
        red.blendIf = th
        #expect(near(px(renderer.render(doc([bg, red], 20, 10), scale: 1), 15, 5), (200, 200, 200, 255)))
        #expect(BlendIfRange(100, 140, 200, 240).weight(120) == 0.5)
        #expect(BlendIfRange(100, 140, 200, 240).weight(220) == 0.5)
    }

    // MARK: Model

    @Test func stylesRoundTripAndOldDocumentsDecode() throws {
        var l = DocLayer(.paint(PaintContent(width: 4, height: 4, transform: LayerTransform(x: 2, y: 2))))
        l.styles = LayerStyleKind.allCases.map(\.defaultStyle)
        var b = BlendIf(); b.blue.this = BlendIfRange(10, 20, 30, 40)
        l.blendIf = b
        var d = doc([l]); d.globalLightAngle = 45; d.globalLightAltitude = 60
        let back = try JSONDecoder().decode(PhotonDocument.self, from: JSONEncoder().encode(d))
        #expect(back == d)

        // phase 1 wrote styles with fewer fields, and a stroke as a shape stroke
        let old = #"[{"dropShadow":{"_0":{"color":{"r":0,"g":0,"b":0},"opacity":0.5,"angle":90,"distance":3,"size":2}}},"#
            + #"{"stroke":{"_0":{"color":{"r":1,"g":0,"b":0},"width":2,"alignment":"center","dash":[]}}},{"satin":{}}]"#
        let lossy = try JSONDecoder().decode(LossyArray<LayerStyle>.self, from: Data(old.utf8)).values
        #expect(lossy.count == 2)
        guard case .dropShadow(let s) = lossy[0], case .stroke(let k) = lossy[1] else { Issue.record("kinds"); return }
        #expect(s.opacity == 0.5 && s.angle == 90 && s.enabled && s.knocksOut && !s.useGlobalLight && s.blend == .multiply)
        #expect(k.position == .center && k.width == 2 && k.opacity == 1)
        #expect(LayerStyleKind.named("drop-shadow") == .dropShadow && LayerStyleKind.named("Bevel & Emboss") == .bevel)
    }
}
