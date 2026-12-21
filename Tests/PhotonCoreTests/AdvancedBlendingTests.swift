import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Fill opacity in the special eight modes and Blending Options ▸ Advanced Blending (channels,
/// knockout, the five checkboxes), against worked values.
struct AdvancedBlendingTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("AdvancedBlending.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func solid(_ r: Double, _ g: Double, _ b: Double, _ name: String = "Fill") -> DocLayer {
        DocLayer(.fill(FillContent(.solid(RGB(r, g, b)))), name: name)
    }

    func square(_ rgb: (UInt8, UInt8, UInt8), size: Int = 10, at c: Double = 20, name: String = "Square") throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(size, size) { _, _ in rgb }, format: .legacy)
        return DocLayer(.image(ImageContent(assetID: id, pixelWidth: size, pixelHeight: size, transform: LayerTransform(x: c, y: c))), name: name)
    }

    func render(_ layers: [DocLayer], _ w: Int = 40, _ h: Int = 40) -> CIImage {
        renderer.render(PhotonDocument(canvas: DocCanvas(width: w, height: h), layers: layers), scale: 1)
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

    func near(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int), _ tol: Int = 2) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol && abs(a.3 - b.3) <= tol
    }

    // MARK: Fill in the special eight

    /// Worked values: (backdrop, layer, Fill 50% result, Opacity 50% result).
    static let worked: [(BlendMode, Double, Double, Double, Double)] = [
        (.linearDodge, 0.6, 0.6, 0.9, 0.8),            // min(1, .6 + .5·.6) vs .6 + (1 − .6)·.5
        (.colorDodge, 0.5, 0.8, 0.5 / 0.6, 0.75),      // dodge(.5, .4) vs dodge(.5, .8) = 1
        (.colorBurn, 0.5, 0.2, 1 - 0.5 / 0.6, 0.25),   // burn(.5, 1 − .5·.8) vs burn = 0
        (.linearBurn, 0.7, 0.2, 0.3, 0.35),            // .7 − .5·.8 vs max(.7 + .2 − 1, 0) = 0
        (.vividLight, 0.3, 0.9, 0.5, 0.65),            // vivid(.3, .7) = dodge(.3, .4) vs dodge(.3, .8) = 1
        (.linearLight, 0.3, 0.9, 0.7, 0.65),           // .3 + .5·.8 vs clamp(.3 + 1.8 − 1) = 1
        (.difference, 0.2, 0.8, 0.2, 0.4),             // |.2 − .4| vs |.2 − .8| = .6
        (.hardMix, 0.6, 0.3, 0.5, 0.3),                // (.6 − .5·.7)/.5 vs .6 + .3 < 1 → 0
    ]

    @Test func specialEightFormulasMatchWorkedValues() {
        for (m, b, s, fill, opacity) in Self.worked {
            #expect(m.fillWorksInFormula)
            #expect(abs(FillBlend.channel(b, s, m, fill: 0.5) - fill) < 1e-9, "\(m) Fill 50%: \(FillBlend.channel(b, s, m, fill: 0.5)) ≠ \(fill)")
            #expect(abs(FillBlend.composite(b, s, m, fill: 1, opacity: 0.5) - opacity) < 1e-9, "\(m) Opacity 50%")
            #expect(abs(fill - opacity) > 0.04, "\(m): Fill and Opacity differ")
            // the ends: Fill 0 leaves the backdrop, Fill 100% is the plain mode
            #expect(abs(FillBlend.channel(b, s, m, fill: 0) - b) < 1e-9, "\(m) Fill 0")
            #expect(abs(FillBlend.channel(b, s, m, fill: 1) - BlendMath.channel(b, s, m)) < 1e-9, "\(m) Fill 100%")
        }
        // every other mode: Fill works like Opacity
        for m in [BlendMode.normal, .multiply, .screen, .overlay, .softLight, .hardLight, .pinLight, .exclusion, .subtract, .divide] {
            #expect(!m.fillWorksInFormula)
            #expect(abs(FillBlend.channel(0.3, 0.8, m, fill: 0.4) - FillBlend.composite(0.3, 0.8, m, fill: 1, opacity: 0.4)) < 1e-9, "\(m)")
        }
    }

    /// Adobe's forum measurement: Color Burn at Fill X% = Fill 100% with a white layer at
    /// (100 − X)% clipped to it.
    @Test func colorBurnFillIsAClippedWhiteLayer() {
        for f in stride(from: 0.0, through: 1.0, by: 0.1) {
            for s in stride(from: 0.0, through: 1.0, by: 0.125) {
                let lightened = s + (1 - s) * (1 - f)
                for b in [0.1, 0.45, 0.8] {
                    #expect(abs(FillBlend.channel(b, s, .colorBurn, fill: f) - BlendMath.channel(b, lightened, .colorBurn)) < 1e-9)
                }
            }
        }
    }

    /// The same thread counts Hard Mix's output levels over a ramp: 2 at Fill 100%, 27 at 90%,
    /// 129 at 50%.
    @Test func hardMixLevelsGrowAsFillDrops() {
        func levels(_ f: Double) -> Int {
            Set((0...255).map { v in Int((FillBlend.channel(Double(v) / 255, 128.0 / 255, .hardMix, fill: f) * 255).rounded()) }).count
        }
        #expect(levels(1) == 2)
        #expect(abs(levels(0.9) - 27) <= 1, "\(levels(0.9))")
        #expect(abs(levels(0.5) - 129) <= 1, "\(levels(0.5))")
        #expect(levels(0) == 256)
    }

    @Test func compositorUsesFillInsideTheFormula() {
        for (m, b, s, fill, opacity) in Self.worked {
            var top = solid(s, s, s, "Top"); top.blend = m; top.fill = 0.5
            let out = render([solid(b, b, b, "Below"), top], 4, 4)
            let v = Int((fill * 255).rounded())
            #expect(near(px(out, 1, 1), (v, v, v, 255)), "\(m) Fill 50%: \(px(out, 1, 1)) ≠ \(v)")
            top.fill = 1; top.opacity = 0.5
            let o = Int((opacity * 255).rounded())
            #expect(near(px(render([solid(b, b, b, "Below"), top], 4, 4), 1, 1), (o, o, o, 255)), "\(m) Opacity 50%")
        }
        // over transparency the layer shows at Fill × alpha, as in any mode
        var lone = solid(1, 0, 0); lone.blend = .linearDodge; lone.fill = 0.5
        #expect(near(px(render([lone], 4, 4), 1, 1), (255, 0, 0, 128)))
        // with a layer style the special eight still take Fill in the formula
        var styled = solid(0.6, 0.6, 0.6, "Top"); styled.blend = .linearDodge; styled.fill = 0.5
        styled.styles = [.innerShadow(StyleShadow())]
        #expect(near(px(render([solid(0.6, 0.6, 0.6, "Below"), styled], 40, 40), 20, 20), (230, 230, 230, 255)))
    }

    // MARK: Channels

    @Test func uncheckedChannelsKeepWhatIsBelow() {
        var red = solid(1, 0, 0, "Red")
        red.blending.red = false
        let grey = solid(0.5, 0.5, 0.5, "Grey")
        #expect(near(px(render([grey, red], 4, 4), 1, 1), (128, 0, 0, 255)))
        red.blending = AdvancedBlending()
        red.blending.green = false; red.blending.blue = false
        #expect(near(px(render([grey, red], 4, 4), 1, 1), (255, 128, 128, 255)))
        #expect(red.blending.channelLetters == "r")
        var b = AdvancedBlending()
        let ok = b.setChannels("gb")
        #expect(ok && !b.red && b.green && b.blue)
        let bad = b.setChannels("rgba")
        #expect(!bad)
    }

    // MARK: Knockout

    @Test func knockoutDeepShowsTheBackground() throws {
        var bg = solid(1, 1, 1, "Background"); bg.isBackground = true
        let blue = solid(0, 0, 1, "Blue")
        var hole = try square((255, 0, 0), name: "Hole")
        hole.fill = 0
        #expect(near(px(render([bg, blue, hole]), 20, 20), (0, 0, 255, 255)), "no knockout: Fill 0 shows nothing")
        hole.blending.knockout = .deep
        let out = render([bg, blue, hole])
        #expect(near(px(out, 20, 20), (255, 255, 255, 255)), "punched to the Background: \(px(out, 20, 20))")
        #expect(near(px(out, 5, 5), (0, 0, 255, 255)), "outside the layer: untouched")
        // without a Background: to transparency
        let none = render([blue, hole])
        #expect(px(none, 20, 20).3 == 0, "to transparency: \(px(none, 20, 20))")
        // Opacity fades the knockout, Fill shows the content over the stop
        hole.opacity = 0.5
        #expect(near(px(render([bg, blue, hole]), 20, 20), (128, 128, 255, 255)))
        hole.opacity = 1; hole.fill = 0.5
        #expect(near(px(render([bg, blue, hole]), 20, 20), (255, 128, 128, 255)), "\(px(render([bg, blue, hole]), 20, 20))")
    }

    @Test func knockoutShallowStopsAtTheGroupOrClipBase() throws {
        var bg = solid(1, 1, 1, "Background"); bg.isBackground = true
        let green = solid(0, 1, 0, "Green")
        var hole = try square((255, 0, 0), name: "Hole")
        hole.fill = 0; hole.blending.knockout = .shallow
        var g = GroupContent(children: [solid(0, 0, 1, "Blue"), hole]); g.passThrough = false
        let group = DocLayer(.group(g), name: "Group")
        // isolated group: to the bottom of the group, so what is under the group shows
        #expect(near(px(render([bg, green, group]), 20, 20), (0, 255, 0, 255)), "\(px(render([bg, green, group]), 20, 20))")
        // Deep goes on to the Background
        var deep = hole; deep.blending.knockout = .deep
        var gd = g; gd.children = [solid(0, 0, 1, "Blue"), deep]
        #expect(near(px(render([bg, green, DocLayer(.group(gd), name: "Group")]), 20, 20), (255, 255, 255, 255)))
        // a Pass Through group is no stopping point
        var gp = g; gp.passThrough = true
        #expect(near(px(render([bg, green, DocLayer(.group(gp), name: "Group")]), 20, 20), (255, 255, 255, 255)))
        // top level: Shallow = to the Background
        #expect(near(px(render([bg, green, hole]), 20, 20), (255, 255, 255, 255)))
        // clipping set: to its base
        var base = try square((255, 255, 0), size: 30, name: "Base")
        base.blend = .normal
        var blue = solid(0, 0, 1, "Blue"); blue.clipped = true
        var clippedHole = hole; clippedHole.clipped = true
        let out = render([bg, base, blue, clippedHole])
        #expect(near(px(out, 20, 20), (255, 255, 0, 255)), "to the clip base: \(px(out, 20, 20))")
        #expect(near(px(out, 8, 8), (0, 0, 255, 255)))
    }

    // MARK: Blend Interior Effects as Group

    @Test func interiorEffectsJoinTheLayerAsAGroup() throws {
        let grey = solid(0.5, 0.5, 0.5, "Grey")
        var sq = try square((0, 0, 0))
        sq.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0)))]
        sq.blend = .multiply
        // default: the black square multiplies, then the red overlay paints over it in Normal
        #expect(near(px(render([grey, sq]), 20, 20), (255, 0, 0, 255)))
        sq.blending.blendInteriorAsGroup = true
        #expect(near(px(render([grey, sq]), 20, 20), (128, 0, 0, 255)), "red multiplied: \(px(render([grey, sq]), 20, 20))")
        // Fill 0: the overlay stays without the option, goes with the pixels with it
        sq.blend = .normal; sq.fill = 0
        #expect(near(px(render([grey, sq]), 20, 20), (128, 128, 128, 255)))
        sq.blending.blendInteriorAsGroup = false
        #expect(near(px(render([grey, sq]), 20, 20), (255, 0, 0, 255)))
    }

    // MARK: Blend Clipped Layers as Group

    @Test func clippedLayersBlendOnTheirOwnWhenNotGrouped() throws {
        let grey = solid(0.5, 0.5, 0.5, "Grey")
        var base = try square((255, 255, 255), name: "Base")
        base.blend = .multiply
        var red = solid(1, 0, 0, "Red"); red.clipped = true
        // grouped (default): red over white, the set multiplies with grey
        let on = render([grey, base, red])
        #expect(near(px(on, 20, 20), (128, 0, 0, 255)), "\(px(on, 20, 20))")
        #expect(near(px(on, 5, 5), (128, 128, 128, 255)), "outside the base")
        base.blending.blendClippedAsGroup = false
        let off = render([grey, base, red])
        #expect(near(px(off, 20, 20), (255, 0, 0, 255)), "red in Normal straight onto the composite: \(px(off, 20, 20))")
        #expect(near(px(off, 5, 5), (128, 128, 128, 255)), "still limited to the base")
        // the clipped layer's own mode now meets the composite below the base
        red.blend = .multiply
        #expect(near(px(render([grey, base, red]), 20, 20), (128, 0, 0, 255)))
    }

    // MARK: Transparency Shapes Layer

    @Test func transparencyShapesLayerOffSpreadsEffectsOverTheLayer() throws {
        let white = solid(1, 1, 1, "White")
        var sq = try square((0, 0, 0))
        sq.styles = [.colorOverlay(StyleColorOverlay(color: RGB(0, 0, 1)))]
        #expect(near(px(render([white, sq]), 5, 5), (255, 255, 255, 255)))
        sq.blending.transparencyShapesLayer = false
        #expect(near(px(render([white, sq]), 5, 5), (0, 0, 255, 255)), "the overlay covers the whole layer")
        // …shaped by its masks
        sq.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]), linked: false)
        let out = render([white, sq])
        #expect(near(px(out, 5, 5), (0, 0, 255, 255)) && near(px(out, 35, 5), (255, 255, 255, 255)), "\(px(out, 5, 5)) \(px(out, 35, 5))")
        // knockout follows the same shape
        var bg = solid(1, 0, 0, "Background"); bg.isBackground = true
        var ko = try square((0, 0, 0)); ko.fill = 0; ko.blending.knockout = .deep; ko.blending.transparencyShapesLayer = false
        let k = render([bg, solid(0, 1, 0, "Green"), ko])
        #expect(near(px(k, 5, 5), (255, 0, 0, 255)), "knocked out everywhere: \(px(k, 5, 5))")
    }

    // MARK: Masks that hide effects

    @Test func layerMaskHidesEffectsInsteadOfShapingThem() throws {
        let white = solid(1, 1, 1, "White")
        var sq = try square((0, 0, 0))
        var st = StyleStroke(); st.width = 3; st.position = .outside; st.color = RGB(1, 0, 0)
        sq.styles = [.stroke(st)]
        // canvas mask: hide x ≥ 20 (the square's right half)
        sq.mask = LayerMask(Mask(base: 0, items: [MaskItem(.add, .path(.rectangle(CGRect(x: 0, y: 0, width: 0.5, height: 1))))]), linked: false)
        let shaped = render([white, sq])
        #expect(near(px(shaped, 21, 20), (255, 0, 0, 255)), "the mask shapes the stroke: a ring along its edge \(px(shaped, 21, 20))")
        #expect(near(px(shaped, 13, 20), (255, 0, 0, 255)), "left outer stroke")
        sq.blending.layerMaskHidesEffects = true
        let hidden = render([white, sq])
        #expect(near(px(hidden, 21, 20), (255, 255, 255, 255)), "no ring at the mask's edge: \(px(hidden, 21, 20))")
        #expect(near(px(hidden, 27, 20), (255, 255, 255, 255)), "the right outer stroke is hidden by the mask")
        #expect(near(px(hidden, 13, 20), (255, 0, 0, 255)) && near(px(hidden, 17, 20), (0, 0, 0, 255)))
        // vector mask: the same switch
        var v = try square((0, 0, 0)); v.styles = [.stroke(st)]
        var vm = VectorMask(path: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 40))); vm.linked = false
        v.vectorMask = vm
        #expect(near(px(render([white, v]), 21, 20), (255, 0, 0, 255)))
        v.blending.vectorMaskHidesEffects = true
        #expect(near(px(render([white, v]), 21, 20), (255, 255, 255, 255)))
    }

    // MARK: Blend If and the styles

    @Test func blendIfLeavesEffectsUnlessInteriorIsGrouped() throws {
        let white = solid(1, 1, 1, "White")
        var sq = try square((0, 0, 0))
        sq.styles = [.colorOverlay(StyleColorOverlay(color: RGB(1, 0, 0)))]
        var b = BlendIf(); b.gray.this = BlendIfRange(20, 20, 255, 255)        // the black pixels drop out
        sq.blendIf = b
        #expect(near(px(render([white, sq]), 20, 20), (255, 0, 0, 255)), "the overlay paints after the blend")
        sq.blending.blendInteriorAsGroup = true
        #expect(near(px(render([white, sq]), 20, 20), (255, 255, 255, 255)), "merged into the pixels, it drops out with them")
        // exterior effects never follow Blend If
        var d = StyleShadow(); d.distance = 6; d.size = 0; d.opacity = 1; d.blend = .normal
        var sh = try square((0, 0, 0)); sh.styles = [.dropShadow(d)]
        var u = BlendIf(); u.gray.underlying = BlendIfRange(0, 0, 200, 200)  // hidden over white
        sh.blendIf = u
        let out = render([white, sh])
        #expect(near(px(out, 20, 20), (0, 0, 0, 255)) == false, "the layer drops out over white")
        #expect(px(out, 23, 28).0 < 20, "the shadow stays: \(px(out, 23, 28))")
    }

    // MARK: Model

    @Test func codecIsLenientAndBackwardCompatible() throws {
        var l = solid(1, 0, 0)
        #expect(try String(decoding: JSONEncoder().encode(l), as: UTF8.self).contains("advancedBlending") == false, "defaults aren't stored")
        l.blending.knockout = .deep
        l.blending.green = false
        l.blending.blendClippedAsGroup = false
        l.blending.layerMaskHidesEffects = true
        let back = try JSONDecoder().decode(DocLayer.self, from: JSONEncoder().encode(l))
        #expect(back.blending == l.blending && back.advancedBlending != nil)
        // bad values fall back one by one
        let json = #"{"content":{"fill":{"_0":{"kind":{"solid":{"_0":{"r":1,"g":0,"b":0}}}}}},"name":"X","advancedBlending":{"knockout":"sideways","red":false,"blendInteriorAsGroup":"yes","transparencyShapesLayer":false}}"#
        if let d = try? JSONDecoder().decode(DocLayer.self, from: Data(json.utf8)) {
            #expect(d.blending.knockout == .none && !d.blending.red && !d.blending.blendInteriorAsGroup && !d.blending.transparencyShapesLayer)
        }
        let all = try JSONDecoder().decode(AdvancedBlending.self, from: Data(#"{"knockout":"shallow","vectorMaskHidesEffects":true,"junk":1}"#.utf8))
        #expect(all.knockout == .shallow && all.vectorMaskHidesEffects && all.blendClippedAsGroup && all.transparencyShapesLayer)
        // setting the defaults back clears the stored value
        l.blending = AdvancedBlending()
        #expect(l.advancedBlending == nil)
    }

    // MARK: PSD

    @Test func psdRoundTripsBlendingOptionsAndBlendIf() throws {
        var a = try square((200, 40, 40), name: "A")
        a.blending.knockout = .shallow
        a.blending.blue = false
        a.blending.blendInteriorAsGroup = true
        a.blending.blendClippedAsGroup = false
        a.blending.transparencyShapesLayer = false
        a.blending.layerMaskHidesEffects = true
        a.blending.vectorMaskHidesEffects = true
        var bi = BlendIf()
        bi.gray.this = BlendIfRange(10, 40, 200, 230)
        bi.red.underlying = BlendIfRange(0, 0, 128, 128)
        a.blendIf = bi
        var b = try square((40, 200, 40), name: "B")
        b.blending.knockout = .deep
        let c = try square((40, 40, 200), name: "C")              // defaults: no blocks
        let doc = PhotonDocument(canvas: DocCanvas(width: 40, height: 40), layers: [solid(1, 1, 1, "White"), a, b, c])
        let (data, report) = try PSDExport.data(doc, renderer: renderer)
        #expect(!report.notes.contains { $0.contains("Blend If") })
        let file = try PSDFile.parse(data)
        let ra = try #require(file.layers.first { $0.displayName == "A" })
        #expect(ra.block("knko") == Data([1, 0, 0, 0]) && ra.block("infx") == Data([1, 0, 0, 0]) && ra.block("clbl") == Data([0, 0, 0, 0]))
        #expect(ra.block("tsly") == Data([0, 0, 0, 0]) && ra.block("lmgm") == Data([1, 0, 0, 0]) && ra.block("vmgm") == Data([1, 0, 0, 0]))
        #expect(ra.block("brst") == Data([0, 0, 0, 2]), "blue (channel 2) left out")
        #expect(ra.blendingRanges?.prefix(8) == Data([10, 40, 200, 230, 0, 0, 255, 255]))
        #expect(file.layers.first { $0.displayName == "B" }?.block("knko") == Data([2, 0, 0, 0]))
        let rc = try #require(file.layers.first { $0.displayName == "C" })
        #expect(rc.block("knko") == nil && rc.block("brst") == nil)

        let dir = DocumentPackage(directory: TestImages.dir().appendingPathComponent("AdvBack-\(UUID().uuidString).photon", isDirectory: true))
        try dir.ensureFolders()
        let back = try PSDImport.read(data: data, into: dir).document
        let ba = try #require(back.allLayers.first { $0.name == "A" })
        #expect(ba.blending == a.blending)
        #expect(ba.blendIf == bi)
        #expect(back.allLayers.first { $0.name == "B" }?.blending.knockout == .deep)
        let bc = try #require(back.allLayers.first { $0.name == "C" })
        #expect(bc.advancedBlending == nil && bc.blendIf == nil)
    }

    // MARK: Moving effects between layers

    @Test func dragEffectsMovesOrCopies() throws {
        var a = solid(1, 0, 0, "A"), b = solid(0, 1, 0, "B")
        a.styles = [.dropShadow(StyleShadow()), .stroke(StyleStroke())]
        b.styles = [.outerGlow(StyleGlow())]
        var doc = PhotonDocument(canvas: DocCanvas(width: 10, height: 10), layers: [a, b])
        try StyleTransfer.transfer(from: a.id, to: b.id, copy: true, in: &doc)
        #expect(doc.layer(a.id)?.styles.count == 2 && doc.layer(b.id)?.styles.map(\.kind) == [.dropShadow, .stroke], "all: replaces the target's")
        try StyleTransfer.transfer(from: a.id, to: b.id, index: 1, copy: false, in: &doc)
        #expect(doc.layer(a.id)?.styles.map(\.kind) == [.dropShadow], "moved one")
        #expect(doc.layer(b.id)?.styles.map(\.kind) == [.dropShadow, .stroke, .stroke], "strokes can repeat")
        doc.update(b.id) { $0.styles = [.bevel(StyleBevel())] }
        doc.update(a.id) { $0.styles = [.bevel(StyleBevel()), .satin(StyleSatin())] }
        try StyleTransfer.transfer(from: a.id, to: b.id, index: 0, copy: true, in: &doc)
        #expect(doc.layer(b.id)?.styles.count == 1, "one Bevel per layer: replaced")
        #expect(throws: StyleTransfer.Failure.sameLayer) { try StyleTransfer.transfer(from: a.id, to: a.id, copy: true, in: &doc) }
        var adj = DocLayer(.adjustment(.invert)); adj.name = "Inv"
        doc.layers.append(adj)
        #expect(throws: StyleTransfer.Failure.cannotHaveStyles("Inv")) { try StyleTransfer.transfer(from: a.id, to: adj.id, copy: true, in: &doc) }
        #expect(StyleTransfer.label(copy: true, one: false) == "Copy Effects" && StyleTransfer.label(copy: false, one: true) == "Move Effect")
    }
}
