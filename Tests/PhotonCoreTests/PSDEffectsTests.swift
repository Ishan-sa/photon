import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import PhotonCore

/// Layer styles as Photoshop layer effects in a PSD ('lfx2'/'lmfx', 'Patt', Global Light), and back.
struct PSDEffectsTests {
    let package: DocumentPackage
    let renderer: DocumentRenderer

    init() throws {
        package = DocumentPackage(directory: TestImages.dir().appendingPathComponent("PSDFX.photon", isDirectory: true))
        try package.ensureFolders()
        renderer = DocumentRenderer(package: package)
    }

    func target() throws -> DocumentPackage {
        let p = DocumentPackage(directory: TestImages.dir().appendingPathComponent("PSDFXBack-\(UUID().uuidString).photon", isDirectory: true))
        try p.ensureFolders()
        return p
    }

    func paint(_ name: String, _ w: Int, _ h: Int, at c: CGPoint, _ rgb: (UInt8, UInt8, UInt8)) throws -> DocLayer {
        let id = try package.addAsset(image: TestImages.cgImage(w, h) { _, _ in rgb }, format: .legacy)
        return DocLayer(.paint(PaintContent(width: w, height: h, transform: LayerTransform(x: Double(c.x), y: Double(c.y)), bitmapAssetID: id)),
                        name: name)
    }

    /// One of every style, off their defaults, plus a second drop shadow and stroke (lmfx).
    static func everyStyle() -> [LayerStyle] {
        var ds = StyleShadow(); ds.distance = 7; ds.size = 9; ds.spread = 20; ds.angle = 45; ds.useGlobalLight = false
        ds.color = RGB(0.2, 0.1, 0.4); ds.opacity = 0.6; ds.contour = .cone; ds.antiAlias = true; ds.knocksOut = false; ds.noise = 0.1
        var ds2 = StyleShadow(); ds2.distance = 2; ds2.size = 0; ds2.blend = .normal; ds2.useGlobalLight = true
        var ins = StyleShadow(); ins.blend = .overlay; ins.distance = 3; ins.contour = .ringDouble
        var og = StyleGlow(); og.size = 12; og.spread = 10; og.range = 70; og.technique = .precise
        var g = GradientFill(); g.stops = [GradientStop(0, RGB(1, 0, 0)), GradientStop(0.5, RGB(0, 1, 0)), GradientStop(1, RGB(0, 0, 1))]
        g.midpoints = [0.25, 0.75]
        g.opacityStops = [GradientOpacityStop(0, 1, midpoint: 0.25), GradientOpacityStop(1, 0.5)]
        og.gradient = g
        var ig = StyleGlow(); ig.source = .center; ig.color = RGB(1, 0.5, 0); ig.contour = .halfRound
        var st = StyleStroke(); st.width = 4; st.position = .center; st.color = RGB(0, 0.5, 1)
        var st2 = StyleStroke(); st2.width = 2; st2.position = .inside; st2.shapeBurst = true; st2.gradient = g
        var st3 = StyleStroke(); st3.width = 3; st3.fillType = .pattern; st3.pattern = PatternFill(.dots, scale: 50); st3.pattern?.linked = false
        var go = StyleGradientOverlay(); go.gradient = g; go.gradient.angle = 30; go.gradient.style = .radial; go.gradient.scale = 80
        go.gradient.reverse = true; go.alignWithLayer = false; go.blend = .softLight; go.opacity = 0.5
        var bv = StyleBevel(); bv.style = .pillowEmboss; bv.technique = .chiselSoft; bv.depth = 250; bv.up = false; bv.size = 7; bv.soften = 2
        bv.glossContour = .ring; bv.glossAntiAlias = true; bv.contourEnabled = true; bv.contour = .cone; bv.contourRange = 70
        bv.textureEnabled = true; bv.texture = PatternFill(.noise, scale: 200); bv.textureDepth = -150; bv.textureInvert = true
        var sat = StyleSatin(); sat.angle = 40; sat.distance = 5; sat.invert = false; sat.contour = .ring
        var po = StylePatternOverlay(PatternFill(.stripes, scale: 75, angle: 30)); po.pattern.offsetX = 3; po.blend = .multiply
        var off = LayerStyle.colorOverlay(StyleColorOverlay(color: RGB(0.3, 0.6, 0.9), blend: .color, opacity: 0.4)); off.enabled = false
        return [.dropShadow(ds), .dropShadow(ds2), .innerShadow(ins), .outerGlow(og), .innerGlow(ig), .stroke(st), .stroke(st2), .stroke(st3),
                off, .gradientOverlay(go), .bevel(bv), .satin(sat), .patternOverlay(po)]
    }

    /// The same styles within rounding (settings as the CLI lists them, gradients and contours).
    static func same(_ a: [LayerStyle], _ b: [LayerStyle]) -> Bool {
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) {
            let dx = LayerStyleParams.describe(x), dy = LayerStyleParams.describe(y)
            guard dx.count == dy.count, zip(dx, dy).allSatisfy({ $0 == $1 }) else {
                print("differs:", dx.filter { p in !dy.contains { $0 == p } }, "vs", dy.filter { p in !dx.contains { $0 == p } })
                return false
            }
            for t in stride(from: 0.0, through: 1.0, by: 0.05) {
                for (gx, gy) in zip(gradients(x), gradients(y)) {
                    let cx = gx.color(at: t), cy = gy.color(at: t)
                    guard abs(cx.r - cy.r) + abs(cx.g - cy.g) + abs(cx.b - cy.b) < 0.02, abs(gx.opacity(at: t) - gy.opacity(at: t)) < 0.02 else {
                        print("gradient differs at", t); return false
                    }
                }
                for (cx, cy) in zip(contours(x), contours(y)) where abs(cx.value(t) - cy.value(t)) > 0.01 { print("contour", t); return false }
            }
        }
        return true
    }

    static func gradients(_ s: LayerStyle) -> [GradientFill] {
        switch s {
        case .outerGlow(let x), .innerGlow(let x): x.gradient.map { [$0] } ?? []
        case .stroke(let x): x.gradient.map { [$0] } ?? []
        case .gradientOverlay(let x): [x.gradient]
        default: []
        }
    }

    static func contours(_ s: LayerStyle) -> [StyleContour] {
        switch s {
        case .dropShadow(let x), .innerShadow(let x): [x.contour]
        case .outerGlow(let x), .innerGlow(let x): [x.contour]
        case .bevel(let x): [x.glossContour, x.contour]
        case .satin(let x): [x.contour]
        default: []
        }
    }

    @Test func layerEffectsRoundTrip() throws {
        let canvas = DocCanvas(width: 60, height: 60)
        var l = try paint("FX", 30, 30, at: CGPoint(x: 30, y: 30), (200, 120, 40))
        l.styles = Self.everyStyle()
        l.fill = 0.7
        var doc = PhotonDocument(canvas: canvas, layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White"), l])
        doc.globalLightAngle = 75; doc.globalLightAltitude = 40
        let (data, report) = try PSDExport.data(doc, renderer: renderer)
        #expect(report.bakedStyles.isEmpty)
        #expect(report.effects == ["FX"])
        let file = try PSDFile.parse(data)
        let rec = try #require(file.layers.last)
        #expect(rec.block("lfx2") != nil && rec.block("lmfx") != nil, "lmfx carries the repeated kinds")
        #expect(file.globalBlocks.contains { $0.key == "Patt" })

        let back = try PSDImport.read(data: data, into: try target())
        #expect(back.warnings.isEmpty, "\(back.warnings)")
        let bl = back.document.layers[1]
        // Photon lists them in the dialog's order (each kind's instances in their own order)
        let order = { (s: LayerStyle) in LayerStyleKind.allCases.firstIndex(of: s.kind)! }
        let sorted = l.styles.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element)
        #expect(Self.same(bl.styles, sorted))
        #expect(abs(bl.fill - 0.7) < 0.01)
        #expect(back.document.globalLightAngle == 75 && back.document.globalLightAltitude == 40)
    }

    @Test func importedEffectsLookTheSame() throws {
        let canvas = DocCanvas(width: 48, height: 48)
        var l = try paint("Box", 20, 20, at: CGPoint(x: 24, y: 24), (40, 90, 200))
        var d = StyleShadow(); d.distance = 5; d.size = 4; d.useGlobalLight = true
        var bv = StyleBevel(); bv.size = 4; bv.useGlobalLight = true
        var st = StyleStroke(); st.width = 3; st.color = RGB(1, 0.8, 0)
        l.styles = [.dropShadow(d), .satin(StyleSatin()), .patternOverlay({ var o = StylePatternOverlay(PatternFill(.checker)); o.opacity = 0.4; return o }()),
                    .stroke(st), .bevel(bv)]
        var doc = PhotonDocument(canvas: canvas, layers: [DocLayer(.fill(FillContent(.solid(.white))), name: "White"), l])
        doc.globalLightAngle = 60
        let (data, _) = try PSDExport.data(doc, renderer: renderer)
        let pkg = try target()
        let back = try PSDImport.read(data: data, into: pkg).document
        let a = TestImages.srgb8(renderer.render(doc, scale: 1)).p
        let b = TestImages.srgb8(DocumentRenderer(package: pkg).render(back, scale: 1)).p
        let maxd = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 999
        #expect(maxd <= 3, "max \(maxd)")
    }

    @Test func documentPatternsTravelInThePSD() throws {
        // a pattern only this document has (not built in, not in the library)
        let tile = try TestImages.cgImage(8, 8) { x, y in (x < 4) != (y < 4) ? (255, 0, 0) : (0, 0, 255) }
        let asset = try package.addAsset(image: tile, format: .legacy)
        let p = PatternFill(patternID: "doc-only-\(UUID().uuidString)", name: "Red Blue", assetID: asset)
        var l = try paint("P", 16, 16, at: CGPoint(x: 16, y: 16), (0, 0, 0))
        l.styles = [.patternOverlay(StylePatternOverlay(p))]
        let doc = PhotonDocument(canvas: DocCanvas(width: 32, height: 32), layers: [l])
        let (data, _) = try PSDExport.data(doc, renderer: renderer)
        let pkg = try target()
        let back = try PSDImport.read(data: data, into: pkg)
        #expect(back.warnings.isEmpty, "\(back.warnings)")
        guard case .patternOverlay(let o)? = back.document.layers[0].styles.first else { Issue.record("no overlay"); return }
        #expect(o.pattern.name == "Red Blue" && o.pattern.assetID != nil)
        let a = TestImages.srgb8(renderer.render(doc, scale: 1)).p
        let b = TestImages.srgb8(DocumentRenderer(package: pkg).render(back.document, scale: 1)).p
        #expect(zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 999 <= 2)
    }

    @Test func unrepresentableStylesBakeAndGroupsKeepTheirs() throws {
        var l = try paint("Two satins", 10, 10, at: CGPoint(x: 10, y: 10), (0, 0, 0))
        l.styles = [.satin(StyleSatin()), .satin(StyleSatin())]
        var g = DocLayer(.group(GroupContent(children: [try paint("In", 6, 6, at: CGPoint(x: 5, y: 5), (255, 0, 0))])), name: "G")
        g.styles = [.stroke(StyleStroke())]
        let doc = PhotonDocument(canvas: DocCanvas(width: 20, height: 20), layers: [l, g])
        let (data, report) = try PSDExport.data(doc, renderer: renderer)
        #expect(report.bakedStyles == ["Two satins"] && report.effects == ["G"] && report.notes.isEmpty)
        let back = try PSDImport.read(data: data, into: try target()).document
        #expect(back.layers[0].styles.isEmpty)
        #expect(back.layers[1].styles.map(\.kind) == [.stroke])
    }
}

extension PSDEffectsTests {
    @Test func everyBlendModeHasAnEffectKey() {
        for m in BlendMode.allCases {
            let v = PSDEffects.blend(m)
            #expect(PSDEffects.blend(v) == (m, true), "\(m)")
        }
    }
}
